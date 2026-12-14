import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../desktop_player_bindings.dart';
import '../../models.dart';
import '../../picture_in_picture.dart';
import '../../playback_session.dart';
import '../../wide_window.dart';
import '../app_scope.dart';
import '../widgets/focus_ring.dart';
import 'detail_playback_route.dart';
import 'mini_player.dart';
import 'playback_handle.dart';
import 'playback_sheets.dart';
import 'player_surface.dart';
import 'player_input.dart';
import 'window_fullscreen.dart';

class PlayerPage extends StatefulWidget {
  const PlayerPage({
    super.key,
    required this.store,
    required this.handle,
    this.padFullscreen,
    this.backExitsPage = false,
    this.onWindowFullscreen,
    this.onMiniWindow,
    this.videoVisible = true,
  });
  final LocalStore store;
  final PlaybackHandle handle;
  final ValueNotifier<bool>? padFullscreen;

  /// 从悬浮窗进全屏时返回直接退页回窗，不先退全屏落中间页。
  final bool backExitsPage;
  final ValueChanged<bool>? onWindowFullscreen;
  final VoidCallback? onMiniWindow;
  final bool videoVisible;

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> with WidgetsBindingObserver {
  final _focus = FocusNode(debugLabel: 'player');
  final _hint = ValueNotifier('');
  Timer? _hintTimer;
  late bool _wide = widget.store.playerWide;
  final _pip = PictureInPicture.instance;
  late ({double? aspect, bool mini}) _lastWideInputs;
  bool _wideSyncScheduled = false;
  bool _windowFullscreen = false;
  LogicalKeyboardKey? _seekKey;
  int? _seekEpisode;
  late final _inputs = PlayerInputController(
    session: () => _playback,
    scope: PlayerInputScope.video,
    onFullscreen: () => unawaited(_toggleFullscreen()),
    onHint: _say,
  );

  PlaybackSession get _playback => widget.handle.session;
  List<Episode> get _episodes => _playback.detail.episodes;
  bool get _touch => widget.padFullscreen != null;
  bool get _fullscreen => widget.padFullscreen?.value ?? _windowFullscreen;
  bool get _desktopWindow => desktopPlatform && !_touch;
  bool get _wideAllowed =>
      !_touch &&
      !_playback.audio &&
      _playback.aspectKnown &&
      _playback.aspectRatio >= 1;
  bool get _wideEffective => _wide && _wideAllowed;
  bool get _widePaused => !_desktopWindow || _fullscreen || _pip.window;
  ({double? aspect, bool mini}) get _wideInputs => (
    aspect: _wideAllowed
        ? wideTargetAspect(_playback.aspectRatio, _playback.videoFit)
        : null,
    mini: _pip.window,
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_key);
    _lastWideInputs = _wideInputs;
    _playback.addListener(_wideChanged);
    _pip.addListener(_wideChanged);
    if (_wideEffective) unawaited(_syncWideWindow());
  }

