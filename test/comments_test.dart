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
Map<String, dynamic> response(List<String> ids, {String cursor = ''}) => {
  'ok': true,
  'data': {
    'items': [
      for (final id in ids) {'id': id, 'text': id, 'score': '9.5'},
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
  testWidgets('series reviews load another page and deduplicate', (
    tester,
  ) async {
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
    expect(find.text('9.5'), findsOneWidget);
    expect(calls.single['command'], 'series');
    expect(calls.single.containsKey('chapter'), isFalse);
    await tester.tap(find.text('加载更多'));
    await tester.pumpAndSettle();
    expect(calls.last['cursor'], 'page2');
    expect(find.text('first'), findsOneWidget);
    expect(find.text('second'), findsOneWidget);
  });
  testWidgets(
    'episode change ignores late results and never shows review scores',
    (tester) async {
      final first = Completer<Map<String, dynamic>>();
      final calls = <Map>[];
      final repo = NativeRepository(
        nativeRequest: (body) async {
          calls.add(jsonDecode(body) as Map);
          if (calls.length == 1) return first.future;
          return response(['current']);
        },
      );
      await tester.pumpWidget(sheet(repo, episode(1)));
      await tester.pumpWidget(sheet(repo, episode(2)));
      await tester.pumpAndSettle();
      first.complete(response(['old']));
      await tester.pumpAndSettle();
      expect(find.text('old'), findsNothing);
      expect(find.text('current'), findsOneWidget);
      expect(find.text('9.5'), findsNothing);
      expect(calls.last['command'], 'episode');
      expect(calls.last['chapter']['id'], 'hongguo:11:2');
      await tester.pumpWidget(sheet(repo, episode(2)));
      expect(calls.length, 2);
    },
  );
  testWidgets('remote can scroll a long review list', (tester) async {
    final repo = NativeRepository(
      nativeRequest: (_) async =>
          response(List.generate(20, (i) => 'review-$i')),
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
