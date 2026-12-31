"""Inspect a packaged unsigned device build offline, including all upstream asset hashes."""
import hashlib
import json
import plistlib
import struct
import sys
import zipfile
from pathlib import Path

with zipfile.ZipFile(sys.argv[1]) as z:
    assert z.testzip() is None
    names = z.namelist()
    prefix = 'Payload/Wujie.app/'
    assert all(n.startswith('Payload/') and '..' not in n.split('/') for n in names)
    assert not any('_CodeSignature/' in n or n.endswith(('.mobileprovision', '.sqlite', '.sqlite3', '.env')) for n in names)
    info = plistlib.loads(z.read(prefix+'Info.plist'))
    assert info['CFBundleIdentifier'] == 'com.wujie.indigoagent'
    assert 'public.json' in info['CFBundleDocumentTypes'][0]['LSItemContentTypes']
    assert info['CFBundleShortVersionString']=='1.1.0' and info['CFBundleVersion']=='2'
    assert 'iPhoneOS' in info['CFBundleSupportedPlatforms']
    binary = z.read(prefix + info['CFBundleExecutable'])
    header = struct.unpack_from('<8I', binary, 0)
    assert header[:2] == (0xfeedfacf, 0x100000c) and header[3] == 2
    pos = 32
    for _ in range(header[4]):
        cmd, size = struct.unpack_from('<II', binary, pos)
        assert cmd != 0x1d, 'unexpected embedded code signature'
        pos += size
    assert pos == 32 + header[5]
    def resource(leaf):
        found = [n for n in names if n.endswith('/'+leaf)]
        assert len(found) == 1, (leaf, found)
        return z.read(found[0])
    cfg = json.loads(resource('Default.json'))
    assert cfg['activeProfile'] == 'blank' and not cfg['sources']
    assert set(cfg['profiles']) == {'blank','roleplay'}
    assert not cfg['profiles']['blank']['identity'] and not cfg['profiles']['blank']['instructions']
    assert cfg['profiles']['blank']['tools']['overrides']['web_search']=='auto'
    assert b'wjCompileJSON' in resource('Engine.js')
    assert b'ZipZipPipe' in resource('NOTICE.md')
    assert len(resource('Waterside.jpg')) > 100000
    assert len(resource('Wisteria.jpg')) > 100000
    hashes = Path(__file__).with_name('pets.sha256').read_text().splitlines()
    assert len(hashes) == 16 == len([n for n in names if n.endswith('.webp')])
    for pair in hashes:
        digest, leaf = pair.split()
        assert hashlib.sha256(resource(leaf)).hexdigest() == digest
    print('Validated iPhoneOS arm64, unsigned, preset engine, default profiles, notice and all 16 sprite sheets.')
print('SHA256',hashlib.sha256(Path(sys.argv[1]).read_bytes()).hexdigest())
