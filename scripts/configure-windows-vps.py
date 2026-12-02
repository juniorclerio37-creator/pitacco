"""Prepare only the official Windows release; keep CI/homologation source intact."""
from pathlib import Path
import json
import re

config = json.loads(Path('config/vps-public.json').read_text(encoding='utf-8'))
url, key = config['endpoint'], config['publishableKey']
legacy_url = 'https://mdevzehqcpcgxspwbiyz.supabase.co'
legacy_key = 'sb_publishable_JLIp1y5II26GrztrKDNIyQ_ryETrCuj'
if url != 'https://api.pitacco.com.br' or not re.fullmatch(r'sb_publishable_[A-Za-z0-9_-]+', key) or key == legacy_key:
    raise SystemExit('Invalid VPS public configuration')
p = Path('web/src.jsx')
s = p.read_text(encoding='utf-8')
anchor = 'const useOfficial=isHostedPitacco||(nativeAvailable()&&!detectedConfig.url);'
if s.count(anchor) != 1:
    raise SystemExit('Unexpected official Windows connection configuration')
# Recognize a saved connection to the exact retired project; leave explicitly
# configured custom and homologation connections intact.
replacement = """const retiredPitaccoProject=typeof detectedConfig.url==='string'&&detectedConfig.url.replace(/\\/$/,'')===('https://'+'mdevzehqcpcgxspwbiyz'+'.supabase.co');
const useOfficial=isHostedPitacco||(nativeAvailable()&&(!detectedConfig.url||retiredPitaccoProject));"""
s = s.replace(anchor, replacement)
if legacy_url not in s or legacy_key not in s:
    raise SystemExit('Expected legacy configuration not found')
s = s.replace(legacy_url, url).replace(legacy_key, key)
if legacy_url in s or legacy_key in s:
    raise SystemExit('Legacy configuration remains')
p.write_text(s, encoding='utf-8')
# Other restored frontend modules may carry the same official browser config.
for f in Path('web').iterdir():
    if f.is_file() and f.suffix in ('.jsx','.js','.mjs','.html','.json'):
        text = f.read_text(encoding='utf-8')
        changed = text.replace(legacy_url, url).replace(legacy_key, key)
        if text != changed:
            f.write_text(changed, encoding='utf-8')
print('Windows release configured for VPS, including previously saved official legacy connections.')

# The updater compares semantic versions, not Git commit IDs.
# Bump only the official native release; web and homologation builds stay unchanged.
previous, version = '0.12.35', '0.12.36'
for relative in ('package.json', 'package-lock.json', 'src-tauri/tauri.conf.json'):
    f = Path('web') / relative
    data = json.loads(f.read_text(encoding='utf-8'))
    if data.get('version') != previous:
        raise SystemExit('Unexpected version in ' + relative)
    data['version'] = version
    if relative == 'package-lock.json':
        root = data.get('packages', {}).get('')
        if root is not None:
            if root.get('version') != previous:
                raise SystemExit('Unexpected npm lock root version')
            root['version'] = version
    f.write_text(json.dumps(data, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
for relative in ('src-tauri/Cargo.toml', 'src-tauri/Cargo.lock'):
    f = Path('web') / relative
    data = f.read_text(encoding='utf-8')
    # Restrict the lockfile change to the application's own package block.
    if relative.endswith('Cargo.toml'):
        data, count = re.subn(r'(?m)^(version\s*=\s*")' + re.escape(previous) + r'(")', lambda m: m[1]+version+m[2], data, count=1)
    else:
        data, count = re.subn(r'(?m)^(name = "deliverygestor-desktop"\nversion = ")' + re.escape(previous) + r'(")', lambda m: m[1]+version+m[2], data, count=1)
    if count != 1:
        raise SystemExit('Unexpected Rust application version in ' + relative)
    f.write_text(data, encoding='utf-8')
ui = Path('web/src.jsx')
ui.write_text(ui.read_text(encoding='utf-8').replace('Pitacco Windows v'+previous, 'Pitacco Windows v'+version), encoding='utf-8')
print('Official Windows release version: ' + version)
