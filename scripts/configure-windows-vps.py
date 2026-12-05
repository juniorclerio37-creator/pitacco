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
# Official native releases must use both the current endpoint and its matching key.
# Homologation remains controlled by VITE_PITACCO_HOMOLOGACAO.
replacement = """const retiredPitaccoProject=typeof detectedConfig.url==='string'&&detectedConfig.url.replace(/\\/$/,'')===('https://'+'mdevzehqcpcgxspwbiyz'+'.supabase.co');
const useOfficial=isHostedPitacco||(nativeAvailable());"""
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
# Native background watcher is compiled Rust, not covered by frontend replacement.
native = Path('web/src-tauri/src/main.rs')
native_source = native.read_text(encoding='utf-8')
if legacy_url not in native_source:
    raise SystemExit('Native background endpoint missing')
native_source = native_source.replace(legacy_url, url)
assert legacy_url not in native_source
native.write_text(native_source, encoding='utf-8')
print('Windows release configured for VPS, including previously saved official legacy connections and native alerts.')

# The updater compares the packaged Tauri version, not the commit ID.
# The last successfully published installer was 0.12.56.
import tomllib
version = '0.12.66'
target = tuple(map(int, version.split('.')))
def valid_previous(value, location):
    if not isinstance(value, str) or not re.fullmatch(r'\d+\.\d+\.\d+', value):
        raise SystemExit('Unexpected version in ' + location + ': ' + str(value))
    if tuple(map(int, value.split('.'))) > target:
        raise SystemExit('Refusing to downgrade ' + location + ': ' + value)
    return value

# Tauri's explicit version determines the installer and updater manifest.
# Read each manifest independently; historical npm and Rust metadata may differ.
for relative in ('package.json', 'package-lock.json', 'src-tauri/tauri.conf.json'):
    f = Path('web') / relative
    data = json.loads(f.read_text(encoding='utf-8'))
    current = valid_previous(data.get('version'), relative)
    if relative.endswith('tauri.conf.json') and current not in ('0.12.47', '0.12.48', '0.12.49', '0.12.50', '0.12.51', '0.12.52', '0.12.53', '0.12.54', '0.12.55', '0.12.56', '0.12.57', '0.12.58', '0.12.59', version):
        raise SystemExit('Unexpected official installer version: ' + current)
    data['version'] = version
    if relative.endswith('tauri.conf.json'):
        security = data['app']['security']
        csp = security.get('csp')
        if not isinstance(csp, str):
            raise SystemExit('Unexpected Windows CSP configuration; do not disable CSP')
        directives = [part.strip().split() for part in csp.split(';') if part.strip()]
        matches = [part for part in directives if part[0] == 'connect-src']
        if len(matches) != 1:
            raise SystemExit('Expected exactly one connect-src directive')
        connect = matches[0]
        for origin in ('https://api.pitacco.com.br', 'wss://api.pitacco.com.br'):
            if origin not in connect:
                connect.append(origin)
        security['csp'] = '; '.join(' '.join(part) for part in directives)
        assert 'https://api.pitacco.com.br' in connect and 'wss://api.pitacco.com.br' in connect
        print('Windows CSP: official VPS HTTPS and WSS authorized; other directives preserved.')
        for window in data.get('app', {}).get('windows', []):
            if window.get('label', 'main') == 'main':
                window['title'] = 'Pitacco Windows — v' + version
    if relative == 'package-lock.json':
        root = data.get('packages', {}).get('')
        if root is not None:
            valid_previous(root.get('version'), relative + ' root')
            root['version'] = version
    f.write_text(json.dumps(data, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    print(relative + ': ' + current + ' -> ' + version)

cargo = Path('web/src-tauri/Cargo.toml')
cargo_text = cargo.read_text(encoding='utf-8')
package = tomllib.loads(cargo_text)['package']
name = package['name']
current = valid_previous(package['version'], 'Cargo.toml package')
section = re.search(r'(?ms)^\[package\]\s*\n.*?(?=^\[|\Z)', cargo_text)
if not section:
    raise SystemExit('Cargo package section not found')
changed, count = re.subn(r'(?m)^(version\s*=\s*")'+re.escape(current)+r'(")', lambda m: m[1]+version+m[2], section[0])
if count != 1:
    raise SystemExit('Ambiguous Cargo package version')
cargo.write_text(cargo_text[:section.start()]+changed+cargo_text[section.end():], encoding='utf-8')

lock = Path('web/src-tauri/Cargo.lock')
lock_text = lock.read_text(encoding='utf-8')
pattern = r'(?m)^(name = "'+re.escape(name)+r'"\nversion = ")'+re.escape(current)+r'(")'
lock_text, count = re.subn(pattern, lambda m: m[1]+version+m[2], lock_text)
if count != 1:
    raise SystemExit('Expected exactly one matching application lock entry')
lock.write_text(lock_text, encoding='utf-8')
ui = Path('web/src.jsx')
ui.write_text(re.sub(r'Pitacco Windows v\d+\.\d+\.\d+', 'Pitacco Windows v'+version, ui.read_text(encoding='utf-8')), encoding='utf-8')
print('Official Windows release version: ' + version)
