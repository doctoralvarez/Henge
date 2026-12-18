#!/usr/bin/env python3
"""Adds a build to the SideStore source (source.json), newest first.
usage: sidestore_source.py <Henge.ipa> <download URL> <source.json>   (run from the repository's top folder)"""
import datetime, json, os, plistlib, re, sys, zipfile

ipa, url, path = sys.argv[1:4]
with zipfile.ZipFile(ipa) as z:
    info = plistlib.loads(z.read('Payload/Henge.app/Info.plist'))
version, build = info['CFBundleShortVersionString'], info['CFBundleVersion']
notes = re.search(rf'^## {re.escape(version)} \({build}\)\n(.*?)(?=^## )', open('CHANGELOG.md', encoding='utf-8').read(), re.S | re.M)
entry = {
    'version': version, 'buildVersion': build,
    'date': datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'),
    'localizedDescription': re.sub(r'\n  ', ' ', notes.group(1).strip()) if notes else f'Henge {version}',
    'downloadURL': url, 'size': os.path.getsize(ipa), 'minOSVersion': info.get('MinimumOSVersion', '17.0'),
}
try:
    old = json.load(open(path, encoding='utf-8'))['apps'][0]['versions']
except (OSError, KeyError, IndexError, ValueError):
    old = []
versions = ([entry] + [v for v in old if v['buildVersion'] != build])[:10]
with open('ios/Henge/Henge.entitlements', 'rb') as f:
    entitlements = sorted(plistlib.load(f))
repo = 'https://github.com/doctoralvarez/Henge'
icon = 'https://raw.githubusercontent.com/doctoralvarez/Henge/disco-ampliable/docs/icon.png'
app = {
    'name': 'Henge (fork)', 'bundleIdentifier': info['CFBundleIdentifier'], 'developerName': 'Leviidev; fork by doctoralvarez',
    'subtitle': 'macOS on an iPad or iPhone, unofficial build',
    'localizedDescription': 'An unofficial fork of Henge (github.com/Leviidev/Henge), with a disk that can grow, a Mac that keeps '
                            f'working in the background and more. GPL-2.0; the source is at {repo}.',
    'iconURL': icon, 'tintColor': '#5B7CFA', 'category': 'utilities', 'versions': versions,
    'appPermissions': {'entitlements': entitlements, 'privacy': {k: v for k, v in info.items() if k.endswith('UsageDescription')}},
    # For readers of the older format.
    'version': version, 'versionDate': entry['date'], 'versionDescription': entry['localizedDescription'],
    'downloadURL': url, 'size': entry['size'],
}
json.dump({'name': 'Henge (fork de doctoralvarez)', 'identifier': 'com.github.doctoralvarez.henge', 'website': repo, 'iconURL': icon,
           'apps': [app], 'news': []}, open(path, 'w', encoding='utf-8'), ensure_ascii=False, indent=2)
print(f'{version} ({build}): {len(versions)} builds in the source')
