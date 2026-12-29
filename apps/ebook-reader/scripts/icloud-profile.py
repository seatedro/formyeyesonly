import datetime
import hashlib
import os
import plistlib
import sys
from pathlib import Path


def require(condition, message):
    if not condition:
        sys.exit(message)


def validate(platform, profile, template):
    team = "VK43APAFJG"
    require(team in profile["TeamIdentifier"], "Not a Shiori team profile")
    require(profile["ExpirationDate"] > datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None),
            "Expired profile")
    grants = profile["Entitlements"]
    key = "application-identifier" if platform == "ios" else "com.apple.application-identifier"
    app = grants.get(key)
    require(app in [prefix + ".com.seatedro.shiori" for prefix in profile["ApplicationIdentifierPrefix"]],
            "Expected an explicit Shiori App ID for this platform")
    require(grants.get("com.apple.developer.team-identifier") == team, "Wrong profile team")
    require(profile.get("ProvisionedDevices") and (platform == "mac" or grants.get("get-task-allow")),
            "Expected a development profile for registered devices")
    if platform == "mac":
        identity = os.environ.get("SHIORI_MAC_IDENTITY", "").lower()
        require(any(hashlib.sha1(cert).hexdigest() == identity for cert in profile["DeveloperCertificates"]),
                "The Mac profile must include the selected signing identity")
    for name, values in template.items():
        allowed = grants.get(name, [])
        require(isinstance(allowed, list) and all(value in allowed for value in values),
                f"Profile does not explicitly grant {name} for Shiori")
    return {**template, key: app, "com.apple.developer.team-identifier": team}


if __name__ == "__main__":
    platform, source, output, *signed = sys.argv[1:]
    profile = plistlib.loads(Path(source).read_bytes())
    template = plistlib.loads((Path(__file__).parent.parent / "apple/Shiori.entitlements").read_bytes())
    entitlements = validate(platform, profile, template)
    if signed:
        actual = plistlib.loads(Path(signed[0]).read_bytes())
        require(not {"aps-environment", "com.apple.developer.aps-environment"}.intersection(actual),
                "Unexpected push entitlement")
        for name, value in entitlements.items():
            require(actual.get(name) == value, f"Signed app is missing the expected {name}")
    else:
        Path(output).write_bytes(plistlib.dumps(entitlements))
    print(profile["UUID"])
