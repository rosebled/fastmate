#!/bin/bash
# Builds, signs and publishes a Fastmate release that Sparkle can install.
#
#   scripts/release.sh <version> <release-notes.md>
#
# For example: scripts/release.sh 1.11.0 ~/notes.md
#
# Steps: bumps the version, builds the app, zips it, signs the zip with the EdDSA key in this
# Mac's login keychain (account "fastmate", made with Sparkle's generate_keys), adds the update
# to appcast.xml, publishes a GitHub release with the zip, then pushes the appcast. The appcast
# goes out last, so apps never see an update whose zip isn't uploaded yet.
#
# The first time sign_update reads the key, macOS asks for your login password: choose Always Allow.
#
# Needs: a clean checkout of master in step with origin, gh signed in with push access, and the
# signing key in the keychain (import a backup with generate_keys --account fastmate -f <file>).
set -euo pipefail

SPARKLE_VERSION=2.11.0
SPARKLE_SHA256=34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e
KEY_ACCOUNT=fastmate
REPO=rosebled/fastmate

VERSION=${1:-}
NOTES=${2:-}
if [[ -z "$VERSION" || -z "$NOTES" ]]; then
    echo "Usage: $0 <version> <release-notes.md>" >&2
    exit 1
fi
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
    echo "Version must look like 1.11.0" >&2
    exit 1
fi
if [[ ! -f "$NOTES" || ! -s "$NOTES" ]]; then
    echo "Release notes file $NOTES is missing or empty" >&2
    exit 1
fi
NOTES=$(cd "$(dirname "$NOTES")" && pwd)/$(basename "$NOTES")

cd "$(dirname "$0")/.."
ROOT=$(pwd)
TAG="v$VERSION"
PROJECT=Fastmate.xcodeproj/project.pbxproj

