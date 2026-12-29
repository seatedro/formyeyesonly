import datetime
import hashlib
import os
import plistlib
import subprocess
import sys
import tempfile
from pathlib import Path


root = Path(__file__).resolve().parent.parent
team = "VK43APAFJG"
caps = plistlib.loads((root / "apple/Shiori.entitlements").read_bytes())
assert caps == {
    "com.apple.developer.icloud-services": ["CloudDocuments"],
    "com.apple.developer.icloud-container-identifiers": ["iCloud.com.seatedro.shiori"],
    "com.apple.developer.ubiquity-container-identifiers": ["iCloud.com.seatedro.shiori"],
}


def run(platform, profile, ok=True, signed=None):
    with tempfile.TemporaryDirectory() as tmp:
        source, output = Path(tmp, "profile"), Path(tmp, "output")
        source.write_bytes(plistlib.dumps(profile))
        cmd = [sys.executable, root / "scripts/icloud-profile.py", platform, source, output]
        if signed is not None:
            output.write_bytes(plistlib.dumps(signed))
            cmd.append(output)
        result = subprocess.run(cmd, capture_output=True, env={
            **os.environ, "SHIORI_MAC_IDENTITY": hashlib.sha1(b"synthetic").hexdigest()
        })
        assert (result.returncode == 0) == ok, result.stderr
        if ok:
            return plistlib.loads(output.read_bytes())


for platform in ["ios", "mac"]:
    app = "application-identifier" if platform == "ios" else "com.apple.application-identifier"
    grants = {**caps, app: "PREFIX.com.seatedro.shiori", "com.apple.developer.team-identifier": team}
    profile = {
        "UUID": "fixture", "TeamIdentifier": [team], "ApplicationIdentifierPrefix": ["PREFIX"],
        "DeveloperCertificates": [b"synthetic"], "ProvisionedDevices": ["device"],
        "ExpirationDate": datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None) + datetime.timedelta(days=1),
        "Entitlements": {**grants, "get-task-allow": True},
    }
    assert run(platform, profile) == grants
    run(platform, profile, signed=grants)
    run(platform, profile, ok=False, signed=caps)
    run(platform, profile, ok=False, signed={**grants, "aps-environment": "development"})
    run(platform, profile, ok=False, signed={**grants, "com.apple.developer.icloud-services": ["CloudDocuments", "CloudKit"]})
    legacy = {k: v for k, v in profile["Entitlements"].items() if k not in caps}
    legacy["com.apple.developer.ubiquity-container-identifiers"] = ["PREFIX.*"]
    legacy["com.apple.developer.ubiquity-kvstore-identifier"] = "PREFIX.*"
    run(platform, {**profile, "Entitlements": legacy}, ok=False)
    run(platform, {**profile, "TeamIdentifier": ["another"]}, ok=False)
    run(platform, {**profile, "ExpirationDate": datetime.datetime(2000, 1, 1)}, ok=False)
    if platform == "mac":
        run(platform, {**profile, "DeveloperCertificates": [b"another"]}, ok=False)
    for key in [app, *caps]:
        run(platform, {**profile, "Entitlements": {**profile["Entitlements"], key: []}}, ok=False)
print("Synthetic iPhone and Mac profile, signature entitlements and rejection checks passed")
