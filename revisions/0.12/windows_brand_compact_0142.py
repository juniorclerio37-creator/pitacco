"""Windows-only visual overlay; preserve establishment identity and operational logic."""
from pathlib import Path
p=Path('web/src.jsx')
s=p.read_text(encoding='utf-8')
assert "import './windows-brand-compact.css';" not in s
p.write_text("import './windows-brand-compact.css';\n"+s,encoding='utf-8')
# Generate the native icon at packaging time, not in the shared merchant UI.
