import 'dart:convert';
import 'dart:io';

import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/webdav_backup.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DavConfig config;
  String? document;
  var version = 0;
  var race = false;
  var noEtag = false;
  var conditional = false;
  var gets = 0;
  Future<void> Function()? onRead;
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    document = null;
    version = gets = 0;
    race = noEtag = false;
    conditional = false;
    onRead = null;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    config = DavConfig(
      'http://127.0.0.1:${server.port}/dav',
      'client',
      'p-test',
    );
    server.listen((req) async {
      final res = req.response;
      final etag = '"v$version"';
      if (req.uri.path != '/dav/guoapp-backup.json' ||
          req.headers.value('authorization') !=
              'Basic ${base64.encode(utf8.encode('client:p-test'))}') {
        res.statusCode = 401;
      } else if (req.method == 'GET') {
        gets++;
        await onRead?.call();
        if (document == null) {
          res.statusCode = 404;
        } else if (conditional && req.headers.value('if-none-match') == etag) {
          res.statusCode = 304;
        } else {
          if (!noEtag) res.headers.set('etag', etag);
          res.add(utf8.encode(document!));
        }
      } else if (req.method == 'PUT') {
        final data = await utf8.decoder.bind(req).join();
        if (race ||
            (document == null
                ? req.headers.value('if-none-match') != '*'
                : req.headers.value('if-match') != etag)) {
          res.statusCode = 412;
        } else {
          document = data;
          version++;
          res.statusCode = 201;
        }
      }
      await res.close();
    });
  });

  Future<DavResult> sync(
    LocalStore store, {
    DavChoice? pick,
    List<String> installed = const [],
  }) => HttpOverrides.runZoned(
    () => DavSync.run(
      store,
      config,
      modules: () async => installed,
      chooseUpload: pick,
    ),
    createHttpClient: (context) => _RealHttp().createHttpClient(context),
  );

  test(
    'two clients use one importable backup and do not bounce after restart',
    () async {
      final a = await openStore({}, null, temporaryFiles());
      await a.setDisplayMode('window');
      await a.rememberSearch('追剧');
      await a.toggleFavorite(drama('1'));
      expect(await sync(a, installed: ['hongguo']), DavResult.uploaded);
      expect(document, isNot(contains('p-test')));
      final b = await openStore({}, null, temporaryFiles());
      await b.setDisplayMode('television');
      await b.setTmdbApiKey('device-only');
      await expectLater(sync(b), throwsA(isA<DavError>()));
      expect(version, 1);
      expect(await sync(b, pick: (l, r) async => false), DavResult.downloaded);
      expect(b.recentSearches, ['追剧']);
      expect(b.displayMode, 'television');
      expect(b.tmdbApiKey, 'device-only');
      expect(b.takeRestoredModules(), ['hongguo']);
      final next = await restartStore(b);
      expect(await sync(next), DavResult.unchanged);
      await next.setThemeMode('dark');
      expect(await sync(next), DavResult.uploaded);
      expect(document, isNot(contains('device-only')));
      expect(await sync(a, installed: ['hongguo']), DavResult.downloaded);
      expect(a.themeMode, 'dark');
      expect(a.displayMode, 'window');
      expect(await sync(a, installed: ['hongguo']), DavResult.unchanged);
      expect(version, 2);
      final c = await openStore();
      await c.importBackup(document!);
      expect(c.favorites.single.id, drama('1').id);
      expect(c.recentSearches, ['追剧']);
    },
  );

  test('equal timestamps with different contents require a decision', () async {
    final a = await openStore();
    await sync(a);
    final remote = jsonDecode(document!) as Map;
    remote['themeMode'] = 'dark';
    document = jsonEncode(remote);
    await expectLater(sync(a), throwsA(isA<DavError>()));
    expect(
      await sync(
        a,
        pick: (local, cloud) async {
          expect(local, cloud);
          return null;
        },
      ),
      DavResult.cancelled,
    );
    expect(version, 1);
    expect(a.themeMode, isNot('dark'));
    expect(await sync(a, pick: (_, _) async => true), DavResult.uploaded);
    expect(
      jsonDecode(document!)['updatedAt'],
      greaterThan(remote['updatedAt'] as int),
    );
  });

  test('conditional reads avoid redownloading unchanged backups', () async {
    final a = await openStore();
    await sync(a);
    conditional = true;
    document = 'must not be read for unchanged ETag';
    expect(await sync(a), DavResult.unchanged);
    version++;
    await expectLater(sync(a), throwsA(isA<DavError>()));
  });

  test(
    'automatic sync never replaces profiles and a guest cannot sync',
    () async {
      final a = await openStore();
      await sync(a);
      final b = await openStore();
      await b.saveProfile(
        id: 'default',
        name: 'Other admin',
        sources: [],
        download: true,
      );
      document = jsonEncode({
        ...jsonDecode(await b.exportBackup()) as Map,
        'updatedAt': DateTime.now().millisecondsSinceEpoch + 1000,
      });
      await expectLater(sync(a), throwsA(isA<DavError>()));
      expect(a.profile.name, isNot('Other admin'));
      await a.saveProfile(name: 'Guest', sources: [], download: false);
      await a.switchProfile(a.profiles.firstWhere((p) => !p.admin).id);
      final count = gets;
      await expectLater(sync(a), throwsA(isA<DavError>()));
      expect(gets, count);
      expect(version, 1);
    },
  );

  test(
    'credentials stay in the local vault and clearing it keeps the server file',
    () async {
      final a = await openStore();
      final prefs = a.preferences;
      await DavVault.save(
        prefs,
        DavConfig(
          config.directory.toString(),
          config.user,
          config.password,
          automatic: true,
        ),
      );
      expect((await DavVault.load(prefs))!.password, config.password);
      expect(DavVault.enabled(prefs), isTrue);
      await sync(a);
      for (final text in [
        document!,
        await a.exportBackup(),
        prefs.getKeys().map(prefs.get).join(),
      ]) {
        expect(text, isNot(contains(config.password)));
        expect(text, isNot(contains(config.directory.toString())));
      }
      await DavVault.clear(prefs);
      expect(await DavVault.load(prefs), isNull);
      expect(DavVault.enabled(prefs), isFalse);
      expect(DavSync.lastSync(prefs), isNull);
      expect(document, isNotNull);
    },
  );

  test('newer remote wins even if both sides edited offline', () async {
    final a = await openStore();
    await sync(a);
    await a.setThemeMode('light');
    final remote = jsonDecode(document!) as Map;
    remote['themeMode'] = 'dark';
    remote['updatedAt'] = DateTime.now().millisecondsSinceEpoch + 1000;
    document = jsonEncode(remote);
    expect(await sync(a), DavResult.downloaded);
    expect(a.themeMode, 'dark');
    expect(await sync(a), DavResult.unchanged);
  });

  test(
    'invalid JSON, invalid timestamp and competing PUT leave both sides intact',
    () async {
      final a = await openStore();
      await sync(a);
      final original = document!;
      await a.setThemeMode('dark');
      for (final bad in [
        '<html>',
        jsonEncode({...jsonDecode(original) as Map, 'updatedAt': 'invalid'}),
      ]) {
        document = bad;
        await expectLater(sync(a), throwsA(isA<DavError>()));
        expect(document, bad);
        expect(a.themeMode, 'dark');
      }
      document = original;
      race = true;
      await expectLater(sync(a), throwsA(isA<DavError>()));
      race = false;
      noEtag = true;
      await expectLater(sync(a), throwsA(isA<DavError>()));
      expect(document, original);
      expect(version, 1);
    },
  );

  test('local write during GET blocks restore', () async {
    final a = await openStore();
    await sync(a);
    final b = await openStore();
    onRead = () => b.rememberSearch('保留');
    await expectLater(
      sync(b, pick: (l, r) async => false),
      throwsA(isA<DavError>()),
    );
    expect(b.recentSearches, ['保留']);
    expect(version, 1);
  });

  test(
    'untimestamped legacy JSON can be explicitly restored, cancel does nothing',
    () async {
      final a = await openStore();
      await a.setThemeMode('light');
      final legacy = jsonDecode(await a.exportBackup()) as Map
        ..remove('updatedAt')
        ..remove('language')
        ..remove('sourceOrder');
      document = jsonEncode(legacy);
      final b = await openStore();
      expect(await sync(b, pick: (l, r) async => null), DavResult.cancelled);
      expect(b.themeMode, isNot('light'));
      expect(await sync(b, pick: (l, r) async => false), DavResult.downloaded);
      expect(b.themeMode, 'light');
      expect(version, 0);
      expect(gets, 3);
      expect(await sync(b), DavResult.unchanged);
      expect(version, 0);
    },
  );
}

class _RealHttp extends HttpOverrides {}
