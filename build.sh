#!/bin/zsh
set -eu
cd "${0:A:h}"
signing_identity="${CALENDAR_STUDIO_SIGNING_IDENTITY:-Calendar Studio Local Development}"
if [[ "${1:-}" == '--temporary-signing' ]]; then
    signing_identity='-'
    echo 'Using temporary signing; Calendar permission may be requested again after this update.'
fi
if [[ "$signing_identity" != '-' ]] && ! /usr/bin/security find-identity -v -p codesigning | /usr/bin/grep -Fq "\"$signing_identity\""; then
    echo "No persistent signing identity found: $signing_identity" >&2
    echo 'Run ./setup-signing.sh once before building. Temporary signing causes repeated Calendar permission prompts.' >&2
    exit 1
fi
mkdir -p build
app_destination="$PWD/build/Sunshine Calendar.app"
build_stage=$(mktemp -d "$PWD/build/.calendar-build.XXXXXX")
trap 'rm -rf "$build_stage"' EXIT
app_stage="$build_stage/Sunshine Calendar.app"
mkdir -p "$app_stage/Contents/MacOS" "$app_stage/Contents/Resources"
# The credential helper must retain the exact same code hash across UI rebuilds.
# Keychain partitions for self-signed apps otherwise bind each new UI build hash.
helper_fingerprint=$(cat Helpers/NotionKeychainHelper.swift | shasum -a 256 | cut -d ' ' -f 1)
helper_identity='temporary'
if [[ "$signing_identity" != '-' ]]; then
    helper_identity=$(/usr/bin/security find-identity -v -p codesigning | awk -v identity="$signing_identity" 'index($0, "\"" identity "\"") {print $2; exit}')
fi
helper_version="runtime-v1-$helper_fingerprint-$helper_identity"
helper_cache="$PWD/build/credential-helper/$helper_version"
helper_name='Sunshine Notion Connection'
mkdir -p "$helper_cache" "$app_stage/Contents/Helpers"
if [[ ! -f "$helper_cache/$helper_name" ]] && [[ -f "$app_destination/Contents/Helpers/$helper_name" ]] && [[ -f "$app_destination/Contents/Resources/NotionHelperVersion.txt" ]] && [[ "$(cat "$app_destination/Contents/Resources/NotionHelperVersion.txt")" == "$helper_version" ]]; then
    cp "$app_destination/Contents/Helpers/$helper_name" "$helper_cache/$helper_name"
fi
if [[ ! -f "$helper_cache/$helper_name" ]]; then
    CLANG_MODULE_CACHE_PATH="$PWD/build/ModuleCache" swiftc -O -parse-as-library -swift-version 5 -target arm64-apple-macos14.0 -module-cache-path "$PWD/build/ModuleCache" Helpers/NotionKeychainHelper.swift -o "$helper_cache/$helper_name" -framework Security
    codesign --force --options runtime --sign "$signing_identity" --identifier com.devon.calendarstudio.notion-keychain "$helper_cache/$helper_name"
fi
codesign --verify --strict "$helper_cache/$helper_name"
cp "$helper_cache/$helper_name" "$app_stage/Contents/Helpers/$helper_name"
printf '%s' "$helper_version" > "$app_stage/Contents/Resources/NotionHelperVersion.txt"
CLANG_MODULE_CACHE_PATH="$PWD/build/ModuleCache" swiftc -O -parse-as-library -swift-version 5 -target arm64-apple-macos14.0 -module-cache-path "$PWD/build/ModuleCache" Sources/*.swift -o "$app_stage/Contents/MacOS/CalendarStudio" -framework MediaPlayer -framework AVFoundation -framework SwiftUI -framework AppKit -framework EventKit -framework CoreLocation -framework MapKit -framework Security
cp Info.plist "$app_stage/Contents/Info.plist"
cp -R Resources/FocusAudio "$app_stage/Contents/Resources/"
cp Resources/PomodoroTomato.png "$app_stage/Contents/Resources/"
cp Resources/NotionLogo.png Resources/NotionLogo-attribution.txt "$app_stage/Contents/Resources/"
cp Resources/WeatherLocator.json Resources/WeatherLocatorAttribution.txt "$app_stage/Contents/Resources/"
cp Resources/zone.tab "$app_stage/Contents/Resources/zone.tab"
cp Resources/TimezoneLand.geojson Resources/TimezoneLand-attribution.txt Resources/EmojiCatalog.json Resources/EmojiCatalog-LICENSE.txt "$app_stage/Contents/Resources/"
cp -R Resources/AttributionIcons "$app_stage/Contents/Resources/AttributionIcons"
cp -R Resources/FieldIcons "$app_stage/Contents/Resources/FieldIcons"
cp Resources/Relaunch.sh "$app_stage/Contents/Resources/Relaunch.sh"
# Keep the icon full-bleed and opaque: macOS 26 rounds it into the app-icon shape itself,
# but boxes icons that draw their own rounded square inside a gray squircle.
cp Resources/CalendarStudio.icns "$app_stage/Contents/Resources/CalendarStudio.icns"
codesign --force --sign "$signing_identity" --identifier com.devon.calendarstudio "$app_stage"
codesign --verify --strict "$app_stage"
# Build and sign a fresh bundle rather than changing a running executable in place.
if [[ -d "$app_destination" ]]; then mv "$app_destination" "$build_stage/previous.app"; fi
if ! mv "$app_stage" "$app_destination"; then
    if [[ -d "$build_stage/previous.app" ]]; then mv "$build_stage/previous.app" "$app_destination"; fi
    exit 1
fi
# Retire the old app name only after the renamed bundle is safely installed.
if [[ -d "$PWD/build/Calendar Studio.app" ]]; then
    mv "$PWD/build/Calendar Studio.app" "$build_stage/old-name.app"
fi
echo 'Built Sunshine Calendar.app in the build folder.'
