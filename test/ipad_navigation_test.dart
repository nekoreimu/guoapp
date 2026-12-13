import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/shell/app_shell.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  for (final v3 in [true, false]) {
    testWidgets(
      'iPad keeps bottom tabs across rotation and split view (v3: $v3)',
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      (tester) async {
        final view = tester.view;
        addTearDown(view.reset);
        view.devicePixelRatio = 1;
        view.physicalSize = const Size(820, 1180);
        view.viewPadding = const FakeViewPadding(bottom: 20);
        view.padding = const FakeViewPadding(bottom: 20);
        final store = (await tester.runAsync(() async {
          final store = await openStore();
          await store.setV3Ui(v3);
          await store.setHistoryTab(true);
          await store.setSideBarHidden(v3);
          return store;
        }))!;
        await tester.pumpWidget(
          AppScope(
            repository: FakeRepository(),
            child: MaterialApp(
              builder: (_, child) => WindowBreakpoints(child: child!),
              home: AppShell(store: store),
            ),
          ),
        );
        await tester.pump();
        final bar = find.byType(FloatingTabBar);
        Finder tab(String name) => find.byKey(ValueKey('nav-$name'));
        for (final size in const [
          Size(820, 1180),
          Size(1180, 820),
          Size(480, 820),
          Size(820, 1180),
        ]) {
          view.physicalSize = size;
          await tester.pump();
          expect(bar, findsOneWidget);
          for (final name in ['explore', 'follow', 'live', 'history', 'mine']) {
            expect(tab(name).hitTestable(), findsOneWidget);
            final rect = tester.getRect(tab(name));
            expect(rect.bottom, lessThanOrEqualTo(size.height - 20));
            expect(rect.top, greaterThan(size.height - 120));
          }
        }
        await tester.tap(tab('follow'));
        await tester.pump();
        expect(tester.widget<FloatingTabBar>(bar).selected, 1);
        await tester.tap(tab('explore'));
        await tester.pump();
        expect(tester.widget<FloatingTabBar>(bar).selected, 0);
        final navigator = tester.state<NavigatorState>(
          find.byType(Navigator).last,
        );
        navigator.push(
          MaterialPageRoute<void>(builder: (_) => const Scaffold()),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(bar, findsNothing);
        navigator.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump();
        expect(tab('explore').hitTestable(), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        // V3 首页在首次布局后延迟 600ms 加载分区。
        await tester.pump(const Duration(milliseconds: 600));
      },
    );
  }
}
