import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_language.dart';
import 'local_profiles.dart';
import 'local_store.dart';

class DavError implements Exception {
  DavError(this.message);
  final String message;
  @override
  String toString() => message;
}

class DavConfig {
  DavConfig(String url, this.user, this.password, {this.automatic = false}) {
    final base = Uri.tryParse(url.trim());
    if (base == null ||
        !['https', 'http'].contains(base.scheme) ||
        base.host.isEmpty ||
        base.hasQuery ||
        base.hasFragment ||
        base.userInfo.isNotEmpty ||
        user.contains(':') ||
        user.trim().isEmpty ||
        password.isEmpty) {
      throw DavError(tr('请填写 WebDAV 目录地址、用户名和密码'));
    }
    directory = base.path.endsWith('/') ? base : Uri.parse('$base/');
  }
  late final Uri directory;
  final String user;
  final String password;
  final bool automatic;
  Uri get file => directory.resolve('guoapp-backup.json');
  String get id => _digest([file.toString(), user]);
}

// The preference holds a per-installation reference, never the credentials.
class DavVault {
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(resetOnError: false),
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
  );
  static const _key = 'davBackup.v1.key';
  static const _auto = 'davBackup.v1.auto';
  static const _timeout = Duration(seconds: 8);
  static final _validKey = RegExp(r'^guoapp[.]dav[.][0-9a-f]{32}$');
  static String? _reference(SharedPreferences prefs) {
    final key = prefs.getString(_key);
    return key != null && _validKey.hasMatch(key) ? key : null;
  }

  static bool enabled(SharedPreferences prefs) => prefs.getBool(_auto) == true;

  static Future<DavConfig?> load(SharedPreferences prefs) async {
    if (!prefs.containsKey(_key)) return null;
    final key = _reference(prefs);
    if (key == null) throw const FormatException();
    final raw = await _storage.read(key: key).timeout(_timeout);
    if (raw == null) throw const FormatException();
    final data = jsonDecode(raw) as Map;
    return DavConfig(
      data['url'],
      data['user'],
      data['password'],
      automatic: enabled(prefs),
    );
  }

  static Future<void> save(SharedPreferences prefs, DavConfig config) async {
    final key = _reference(prefs) ?? 'guoapp.dav.${randomProfileToken()}';
    final value = jsonEncode({
      'url': config.directory.toString(),
      'user': config.user,
      'password': config.password,
    });
    await _storage.write(key: key, value: value).timeout(_timeout);
    if (!await prefs.setString(_key, key) ||
        !await prefs.setBool(_auto, config.automatic)) {
      throw DavError(tr('无法保存同步配置'));
    }
  }

  static Future<void> clear(SharedPreferences prefs) async {
    await prefs.remove(_auto);
    final key = _reference(prefs);
    if (key != null) await _storage.delete(key: key).timeout(_timeout);
    await prefs.remove(_key);
    await prefs.remove(DavSync.stateKey);
  }
}

