#!/usr/bin/env python3
"""Prepare a self-hosted release tree from verified packages. No network writes."""
import argparse
import base64
import datetime
import email.utils
import hashlib
import html
import json
import os
import plistlib
import re
import shutil
import subprocess
import xml.etree.ElementTree as ET
import zipfile
from pathlib import Path

from ios_ipa import verify_unsigned_ipa
from release_update_metadata import load_minimum_versions, version_key, write_ios_install_marker
from sparkle_ed25519 import load_seed, sign_bytes, verify_bytes

ROOT = Path(__file__).resolve().parents[1]
BASE = os.environ.get('TALLY_RELEASES_BASE_URL', 'https://github.com/daQzi/tally/releases/download/').rstrip('/') + '/'
SPARKLE = 'http://www.andymatuschak.org/xml-namespaces/sparkle'


def write_json(path, payload):
    path.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')


def write_feed(folder, archive, plist, key, notes, now):
    with zipfile.ZipFile(archive) as z:
        info = plistlib.loads(z.read('Tally.app/Contents/Info.plist'))
        z.getinfo('Tally.app/Contents/MacOS/Tally')
    for field in ['CFBundleName', 'CFBundleDisplayName', 'CFBundleExecutable', 'CFBundleIdentifier',
                  'CFBundleVersion', 'CFBundleShortVersionString', 'SUPublicEDKey', 'SUFeedURL']:
        if info[field] != plist[field]:
            raise ValueError(f'Unexpected macOS {field}')
    data = archive.read_bytes()
    signature = sign_bytes(load_seed(str(key)), data)
    if not verify_bytes(base64.b64decode(plist['SUPublicEDKey']), data, signature):
        raise ValueError('Sparkle signature does not match the public key in the application')
    ET.register_namespace('sparkle', SPARKLE)
    rss = ET.Element('rss', version='2.0')
    channel = ET.SubElement(rss, 'channel')
    ET.SubElement(channel, 'title').text = 'Tally'
    item = ET.SubElement(channel, 'item')
    ET.SubElement(item, 'title').text = 'Tally ' + folder.name
    ET.SubElement(item, 'pubDate').text = email.utils.format_datetime(now)
    ET.SubElement(item, 'description').text = notes
    for field, value in [('version', 'CFBundleVersion'), ('shortVersionString', 'CFBundleShortVersionString'),
                         ('minimumSystemVersion', 'LSMinimumSystemVersion')]:
        ET.SubElement(item, f'{{{SPARKLE}}}{field}').text = plist[value]
    ET.SubElement(item, 'enclosure', {
        'url': f'{BASE}{folder.name}/{archive.name}', 'length': str(len(data)), 'type': 'application/octet-stream',
        f'{{{SPARKLE}}}edSignature': base64.b64encode(signature).decode(), f'{{{SPARKLE}}}os': 'macos',
    })
    ET.indent(rss)
    ET.ElementTree(rss).write(folder / 'appcast.xml', xml_declaration=True, encoding='utf-8')