# Checkout state
[[ "$(git branch --show-current)" == master ]] || { echo "Check out master first" >&2; exit 1; }
[[ -z "$(git status --porcelain)" ]] || { echo "Commit or stash your changes first" >&2; exit 1; }
git fetch -q origin master --tags
[[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/master)" ]] || { echo "master isn't in step with origin/master: pull or push first" >&2; exit 1; }
gh auth status >/dev/null 2>&1 || { echo "Sign in to GitHub with gh auth login first" >&2; exit 1; }
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null || git ls-remote --exit-code --tags origin "refs/tags/$TAG" >/dev/null; then
    echo "Tag $TAG already exists" >&2
    exit 1
fi

CURRENT_VERSION=$(sed -n 's/.*MARKETING_VERSION = \(.*\);/\1/p' "$PROJECT" | head -1)
CURRENT_BUILD=$(sed -n 's/.*CURRENT_PROJECT_VERSION = \(.*\);/\1/p' "$PROJECT" | head -1)
NEW_BUILD=$((CURRENT_BUILD + 1))
if [[ "$CURRENT_VERSION" == "$VERSION" || "$(printf '%s\n%s\n' "$CURRENT_VERSION" "$VERSION" | sort -V | tail -1)" != "$VERSION" ]]; then
    echo "Version $VERSION isn't newer than $CURRENT_VERSION" >&2
    exit 1
fi

# Sparkle's signing tools (not part of the Swift package)
TOOLS="$ROOT/build/sparkle-tools"
if [[ ! -x "$TOOLS/bin/sign_update" || "$(cat "$TOOLS/VERSION" 2>/dev/null)" != "$SPARKLE_VERSION" ]]; then
    rm -rf "$TOOLS" && mkdir -p "$TOOLS"
    curl -fsSL -o "$TOOLS/sparkle.tar.xz" "https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE_VERSION/Sparkle-$SPARKLE_VERSION.tar.xz"
    echo "$SPARKLE_SHA256  $TOOLS/sparkle.tar.xz" | shasum -a 256 -c - >/dev/null
    tar -xf "$TOOLS/sparkle.tar.xz" -C "$TOOLS" bin
    echo "$SPARKLE_VERSION" > "$TOOLS/VERSION"
fi

# The key in the keychain must match the public key the app ships with
KEYCHAIN_PUBLIC_KEY=$("$TOOLS/bin/generate_keys" --account "$KEY_ACCOUNT" -p)
APP_PUBLIC_KEY=$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' Fastmate/Info.plist)
if [[ "$KEYCHAIN_PUBLIC_KEY" != "$APP_PUBLIC_KEY" ]]; then
    echo "The signing key in the keychain doesn't match SUPublicEDKey in Info.plist" >&2
    exit 1
fi

# Bump the version (Sparkle compares CFBundleVersion, so the build number always goes up)
sed -i '' "s/MARKETING_VERSION = .*;/MARKETING_VERSION = $VERSION;/; s/CURRENT_PROJECT_VERSION = .*;/CURRENT_PROJECT_VERSION = $NEW_BUILD;/" "$PROJECT"

restore_project() {
    if [[ -z "${COMMITTED:-}" ]]; then
        git checkout -q HEAD -- "$PROJECT" appcast.xml
    fi
}
trap restore_project EXIT

# Build
OUT="$ROOT/build/release-$VERSION"
rm -rf "$OUT"
xcodebuild -packageAuthorizationProvider netrc -project Fastmate.xcodeproj -scheme Fastmate -configuration Release -derivedDataPath "$OUT/derived" clean build >"$OUT.log" 2>&1 || {
    echo "Build failed, see $OUT.log" >&2
    exit 1
}
APP="$OUT/derived/Build/Products/Release/Fastmate.app"
codesign --verify --deep --strict "$APP"
BUILT_VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
BUILT_BUILD=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")
[[ "$BUILT_VERSION" == "$VERSION" && "$BUILT_BUILD" == "$NEW_BUILD" ]] || { echo "Built app has version $BUILT_VERSION ($BUILT_BUILD)" >&2; exit 1; }

# Zip and sign
ZIP_NAME="Fastmate-$VERSION.zip"
ZIP="$OUT/$ZIP_NAME"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
SIGNATURE=$("$TOOLS/bin/sign_update" --account "$KEY_ACCOUNT" "$ZIP")
[[ "$SIGNATURE" == *'sparkle:edSignature="'* ]] || { echo "Signing failed: $SIGNATURE" >&2; exit 1; }

# Add the update to the appcast
URL="https://github.com/$REPO/releases/download/$TAG/$ZIP_NAME"
MINIMUM_SYSTEM=$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$APP/Contents/Info.plist")
python3 - "$ROOT/appcast.xml" "$VERSION" "$NEW_BUILD" "$URL" "$SIGNATURE" "$MINIMUM_SYSTEM" "$NOTES" "$REPO" <<'PY'
import sys, email.utils
path, version, build, url, signature, minimum, notes_path, repo = sys.argv[1:]
notes = open(notes_path, encoding="utf-8").read().strip().replace("]]>", "]]]]><![CDATA[>")
item = f"""        <item>
            <title>Version {version}</title>
            <pubDate>{email.utils.formatdate(usegmt=True)}</pubDate>
            <sparkle:version>{build}</sparkle:version>
            <sparkle:shortVersionString>{version}</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>{minimum}</sparkle:minimumSystemVersion>
            <link>https://github.com/{repo}/releases/tag/v{version}</link>
            <description sparkle:format="markdown"><![CDATA[{notes}]]></description>
            <enclosure url="{url}" {signature} type="application/octet-stream"/>
        </item>
"""
appcast = open(path, encoding="utf-8").read()
marker = "        <language>en</language>\n"
assert appcast.count(marker) == 1, "appcast.xml is missing its <language> line"
appcast = appcast.replace(marker, marker + item, 1)  # newest first
open(path, "w", encoding="utf-8").write(appcast)
PY
xmllint --noout appcast.xml

# Commit and tag locally, publish the release with the zip, then push the appcast
git add "$PROJECT" appcast.xml
git commit -q -m "Release $VERSION"
COMMITTED=1
git tag -a "$TAG" -m "Fastmate $VERSION"
git push -q origin "$TAG" || {
    echo "Pushing tag $TAG failed. Nothing is published. To start over: git tag -d $TAG && git reset --hard HEAD~1" >&2
    exit 1
}
gh release create "$TAG" "$ZIP" --repo "$REPO" --verify-tag --title "Fastmate $VERSION" --notes-file "$NOTES" || {
    echo "Creating the GitHub release failed; tag $TAG is pushed but nothing else is published. Either retry:" >&2
    echo "  gh release create $TAG \"$ZIP\" --repo $REPO --verify-tag --title \"Fastmate $VERSION\" --notes-file \"$NOTES\" && git push origin master" >&2
    echo "or start over: git push origin :refs/tags/$TAG && git tag -d $TAG && git reset --hard HEAD~1" >&2
    exit 1
}
git push -q origin master || {
    echo "The release is live, but pushing master (with the new appcast) failed, so apps can't see it yet." >&2
    echo "Run git pull --rebase origin master && git push origin master" >&2
    exit 1
}

echo "Released Fastmate $VERSION: https://github.com/$REPO/releases/tag/$TAG"
