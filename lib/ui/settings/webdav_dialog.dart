import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../../webdav_backup.dart';
import '../app_scope.dart';
import '../widgets/form_text_field.dart';

String _time(int millis) => millis == 0
    ? tr('未知时间')
    : DateTime.fromMillisecondsSinceEpoch(millis).toString().split('.').first;

String davSubtitle(LocalStore store) {
  final last = DavSync.lastSync(store.preferences);
  return last == null ? tr('多端共用同一份备份，按修改时间同步') : tr('上次同步 {0}', [_time(last)]);
}

Future<String?> showDavDialog(BuildContext context, LocalStore store) =>
    showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _DavDialog(store),
    );

class _DavDialog extends StatefulWidget {
  const _DavDialog(this.store);
  final LocalStore store;
  @override
  State<_DavDialog> createState() => _DavDialogState();
}

class _DavDialogState extends State<_DavDialog> {
  final url = TextEditingController();
  final user = TextEditingController();
  final password = TextEditingController();
  bool busy = true;
  bool automatic = false;
  bool saved = false;
  String? error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final config = await DavVault.load(widget.store.preferences);
      if (!mounted || config == null) return;
      saved = true;
      url.text = config.directory.toString();
      user.text = config.user;
      password.text = config.password;
      automatic = config.automatic;
    } catch (_) {
      saved = true;
      error = tr('无法读取安全存储，请重新配置');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  void dispose() {
    url.dispose();
    user.dispose();
    password.dispose();
    super.dispose();
  }

  Future<bool?> _choose(int local, int cloud) => showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: Text(tr('保留哪一份备份？')),
      content: Text(
        [
          tr('本机  {0}', [_time(local)]),
          tr('云端  {0}', [_time(cloud)]),
          tr('所选备份将替换另一端的全部用户、密码、记录和偏好。新设备建议使用云端。'),
        ].join('\n\n'),
      ),
      actions: [
        TextButton(
          autofocus: true,
          onPressed: () => Navigator.pop(context),
          child: Text(tr('取消')),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(tr('用本机覆盖云端')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(tr('从云端恢复')),
        ),
      ],
    ),
  );

  Future<void> _run({bool forget = false}) async {
    final store = widget.store;
    final repository = AppScope.of(context).repository;
    if (!store.canSyncBackup) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (DavSync.busy(store)) throw DavError(tr('同步进行中'));
      if (forget) {
        await DavVault.clear(store.preferences);
        if (mounted) Navigator.pop(context, tr('已清除本机配置，云端备份保留'));
        return;
      }
      final config = DavConfig(
        url.text,
        user.text.trim(),
        password.text,
        automatic: automatic,
      );
      if (config.directory.scheme == 'http') {
        final proceed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            scrollable: true,
            title: Text(tr('使用未加密的 HTTP？')),
            content: Text(tr('用户名、密码和备份将以明文传输，自动同步也会使用此地址。建议改用 HTTPS。')),
            actions: [
              TextButton(
                autofocus: true,
                onPressed: () => Navigator.pop(context),
                child: Text(tr('取消')),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(tr('继续同步')),
              ),
            ],
          ),
        );
        if (!mounted || proceed != true) return;
      }
      final result = await DavSync.run(
        store,
        config,
        modules: () async => [
          for (final module in await repository.modules()) module.id,
        ],
        stillActive: () => mounted,
        chooseUpload: _choose,
      );
      if (result == DavResult.cancelled) return;
      try {
        await DavVault.save(store.preferences, config);
      } catch (_) {
        throw DavError(tr('同步成功，但无法保存配置，请检查系统安全存储'));
      }
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      Navigator.pop(context, switch (result) {
        DavResult.uploaded => tr('已上传本机备份'),
        DavResult.downloaded => tr('已恢复云端备份'),
        _ => tr('本机与云端已一致'),
      });
    } on DavError catch (failure) {
      error = failure.message;
    } on StateError catch (failure) {
      error = failure.message;
    } catch (_) {
      error = tr('同步失败，请检查配置和本机存储后重试');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope<String>(
    canPop: !busy,
    child: AlertDialog(
      scrollable: true,
      title: Text(tr('WebDAV 同步')),
      content: SizedBox(
        width: 450,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              tr(
                '请填写各端共用的已有目录。备份文件 guoapp-backup.json 含用户和观看记录，未加密，请使用私有 HTTPS 目录。',
              ),
            ),
            const SizedBox(height: 14),
            FormTextField(
              controller: url,
              enabled: !busy,
              url: true,
              decoration: InputDecoration(
                labelText: tr('WebDAV 目录地址'),
                hintText: 'https://example.com/dav/',
              ),
            ),
            const SizedBox(height: 10),
            FormTextField(
              controller: user,
              enabled: !busy,
              decoration: InputDecoration(labelText: tr('用户名')),
            ),
            const SizedBox(height: 10),
            FormTextField(
              controller: password,
              enabled: !busy,
              obscure: true,
              decoration: InputDecoration(labelText: tr('密码或应用专用密码')),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: automatic,
              onChanged: busy
                  ? null
                  : (value) => setState(() => automatic = value),
              title: Text(tr('自动同步')),
              subtitle: Text(
                tr('管理员打开应用、返回前台或停留在主页时同步。较新的整份备份会覆盖旧版，请保持设备时间准确。'),
              ),
            ),
            if (busy) const LinearProgressIndicator(),
            if (error != null)
              Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
      ),
      actions: [
        if (saved)
          TextButton(
            onPressed: busy ? null : () => _run(forget: true),
            child: Text(tr('清除本机配置')),
          ),
        TextButton(
          onPressed: busy ? null : () => Navigator.pop(context),
          child: Text(tr('取消')),
        ),
        FilledButton(
          onPressed: busy ? null : () => _run(),
          child: Text(tr('保存并同步')),
        ),
      ],
    ),
  );
}
