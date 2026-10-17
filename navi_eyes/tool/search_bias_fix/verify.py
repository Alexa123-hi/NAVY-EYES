"""Check unchanged navigation/Worker/vision and inspect APK without secrets."""
import hashlib
import json
from pathlib import Path
import zipfile

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
baseline = json.loads((HERE / 'unchanged_hashes.json').read_text(encoding='utf-8-sig'))
baseline += json.loads((ROOT / 'tool/navigation_context_validation/protected_hashes.json').read_text(encoding='utf-8-sig'))
changed = []
for item in baseline:
    path = Path(item['Path'])
    if hashlib.sha256(path.read_bytes()).hexdigest().upper() != item['Hash']:
        changed.append(path.relative_to(ROOT).as_posix())
apk = ROOT / 'build/app/outputs/flutter-apk/app-debug.apk'
matches = []
with zipfile.ZipFile(apk) as archive:
    for entry in archive.infolist():
        if entry.is_dir():
            continue
        data = archive.read(entry)
        if b'ORS_API_KEY' in data or 'ORS_API_KEY'.encode('utf-16le') in data:
            matches.append(entry.filename)
source_matches = []
for folder in ['lib', 'android/app/src/main', 'assets']:
    for path in (ROOT / folder).rglob('*'):
        if path.is_file() and path.suffix in {'.dart', '.kt', '.java', '.xml', '.json'}:
            if b'ORS_API_KEY' in path.read_bytes():
                source_matches.append(path.relative_to(ROOT).as_posix())
result = {'files_checked': len(baseline), 'changed': changed,
          'source_key_identifier_matches': source_matches, 'apk_key_identifier_matches': matches,
          'apk_sha256': hashlib.sha256(apk.read_bytes()).hexdigest().upper(),
          'scope': 'No access to actual Cloudflare secret. Source/identifier/artifact checks only.'}
(HERE / 'verification.json').write_text(json.dumps(result, indent=2), encoding='utf-8')
print(json.dumps(result))
if changed or matches or source_matches:
    raise SystemExit(1)
