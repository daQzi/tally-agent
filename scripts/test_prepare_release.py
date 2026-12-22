import argparse
import json
import plistlib
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

import prepare_release as release


class ReleaseRecovery(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        root = Path(folder.name)
        self.args = argparse.Namespace(packages=root, output=root / 'public', notes='Test', key=root / 'key',
                                       android_tools=root, ios_install_url='')
        info = plistlib.loads((release.ROOT / 'products/tally-agent/macos/Resources/Info.plist').read_bytes())
        version = info['CFBundleShortVersionString']
        self.final = self.args.output / f'v{version}'
        for suffix in ['macOS-universal.zip', 'macOS-universal.dmg', 'Android-arm64.apk', 'Windows-Setup-x64.exe']:
            (root / f'Tally-Agent-v{version}-{suffix}').write_bytes(b'fixture')
        self.archive = next(root.glob('*.zip'))
        apk = (f"name='app.tally.remote' versionCode='{info['CFBundleVersion']}' versionName='{version}'"
               "\napplication-label:'Tally Agent'")
        mock = patch.object(release.subprocess, 'check_output', side_effect=lambda cmd, **kw:
                            'Signer #1 certificate SHA-256 digest: ' + 'a' * 64 if cmd[0].name == 'apksigner' else apk)
        mock.start()
        self.addCleanup(mock.stop)

    def prepare(self):
        with patch.object(release, 'write_feed', side_effect=lambda dest, *a: (dest / 'appcast.xml').write_text('feed')):
            release.prepare(self.args)

    def test_missing_retry_and_refuse_overwrite(self):
        self.archive.unlink()
        for _ in range(2):
            with self.assertRaises(FileNotFoundError):
                release.prepare(self.args)
            self.assertFalse(self.final.exists())
        self.archive.write_bytes(b'fixed')
        self.prepare()
        with self.assertRaises(FileExistsError):
            self.prepare()
        self.assertEqual((self.final / self.archive.name).read_bytes(), b'fixed')

    def test_mismatched_android_marker_blocks_publication(self):
        apk = next(self.args.packages.glob('*.apk'))
        info = plistlib.loads((release.ROOT / 'products/tally-agent/macos/Resources/Info.plist').read_bytes())
        marker = self.args.packages / 'android-install.json'
        marker.write_text(json.dumps(dict(name=apk.name, signer_sha256='b' * 64,
                                          version_code=int(info['CFBundleVersion']))))
        with self.assertRaisesRegex(ValueError, 'Android update metadata'):
            self.prepare()
        self.assertFalse(self.final.exists())

    def test_corrupt_zip_does_not_reserve_tag(self):
        with self.assertRaises(zipfile.BadZipFile):
            release.prepare(self.args)
        self.assertEqual(list(self.args.output.iterdir()), [])

    def test_index_failure_keeps_version_and_previous_indexes(self):
        self.args.output.mkdir()
        latest = self.args.output / 'latest.json'
        latest.write_text('old')
        with patch.object(release, 'write_indexes', side_effect=OSError('disk full')), self.assertRaises(OSError):
            self.prepare()
        self.assertTrue((self.final / 'SHA256SUMS.txt').is_file())
        self.assertEqual(latest.read_text(), 'old')
        with patch('sys.argv', ['prepare_release', '--rebuild-indexes', str(self.args.output)]):
            release.main()
        self.assertEqual(json.loads(latest.read_text())['tag_name'], self.final.name)
        self.assertIn(self.archive.name, (self.args.output / 'index.html').read_text())
