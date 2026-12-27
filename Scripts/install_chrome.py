"""Register the per-user Native Messaging host for this extension only."""
import base64
import hashlib
import json
import sys
from pathlib import Path

root = Path(__file__).resolve().parents[1]
manifest = json.loads((root / "ChromeExtension/manifest.json").read_text())
digest = hashlib.sha256(base64.b64decode(manifest["key"])).hexdigest()[:32]
extension = "".join(chr(97 + int(n, 16)) for n in digest)
host = dict(name="local.apptunnel.chrome", description="AppTunnel Chrome Bridge",
            type="stdio", allowed_origins=[f"chrome-extension://{extension}/"])
if sys.argv[1:] == ["--template"]:
    print(json.dumps(host, indent=2))
    raise SystemExit
binary = root / "AppTunnel.app/Contents/MacOS/ChromeBridge"
if not binary.is_file():
    raise SystemExit("Сначала соберите AppTunnel.app")
folder = Path.home() / "Library/Application Support/Google/Chrome/NativeMessagingHosts"
folder.mkdir(parents=True, exist_ok=True)
host["path"] = str(binary)
target = folder / "local.apptunnel.chrome.json"
if target.exists() and json.loads(target.read_text()) != host:
    raise SystemExit("Существующая регистрация отличается")
target.write_text(json.dumps(host, indent=2) + "\n")
print(extension)