def add_update_aliases(root, release):
    # v1.1.0 only discovers DingPin-prefixed files and requires exact name/URL matches.
    # Keep the bridge in the update API, after the canonical files used by the website.
    if release['tag_name'] != 'v1.1.1':
        return
    folder = root / release['tag_name']
    aliases = []
    for asset in release['assets']:
        name = asset['name']
        if not name.startswith('Tally-') or name.endswith('.dmg'):
            continue
        alias = name.replace('Tally-', 'DingPin-', 1)
        path = folder / alias
        if not path.exists():
            path.hardlink_to(folder / name)
        elif hashlib.sha256(path.read_bytes()).hexdigest() != asset['digest'].removeprefix('sha256:'):
            raise ValueError(f'Inconsistent update alias: {alias}')
        aliases.append(dict(asset, name=alias, browser_download_url=f'{BASE}{folder.name}/{alias}'))
    release['assets'].extend(aliases)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('packages', type=Path)
    parser.add_argument('output', type=Path, help='Release root, including any previously published versions')
    parser.add_argument('--notes', required=True)
    parser.add_argument('--key', type=Path, required=True)
    parser.add_argument('--android-tools', type=Path, required=True, help='SDK build-tools directory')
    parser.add_argument('--ios-install-url', default='')
    args = parser.parse_args()
    plist = plistlib.loads((ROOT / 'apps/macos/Resources/Info.plist').read_bytes())
    version = plist['CFBundleShortVersionString']
    tag = f'v{version}'
    prefix = f'Tally-{tag}-'
    names = ['macOS-universal.zip', 'macOS-universal.dmg', 'Android-arm64.apk', 'Windows-Setup-x64.exe']
    ipa = args.packages / (prefix + 'iOS-unsigned.ipa')
    if ipa.exists():
        verify_unsigned_ipa(ipa, version, plist['CFBundleVersion'])
        names.append('iOS-unsigned.ipa')
    dest = args.output / tag
    dest.mkdir(parents=True, exist_ok=False)
    now = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0)
    for name in names:
        shutil.copyfile(args.packages / (prefix + name), dest / (prefix + name))
    write_ios_install_marker(dest, args.ios_install_url)
    apk = dest / (prefix + 'Android-arm64.apk')
    signer = subprocess.check_output([args.android_tools / 'apksigner', 'verify', '--print-certs', apk], text=True)
    cert = re.search(r'Signer #1 certificate SHA-256 digest: ([0-9a-f]{64})', signer)[1]
    package = subprocess.check_output([args.android_tools / 'aapt', 'dump', 'badging', apk], text=True).splitlines()
    if f"name='app.tally.remote' versionCode='{plist['CFBundleVersion']}' versionName='{version}'" not in package[0]:
        raise ValueError('Android identity or version mismatch')
    if "application-label:'Tally'" not in package:
        raise ValueError('Android application label must be Tally')
    write_feed(dest, dest / (prefix + names[0]), plist, args.key, args.notes, now)
    installable = {'macos', 'windows', 'android'}
    # An unsigned IPA needs user signing; it cannot satisfy a mandatory update.
    if args.ios_install_url:
        installable.add('ios')
    policy = load_minimum_versions(ROOT / 'shared/release/minimum_supported_versions.json', version, installable)
    assets, checksums = [], []
    # The native checker associates metadata with the first matching Mac package.
    for path in sorted(dest.iterdir(), key=lambda p: (p.suffix != ".zip", p.name)):
        sha = hashlib.sha256(path.read_bytes()).hexdigest()
        checksums.append(f'{sha}  {path.name}\n')
        item = dict(name=path.name, size=path.stat().st_size, browser_download_url=f'{BASE}{tag}/{path.name}', digest='sha256:' + sha)
        if path == apk:
            item['android'] = dict(signer_sha256=cert, version_code=int(plist['CFBundleVersion']))
        assets.append(item)
    (dest / 'SHA256SUMS.txt').write_text(''.join(checksums))
    entry = dict(tag_name=tag, name='Tally ' + tag, body=args.notes, html_url=BASE + '#' + tag,
                 published_at=now.isoformat(), draft=False, prerelease='-' in version, assets=assets,
                 minimum_supported_versions=policy, ios_install_url=args.ios_install_url or None)
    write_json(dest / 'latest.json', entry)
    releases = [json.loads(p.read_text()) for p in args.output.glob('v*/latest.json')]
    releases.sort(key=lambda r: version_key(r['tag_name'][1:]), reverse=True)
    stable = next((r for r in releases if not r['prerelease']), None)
    if stable:
        write_json(args.output / 'latest.json', stable)
        shutil.copyfile(args.output / stable['tag_name'] / 'appcast.xml', args.output / 'appcast.xml')
    sections = []
    display_releases = [stable] if stable else releases[:1]
    for release in display_releases:
        label = html.escape(release['tag_name'])
        # Leave the update ZIP first in the API, but put installers first on the page.
        downloads = sorted(release['assets'], key=lambda asset: asset['name'])
        links = ''.join(f'<li><a href="{html.escape(a["browser_download_url"])}" download>{html.escape(a["name"])}</a>'
                        f'<small>{a["size"]/1048576:.1f} MB</small></li>' for a in downloads
                        if a['name'].endswith(('.apk', '.dmg', '.exe', '.zip', '.ipa')))
        ios_note = ''
        if any(a['name'].endswith('-iOS-unsigned.ipa') for a in downloads):
            ios_note = ('<p>iPhone / iPad（系统版本 17 及以上）：IPA 未签名，不能直接安装。'
                        '请用 <a href="https://faq.altstore.io/altstore-classic/your-altstore">AltStore Classic</a> '
                        '或 <a href="https://sideloadly.io/">Sideloadly</a> 导入 IPA，用自己的 Apple 账户签名安装。'
                        '免费账户每 7 天需要续签。</p>')
        sections.append(f'<section id="{label}"><h2>{label}</h2><p>{html.escape(release["body"])}</p>'
                        f'<ul>{links}</ul>{ios_note}<a href="{label}/SHA256SUMS.txt">SHA-256 校验文件</a></section>')
    page = (ROOT / 'shared/release/index.html').read_text().replace('<!-- releases -->', '\n'.join(sections))
    (args.output / 'index.html').write_text(page, encoding='utf-8')
    for release in releases:
        add_update_aliases(args.output, release)
    write_json(args.output / 'releases.json', releases)
    print(f'{tag}: verified Sparkle signature, APK signer and {len(checksums)} checksums')


if __name__ == '__main__':
    main()
