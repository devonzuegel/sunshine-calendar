#!/bin/zsh
# Archive Sunshine and upload it to TestFlight, so it installs from the TestFlight app
# on any of your devices (no cable or Developer Mode needed; builds last 90 days).
#
# One-time setup (see iOS/README.md):
#   1. Xcode → Settings → Accounts: sign in with your Apple Developer account,
#      or provide an App Store Connect API key via ASC_KEY_PATH, ASC_KEY_ID, ASC_ISSUER_ID.
#   2. Your team is detected from Xcode; with several teams, set
#      SUNSHINE_DEVELOPMENT_TEAM = ... in iOS/Config/Local.xcconfig.
#   3. In App Store Connect → Apps → "+", create an app record for the bundle ID
#      (default com.devon.calendarstudio.ios; override with SUNSHINE_BUNDLE_ID in Local.xcconfig).
#   4. Install the TestFlight app on your iPhone. Internal testers (your own Apple ID)
#      get each processed build automatically.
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
    [[ -n "$team" ]] && printf 'SUNSHINE_DEVELOPMENT_TEAM = %s\n' "$team" >> "$local_config"
fi
[[ -n "$team" ]] || { echo "Sign in at Xcode → Settings → Accounts, or add 'SUNSHINE_DEVELOPMENT_TEAM = <team ID>' to iOS/$local_config" >&2; exit 1; }

auth=()
if [[ -n "${ASC_KEY_PATH:-}" && -n "${ASC_KEY_ID:-}" && -n "${ASC_ISSUER_ID:-}" ]]; then
    auth=(-authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
fi

out="$PWD/../build/ios-archive"
mkdir -p "$out"
build_number=$(date +%Y%m%d%H%M)
archive="$out/Sunshine-$build_number.xcarchive"

echo "Archiving build $build_number…"
log="$out/archive-$build_number.log"
if ! xcodebuild archive -project SunshineCalendar.xcodeproj -scheme Sunshine -configuration Release \
    -destination 'generic/platform=iOS' -archivePath "$archive" -allowProvisioningUpdates "${auth[@]}" \
    DEVELOPMENT_TEAM="$team" SUNSHINE_BUILD_NUMBER="$build_number" > "$log" 2>&1; then
    grep -E "error:" "$log" | sort -u >&2 || true
    echo "Archive failed. Full log: $log" >&2
    exit 1
fi

options="$out/ExportOptions.plist"
cat > "$options" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>app-store-connect</string>
<key>destination</key><string>upload</string>
<key>teamID</key><string>$team</string>
<key>signingStyle</key><string>automatic</string>
<key>manageAppVersionAndBuildNumber</key><false/>
<key>testFlightInternalTestingOnly</key><true/>
</dict></plist>
PLIST

echo "Uploading to App Store Connect…"
xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$options" -exportPath "$out/export-$build_number" \
    -allowProvisioningUpdates "${auth[@]}"
echo "Uploaded. Processing takes a few minutes; the build then appears in TestFlight on your iPhone."
