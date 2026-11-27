#!/bin/zsh
# Build Sunshine for iPhone and install it on a paired iPhone.
#
# One-time setup (see iOS/README.md):
#   1. Xcode → Settings → Accounts: sign in with your Apple Developer account.
#      (Your team is detected from Xcode; with several teams, put the one to use in
#      iOS/Config/Local.xcconfig as SUNSHINE_DEVELOPMENT_TEAM = ABCDE12345.)
#   2. Connect the iPhone by cable once, tap "Trust", and turn on
#      Settings → Privacy & Security → Developer Mode (the phone restarts).
#      Afterwards the phone can also be reached over Wi‑Fi.
#
# Usage: iOS/scripts/install-on-iphone.sh [device name or identifier]
set -eu
cd "${0:A:h}/.."

local_config="Config/Local.xcconfig"
team="${SUNSHINE_DEVELOPMENT_TEAM:-}"
if [[ -z "$team" && -f "$local_config" ]]; then
    team=$(sed -n 's/^[[:space:]]*SUNSHINE_DEVELOPMENT_TEAM[[:space:]]*=[[:space:]]*\([A-Z0-9]*\).*/\1/p' "$local_config" | head -1)
fi
if [[ -z "$team" ]]; then
    # After signing in to Xcode → Settings → Accounts, use its paid team automatically.
    team=$(defaults export com.apple.dt.Xcode - 2>/dev/null | /usr/bin/python3 -c '
import plistlib, sys
teams = {}
def walk(node):
    if isinstance(node, dict):
        if "teamID" in node and not node.get("isFreeProvisioningTeam", False):
            teams[node["teamID"]] = node.get("teamName", "")
        for value in node.values(): walk(value)
    elif isinstance(node, list):
        for value in node: walk(value)
try: walk(plistlib.loads(sys.stdin.buffer.read()))
except Exception: pass
print(next(iter(teams)) if len(teams) == 1 else "")
')
    if [[ -n "$team" ]]; then
        echo "Using your Xcode team $team (saved to iOS/$local_config)."
        printf 'SUNSHINE_DEVELOPMENT_TEAM = %s\n' "$team" >> "$local_config"
    fi
fi
if [[ -z "$team" ]]; then
    echo "No Team ID. Sign in at Xcode → Settings → Accounts, or add" >&2
    echo "'SUNSHINE_DEVELOPMENT_TEAM = <your team ID>' to iOS/$local_config" >&2
    echo "(Find it at developer.apple.com → Account → Membership details.)" >&2
    exit 1
fi
bundle_id=$(sed -n 's/^[[:space:]]*SUNSHINE_BUNDLE_ID[[:space:]]*=[[:space:]]*\([^[:space:]]*\).*/\1/p' "$local_config" 2>/dev/null | head -1)
[[ -n "$bundle_id" ]] || bundle_id=$(sed -n 's/^SUNSHINE_BUNDLE_ID[[:space:]]*=[[:space:]]*\([^[:space:]]*\).*/\1/p' Config/Base.xcconfig | head -1)

work=$(mktemp -d "${TMPDIR:-/tmp}/sunshine-install.XXXXXX")
trap 'rm -rf "$work"' EXIT

# Pick the requested device, or the first paired physical iPhone/iPad.
xcrun devicectl list devices --json-output "$work/devices.json" >/dev/null
device=$(/usr/bin/python3 - "$work/devices.json" "${1:-}" <<'PY'
import json, sys
wanted = sys.argv[2].lower()
devices = json.load(open(sys.argv[1])).get("result", {}).get("devices", [])
for d in devices:
    hw = d.get("hardwareProperties", {})
    name = d.get("deviceProperties", {}).get("name", "")
    if hw.get("platform") != "iOS" or hw.get("reality") != "physical":
        continue
    if wanted and wanted not in (name.lower(), d.get("identifier", "").lower()):
        continue
    print(d["identifier"]); break
PY
)
if [[ -z "$device" ]]; then
    echo "No paired iPhone found. Connect it by cable, unlock it, tap Trust, and enable Developer Mode." >&2
    xcrun devicectl list devices >&2 || true
    exit 1
fi

auth=()
if [[ -n "${ASC_KEY_PATH:-}" && -n "${ASC_KEY_ID:-}" && -n "${ASC_ISSUER_ID:-}" ]]; then
    auth=(-authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
fi

echo "Building Sunshine for team $team…"
mkdir -p "$PWD/../build"
log="$PWD/../build/ios-device-build.log"
if ! xcodebuild -project SunshineCalendar.xcodeproj -scheme Sunshine -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$PWD/../build/ios-device" \
    -allowProvisioningUpdates "${auth[@]}" \
    DEVELOPMENT_TEAM="$team" build > "$log" 2>&1; then
    grep -E "error:" "$log" | sort -u >&2 || true
    echo "Build failed. Full log: $log" >&2
    exit 1
fi
app="$PWD/../build/ios-device/Build/Products/Release-iphoneos/Sunshine.app"

echo "Installing on $device…"
xcrun devicectl device install app --device "$device" "$app"
xcrun devicectl device process launch --device "$device" "$bundle_id" >/dev/null 2>&1 || true
echo "Installed Sunshine. If iOS says the developer isn't trusted: Settings → General → VPN & Device Management."
