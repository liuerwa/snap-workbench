#!/usr/bin/env python3
"""Regression checks for release drafts and anonymous artifact verification."""
import ast
import hashlib
import json
from pathlib import Path
import textwrap
import unittest

ROOT = Path(__file__).resolve().parent.parent


def workflow_function(path, name, step=None):
    text = (ROOT / path).read_text()
    if step:
        text = text.split('      - name: ' + step, 1)[1]
    script = text.split("python3 - <<'PYTHON'\n", 1)[1].split('\n          PYTHON', 1)[0]
    tree = ast.parse(textwrap.dedent(script))
    function = next(node for node in tree.body if isinstance(node, ast.FunctionDef) and node.name == name)
    return compile(ast.Module(body=[function], type_ignores=[]), str(path), 'exec')


def require(condition, message):
    if not condition:
        raise ValueError(message)


class DraftLookupTests(unittest.TestCase):
    def lookup(self, pages):
        def api(endpoint):
            if endpoint.startswith('releases?per_page=100&page='):
                return pages[int(endpoint.rsplit('=', 1)[1]) - 1]
            if endpoint.startswith('releases/') and endpoint.rsplit('/', 1)[1].isdigit():
                return {'id': int(endpoint.rsplit('/', 1)[1]), 'tag_name': 'v0.2.0', 'draft': True}
            self.fail('Draft lookup must work before /releases/tags/TAG exists: ' + endpoint)
        scope = {'api': api, 'require': require, 'tag': 'v0.2.0'}
        exec(workflow_function('scripts/distribution/publish.yml', 'current_release'), scope)
        return scope['current_release']()

    def test_missing_release(self):
        self.assertIsNone(self.lookup([[]]))

    def test_draft_before_git_tag_exists(self):
        self.assertEqual(self.lookup([[{'id': 12, 'tag_name': 'v0.2.0'}]])['id'], 12)

    def test_draft_after_first_page(self):
        other = [{'id': index, 'tag_name': 'v9.9.9'} for index in range(100)]
        self.assertEqual(self.lookup([other, [{'id': 42, 'tag_name': 'v0.2.0'}]])['id'], 42)

    def test_ambiguous_drafts_rejected(self):
        with self.assertRaisesRegex(ValueError, 'Duplicate'):
            self.lookup([[{'id': 1, 'tag_name': 'v0.2.0'}, {'id': 2, 'tag_name': 'v0.2.0'}]])


class PublicDownloadTests(unittest.TestCase):
    def verify(self, changed=None, missing=None):
        manifest = {'version': '0.2.0', 'build': 2}
        files = {'release.json': json.dumps(manifest).encode(), 'appcast.xml': b'<rss/>',
                 'SnapWorkbench-0.2.0-universal.dmg': b'dmg-bytes',
                 'SnapWorkbench-0.2.0-universal.zip': b'zip-bytes', 'SHA256SUMS': b'checksums'}
        expected = {name: {'size': len(content), 'digest': 'sha256:' + hashlib.sha256(content).hexdigest()}
                    for name, content in files.items()}
        seen = set()
        def download(url, limit):
            prefix = 'https://github.com/liuerwa/snap-workbench-releases/releases/download/v0.2.0/'
            self.assertTrue(url.startswith(prefix), 'Verification must use public downloads without API requests')
            name = url[len(prefix):]
            seen.add(name)
            if name == missing:
                raise OSError('Not yet published')
            content = files[name]
            if name == changed:
                content = b'X' + content[1:]
            self.assertLessEqual(len(content), limit)
            return content
        scope = {'repository': 'liuerwa/snap-workbench-releases', 'tag': 'v0.2.0', 'expected': expected,
                 'manifest': manifest, 'manifest_bytes': files['release.json'], 'download': download,
                 'hashlib': hashlib, 'json': json}
        exec(workflow_function('.github/workflows/release.yml', 'verify',
                               'Verify public publication (up to ten minutes)'), scope)
        scope['verify']()
        self.assertEqual(seen, set(files))

    def test_all_five_public_downloads_verified_without_api(self):
        self.verify()

    def test_same_size_tampered_dmg_rejected(self):
        with self.assertRaisesRegex(ValueError, 'differs'):
            self.verify(changed='SnapWorkbench-0.2.0-universal.dmg')

    def test_unpublished_asset_is_not_success(self):
        with self.assertRaisesRegex(OSError, 'Not yet published'):
            self.verify(missing='SnapWorkbench-0.2.0-universal.zip')


if __name__ == '__main__':
    unittest.main()
