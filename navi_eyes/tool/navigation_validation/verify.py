"""Local evidence checks. Never prints credential values or user coordinates."""
import argparse
import hashlib
import json
import os
import re
from pathlib import Path
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[2]
EVIDENCE = ROOT / "tool" / "navigation_validation"
SKIP = {"build", ".dart_tool", ".git", ".gradle", "node_modules", ".wrangler"}
CHANGED_DART = {
    "lib/models/navigation_route.dart", "lib/models/place_search_result.dart",
    "lib/screens/navigation_screen.dart", "lib/screens/navigation_map.dart",
    "lib/services/navigation/navigation_coordinator.dart",
    "lib/services/navigation/routing_service.dart",
    "lib/services/navigation/place_search_service.dart",
    "test/gps_navigation_test.dart", "test/navigation_screen_test.dart",
    "test/place_search_service_test.dart", "test/navigation_map_search_test.dart",
}
BACKUP = Path(tempfile.gettempdir()) / "navi_eyes_navigation_format_snapshot"


def files():
    for base, dirs, names in os.walk(ROOT):
        dirs[:] = [d for d in dirs if d not in SKIP]
        for name in names:
            yield Path(base) / name


def snapshot():
    for path in files():
        relative = path.relative_to(ROOT)
        if path.suffix != ".dart" or relative.as_posix() in CHANGED_DART:
            continue
        target = BACKUP / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(path.read_bytes())
    print("Non-navigation Dart files saved before dart format .")


def restore_format_only():
    restored = []
    for saved in BACKUP.rglob("*.dart"):
        relative = saved.relative_to(BACKUP)
        target = (ROOT / relative).resolve()
        if not target.is_relative_to(ROOT) or relative.as_posix() in CHANGED_DART:
            raise RuntimeError("Unexpected restore target")
        if target.read_bytes() != saved.read_bytes():
            target.write_bytes(saved.read_bytes())
            restored.append(relative.as_posix())
    print(json.dumps({"unrelated_format_changes_restored": restored}))


def verify():
    baseline = json.loads((EVIDENCE / "protected_hashes.json").read_text(encoding="utf-8-sig"))
    changed = []
    for item in baseline:
        path = Path(item["Path"])
        digest = hashlib.sha256(path.read_bytes()).hexdigest().upper()
        if digest != item["Hash"]:
            changed.append(str(path.relative_to(ROOT)))
    identifiers = []
    key_assignments = []
    for path in files():
        if path.suffix.lower() not in {".dart", ".yaml", ".json", ".js", ".kt", ".xml", ".kts"}:
            continue
        data = path.read_bytes()
        relative = path.relative_to(ROOT).as_posix()
        if relative.startswith(("lib/", "android/", "assets/")) and b"ORS_API_KEY" in data:
            identifiers.append(relative)
        # The environment identifier belongs in Worker source; a literal real
        # credential does not. Test-only fixtures and docs are intentionally excluded.
        if relative == "server/routes_proxy/src/index.js" and (
            re.search(rb"\bORS_API_KEY\s*=(?!=)", data) or b"ORS_API_KEY:" in data
        ):
            key_assignments.append(relative)
    apk = ROOT / "build/app/outputs/flutter-apk/app-debug.apk"
    apk_matches = []
    if apk.exists():
        with zipfile.ZipFile(apk) as archive:
            for entry in archive.infolist():
                if entry.is_dir():
                    continue
                data = archive.read(entry)
                if b"ORS_API_KEY" in data or "ORS_API_KEY".encode("utf-16le") in data:
                    apk_matches.append(entry.filename)
    result = {
        "protected_files_checked": len(baseline), "protected_files_changed": changed,
        "flutter_android_assets_ORS_API_KEY_matches": identifiers,
        "worker_literal_key_assignment_matches": key_assignments,
        "apk_exists": apk.exists(), "apk_ORS_API_KEY_matches": apk_matches,
        "scope": "No secret value available from Cloudflare. Source/artifact and architecture checks, not a remote account audit.",
    }
    (EVIDENCE / "verification.json").write_text(json.dumps(result, indent=2), encoding="utf-8")
    print(json.dumps(result))
    if changed or identifiers or key_assignments or apk_matches:
        raise SystemExit(1)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=["snapshot", "restore-format", "verify"])
    args = parser.parse_args()
    {"snapshot": snapshot, "restore-format": restore_format_only, "verify": verify}[args.mode]()
