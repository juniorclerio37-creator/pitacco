"""Apply the restored original Pitacco artwork and compact Windows-only controls."""
from pathlib import Path
import hashlib
logo=Path('web/public/pitacco-logo.png')
assert hashlib.sha256(logo.read_bytes()).hexdigest()=='25eb351e8ded256d0c16b9432796c40b48e7629469a0cd855c4646ba5aa732dc','Original Pitacco artwork mismatch'
p=Path('web/src.jsx')
s=p.read_text(encoding='utf-8')
# Keep website artwork and the selected store's own logo unchanged.
s=s.replace('src="/pitacco-brand-013.svg" alt="Pitacco"', 'src={nativeAvailable()?"/pitacco-logo.png":"/pitacco-brand-013.svg"} alt="Pitacco"')
anchor='<header>{admin&&!nativeAvailable()&&<button'
assert s.count(anchor)==1,'Merchant header changed'
s=s.replace(anchor,'<header>{nativeAvailable()&&!isDriver&&<img className="windows-official-brand" src="/pitacco-logo.png" alt="Pitacco"/>}{admin&&!nativeAvailable()&&<button',1)
s="import './windows-brand-compact.css';\n"+s
p.write_text(s,encoding='utf-8')
