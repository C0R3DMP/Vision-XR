import argparse, hashlib, json, shutil
from pathlib import Path
parser=argparse.ArgumentParser(description='Restore R17 assets only from an authorized local copy')
parser.add_argument('source',type=Path)
parser.add_argument('--check-only',action='store_true')
args=parser.parse_args()
root=Path(__file__).resolve().parent.parent
source=args.source.resolve(strict=True)
records=json.loads((root/'docs/R17-withheld-assets.json').read_text())
verified=[]
for a in records:
 p=Path(a['path']); s=source/p; d=root/p
 if p.is_absolute() or '..' in p.parts or not s.resolve().is_relative_to(source) or not d.resolve().is_relative_to(root): raise ValueError(f'Unsafe path: {p}')
 if not s.is_file() or s.stat().st_size!=a['bytes'] or hashlib.sha256(s.read_bytes()).hexdigest()!=a['sha256']: raise ValueError(f'Missing or mismatched authorized asset: {p}')
 if d.exists() and hashlib.sha256(d.read_bytes()).hexdigest()!=a['sha256']: raise ValueError(f'Would overwrite different asset: {p}')
 verified.append((s,d))
if not args.check_only:
 for s,d in verified:
  if not d.exists():
   d.parent.mkdir(parents=True,exist_ok=True); shutil.copy2(s,d)
print(f'Verified {len(verified)} assets; check-only={args.check_only}')
