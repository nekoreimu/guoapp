import 'dart:async';
import 'dart:convert';

import 'package:duanju_app/core_bridge.dart';
import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/widgets/comment_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const drama = Drama(id: 'hongguo:11', title: '示例', source: 'hongguo');
Episode episode(int n) => Episode({
  'id': 'hongguo:11:$n',
  'source': 'hongguo',
  'videoUrl': 'hongguo-cenc://$n',
}, n);
Map<String, dynamic> response(
  List<String> ids, {
  String cursor = '',
  Map<String, int> replies = const {},
}) => {
  'ok': true,
  'data': {
    'items': [
      for (final id in ids)
        {'id': id, 'text': id, 'score': '9.5', 'replies': replies[id] ?? 0},
    ],
    'cursor': cursor,
  },
};
Widget sheet(AppRepository repository, [Episode? current]) => MaterialApp(
  theme: ThemeData(splashFactory: NoSplash.splashFactory),
  home: Scaffold(
    body: SizedBox(
      width: 285,
      height: 320,
      child: CommentList(
        repository: repository,
        drama: drama,
        episode: current,
      ),
    ),
  ),
);

void main() {
  setUp(
    () => SourceSite.install(const [
      SourceSite('hongguo', '红果', '', comments: true),
    ]),
  );
  testWidgets(
    'review replies load on demand, retry, deduplicate and stay cached',
    (tester) async {
      final calls = <Map>[];
      final repo = NativeRepository(
        nativeRequest: (body) async {
          calls.add(jsonDecode(body) as Map);
          return switch (calls.length) {
            1 => response(['review', 'no replies'], replies: {'review': 2}),
            2 => {
              'ok': true,
              'data': {
                'items': [
                  {'id': 'a', 'author': '小明', 'text': '好看', 'replyTo': '小红'},
                ],
                'cursor': '10',
              },
            },
            3 => {'ok': false, 'error': 'offline'},
            _ => response(['a', 'second']),
          };
        },
      );
      await tester.pumpWidget(sheet(repo));
      await tester.pumpAndSettle();
      expect(calls.single.containsKey('commentId'), isFalse);
      expect(find.byIcon(Icons.expand_more), findsOneWidget);
      await tester.tap(find.text('展开 2 条回复'));
      await tester.pumpAndSettle();
      expect(calls.last['command'], 'series');
      expect(calls.last['commentId'], 'review');
      expect(calls.last['session'], isNot(calls.first['session']));
      expect(find.text('小明 回复 小红'), findsOneWidget);
      expect(find.text('好看'), findsOneWidget);
      await tester.ensureVisible(find.text('查看更多回复'));
      await tester.tap(find.text('查看更多回复'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byIcon(Icons.refresh));
      await tester.tap(find.byIcon(Icons.refresh));
      await tester.pumpAndSettle();
      expect(calls.map((c) => c['cursor']), ['', '', '10', '10']);
      expect(find.text('a'), findsNothing);
      expect(find.text('second'), findsOneWidget);
      expect(find.text('查看更多回复'), findsNothing);
      await tester.ensureVisible(find.text('收起回复'));
      await tester.tap(find.text('收起回复'));
      await tester.pumpAndSettle();
      expect(find.text('好看'), findsNothing);
      await tester.tap(find.text('展开 2 条回复'));
      await tester.pumpAndSettle();
      expect(find.text('second'), findsOneWidget);
      expect(calls, hasLength(4));
    },
  );
  testWidgets(
    'episode threads are independent and discard late replies on switch',
    (tester) async {
      final calls = <Map>[];
      final pending = Completer<Map<String, dynamic>>();
      final repo = NativeRepository(
        nativeRequest: (body) async {
          final request = jsonDecode(body) as Map;
          calls.add(request);
          if (request['commentId'] == 'first') return pending.future;
          if (request['commentId'] == 'other') return response([]);
          return response(
            ['first', 'other'],
            replies: {'first': 1, 'other': 2},
          );
        },
      );
      await tester.pumpWidget(sheet(repo, episode(1)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('展开 1 条回复'));
      await tester.pump();
      expect(calls.last['command'], 'episode');
      expect(calls.last['chapter']['id'], 'hongguo:11:1');
      await tester.ensureVisible(find.text('展开 2 条回复'));
      await tester.tap(find.text('展开 2 条回复'));
      await tester.pump();
      await tester.pump();
      expect(calls.map((c) => c['session']).toSet(), hasLength(3));
      expect(find.text('暂无回复'), findsOneWidget);
      await tester.tap(find.text('收起回复').first);
      await tester.pumpAndSettle();
      expect(find.text('展开 1 条回复'), findsOneWidget);
      await tester.pumpWidget(sheet(repo, episode(2)));
      await tester.pumpAndSettle();
      pending.complete(response(['stale']));
      await tester.pumpAndSettle();
      expect(find.text('stale'), findsNothing);
      expect(find.text('收起回复'), findsNothing);
      expect(find.text('暂无回复'), findsNothing);
      expect(calls, hasLength(4));
    },
  );
  testWidgets('short review pages auto-fill and deduplicate', (tester) async {
    final calls = <Map>[];
    final repo = NativeRepository(
      nativeRequest: (body) async {
        calls.add(jsonDecode(body) as Map);
        return calls.length == 1
            ? response(['first'], cursor: 'page2')
            : response(['first', 'second']);
      },
    );
    await tester.pumpWidget(sheet(repo));
    await tester.pumpAndSettle();
    expect(find.text('剧评'), findsOneWidget);
    expect(find.text('9.5'), findsNWidgets(2));
    expect(find.text('加载更多'), findsNothing);
    expect(calls, hasLength(2));
    expect(calls.first['command'], 'series');
    expect(calls.first.containsKey('chapter'), isFalse);
    expect(calls.last['cursor'], 'page2');
    expect(find.text('first'), findsOneWidget);
    expect(find.text('second'), findsOneWidget);
  });
  testWidgets('scrolling near the end fetches one episode page at a time', (
    tester,
  ) async {
    final next = Completer<Map<String, dynamic>>();
    final calls = <Map>[];
    final repo = NativeRepository(
      nativeRequest: (body) async {
        calls.add(jsonDecode(body) as Map);
        if (calls.length == 1) {
          return response(List.generate(20, (i) => 'row-$i'), cursor: 'next');
        }
        return next.future;
      },
    );
    await tester.pumpWidget(sheet(repo, episode(7)));
    await tester.pumpAndSettle();
    expect(calls, hasLength(1));
    final list = find.byType(ListView);
    await tester.drag(list, const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(calls, hasLength(1));
    await tester.drag(list, const Offset(0, -2000));
    await tester.pump();
    await tester.drag(list, const Offset(0, -150));
    await tester.pump();
    expect(calls, hasLength(2));
    expect(calls.last['command'], 'episode');
    expect(calls.last['chapter']['id'], 'hongguo:11:7');
    expect(calls.last['cursor'], 'next');
    next.complete(response(['row-19', 'last']));
    await tester.pumpAndSettle();
    await tester.drag(list, const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(find.text('row-19'), findsOneWidget);
    expect(find.text('last'), findsOneWidget);
    expect(calls, hasLength(2));
  });
  testWidgets('failed page waits for retry and keeps the same cursor', (
    tester,
  ) async {
    final cursors = <String>[];
    final repo = NativeRepository(
      nativeRequest: (body) async {
        cursors.add(jsonDecode(body)['cursor'] as String);
        return switch (cursors.length) {
          1 => response(['first'], cursor: 'next'),
          2 => {'ok': false, 'error': 'offline'},
          _ => response(['second']),
        };
      },
    );
    await tester.pumpWidget(sheet(repo));
    await tester.pumpAndSettle();
    expect(cursors, ['', 'next']);
    expect(find.text('first'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.refresh));
    await tester.pumpAndSettle();
    expect(cursors, ['', 'next', 'next']);
    expect(find.text('second'), findsOneWidget);
  });
  testWidgets('empty pages with advancing cursors cannot loop forever', (
    tester,
  ) async {
    var calls = 0;
    final repo = NativeRepository(
      nativeRequest: (_) async => response([], cursor: 'page-${++calls}'),
    );
    await tester.pumpWidget(sheet(repo));
    await tester.pumpAndSettle();
    expect(calls, 3);
    expect(find.byIcon(Icons.refresh), findsOneWidget);
  });
  testWidgets(
    'episode change ignores a pending auto-load and resets the cursor',
    (tester) async {
      final pendingPage = Completer<Map<String, dynamic>>();
      final calls = <Map>[];
      final repo = NativeRepository(
        nativeRequest: (body) async {
          calls.add(jsonDecode(body) as Map);
          if (calls.length == 1) return response(['first'], cursor: 'next');
          if (calls.length == 2) return pendingPage.future;
          return response(['current']);
        },
      );
      await tester.pumpWidget(sheet(repo, episode(1)));
      await tester.pump();
      await tester.pump();
      expect(calls.last['cursor'], 'next');
      await tester.pumpWidget(sheet(repo, episode(2)));
      await tester.pumpAndSettle();
      pendingPage.complete(response(['old'], cursor: 'stale'));
      await tester.pumpAndSettle();
      expect(find.text('first'), findsNothing);
      expect(find.text('old'), findsNothing);
      expect(find.text('current'), findsOneWidget);
      expect(find.text('9.5'), findsNothing);
      expect(calls.last['command'], 'episode');
      expect(calls.last['chapter']['id'], 'hongguo:11:2');
      expect(calls.last['cursor'], isEmpty);
      await tester.pumpWidget(sheet(repo, episode(2)));
      expect(calls.length, 3);
    },
  );
  testWidgets('remote scrolling auto-loads more reviews', (tester) async {
    var calls = 0;
    final repo = NativeRepository(
      nativeRequest: (_) async => ++calls == 1
          ? response(List.generate(12, (i) => 'review-$i'), cursor: 'next')
          : response(['last']),
    );
    await tester.pumpWidget(sheet(repo));
    await tester.pumpAndSettle();
    final list = tester.widget<ListView>(find.byType(ListView));
    expect(list.controller!.offset, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(list.controller!.offset, greaterThan(0));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(list.controller!.offset, 0);
    expect(calls, 1);
    for (
      var i = 0;
      i < 10 && find.text('last').hitTestable().evaluate().isEmpty;
      i++
    ) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
    }
    expect(calls, 2);
    expect(find.text('last').hitTestable(), findsOneWidget);
  });
  testWidgets('failed request can retry and show an empty episode', (
    tester,
  ) async {
    int calls = 0;
    final repo = NativeRepository(
      nativeRequest: (_) async =>
          ++calls == 1 ? {'ok': false, 'error': 'offline'} : response([]),
    );
    await tester.pumpWidget(sheet(repo, episode(3)));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.refresh));
    await tester.pumpAndSettle();
    expect(find.text('暂无本集评论'), findsOneWidget);
    expect(calls, 2);
  });
  test('comments require a current module and matching numeric video ID', () {
    expect(supportsReviews(drama, [episode(1)]), isTrue);
    expect(hasEpisodeComments(drama, episode(1)), isTrue);
    final web = Episode({
      ...episode(1).raw,
      'videoUrl': 'hongguo-cenc://v1_preview',
    }, 1);
    expect(hasEpisodeComments(drama, web), isFalse);
    final foreign = Episode({...episode(1).raw, 'id': 'hongguo:22:1'}, 1);
    expect(hasEpisodeComments(drama, foreign), isFalse);
    SourceSite.install([
      SourceSite.fromJson({'id': 'hongguo', 'danmaku': true}),
    ]);
    expect(hasEpisodeComments(drama, episode(1)), isFalse);
    expect(supportsReviews(drama, [episode(1)]), isFalse);
  });
  test('other sources and audio do not expose reviews', () {
    expect(
      supportsReviews(const Drama(id: 'a:1', source: 'a', title: 'a'), [
        episode(1),
      ]),
      isFalse,
    );
    expect(
      supportsReviews(drama, [
        Episode({'mediaType': 'audio'}, 1),
      ]),
      isFalse,
    );
  });
}
