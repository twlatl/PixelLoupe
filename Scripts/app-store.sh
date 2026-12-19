#!/bin/zsh
# Builds PixelLoupe for the Mac App Store: archives the PixelLoupe App Store scheme (sandboxed, without Sparkle; see
# docs/adr/0007-app-store-build.md), checks the archive, then uploads it to App Store Connect, where it appears under
# TestFlight once Apple has processed it. Submitting it for review is done in App Store Connect.
#
#   Scripts/app-store.sh <version> [<output folder>]
#
# <version> is the app's version (CFBundleShortVersionString), such as 1.2.0. The version and build number are passed
# to xcodebuild, as Scripts/release.sh does, so the project's own MARKETING_VERSION and CURRENT_PROJECT_VERSION are
# never edited. The build number (CFBundleVersion) is the UTC time of the build to the minute, such as 202610181432,
# as in release.sh, so App Store and Developer ID builds never share one and each is higher than every earlier one.
# The output folder (default build/app-store) gets the archive, PixelLoupe-<version>-<build>.xcarchive, which Xcode's
# Organizer can also open, distribute or symbolicate from.
#
# Signing is automatic: Xcode signs the archive for development, then signs the upload for distribution with the
# project's team, making the certificate and provisioning profile if they don't exist yet. It signs in with:
#   ASC_KEY, ASC_KEY_ID, ASC_ISSUER
#                     An App Store Connect API key (the .p8 file, its ID and the issuer ID), which needs the Admin or
#                     App Manager role to manage signing. NOTARY_KEY, NOTARY_KEY_ID and NOTARY_ISSUER, release.sh's
#                     names for the same kind of key, are used when these aren't set. With neither, the account
#                     signed in to Xcode (Settings › Apple Accounts) is used.
# And from the environment:
#   UPLOAD=0          Export the signed installer package (PixelLoupe.pkg) into the output folder instead of uploading
#                     it, to look at it or to upload it later with Transporter.
#   SIGNING_IDENTITY  "-" archives signed ad hoc, without a team, and stops after checking the archive: a dry run on a
#                     Mac that isn't signed in. Nothing is exported or uploaded then.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $# -lt 1 || ! "$1" =~ '^[0-9]+\.[0-9]+(\.[0-9]+)?$' ]]; then
  print -u2 "usage: Scripts/app-store.sh <version, such as 1.2.0> [<output folder>]"
  exit 64
fi
version="$1"
output="${2:-build/app-store}"
build=$(date -u +%Y%m%d%H%M)
adhoc=$([[ "${SIGNING_IDENTITY:-}" == "-" ]] && print 1 || print 0)
upload=$([[ "${UPLOAD:-1}" == 0 ]] && print 0 || print 1)
scheme="PixelLoupe App Store"
# The project's team, which the App Store Connect record belongs to.
team=$(sed -nE 's/^[[:space:]]*DEVELOPMENT_TEAM = ([A-Z0-9]+);/\1/p' PixelLoupe.xcodeproj/project.pbxproj | head -1)

work=$(mktemp -d "${TMPDIR:-/tmp}/PixelLoupe-app-store.XXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir -p "$output"
archive="$output/PixelLoupe-$version-$build.xcarchive"
step() { print "\n▸ $1" }

# How xcodebuild signs in to Apple to manage signing and to upload.
authentication=()
key="${ASC_KEY:-${NOTARY_KEY:-}}"
if [[ -n "$key" ]]; then
  key_id="${ASC_KEY_ID:-${NOTARY_KEY_ID:-}}"
  issuer="${ASC_ISSUER:-${NOTARY_ISSUER:-}}"
  [[ -s "$key" ]] || { print -u2 "The API key file ($key) is missing or empty."; exit 1 }
  [[ -n "$key_id" && -n "$issuer" ]] || { print -u2 "The API key needs its ID and issuer ID too (ASC_KEY_ID, ASC_ISSUER)."; exit 1 }
  authentication=(-authenticationKeyPath "${key:A}" -authenticationKeyID "$key_id" -authenticationKeyIssuerID "$issuer")
  using="the App Store Connect API key $key_id"
else
  using="the account signed in to Xcode"
fi

if (( adhoc )); then
  signing=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=)
  step "Archiving PixelLoupe $version ($build) for the App Store (signed ad hoc; a dry run)"
