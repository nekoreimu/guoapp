import 'dart:convert';

import 'package:duanju_app/background_playback.dart';
import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_session.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/detail/detail_page.dart';
import 'package:duanju_app/ui/player/detail_playback_route.dart';
import 'package:duanju_app/ui/player/docked_playback_bar.dart';
import 'package:duanju_app/ui/player/episode_grid.dart';
import 'package:duanju_app/ui/player/landscape_player_page.dart';
import 'package:duanju_app/ui/player/playback_handle.dart';
import 'package:duanju_app/ui/player/player_controls.dart';
import 'package:duanju_app/ui/player/player_surface.dart';
import 'package:duanju_app/ui/player/player_video.dart';
import 'package:duanju_app/ui/player/portrait_player_page.dart';
import 'package:duanju_app/ui/shell/app_shell.dart';
import 'package:duanju_app/ui/widgets/follow_button.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_player.dart';
import 'support/fakes.dart';
import 'support/source_fixture.dart';

class _Repository extends FakeRepository {
  static final _testCover = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg==',
  );

  @override
  CoverAsset? cachedCover(Drama drama) => CoverAsset.memory(_testCover);

  @override
  Future<CoverAsset> cover(Drama drama, {bool force = false}) async =>
      CoverAsset.memory(_testCover);

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) async => const PlaybackPlan(url: 'https://media.test/1.mp4');
}