String _digest(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

typedef _Remote = ({
  String body,
  String? etag,
  DateTime? modified,
  bool unchanged,
});

class _DavClient {
  _DavClient(this.config);
  final DavConfig config;
  static const _limit = 8 * 1024 * 1024;

  Future<_Remote?> request({
    String? upload,
    _Remote? previous,
    String? ifNoneMatch,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      return await _send(
        client,
        upload,
        previous,
        ifNoneMatch,
      ).timeout(const Duration(seconds: 35));
    } on TimeoutException {
      throw DavError(tr('WebDAV 连接超时'));
    } on IOException {
      throw DavError(tr('无法连接 WebDAV，请检查地址、网络和证书'));
    } finally {
      client.close(force: true);
    }
  }

  Future<_Remote?> _send(
    HttpClient client,
    String? upload,
    _Remote? previous,
    String? ifNoneMatch,
  ) async {
    final request = await client.openUrl(
      upload == null ? 'GET' : 'PUT',
      config.file,
    );
    request.followRedirects = false;
    final auth = base64.encode(
      utf8.encode('${config.user}:${config.password}'),
    );
    request.headers.set(HttpHeaders.authorizationHeader, 'Basic $auth');
    request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
    if (ifNoneMatch != null) {
      request.headers.set(HttpHeaders.ifNoneMatchHeader, ifNoneMatch);
    }
    if (upload != null) {
      if (previous == null) {
        request.headers.set(HttpHeaders.ifNoneMatchHeader, '*');
      } else if (previous.etag != null && !previous.etag!.startsWith('W/')) {
        request.headers.set(HttpHeaders.ifMatchHeader, previous.etag!);
      } else if (previous.modified != null) {
        request.headers.set(
          HttpHeaders.ifUnmodifiedSinceHeader,
          HttpDate.format(previous.modified!),
        );
      } else {
        throw DavError(tr('服务器未提供 ETag 或修改时间，无法安全覆盖云端备份'));
      }
      final bytes = utf8.encode(upload);
      if (bytes.length > _limit) throw DavError(tr('备份文件过大'));
      request.headers.contentType = ContentType.json;
      request.contentLength = bytes.length;
      request.add(bytes);
    }
    final response = await request.close();
    final code = response.statusCode;
    if (code == 304 && ifNoneMatch != null) {
      return (body: '', etag: ifNoneMatch, modified: null, unchanged: true);
    }
    if (code == 404 && upload == null) return null;
    if (code == 412) throw DavError(tr('云端已被其他设备更新，请重新同步'));
    if (upload != null && [200, 201, 204].contains(code)) return null;
    if (code != 200 || upload != null) {
      throw DavError(tr('WebDAV 请求失败（HTTP {0}），请检查目录和读写权限', [code]));
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response) {
      if (bytes.length + chunk.length > _limit) throw DavError(tr('备份文件过大'));
      bytes.add(chunk);
    }
    final modified = response.headers.value(HttpHeaders.lastModifiedHeader);
    return (
      body: utf8.decode(bytes.takeBytes()),
      etag: response.headers.value(HttpHeaders.etagHeader),
      modified: modified == null ? null : HttpDate.parse(modified),
      unchanged: false,
    );
  }
}

enum DavResult { uploaded, downloaded, unchanged, cancelled }

typedef DavChoice = Future<bool?> Function(int localTime, int cloudTime);

// Screen layout and TV input stay on the device. Module installation is
// optional after a restore, so remember *both* sides of the last transfer.
Object? _canonical(Object? value) => switch (value) {
  Map map => {
    for (final key in map.keys.cast<String>().toList()..sort())
      key: _canonical(map[key]),
  },
  List list => list.map(_canonical).toList(),
  _ => value,
};

String _fingerprint(Map data) => _digest(
  _canonical(
    {...data}
      ..remove('updatedAt')
      ..remove('displayMode')
      ..remove('televisionKeyboard'),
  )!,
);

class DavSync {
  static const stateKey = 'davBackup.v1.state';
  static final _busy = <LocalStore>{};
  static bool busy(LocalStore store) => _busy.contains(store);

  static Map _state(SharedPreferences prefs) {
    try {
      final data = jsonDecode(prefs.getString(stateKey) ?? '{}') as Map;
      if (data['time'] is! int ||
          data['synced'] is! int ||
          data['local'] is! String ||
          data['cloud'] is! String) {
        return {};
      }
      return data;
    } catch (_) {
      return {};
    }
  }

  static int? lastSync(SharedPreferences prefs) =>
      _state(prefs)['synced'] as int?;

  static Future<DavResult> run(
    LocalStore store,
    DavConfig config, {
    required Future<List<String>> Function() modules,
    DavChoice? chooseUpload,
    bool Function()? stillActive,
  }) async {
    if (!_busy.add(store)) throw DavError(tr('同步进行中'));
    final epoch = store.profileEpoch;
    final prefs = store.preferences;
    final previous = _state(prefs);
    final linked = previous['id'] == config.id;
    final client = _DavClient(config);
    void check([int? revision]) {
      if (!store.canSyncBackup ||
          epoch != store.profileEpoch ||
          (revision != null && revision != store.backupRevision) ||
          stillActive?.call() == false) {
        throw DavError(tr('同步期间本机数据已变化，请重试'));
      }
    }

    try {
      check();
      final installed = (await modules()).toList()..sort();
      final revision = store.backupRevision;
      final local = store.validateBackup(
        await store.exportBackup(modules: installed),
      );
      check(revision);
      final localHash = _fingerprint(local);
      final dirty = !linked || previous['local'] != localHash;
      var localTime = local['updatedAt'] as int;
      if (linked) {
        final base = previous['time'] as int;
        if (!dirty) {
          localTime = base;
        } else if (localTime <= base) {
          // A module-only change need not touch a LocalStore file.
          localTime = base + 1;
        }
      }
      final remote = await client.request(
        ifNoneMatch: !dirty && previous['etag'] is String
            ? previous['etag']
            : null,
      );
      check(revision);
      if (remote?.unchanged == true) {
        await prefs.setString(
          stateKey,
          jsonEncode({
            ...previous,
            'synced': DateTime.now().millisecondsSinceEpoch,
          }),
        );
        return DavResult.unchanged;
      }
      Map<String, dynamic>? cloud;
      var cloudTime = 0;
      if (remote != null) {
        try {
          cloud = store.validateBackup(remote.body);
          final stamp =
              cloud['updatedAt'] ??
              remote.modified?.millisecondsSinceEpoch ??
              0;
          if (stamp is! int ||
              stamp < 0 ||
              stamp > DateTime.now().millisecondsSinceEpoch + 300000) {
            throw const FormatException();
          }
          cloudTime = stamp;
        } catch (_) {
          throw DavError(tr('云端备份格式或时间戳无效，未覆盖任何数据'));
        }
      }
      final cloudHash = cloud == null ? '' : _fingerprint(cloud);
      final same =
          localHash == cloudHash || (!dirty && previous['cloud'] == cloudHash);
      final changedProfiles =
          cloud != null &&
          (jsonEncode(_canonical(local['profiles'])) !=
                  jsonEncode(_canonical(cloud['profiles'])) ||
              local['forceLogin'] != cloud['forceLogin']);
      var upload = remote == null || localTime > cloudTime;
      if (!same &&
          cloud != null &&
          (!linked ||
              localTime == cloudTime ||
              cloudTime == 0 ||
              changedProfiles)) {
        // First contact, ties and account changes require an explicit choice.
        if (chooseUpload == null) throw DavError(tr('请在备份设置中确认同步方向'));
        final decision = await chooseUpload(localTime, cloudTime);
        if (decision == null) return DavResult.cancelled;
        check(revision);
        upload = decision;
        if (upload && localTime <= cloudTime) localTime = cloudTime + 1;
      }
      var syncedTime = cloudTime;
      var etag = remote?.etag;
      var savedLocal = localHash;
      var savedCloud = cloudHash;
      var result = DavResult.unchanged;
      if (!same && upload) {
        local['updatedAt'] = localTime;
        final payload = jsonEncode(local);
        await client.request(upload: payload, previous: remote);
        // Some DAV gateways return a successful HTML sign-in page on PUT.
        final written = await client.request();
        if (written?.body != payload) throw DavError(tr('写入后校验失败，请重新同步'));
        etag = written?.etag;
        check();
        syncedTime = localTime;
        savedCloud = localHash;
        result = DavResult.uploaded;
      } else if (!same) {
        final current = await client.request();
        if (current?.body != remote!.body) {
          throw DavError(tr('云端已被其他设备更新，请重新同步'));
        }
        check(revision);
        if (syncedTime == 0) syncedTime = DateTime.now().millisecondsSinceEpoch;
        cloud!['updatedAt'] = syncedTime;
        final restored = await store.importSyncedBackup(
          jsonEncode(cloud),
          revision,
          epoch,
          installed,
        );
        savedLocal = _fingerprint(jsonDecode(restored) as Map);
        result = DavResult.downloaded;
      }
      if (!await prefs.setString(
        stateKey,
        jsonEncode({
          'id': config.id,
          'local': savedLocal,
          'cloud': savedCloud,
          'etag': etag,
          'time': syncedTime,
          'synced': DateTime.now().millisecondsSinceEpoch,
        }),
      )) {
        throw DavError(tr('无法保存同步配置'));
      }
      return result;
    } finally {
      _busy.remove(store);
    }
  }
}