else
  signing=(-allowProvisioningUpdates "${authentication[@]}" CODE_SIGN_STYLE=Automatic DEVELOPMENT_TEAM="$team")
  step "Archiving PixelLoupe $version ($build) for the App Store (team $team, signing in with $using)"
fi
# The scheme's Leave Out Sparkle build phase fails the build if Sparkle or its Info.plist keys would ship.
xcodebuild archive \
  -project PixelLoupe.xcodeproj -scheme "$scheme" -configuration Release \
  -destination 'generic/platform=macOS' -archivePath "$archive" \
  -derivedDataPath "$work/DerivedData" \
  MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build" \
  "${signing[@]}" \
  -quiet
app="$archive/Products/Applications/PixelLoupe.app"

step "Checking the archive"
plist="$app/Contents/Info.plist"
shipped=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$plist")
[[ "$shipped" == "$version" ]] || { print -u2 "The app says it's version $shipped, not $version."; exit 1 }
shipped_build=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$plist")
[[ "$shipped_build" == "$build" ]] || { print -u2 "The app says it's build $shipped_build, not $build."; exit 1 }
bundle=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$plist")
/usr/libexec/PlistBuddy -c "Print :LSApplicationCategoryType" "$plist" > /dev/null 2>&1 \
  || { print -u2 "The app has no LSApplicationCategoryType, which the Mac App Store requires."; exit 1 }
entitlements=$(codesign --display --entitlements - --xml "$app" 2>/dev/null || true)
[[ "$entitlements" == *com.apple.security.app-sandbox* ]] \
  || { print -u2 "The app isn't sandboxed, which the Mac App Store requires. Is the scheme \"$scheme\"?"; exit 1 }
# The Leave Out Sparkle phase already checks this; checked again here because an upload can't be taken back.
if [[ -e "$app/Contents/Frameworks/Sparkle.framework" ]] || /usr/libexec/PlistBuddy -c "Print" "$plist" | grep -q '^ *SU'; then
  print -u2 "The archive contains Sparkle or its Info.plist keys, which the App Store build leaves out."
  exit 1
fi
# .env holds API and release secrets in plain text; Scripts/generate-secrets.sh compiles in the ones the app needs.
if [[ -n "$(find "$app" -name '.env*' -print -quit)" ]]; then
  print -u2 "The app bundle contains a .env file. Remove it from the Xcode project's resources."
  exit 1
fi
print "$bundle $shipped ($shipped_build), sandboxed, without Sparkle"

if (( adhoc )); then
  step "Done (a dry run: signed ad hoc, so nothing was exported or uploaded)"
  print "$archive"
  exit 0
fi

# App Store Connect must keep the version and build number given here, so it doesn't renumber the build.
destination=$( (( upload )) && print upload || print export)
cat > "$work/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key>
  <string>app-store-connect</string>
  <key>destination</key>
  <string>$destination</string>
  <key>teamID</key>
  <string>$team</string>
  <key>signingStyle</key>
  <string>automatic</string>
  <key>manageAppVersionAndBuildNumber</key>
  <false/>
  <key>uploadSymbols</key>
  <true/>
</dict>
</plist>
PLIST

if (( upload )); then
  step "Uploading $bundle $version ($build) to App Store Connect"
else
  step "Exporting the installer package for the App Store (UPLOAD=0: not uploaded)"
fi
xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$work/ExportOptions.plist" \
  -exportPath "$output" -allowProvisioningUpdates "${authentication[@]}" -quiet

step "Done"
print "$archive"
if (( upload )); then
  print "Uploaded. It appears in App Store Connect under TestFlight once Apple has processed it, usually within an hour."
else
  print "$output/PixelLoupe.pkg"
fi
