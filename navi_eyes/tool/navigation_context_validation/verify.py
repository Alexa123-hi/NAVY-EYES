"""Verify task scope and APK identifiers without printing secret values."""
import hashlib
import json
from pathlib import Path
import re
import zipfile

ROOT = Path(__file__).resolve().parents[2]
EVIDENCE = Path(__file__).resolve().parent


def digest(data):
    return hashlib.sha256(data).hexdigest().upper()


def compare(name, allow_status_getter=False):
    baseline = json.loads((EVIDENCE / name).read_text(encoding="utf-8-sig"))
    changes = []
    for item in baseline:
        path = Path(item["Path"])
        data = path.read_bytes()
        if allow_status_getter and path.name == "navigation_coordinator.dart":
            data = re.sub(
                rb"  LocationAccessStatus\? get locationAccessStatus =>\s*_locationService.lastAccessStatus;\r?\n",
                b"", data,
            )
        if digest(data) != item["Hash"]:
            changes.append(path.relative_to(ROOT).as_posix())
    return {"checked": len(baseline), "changed": changes}


protected = compare("protected_hashes.json")
navigation = compare("navigation_hashes.json", allow_status_getter=True)
source_matches = []
for directory in ["lib", "android/app/src/main", "assets"]:
    for path in (ROOT / directory).rglob("*"):
        if path.is_file() and path.suffix in {".dart", ".kt", ".java", ".xml", ".json", ".yaml"}:
            if b"ORS_API_KEY" in path.read_bytes():
                source_matches.append(path.relative_to(ROOT).as_posix())
apk = ROOT / "build/app/outputs/flutter-apk/app-debug.apk"
apk_matches = []
with zipfile.ZipFile(apk) as archive:
    for entry in archive.infolist():
        if not entry.is_dir():
            data = archive.read(entry)
            if b"ORS_API_KEY" in data or "ORS_API_KEY".encode("utf-16le") in data:
                apk_matches.append(entry.filename)
result = {
    "protected": protected,
    "navigation_logic_excluding_additive_readonly_permission_getter": navigation,
    "source_ORS_API_KEY_matches": source_matches,
    "apk_ORS_API_KEY_matches": apk_matches,
    "apk_bytes": apk.stat().st_size,
    "apk_sha256": digest(apk.read_bytes()),
    "scope": "No access to the real Cloudflare secret; identifier, source scope and artifact checks.",
}
(EVIDENCE / "verification.json").write_text(json.dumps(result, indent=2), encoding="utf-8")
print(json.dumps(result))
if protected["changed"] or navigation["changed"] or source_matches or apk_matches:
    raise SystemExit(1)
