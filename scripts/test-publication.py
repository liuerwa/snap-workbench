#!/usr/bin/env python3
"""Regression checks for single-repository publication and public downloads."""
import hashlib
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location('publisher', ROOT / 'scripts/publish-release.py')
publisher = importlib.util.module_from_spec(spec)
spec.loader.exec_module(publisher)


class PublicationTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='snap-publisher-test-')
        self.directory = Path(self.temporary.name)
        self.data = {'version': '0.2.1', 'build': 3, 'tag': 'v0.2.1', 'repository': publisher.REPOSITORY,
                     'assets': ['SnapWorkbench-0.2.1-universal.dmg', 'SnapWorkbench-0.2.1-universal.zip', 'appcast.xml', 'SHA256SUMS']}
        for name, content in [('SnapWorkbench-0.2.1-universal.dmg', b'dmg-bytes'),
                              ('SnapWorkbench-0.2.1-universal.zip', b'zip-bytes'), ('appcast.xml', b'<rss/>')]:
            (self.directory / name).write_bytes(content)
        self.write_metadata()
        self.uploads = self.data['assets'] + ['release.json']

    def tearDown(self):
        self.temporary.cleanup()

    def write_metadata(self):
        (self.directory / 'release.json').write_text(json.dumps(self.data))
        names = [name for name in self.data['assets'] if name != 'SHA256SUMS'] + ['release.json']
        (self.directory / 'SHA256SUMS').write_text(''.join(f'{hashlib.sha256((self.directory / name).read_bytes()).hexdigest()}  {name}\n' for name in names))

    def test_valid_five_asset_manifest(self):
        data, uploads = publisher.validate(self.directory, publisher.REPOSITORY)
        self.assertEqual(data, self.data)
        self.assertEqual(set(uploads), set(self.uploads))

    def test_changed_archive_rejected(self):
        (self.directory / self.data['assets'][1]).write_bytes(b'tampered')
        with self.assertRaisesRegex(SystemExit, 'Checksum mismatch'):
            publisher.validate(self.directory, publisher.REPOSITORY)

    def test_extra_file_rejected(self):
        (self.directory / 'private-key').write_bytes(b'unexpected')
        with self.assertRaisesRegex(SystemExit, 'only the five'):
            publisher.validate(self.directory, publisher.REPOSITORY)

    def test_legacy_repository_rejected_for_new_release(self):
        self.data['repository'] = 'liuerwa/snap-workbench-releases'
        self.write_metadata()
        with self.assertRaisesRegex(SystemExit, 'Unexpected release repository'):
            publisher.validate(self.directory, publisher.REPOSITORY)

    def test_missing_release(self):
        with patch.object(publisher, 'api', return_value=[]):
            self.assertIsNone(publisher.current_release('v0.2.1'))

    def test_draft_is_found_before_git_tag_exists(self):
        def api(endpoint):
            self.assertNotIn('/tags/', endpoint)
            if endpoint.startswith('releases?'):
                return [{'id': 12, 'tag_name': 'v0.2.1'}]
            self.assertEqual(endpoint, 'releases/12')
            return {'id': 12, 'draft': True}
        with patch.object(publisher, 'api', side_effect=api):
            self.assertTrue(publisher.current_release('v0.2.1')['draft'])

    def test_lookup_paginates(self):
        pages = [[{'id': i, 'tag_name': 'v9.9.9'} for i in range(100)], [{'id': 42, 'tag_name': 'v0.2.1'}]]
        with patch.object(publisher, 'api', side_effect=[*pages, {'id': 42}]):
            self.assertEqual(publisher.current_release('v0.2.1')['id'], 42)

    def test_duplicate_drafts_rejected(self):
        with patch.object(publisher, 'api', return_value=[{'tag_name': 'v0.2.1'}, {'tag_name': 'v0.2.1'}]):
            with self.assertRaisesRegex(SystemExit, 'Duplicate'):
                publisher.current_release('v0.2.1')

    def check_downloads(self, changed=None, missing=None):
        seen = set()
        def download(url, limit):
            prefix = 'https://github.com/liuerwa/snap-workbench/releases/download/v0.2.1/'
            self.assertTrue(url.startswith(prefix), 'Verification must use canonical public downloads without API requests')
            name = url[len(prefix):]
            seen.add(name)
            if name == missing:
                raise OSError('Not yet published')
            content = (self.directory / name).read_bytes()
            self.assertEqual(len(content), limit)
            return b'X' + content[1:] if name == changed else content
        publisher.verify_public(self.directory, self.data, self.uploads, download)
        self.assertEqual(seen, set(self.uploads))

    def test_all_five_public_downloads_without_api(self):
        self.check_downloads()

    def test_same_size_tampered_dmg_rejected(self):
        with self.assertRaisesRegex(SystemExit, 'Public download differs'):
            self.check_downloads(changed=self.uploads[0])

    def test_missing_download_rejected(self):
        with self.assertRaisesRegex(OSError, 'Not yet published'):
            self.check_downloads(missing=self.uploads[1])

    def test_existing_unexpected_asset_rejected(self):
        with self.assertRaisesRegex(SystemExit, 'Unexpected'):
            publisher.verify_existing({'assets': [{'name': 'other'}]}, self.directory, self.uploads, False)

    def test_published_release_is_only_verified(self):
        sha = 'a' * 40
        def api(endpoint):
            return {'private': False} if not endpoint else {'object': {'type': 'commit', 'sha': sha}}
        with patch.object(publisher, 'api', side_effect=api), \
             patch.object(publisher, 'current_release', return_value={'draft': False, 'prerelease': False}), \
             patch.object(publisher, 'verify_existing') as existing, \
             patch.object(publisher, 'verify_public_eventually') as public, \
             patch.object(publisher, 'gh', side_effect=AssertionError('Must not mutate an already published release')):
            publisher.publish(self.directory, sha)
            existing.assert_called_once()
            public.assert_called_once()

    def test_private_draft_requires_authenticated_verification(self):
        self.publish_new_draft(private=True)

    def test_new_draft_uses_creation_response_without_list_refresh(self):
        self.publish_new_draft(private=False)

    def publish_new_draft(self, private):
        sha = 'a' * 40
        draft = {'id': 100, 'draft': True, 'tag_name': 'v0.2.1', 'assets': []}
        def api(endpoint, method='GET', payload=None):
            if not endpoint:
                return {'private': private}
            if endpoint.startswith('git/ref/'):
                return {'object': {'type': 'commit', 'sha': sha}}
            if endpoint == 'releases' and method == 'POST':
                self.assertEqual(payload['tag_name'], 'v0.2.1')
                self.assertEqual('匿名自动更新不可用' in payload['body'], private)
                return dict(draft)
            self.assertEqual(endpoint, 'releases/100')
            if method == 'PATCH':
                self.assertEqual(payload, {'draft': False, 'make_latest': 'true'})
                return {**draft, 'draft': False}
            return {**draft, 'assets': [{'name': name} for name in self.uploads]}
        with patch.object(publisher, 'api', side_effect=api), \
             patch.object(publisher, 'current_release', return_value=None) as lookup, \
             patch.object(publisher, 'assert_newer'), \
             patch.object(publisher, 'verify_existing', return_value=set()) as verify, \
             patch.object(publisher, 'verify_public_eventually') as anonymous, \
             patch.object(publisher, 'gh'):
            publisher.publish(self.directory, sha)
            lookup.assert_called_once_with('v0.2.1')
            self.assertEqual(anonymous.call_count, 0 if private else 1)
            self.assertEqual(verify.call_count, 3 if private else 2)
            if private:
                self.assertFalse(verify.call_args.args[0]['draft'])
                self.assertTrue(verify.call_args.kwargs['complete'])

    def test_legacy_manifest_build_still_prevents_downgrade(self):
        def gh(*arguments):
            destination = Path(arguments[arguments.index('--dir') + 1]) / 'release.json'
            destination.write_text(json.dumps({'version': '0.2.0', 'tag': 'v0.2.0', 'build': 3,
                                               'repository': 'liuerwa/snap-workbench-releases'}))
        with patch.object(publisher, 'releases', return_value=[{'tag_name': 'v0.2.0', 'draft': False, 'prerelease': False}]), \
             patch.object(publisher, 'gh', side_effect=gh):
            with self.assertRaisesRegex(SystemExit, 'Build must exceed'):
                publisher.assert_newer(self.data)


if __name__ == '__main__':
    unittest.main()