Future<BackgroundPlaybackController> _play(
  WidgetTester tester, {
  bool landscape = false,
  Size? viewport,
  bool wide = false,
  FormFactor form = FormFactor.phone,
  bool autoHide = true,
  bool inShell = false,
  bool v3 = true,
  String description = '',
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize =
      viewport ?? (landscape ? const Size(960, 450) : const Size(440, 900));
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final store = (await tester.runAsync(() async {
    final store = await openStore();
    if (!v3) await store.setV3Ui(false);
    if (wide) await store.setPlayerWide(true);
    await store.setPlaybackPreferences(
      store.playbackPreferences.copyWith(
        directPlay: true,
        autoHideControls: autoHide,
        keepPlayingOnExit: true,
        portraitStyleForWide: false,
      ),
    );
    return store;
  }))!;
  final show = Drama(
    id: 'hongguo:example',
    source: 'hongguo',
    title: 'example',
    description: description,
    episodes: 3,
  );
  final detail = dramaDetail(show, count: 3);
  final repository = _Repository()
    ..details[show.id] = detail
    ..jobs = [];
  final player = FakePlayer();
  final session = PlaybackSession(
    repository: repository,
    store: store,
    detail: detail,
    player: player,
    index: 0,
    autoplay: true,
  );
  final background = BackgroundPlaybackController();
  addTearDown(background.dispose);
  background.dock(PlaybackHandle.forSession(session));
  final nav = GlobalKey<NavigatorState>();
  await tester.pumpWidget(
    AppScope(
      repository: repository,
      formFactor: form,
      backgroundPlayback: background,
      child: MaterialApp(
        theme: ThemeData.dark().copyWith(splashFactory: NoSplash.splashFactory),
        navigatorKey: nav,
        home: inShell
            ? AppShell(store: store)
            : const Scaffold(body: Text('剧库')),
      ),
    ),
  );
  final navigator = inShell
      ? tester.state<NavigatorState>(find.byType(Navigator).last)
      : nav.currentState!;
  navigator.push(
    MaterialPageRoute<void>(
      builder: (_) => DetailPage(store: store, drama: show),
    ),
  );
  await tester.pump();
  player.resize(landscape ? 1920 : 1080, landscape ? 1080 : 1920);
  player.progress(
    const Duration(seconds: 1),
    duration: const Duration(minutes: 2),
  );
  await tester.pumpAndSettle();
  return background;
}

void _expectPlaybackOnly() {
  expect(find.byType(FollowPill), findsNothing);
  expect(find.byType(FollowIcon), findsNothing);
  expect(find.byIcon(Icons.download_rounded), findsNothing);
  expect(find.byTooltip('下载选集'), findsNothing);
}

void main() {
  setUpAll(installSourceFixture);
  final back = find.byTooltip('返回详情页');

  testWidgets('iOS clock skips ticks in the same second and follows seeks', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      final player = FakePlayer();
      var builds = 0;
      await tester.pumpWidget(
        PlaybackProgressBuilder(
          player: player,
          listenBuffer: false,
          builder: (_) {
            builds++;
            return const SizedBox.shrink();
          },
        ),
      );
      for (final ms in [1000, 1100, 1700, 1999]) {
        player.progress(Duration(milliseconds: ms));
        await tester.pump();
      }
      expect(builds, 2);
      player.progress(const Duration(seconds: 2));
      await tester.pump();
      player.progress(Duration.zero);
      await tester.pump();
      expect(builds, 4);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets(
    'portrait episode picker only switches episodes and restores controls',
    (tester) async {
      final background = await _play(tester);
      final session = tester
          .widget<PortraitPlayerPage>(find.byType(PortraitPlayerPage))
          .handle
          .session;
      expect(find.byType(PortraitPlayerPage), findsOneWidget);
      _expectPlaybackOnly();
      await tester.tap(find.text('选集').first);
      await tester.pumpAndSettle();
      _expectPlaybackOnly();
      expect(
        tester.widget<EpisodeGrid>(find.byType(EpisodeGrid)).selecting,
        isFalse,
      );
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(back.hitTestable(), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(back.hitTestable(), findsNothing);
      await tester.tapAt(const Offset(220, 440));
      await tester.pumpAndSettle();
      expect(back.hitTestable(), findsOneWidget);
      expect(find.byIcon(Icons.arrow_back_rounded), findsOneWidget);
      session.setLocked(true);
      await tester.pump();
      expect(back.hitTestable(), findsNothing);
      session.setLocked(false);
      await tester.pump();
      await tester.tap(back);
      await tester.pumpAndSettle();
      expect(find.byType(DetailPage), findsOneWidget);
      expect(find.textContaining('播放'), findsWidgets);
      expect(find.byIcon(Icons.download_rounded), findsWidgets);
      expect(find.textContaining('追剧'), findsWidgets);
      expect(background.session, same(session));
      background.stop();
    },
  );

  testWidgets(
    'fullscreen arrow goes directly to details even with direct play on',
    (tester) async {
      final background = await _play(tester, landscape: true);
      _expectPlaybackOnly();
      expect(find.byType(EpisodeGrid), findsNothing);
      expect(find.byIcon(Icons.fullscreen_exit_rounded), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(back.hitTestable(), findsNothing);
      await tester.tapAt(const Offset(480, 225));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(back.hitTestable(), findsOneWidget);
      final press = tester
          .widget<IconButton>(
            find.ancestor(of: back, matching: find.byType(IconButton)),
          )
          .onPressed!;
      press();
      press();
      await tester.pumpAndSettle();
      expect(find.byType(DetailPage), findsOneWidget);
      expect(find.textContaining('播放'), findsWidgets);
      background.stop();
    },
  );

  for (final (form, size, v3) in [
    (FormFactor.phone, const Size(320, 640), true),
    (FormFactor.phone, const Size(390, 844), false),
    (FormFactor.pad, const Size(834, 1194), true),
  ]) {
    testWidgets(
      'wide video fills portrait viewport with working gestures ($form, v3=$v3)',
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      (tester) async {
        const insets = FakeViewPadding(top: 47, bottom: 34);
        tester.view.padding = insets;
        tester.view.viewPadding = insets;
        addTearDown(tester.view.resetPadding);
        addTearDown(tester.view.resetViewPadding);
        final center = size.center(Offset.zero);
        final background = await _play(
          tester,
          landscape: true,
          viewport: size,
          form: form,
          v3: v3,
          description: 'PORTRAIT SYNOPSIS SENTINEL',
        );
        final session = tester
            .widget<LandscapePlayerPage>(find.byType(LandscapePlayerPage))
            .handle
            .session;
        final player = session.player as FakePlayer;
        expect(tester.getRect(find.byType(PlayerVideo)), Offset.zero & size);
        expect(find.text('暂无简介'), findsNothing);
        expect(
          find.descendant(
            of: find.byType(LandscapePlayerPage),
            matching: find.text('PORTRAIT SYNOPSIS SENTINEL'),
          ),
          findsNothing,
        );
        expect(find.text(session.detail.drama.title), findsOneWidget);
        final fullscreen = find.byTooltip('全屏');
        expect(tester.getTopLeft(back).dy, greaterThanOrEqualTo(insets.top));
        expect(
          tester.getBottomRight(fullscreen).dy,
          lessThanOrEqualTo(size.height - insets.bottom),
        );

        Future<void> doubleTap(Offset point) async {
          await tester.tapAt(point);
          await tester.pump(const Duration(milliseconds: 120));
          await tester.tapAt(point);
          await tester.pumpAndSettle();
        }

        await doubleTap(center);
        expect(session.paused, isTrue);
        await doubleTap(center);
        expect(session.paused, isFalse);
        await tester.tapAt(center);
        await tester.pump(const Duration(milliseconds: 450));
        await tester.pumpAndSettle();
        expect(back.hitTestable(), findsNothing);

        // The lower letterbox used to contain the synopsis.
        final swipe = await tester.startGesture(
          Offset(size.width * .25, size.height * .78),
        );
        final before = player.state.position;
        for (var i = 0; i < 12; i++) {
          await swipe.moveBy(const Offset(8, 0));
        }
        await tester.pump(const Duration(milliseconds: 100));
        await swipe.up();
        await tester.pumpAndSettle();
        expect(
          player.state.position,
          greaterThan(before + const Duration(seconds: 5)),
        );
        final afterSwipe = player.state.position;
        await doubleTap(Offset(size.width * .9, center.dy));
        await tester.pump(const Duration(milliseconds: 750));
        expect(player.state.position, afterSwipe + const Duration(seconds: 10));
        await doubleTap(Offset(size.width * .1, center.dy));
        await tester.pump(const Duration(milliseconds: 750));
        expect(player.state.position, afterSwipe);
        await tester.tapAt(center);
        await tester.pump(const Duration(milliseconds: 450));
        await tester.pumpAndSettle();
        final slider = find.byType(Slider).hitTestable();
        final beforeSlider = player.state.position;
        await tester.drag(slider, const Offset(40, 0));
        await tester.pumpAndSettle();
        expect(
          player.state.position,
          greaterThan(beforeSlider + const Duration(seconds: 10)),
        );
        await tester.tap(back);
        await tester.pumpAndSettle();
        expect(find.byType(DetailPage), findsOneWidget);
        expect(find.byType(DockedPlaybackBar), findsOneWidget);
        background.stop();
      },
    );
  }

  for (final wideVideo in [false, true]) {
    testWidgets('iPad uses mobile controls on rotation (wide: $wideVideo)', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        final background = await _play(
          tester,
          form: FormFactor.pad,
          landscape: wideVideo,
          viewport: const Size(1194, 834),
        );
        for (final size in [const Size(1194, 834), const Size(834, 1194)]) {
          tester.view.physicalSize = size;
          await tester.pumpAndSettle();
          expect(find.byType(PlayerSurface), findsNothing);
          expect(
            wideVideo
                ? find.byType(LandscapePlayerPage)
                : find.byType(PortraitPlayerPage),
            findsOneWidget,
          );
          if (!wideVideo) {
            expect(find.byType(PlayerGlassCapsule), findsNWidgets(2));
            expect(
              tester.getSize(find.byKey(const ValueKey('bottom-card'))).height,
              lessThan(100),
            );
          }
        }
        await tester.tap(back);
        await tester.pumpAndSettle();
        background.stop();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  testWidgets(
    'portrait tap toggles all controls and double tap toggles playback',
    (tester) async {
      final background = await _play(tester, viewport: const Size(320, 640));
      final session = tester
          .widget<PortraitPlayerPage>(find.byType(PortraitPlayerPage))
          .handle
          .session;
      final slider = find.byType(Slider).hitTestable();
      const center = Offset(160, 320);
      expect(slider, findsOneWidget);
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(slider, findsNothing);
      expect(back.hitTestable(), findsNothing);
      expect(session.paused, isFalse);
      await tester.tapAt(center);
      await tester.pumpAndSettle();
      expect(slider, findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(slider, findsNothing);
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tapAt(center);
      await tester.pumpAndSettle();
      expect(session.paused, isTrue);
      expect(slider, findsOneWidget);
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tapAt(center);
      await tester.pumpAndSettle();
      expect(session.paused, isFalse);
      await tester.tap(back);
      await tester.pumpAndSettle();
      background.stop();
    },
  );

  for (final inShell in [false, true]) {
    testWidgets(
      'one working playback bar after exit (nested: $inShell)',
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      (tester) async {
        final background = await _play(
          tester,
          inShell: inShell,
          form: inShell ? FormFactor.pad : FormFactor.phone,
          viewport: inShell ? const Size(820, 1180) : null,
        );
        await tester.tap(back);
        await tester.pumpAndSettle();
        expect(find.byType(DetailPage), findsOneWidget);
        final bar = find.byType(DockedPlaybackBar);
        expect(bar, findsOneWidget);
        Finder button(String label) =>
            find.descendant(of: bar, matching: find.byTooltip(label));
        await tester.tap(button('暂停'));
        await tester.pump();
        expect(background.session!.paused, isTrue);
        await tester.tap(button('播放'));
        await tester.pump();
        expect(background.session!.paused, isFalse);
        await tester.tap(button('停止播放'));
        await tester.pump();
        expect(background.session, isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 600));
      },
    );
  }

  testWidgets('portrait iOS double tap and seeking gestures remain active', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      final background = await _play(tester, viewport: const Size(320, 640));
      final session = tester
          .widget<PortraitPlayerPage>(find.byType(PortraitPlayerPage))
          .handle
          .session;
      final player = session.player as FakePlayer;
      const center = Offset(160, 320);

      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tapAt(center);
      await tester.pumpAndSettle();
      expect(session.paused, isTrue);

      final slider = find.byType(Slider).hitTestable();
      expect(slider, findsOneWidget);
      await tester.drag(slider, const Offset(-30, 0));
      await tester.pumpAndSettle();
      expect(player.seeks, isNotEmpty);
      expect(player.state.position.inSeconds, inInclusiveRange(15, 55));

      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tapAt(center);
      await tester.pumpAndSettle();
      expect(session.paused, isFalse);
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 100));
      final drag = await tester.startGesture(
        tester.getCenter(slider) + const Offset(0, 16),
      );
      await drag.moveBy(const Offset(35, 0));
      await tester.pump(const Duration(milliseconds: 450));
      await drag.up();
      await tester.pumpAndSettle();
      expect(player.state.position.inSeconds, inInclusiveRange(75, 105));
      expect(slider, findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tapAt(center);
      await tester.pumpAndSettle();
      expect(session.paused, isTrue);

      session.setPlaying(true);
      await tester.pump();
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      final beforeSwipe = player.state.position;
      final swipe = await tester.startGesture(const Offset(200, 300));
      await swipe.moveBy(const Offset(-100, 0));
      await tester.pump(const Duration(milliseconds: 100));
      await swipe.up();
      await tester.pumpAndSettle();
      expect(
        player.state.position,
        beforeSwipe - const Duration(milliseconds: 37500),
      );

      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pumpAndSettle();
      await tester.tap(back);
      await tester.pumpAndSettle();
      background.stop();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('drag down during a long press never locks playback speed', (
    tester,
  ) async {
    final background = await _play(tester);
    final session = tester
        .widget<PortraitPlayerPage>(find.byType(PortraitPlayerPage))
        .handle
        .session;
    final gesture = await tester.startGesture(const Offset(40, 280));
    await tester.pump(const Duration(milliseconds: 650));
    await gesture.moveTo(const Offset(40, 840));
    await tester.pump();
    expect(session.boosting, isTrue);
    expect(find.textContaining('松手锁定'), findsNothing);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(session.boosting, isFalse);
    expect(session.player.state.rate, session.speed);
    expect(session.index, 0);
    final interrupted = await tester.startGesture(const Offset(400, 280));
    await tester.pump(const Duration(milliseconds: 650));
    expect(session.boosting, isTrue);
    await interrupted.cancel();
    await tester.pumpAndSettle();
    expect(session.boosting, isFalse);
    expect(session.player.state.rate, session.speed);
    await tester.tap(back);
    await tester.pumpAndSettle();
    background.stop();
  });

  for (final wideVideo in [false, true]) {
    testWidgets('portrait respects disabled auto-hide (wide: $wideVideo)', (
      tester,
    ) async {
      final background = await _play(
        tester,
        landscape: wideVideo,
        viewport: const Size(390, 844),
        autoHide: false,
      );
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(back.hitTestable(), findsOneWidget);
      await tester.tap(back);
      await tester.pumpAndSettle();
      background.stop();
    });
  }

  testWidgets('picking another episode starts it and closes the picker', (
    tester,
  ) async {
    final background = await _play(tester);
    final session = tester
        .widget<PortraitPlayerPage>(find.byType(PortraitPlayerPage))
        .handle
        .session;
    await tester.tap(find.text('选集').first);
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: find.byType(EpisodeGrid), matching: find.text('2')),
    );
    await tester.pumpAndSettle();
    expect(session.index, 1);
    expect(find.byType(EpisodeGrid), findsNothing);
    _expectPlaybackOnly();
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(find.byType(DetailPage), findsOneWidget);
    background.stop();
  });

  for (final form in [FormFactor.window, FormFactor.pad]) {
    testWidgets('landscape uses the whole window for playback ($form)', (
      tester,
    ) async {
      final background = await _play(tester, landscape: true, form: form);
      final grid = find.byType(EpisodeGrid);
      final surface = find.byType(PlayerSurface);
      final width = tester.getSize(surface).width;
      _expectPlaybackOnly();
      expect(grid, findsNothing);
      expect(tester.getSize(surface), const Size(960, 450));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(surface));
      await tester.pump();
      await tester.tap(find.byIcon(Icons.grid_view_rounded));
      await tester.pumpAndSettle();
      expect(tester.widget<EpisodeGrid>(grid).selecting, isFalse);
      _expectPlaybackOnly();
      expect(tester.getSize(surface).width, width);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(grid, findsNothing);
      expect(tester.getSize(surface).width, width);
      await mouse.moveTo(tester.getCenter(surface) + const Offset(10, 10));
      await tester.pump();
      await tester.tap(back);
      await tester.pumpAndSettle();
      expect(find.byType(DetailPage), findsOneWidget);
      background.stop();
    });
  }

  for (final wide in [false, true]) {
    testWidgets(
      'Windows arrow hides and wakes on mouse movement (wide: $wide)',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        try {
          final background = await _play(
            tester,
            landscape: true,
            wide: wide,
            form: FormFactor.window,
          );
          final mouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await mouse.addPointer(location: Offset.zero);
          addTearDown(mouse.removePointer);
          final center = tester.getCenter(find.byType(PlayerSurface));
          expect(find.byType(EpisodeGrid), findsNothing);
          await mouse.moveTo(center);
          await tester.pump();
          await tester.tap(find.byIcon(Icons.grid_view_rounded));
          await tester.pumpAndSettle();
          expect(find.byType(EpisodeGrid), findsOneWidget);
          await tester.tap(find.byTooltip('关闭'));
          await tester.pump();
          expect(find.byType(EpisodeGrid), findsNothing);
          await tester.pump(const Duration(seconds: 2));
          await tester.pumpAndSettle();
          expect(back.hitTestable(), findsNothing);
          await mouse.moveTo(center + const Offset(10, 10));
          await tester.pump(const Duration(milliseconds: 50));
          expect(back.hitTestable(), findsOneWidget);
          await mouse.moveTo(tester.getCenter(back));
          await tester.pump(const Duration(seconds: 1));
          expect(back.hitTestable(), findsOneWidget);
          expect(find.byIcon(Icons.arrow_back_rounded), findsOneWidget);
          await tester.tap(back);
          await tester.pumpAndSettle();
          expect(find.byType(DetailPage), findsOneWidget);
          background.stop();
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  }

  testWidgets('system back still skips details in direct play', (tester) async {
    final background = await _play(tester);
    expect(back, findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('剧库'), findsOneWidget);
    background.stop();
  });

  testWidgets('other routes do not offer a return to details', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: BackToDetailsButton())),
    );
    expect(back, findsNothing);
  });
}
