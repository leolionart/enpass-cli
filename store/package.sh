#!/bin/bash
# Packs the extension for the Chrome Web Store: store/build/enpass-companion-<version>.zip
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p store/build
python3 - <<'PY'
import json, os, zipfile
manifest = json.load(open("extension/manifest.json"))
manifest.pop("key", None)  # the store assigns its own
target = f"store/build/enpass-companion-{manifest['version']}.zip"
with zipfile.ZipFile(target, "w", zipfile.ZIP_DEFLATED) as archive:
    for name in sorted(os.listdir("extension")):
        if name.startswith(".") or name == "manifest.json":
            continue
        archive.write(f"extension/{name}", name)
    archive.writestr("manifest.json", json.dumps(manifest, ensure_ascii=False, indent=2))
print(target)
PY
