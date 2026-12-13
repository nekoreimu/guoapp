import hashlib
import io
import json
import os
import re
import shutil
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUNDLED_DIRECTORY = ROOT / 'native' / 'core' / 'bundled'
MODULE_FILES = ('manifest.json', 'main.js')
ENVIRONMENT_DEFINES = [
    'PROJECT_URL',
    'TELEGRAM_GROUP_URL',
    'TELEGRAM_CHANNEL_URL',
    'BUILD_CHANNEL',
]


class AppBuild:
    slug = 'guoapp'
    display_name = '糖果'

    @property
    def bundle_identifier(self):
        return os.environ.get('PACKAGE_NAME', '').strip() or 'com.guoapp.app'

    @property
    def package_version_suffix(self):
        return os.environ.get('PACKAGE_VERSION_SUFFIX', '').strip()

    @property
    def base_build_number(self):
        # pubspec 的 +构建号显式注入 Dart（GUOAPP_BASE_BUILD），更新比较
        # 与展示直接用它，不再从各平台 buildNumber 反推编码——Android 旧
        # split 前缀、iOS 预发布 base*1000+日序在构建号过 1000 后都会
        # 回绕/歧义。解析不到明确失败，不静默注入 0。
        text = (ROOT / 'pubspec.yaml').read_text(encoding='utf-8')
        match = re.search(r'^version:\s*[\w.-]+\+(\d+)\s*$', text, re.MULTILINE)
        if not match:
            raise SystemExit('pubspec.yaml 的 version 缺少数字构建号（如 2.4.0+188）。')
        return int(match.group(1))

    @property
    def flutter_arguments(self):
        arguments = [f'--dart-define=GUOAPP_BASE_BUILD={self.base_build_number}']
        for name in ENVIRONMENT_DEFINES:
            value = os.environ.get(name, '').strip()
            if value:
                arguments.append(f'--dart-define={name}={value}')
        return arguments

    @property
    def go_arguments(self):
        return ['-ldflags=' + self.linker_flags]

    @property
    def linker_flags(self):
        flags = '-s -w'
        update_server = os.environ.get('UPDATE_SERVER_URL', '').strip()
        if update_server:
            flags += ' -X duanjuapp/native/core.nativeUpdateServer=' + update_server
        module_update_server = os.environ.get('MODULE_UPDATE_URL', '').strip()
        if module_update_server:
            flags += ' -X duanjuapp/native/core.nativeModuleUpdateServer=' + module_update_server
        module_public_key = os.environ.get('MODULE_UPDATE_PUBLIC_KEY', '').strip()
        if module_public_key:
            flags += ' -X duanjuapp/native/core.nativeModuleUpdatePublicKey=' + module_public_key
        project = os.environ.get('PROJECT_URL', '').strip()
        if project:
            flags += ' -X duanjuapp/native/core.nativeProjectURL=' + project
        flavor = os.environ.get('GUOAPP_FLAVOR', '').strip()
        if flavor == 'tv':
            flags += ' -X duanjuapp/native/core.nativeAppSlug=guoapp-tv'
        return flags


app = AppBuild()


def _read_bundled_module_archive(module_id):
    metadata_path = ROOT / 'docs' / 'v1' / 'modules' / module_id / 'latest.json'
    try:
        latest = json.loads(metadata_path.read_text(encoding='utf-8'))['apis']['1']
        archive_bytes = (metadata_path.parent / latest['path']).read_bytes()
    except (OSError, KeyError, TypeError, ValueError) as error:
        raise SystemExit(f'内置模块 {module_id} 的恢复元数据无效：{error}') from error
    actual_sha256 = hashlib.sha256(archive_bytes).hexdigest()
    if actual_sha256 != latest.get('sha256'):
        raise SystemExit(
            f'内置模块 {module_id} ZIP SHA256 不匹配：'
            f'期望 {latest.get("sha256")}，实际 {actual_sha256}'
        )
    try:
        with zipfile.ZipFile(io.BytesIO(archive_bytes)) as archive:
            files = {name: archive.read(name) for name in MODULE_FILES}
        manifest = json.loads(files['manifest.json'])
    except (OSError, KeyError, zipfile.BadZipFile, ValueError) as error:
        raise SystemExit(f'内置模块 {module_id} ZIP 内容无效：{error}') from error
    if (not isinstance(manifest, dict) or manifest.get('id') != module_id
            or not manifest.get('version') or manifest['version'] != latest.get('version')):
        raise SystemExit(f'内置模块 {module_id} manifest 与 latest.json 不匹配')
    return manifest, files


def prepare_bundled_modules(extra=()):
    BUNDLED_DIRECTORY.mkdir(parents=True, exist_ok=True)
    for child in BUNDLED_DIRECTORY.iterdir():
        if child.name != '.gitkeep':
            if child.is_dir():
                shutil.rmtree(child)
            else:
                child.unlink()
    for item in [*os.environ.get('BUNDLED_MODULES', '').split(','), *extra]:
        if not item.strip():
            continue
        source = Path(item.strip())
        if not source.is_absolute():
            source = ROOT / source
        missing = [name for name in MODULE_FILES if not (source / name).is_file()]
        files = None
        if missing:
            bundled_root = (ROOT / 'bundled-modules').resolve()
            source = source.resolve()
            if source.parent != bundled_root:
                raise SystemExit(f'内置模块 {source} 缺少 {"、".join(missing)}')
            manifest, files = _read_bundled_module_archive(source.name)
        else:
            manifest = json.loads((source / 'manifest.json').read_text(encoding='utf-8'))
        target = BUNDLED_DIRECTORY / manifest['id']
        target.mkdir()
        for name in MODULE_FILES:
            if files is None:
                shutil.copy2(source / name, target / name)
            else:
                (target / name).write_bytes(files[name])
        print(f'内置模块：{manifest["id"]} {manifest.get("version", "")}', flush=True)
