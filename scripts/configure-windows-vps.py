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
