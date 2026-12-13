import 'package:duanju_app/resource_settings_editor.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/settings/settings_sections.dart';
import 'package:duanju_app/webdav_backup.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  testWidgets(
    'phone backup settings protect credentials and allow local disconnect',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      await tester.binding.setSurfaceSize(const Size(360, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = (await tester.runAsync(() => openStore()))!;
      final repo = FakeRepository();
      final editor = ResourceSettingsEditor(repo, store);
      addTearDown(editor.dispose);
      await DavVault.save(
        store.preferences,
        DavConfig(
          'http://localhost/dav/',
          'client',
          'private',
          automatic: true,
        ),
      );
      await tester.pumpWidget(
        AppScope(
          repository: repo,
          formFactor: FormFactor.phone,
          child: MaterialApp(
            theme: ThemeData(splashFactory: NoSplash.splashFactory),
            home: Scaffold(
              body: SingleChildScrollView(
                child: SettingsSection(
                  group: SettingsGroup.backup,
                  store: store,
                  editor: editor,
                  open: (_, _) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('WebDAV 同步'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNWidgets(3));
      expect(
        tester.widget<TextField>(find.byType(TextField).last).obscureText,
        isTrue,
      );
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isTrue,
      );
      await tester.tap(find.text('保存并同步'));
      // The dialog underneath keeps its indeterminate progress bar running.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('使用未加密的 HTTP？'), findsOneWidget);
      await tester.tap(find.text('取消').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('清除本机配置'));
      await tester.pumpAndSettle();
      expect(await DavVault.load(store.preferences), isNull);
      expect(find.text('已清除本机配置，云端备份保留'), findsOneWidget);
    },
  );
}
