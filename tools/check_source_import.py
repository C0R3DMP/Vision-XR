import json, re, subprocess
from pathlib import Path
root = Path(__file__).resolve().parent.parent
tracked = set(subprocess.check_output(['git','ls-files','-z'],cwd=root).decode().split(chr(0))) - {''}
records = json.loads((root/'docs/R17-withheld-assets.json').read_text())
for a in records:
 p=Path(a['path'])
 assert not p.is_absolute() and '..' not in p.parts
 assert re.fullmatch('[0-9a-f]{64}',a['sha256']) and a['bytes']>0
 assert str(p) not in tracked, f'Withheld asset tracked: {p}'
for name in tracked:
 p=Path(name)
 assert p.suffix.lower() not in {'.apk','.aab','.jks','.keystore','.p12','.pem','.key'}, name
 assert p.name not in {'local.properties','key.properties'} and not p.name.startswith('.env'), name
for name in ['pubspec.yaml','lib/shell/shell_screen.dart','android/app/src/main/cpp/latest_ready_frame.h','android/app/src/test/cpp/latest_ready_frame_test.cc','android/app/src/main/assets/environments/SOURCES.txt']:
 assert name in tracked, f'Missing expected source: {name}'
print(f'Public source boundary verified: {len(tracked)} tracked files; {len(records)} withheld assets')
