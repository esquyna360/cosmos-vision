#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d /private/tmp/cosmos-vision-build.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT
rsync -a --exclude .git --exclude .build --exclude build --exclude node_modules --exclude models --exclude .runtime --exclude .env --exclude .DS_Store --exclude voice/pessoal.md "$ROOT/" "$WORK/"
cd "$WORK"
COSMOS_VISION_SIGN_IDENTITY=- ./scripts/build-app.sh
APP="build/Cosmos Vision.app"
strip -S -x "$APP/Contents/MacOS/CosmosVision"
mkdir -p "$APP/Contents/Resources"
cp .build/checkouts/FluidAudio/LICENSE "$APP/Contents/Resources/FluidAudio-LICENSE.txt"
cp -R .build/checkouts/FluidAudio/ThirdPartyLicenses "$APP/Contents/Resources/FluidAudio-ThirdPartyLicenses"
codesign --force --options runtime --entitlements build/entitlements.plist --sign - "$APP"
BUNDLE="$WORK/bundle/cosmos-vision"
mkdir -p "$BUNDLE/build" "$ROOT/build/release"
rsync -a --exclude .git --exclude .build --exclude /build --exclude /bundle "$WORK/" "$BUNDLE/"
ditto --norsrc --noextattr "$APP" "$BUNDLE/build/Cosmos Vision.app"
cd "$ROOT/build/release"
COPYFILE_DISABLE=1 tar --uid 0 --gid 0 --uname root --gname wheel -czf cosmos-vision.tar.gz -C "$WORK/bundle" cosmos-vision
shasum -a 256 cosmos-vision.tar.gz > cosmos-vision.tar.gz.sha256
ls -lh