  @override
  void didUpdateWidget(PlayerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.handle.session != _playback) {
      oldWidget.handle.session.removeListener(_wideChanged);
      _playback.addListener(_wideChanged);
    }
    if (desktopPlatform &&
        oldWidget.padFullscreen == null &&
        _touch &&
        !_fullscreen &&
        !_pip.window) {
      unawaited(WideWindow.instance.restore());
    }
    _wideChanged();
  }

  void _wideChanged() {
    final next = _wideInputs;
    if (next == _lastWideInputs) return;
    final allowedChanged =
        (next.aspect == null) != (_lastWideInputs.aspect == null);
    _lastWideInputs = next;
    if (allowedChanged) setState(() {});
    unawaited(_syncWideWindow());
  }

  Future<void> _syncWideWindow() async {
    if (_widePaused) return;
    final window = WideWindow.instance;
    if (!_wideEffective) return window.restore();
    if (_wideSyncScheduled) return;
    _wideSyncScheduled = true;
    Future<void> pending;
    do {
      pending = window.settled;
      await pending;
      await WidgetsBinding.instance.endOfFrame;
    } while (mounted && !_widePaused && pending != window.settled);
    _wideSyncScheduled = false;
    if (!mounted || _widePaused || !_wideEffective) return;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return window.sync(
      aspectRatio: _lastWideInputs.aspect!,
      clientSize: MediaQuery.sizeOf(context),
      devicePixelRatio: dpr,
      displaySize: View.of(context).display.size / dpr,
    );
  }

  @override
  void dispose() {
    _playback.removeListener(_wideChanged);
    _pip.removeListener(_wideChanged);
    HardwareKeyboard.instance.removeHandler(_key);
    _cancelSeekBoost();
    WidgetsBinding.instance.removeObserver(this);
    _hintTimer?.cancel();
    _hint.dispose();
    _focus.dispose();
    if (!_pip.window) {
      if (_windowFullscreen) {
        widget.onWindowFullscreen?.call(false);
        unawaited(_setFullScreen(false));
      }
      if (_desktopWindow) unawaited(WideWindow.instance.restore());
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _playback.setForeground(playerVisible(state));
    if (state != AppLifecycleState.resumed) _cancelSeekBoost();
  }

  void _cancelSeekBoost() {
    if (_seekKey == null) return;
    _seekKey = null;
    _seekEpisode = null;
    _playback.endBoost();
  }

  Future<void> _setFullScreen(bool value) => WideWindow.instance.transition(
    () => setWindowFullScreen(value, waitForTransition: true),
  );

  Future<void> _toggleFullscreen() async {
    if (_playback.locked) return _say(tr('已锁定，点屏幕显示锁图标'));
    if (widget.padFullscreen case final pad?) {
      pad.value = !pad.value;
      _focus.requestFocus();
      return;
    }
    final next = !_windowFullscreen;
    widget.onWindowFullscreen?.call(next);
    setState(() => _windowFullscreen = next);
    _focus.requestFocus();
    await _setFullScreen(next);
    if (mounted && !next) unawaited(_syncWideWindow());
  }

  void _toggleWide() {
    if (!_wideAllowed) return;
    setState(() => _wide = !_wide);
    _focus.requestFocus();
    unawaited(_syncWideWindow());
    unawaited(widget.store.setPlayerWide(_wide).catchError((Object _) {}));
  }

  void _back() {
    if (_playback.locked) {
      _say(tr('已锁定，点屏幕显示锁图标'));
    } else if (_fullscreen && widget.backExitsPage) {
      unawaited(Navigator.maybePop(context));
    } else if (_fullscreen) {
      unawaited(_toggleFullscreen());
    } else if (_wideEffective) {
      _toggleWide();
    } else {
      unawaited(Navigator.maybePop(context));
    }
  }

  void _say(String text) {
    _hintTimer?.cancel();
    _hint.value = text;
    _hintTimer = Timer(const Duration(milliseconds: 1200), () {
      _hint.value = '';
    });
  }

  void _seek(int seconds) {
    final target = _playback.seekBy(seconds);
    if (target == null) return;
    _say(
      seconds > 0
          ? tr('快进至 {0}', [formatClock(target)])
          : tr('后退至 {0}', [formatClock(target)]),
    );
  }

  void _volume(double volume) => _say(
    volume == 0
        ? tr('已静音')
        : volume > 100
        ? tr('音量 {0}% · 增强', [volume.round()])
        : tr('音量 {0}%', [volume.round()]),
  );

  void _episode(int direction) {
    final target = _playback.index + direction;
    if (target < 0) return _say(tr('已经是第一集'));
    if (target >= _episodes.length) return _say(tr('已经是最后一集'));
    unawaited(_playback.play(target));
    _say(tr('第 {0} 集', [_episodes[target].number]));
  }

  bool _key(KeyEvent event) {
    if (!mounted) return false;
    final key = event.logicalKey;
    final down = event is KeyDownEvent;
    final repeat = down || event is KeyRepeatEvent;
    if (key == _seekKey && event is KeyUpEvent) {
      _seekKey = null;
      final sameEpisode = _seekEpisode == _playback.index;
      _seekEpisode = null;
      if (!_playback.endBoost() && sameEpisode) _seek(5);
      PlayerKeyClaim.claim(event);
      return true;
    }
    if (PlayerKeyClaim.isClaimed(event) ||
        PictureInPicture.instance.shown ||
        ModalRoute.of(context)?.isCurrent == false ||
        focusedTextField() != null) {
      return false;
    }
    final keyboard = HardwareKeyboard.instance;
    if (key == LogicalKeyboardKey.escape &&
        !keyboard.isAltPressed &&
        !keyboard.isControlPressed &&
        !keyboard.isMetaPressed &&
        !keyboard.isShiftPressed) {
      if (down) _back();
      PlayerKeyClaim.claim(event);
      return true;
    }
    final action = _inputs.bindings.resolveKey(event, PlayerInputScope.video);
    if (_playback.locked) {
      if (action == PlayerInputAction.fullscreen) {
        if (down) unawaited(_toggleFullscreen());
        PlayerKeyClaim.claim(event);
        return true;
      }
      return false;
    }
    switch (action) {
      case PlayerInputAction.fullscreen:
        if (down) unawaited(_toggleFullscreen());
      case PlayerInputAction.playPause:
        if (down) _playback.togglePlayback();
      case PlayerInputAction.seekForward:
        if (down) {
          _seekKey = key;
          _seekEpisode = _playback.index;
          _playback.beginBoost();
        }
      case PlayerInputAction.seekBackward:
        if (down) _seek(-5);
      case PlayerInputAction.volumeUp:
        if (repeat) _volume(_playback.changeVolume(5));
      case PlayerInputAction.volumeDown:
        if (repeat) _volume(_playback.changeVolume(-5));
      case PlayerInputAction.mute:
        if (down) _volume(_playback.toggleMute());
      case PlayerInputAction.nextEpisode:
        if (down) _episode(1);
      case PlayerInputAction.previousEpisode:
        if (down) _episode(-1);
      default:
        return false;
    }
    PlayerKeyClaim.claim(event);
    return true;
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_playback.locked && !_fullscreen && !_wideEffective,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) _back();
    },
    child: Focus(
      focusNode: _focus,
      autofocus: true,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: Theme(
            data: playerTheme(context),
            child: PlayerSurface(
              handle: widget.handle,
              hint: _hint,
              touch: _touch,
              fullscreen: _fullscreen,
              wide: _wideEffective,
              showDetailsBack: DetailPlaybackRoute.available(context),
              onBack: _back,
              onFullscreen: () => unawaited(_toggleFullscreen()),
              onWide: _wideAllowed ? _toggleWide : null,
              onWheel: (event) => _inputs.wheel(event, context),
              onPointerDown: (event) => _inputs.pointerDown(event, context),
              onMiniWindow: widget.onMiniWindow,
              videoVisible: widget.videoVisible,
              onSurface: _focus.requestFocus,
              onSay: _say,
            ),
          ),
        ),
      ),
    ),
  );
}
