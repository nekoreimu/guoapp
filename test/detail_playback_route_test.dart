import 'package:duanju_app/background_playback.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/playback_session.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/detail/detail_page.dart';
import 'package:duanju_app/ui/player/detail_playback_route.dart';
import 'package:duanju_app/ui/player/playback_handle.dart';
import 'package:duanju_app/ui/player/portrait_player_page.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_player.dart';
import 'support/fakes.dart';
import 'support/source_fixture.dart';

class _Repository extends FakeRepository {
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
  bool wide = false,
}) async {
  await tester.binding.setSurfaceSize(
    landscape ? const Size(960, 450) : const Size(440, 900),
  );
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final store = (await tester.runAsync(() async {
    final store = await openStore();
    if (wide) await store.setPlayerWide(true);
    await store.setPlaybackPreferences(
      store.playbackPreferences.copyWith(
        directPlay: true,
        keepPlayingOnExit: true,
        portraitStyleForWide: false,
      ),
    );
    return store;
  }))!;
  final show = drama('example', episodes: 3);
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
      formFactor: wide ? FormFactor.window : FormFactor.phone,
      backgroundPlayback: background,
      child: MaterialApp(
        theme: ThemeData.dark().copyWith(splashFactory: NoSplash.splashFactory),
        navigatorKey: nav,
        home: const Scaffold(body: Text('剧库')),
      ),
    ),
  );
  nav.currentState!.push(
    MaterialPageRoute<void>(
      builder: (_) => DetailPage(store: store, drama: show),
    ),
  );
  await tester.pump();
  player.resize(landscape ? 1920 : 1080, landscape ? 1080 : 1920);
  await tester.pumpAndSettle();
  return background;
}

void main() {
  setUpAll(installSourceFixture);
  final back = find.byTooltip('返回详情页');

  testWidgets(
    'closing download selection leaves a single persistent back arrow',
    (tester) async {
      final background = await _play(tester);
      final session = tester
          .widget<PortraitPlayerPage>(find.byType(PortraitPlayerPage))
          .handle
          .session;
      expect(find.byType(PortraitPlayerPage), findsOneWidget);
      await tester.tap(find.text('选集').first);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('下载选集'));
      await tester.pump(const Duration(seconds: 4));
      expect(back, findsNothing);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.arrow_back_rounded), findsOneWidget);
      session.setLocked(true);
      await tester.pump();
      expect(back, findsNothing);
      session.setLocked(false);
      await tester.pump();
      await tester.tap(back);
      await tester.pumpAndSettle();
      expect(find.byType(DetailPage), findsOneWidget);
      expect(find.textContaining('播放'), findsWidgets);
      expect(background.session, same(session));
      background.stop();
    },
  );

  testWidgets(
    'fullscreen arrow goes directly to details even with direct play on',
    (tester) async {
      final background = await _play(tester, landscape: true);
      expect(find.byIcon(Icons.fullscreen_exit_rounded), findsOneWidget);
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

  testWidgets('Windows wide mode keeps the arrow after closing episodes', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      final background = await _play(tester, landscape: true, wide: true);
      await tester.tap(find.byIcon(Icons.grid_view_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('关闭'));
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.arrow_back_rounded), findsOneWidget);
      await tester.tap(back);
      await tester.pumpAndSettle();
      expect(find.byType(DetailPage), findsOneWidget);
      background.stop();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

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
