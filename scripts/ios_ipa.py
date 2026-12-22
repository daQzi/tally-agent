#!/usr/bin/env python3
"""Check the unsigned iPhone/iPad package at build time and before publication."""

import argparse
import plistlib
import zipfile
from pathlib import Path


def verify_unsigned_ipa(path: Path, version: str, build: str) -> None:
    expected_names = {f'Tally-Agent-v{version}-iOS-unsigned.ipa', f'Tally-v{version}-iOS-unsigned.ipa'}
    if path.name not in expected_names:
        raise ValueError(f'Unexpected iOS package name: {path.name}')
    with zipfile.ZipFile(path) as archive:
        app = 'Payload/Tally.app/'
        info = plistlib.loads(archive.read(app + 'Info.plist'))
        expected = {
            'CFBundleIdentifier': 'app.tally.ios',
            'CFBundleExecutable': 'Tally',
            'CFBundleShortVersionString': version,
            'CFBundleVersion': build,
            'CFBundleSupportedPlatforms': ['iPhoneOS'],
        }
        for key, value in expected.items():
            if info.get(key) != value:
                raise ValueError(f'Unexpected iOS {key}: {info.get(key)!r}, expected {value!r}')
        executable = archive.getinfo(app + 'Tally')
        if not executable.file_size or not (executable.external_attr >> 16) & 0o111:
            raise ValueError('Missing or non-executable iOS binary')
        if any('/_CodeSignature/' in name or name.endswith('/embedded.mobileprovision')
               for name in archive.namelist()):
            raise ValueError('Expected an unsigned IPA without a provisioning profile')
        if archive.testzip() is not None:
            raise ValueError('Corrupted IPA contents')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('ipa', type=Path)
    args = parser.parse_args()
    source = Path(__file__).resolve().parents[1] / 'products/tally-agent/ios/Resources/Info.plist'
    plist = plistlib.loads(source.read_bytes())
    verify_unsigned_ipa(args.ipa, plist['CFBundleShortVersionString'], plist['CFBundleVersion'])
