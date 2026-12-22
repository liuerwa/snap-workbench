#!/usr/bin/env python3
"""Publish signed installer assets directly in the source repository without changing visibility."""
import argparse
import subprocess
import tempfile
import time
import urllib.error
import urllib.request

import hashlib
import json
import re
from pathlib import Path


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        require(key not in result, "Duplicate JSON key")
        result[key] = value
    return result


def validate(directory, repository):
    require(directory.is_dir() and not directory.is_symlink(), "Invalid artifact directory")
    manifest = directory / "release.json"
    require(manifest.is_file() and not manifest.is_symlink(), "Missing regular release.json")
    require(manifest.stat().st_size < 65536, "Manifest is too large")
    data = json.loads(manifest.read_text(encoding="utf-8"), object_pairs_hook=unique_object)
    require(isinstance(data, dict), "Manifest must be an object")
    require(set(data) == {"version", "build", "tag", "repository", "assets"}, "Invalid manifest fields")
    version = data["version"]
    require(isinstance(version, str) and re.fullmatch(r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)", version), "Invalid version")
    require(type(data["build"]) is int and data["build"] > 0, "Build must be a positive integer")
    require(data["tag"] == "v" + version, "Tag/version mismatch")
    require(data["repository"] == repository, "Unexpected release repository")
    assets = [f"SnapWorkbench-{version}-universal.dmg", f"SnapWorkbench-{version}-universal.zip", "appcast.xml", "SHA256SUMS"]
    require(isinstance(data["assets"], list) and all(isinstance(name, str) for name in data["assets"]), "Invalid assets array")
    require(len(data["assets"]) == len(assets) and set(data["assets"]) == set(assets), "Assets do not match the explicit allowlist")
    uploads = assets + ["release.json"]
    require({path.name for path in directory.iterdir()} == set(uploads), "Artifact directory must contain only the five allowed files")
    for name in uploads:
        path = directory / name
        require(path.is_file() and not path.is_symlink(), "Artifacts must be regular files")
        require(0 < path.stat().st_size < 100 * 1024 * 1024, "Each release artifact must be nonempty and smaller than 100 MiB")
    checksums = {}
    for line in (directory / "SHA256SUMS").read_text(encoding="utf-8").splitlines():
        match = re.fullmatch(r"([0-9a-fA-F]{64}) [ *]([^\r\n]+)", line)
        require(match is not None, "Invalid SHA256SUMS line")
        digest, name = match.groups()
        require(name not in checksums, "Duplicate checksum entry")
        checksums[name] = digest.lower()
    require(set(checksums) == set(uploads) - {"SHA256SUMS"}, "Checksums must cover DMG, ZIP, appcast.xml, and release.json exactly")
    for name, expected in checksums.items():
        digest = hashlib.sha256()
        with (directory / name).open("rb") as stream:
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(chunk)
        require(digest.hexdigest() == expected, "Checksum mismatch: " + name)
    return data, uploads


REPOSITORY = "liuerwa/snap-workbench"


def gh(*arguments):
    subprocess.run(['gh', *arguments], check=True)


def api(endpoint, method='GET', payload=None):
    command = ['gh', 'api', f'repos/{REPOSITORY}' + ('/' + endpoint if endpoint else ''), '--method', method,
               '-H', 'Cache-Control: no-cache']
    if payload is not None:
        command.extend(['--input', '-'])
    result = subprocess.run(command, input=json.dumps(payload) if payload is not None else None,
                            capture_output=True, text=True, check=True)
    return json.loads(result.stdout)


def releases():
    result = []
    page = 1
    while True:
        batch = api(f'releases?per_page=100&page={page}')
        require(isinstance(batch, list), 'Invalid release list')
        result.extend(batch)
        if len(batch) < 100:
            return result
        page += 1


def current_release(tag):
    # Drafts without a Git tag cannot be found via the /releases/tags endpoint.
    matches = [item for item in releases() if item['tag_name'] == tag]
    require(len(matches) <= 1, 'Duplicate releases for the version tag')
    return api(f"releases/{matches[0]['id']}") if matches else None


def assert_newer(data):
    for prior in releases():
        if prior['draft'] or prior['prerelease']:
            continue
        tag = prior['tag_name']
        require(re.fullmatch(r'v(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)', tag), 'Unsupported existing stable version')
        require(tuple(map(int, data['version'].split('.'))) > tuple(map(int, tag[1:].split('.'))), 'Version must exceed all published stable releases')
        with tempfile.TemporaryDirectory(prefix='snap-prior-release-') as temporary:
            gh('release', 'download', tag, '--repo', REPOSITORY, '--pattern', 'release.json', '--dir', temporary)
            path = Path(temporary) / 'release.json'
            require(path.is_file() and path.stat().st_size < 65536, 'Missing prior release manifest')
            previous = json.loads(path.read_text(), object_pairs_hook=unique_object)
        # The immutable 0.2.0 manifest predates the single-repository migration.
        allowed = {REPOSITORY}
        if tag == 'v0.2.0':
            allowed.add('liuerwa/snap-workbench-releases')
        require(previous.get('repository') in allowed and previous.get('tag') == tag and previous.get('version') == tag[1:], 'Prior release identity mismatch')
        require(type(previous.get('build')) is int and 0 < previous['build'] < data['build'], 'Build must exceed all published stable releases')


def verify_existing(release, directory, uploads, complete):
    assets = release['assets']
    names = {item['name'] for item in assets}
    require(len(names) == len(assets) and names <= set(uploads), 'Unexpected or duplicate release assets')
    require(not complete or names == set(uploads), 'Release asset set is incomplete')
    for item in assets:
        require(item['state'] == 'uploaded' and item['size'] == (directory / item['name']).stat().st_size, 'Incomplete or changed asset')
    if names:
        with tempfile.TemporaryDirectory(prefix='snap-existing-release-') as temporary:
            command = ['release', 'download', release['tag_name'], '--repo', REPOSITORY, '--dir', temporary]
            for name in sorted(names):
                command.extend(['--pattern', name])
            gh(*command)
            for name in names:
                require((Path(temporary) / name).read_bytes() == (directory / name).read_bytes(), 'Existing asset differs; refusing to replace: ' + name)
    return names


def verify_public(directory, data, uploads, download=None):
    def fetch(url, limit):
        request = urllib.request.Request(url, headers={'User-Agent': 'SnapWorkbench-download-verifier', 'Accept': 'application/octet-stream'})
        with urllib.request.urlopen(request, timeout=30) as response:
            require(response.status == 200, 'Public download failed')
            return response.read(limit + 1)
    download = download or fetch
    base = f"https://github.com/{REPOSITORY}/releases/download/{data['tag']}/"
    for name in uploads:
        expected = (directory / name).read_bytes()
        content = download(base + name, len(expected))
        require(content == expected, 'Public download differs from signed artifact: ' + name)



def verify_public_eventually(directory, data, uploads):
    deadline = time.monotonic() + 180
    while True:
        try:
            verify_public(directory, data, uploads)
            return
        except (urllib.error.URLError, OSError, SystemExit) as error:
            if time.monotonic() >= deadline:
                raise SystemExit("Public downloads were not verified: " + str(error))
            print("Waiting for public downloads: " + str(error), flush=True)
            time.sleep(5)


def publish(directory, source_sha):
    require(re.fullmatch(r'[0-9a-f]{40}', source_sha), 'Expected a full source commit SHA')
    data, uploads = validate(directory, REPOSITORY)
    private = api('').get('private')
    require(type(private) is bool, 'Cannot determine repository visibility')
    target = api(f"git/ref/tags/{data['tag']}")['object']
    for _ in range(5):
        if target['type'] != 'tag':
            break
        target = api('git/tags/' + target['sha'])['object']
    require(target['type'] == 'commit' and target['sha'] == source_sha, 'Release tag does not point to the verified source commit')
    tag = data['tag']
    release = current_release(tag)
    if release is not None and not release['draft']:
        require(not release['prerelease'], 'Existing release is a prerelease')
        verify_existing(release, directory, uploads, complete=True)
        if not private:
            verify_public_eventually(directory, data, uploads)
        print(f'Already published and verified {tag}')
        return
    assert_newer(data)
    update_note = ("仓库为私有。请登录有仓库权限的 GitHub 账号下载，退出旧版后手动替换应用。匿名自动更新不可用。" if private else
                   "旧版应用可通过检查更新升级；录音、录屏或导出期间会推迟安装。")
    notes = (
        f"SnapWorkbench {data['version']}（build {data['build']}），所有功能免费，无需账号或订阅。\n\n"
        "- 截图：冻结选区内标注、Shift 多窗口合成、自动滚动长图、带壳截图与自定义保存动作。\n"
        "- 效率：贴图库、多色域取色、二维码与连续 OCR、系统翻译（macOS 14.4+）。\n"
        "- 音视频：独立 M4A 录音、MOV/MP4 录屏、点击效果（macOS 15+）与 GIF 裁剪导出。\n\n"
        f"**[下载 DMG 安装包](https://github.com/{REPOSITORY}/releases/download/{tag}/SnapWorkbench-{data['version']}-universal.dmg)**\n\n"
        "打开 DMG，把 `SnapWorkbench.app` 拖入 `Applications（应用程序）`，然后从应用程序中打开。支持 macOS 14 及以上、Apple Silicon 和 Intel。\n\n"
        f"{update_note}\n\n"
        "当前包采用 ad-hoc 签名，尚未通过 Apple 公证。首次打开可能需要按 macOS「隐私与安全性」中的提示确认。"
    )
    if release is None:
        # Keep the ID returned by creation: the releases list may still be cached.
        release = api('releases', method='POST', payload={
            'tag_name': tag, 'target_commitish': source_sha, 'draft': True,
            'name': f"SnapWorkbench {data['version']}", 'body': notes,
        })
    else:
        release = api(f"releases/{release['id']}", method='PATCH', payload={'body': notes})
    require(release is not None and release['draft'] and release['tag_name'] == tag, 'Expected an unpublished draft')
    release_id = release['id']
    present = verify_existing(release, directory, uploads, complete=False)
    missing = [str(directory / name) for name in uploads if name not in present]
    if missing:
        require(api(f'releases/{release_id}')["draft"], 'Release was published during upload')
        gh('release', 'upload', tag, *missing, '--repo', REPOSITORY)
    deadline = time.monotonic() + 60
    while True:
        release = api(f'releases/{release_id}')
        require(release['draft'], 'Release changed during upload')
        if {asset['name'] for asset in release['assets']} == set(uploads):
            break
        require(time.monotonic() < deadline, 'Uploaded asset metadata did not become visible')
        time.sleep(2)
    verify_existing(release, directory, uploads, complete=True)
    assert_newer(data)
    published = api(f'releases/{release_id}', method='PATCH', payload={'draft': False, 'make_latest': 'true'})
    require(not published['draft'], 'Release remains a draft')
    if private:
        verify_existing(published, directory, uploads, complete=True)
    else:
        verify_public_eventually(directory, data, uploads)
    print(f'Published and verified {tag} in {REPOSITORY}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--directory', type=Path, required=True)
    parser.add_argument('--sha')
    parser.add_argument('--validate-only', action='store_true')
    arguments = parser.parse_args()
    if arguments.validate_only:
        validate(arguments.directory, REPOSITORY)
        print('Five signed release artifacts validated')
    else:
        require(arguments.sha is not None, '--sha is required for publication')
        publish(arguments.directory.resolve(), arguments.sha)
