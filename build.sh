#!/bin/bash
# Builds maclock and installs ~/Applications/MacLock.app (+ ~/.local/bin/maclock symlink).
#
#   ./build.sh            build + install
#   PREFIX=/Applications ./build.sh
#
# Signing: if a "maclock-local" code-signing identity exists (scripts/make-signing-cert.sh),
# the app is signed with it and the Accessibility permission survives rebuilds.
# Otherwise it is ad-hoc signed and macOS treats every rebuild as a new app:
# re-enable MacLock under Accessibility after each build.
set -euo pipefail
cd "$(dirname "$0")"

PREFIX="${PREFIX:-$HOME/Applications}"
APP="$PREFIX/MacLock.app"
BIN="$APP/Contents/MacOS/maclock"
BUILD="$(mktemp -d)"
trap 'rm -rf "$BUILD"' EXIT

FLAGS=(-O -swift-version 5 -framework AppKit -framework OpenDirectory -framework ScreenCaptureKit -framework CoreImage -framework IOKit -framework LocalAuthentication)
for arch in arm64 x86_64; do
  swiftc "${FLAGS[@]}" -target "$arch-apple-macos14.0" -o "$BUILD/maclock-$arch" Sources/main.swift
done
lipo -create -output "$BUILD/maclock" "$BUILD/maclock-arm64" "$BUILD/maclock-x86_64"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp "$BUILD/maclock" "$BIN"
IDENTITY="${MACLOCK_SIGN_IDENTITY:-$(security find-identity -p codesigning 2>/dev/null | awk '/"maclock-local"/ {print $2; exit}')}"
if [ -n "$IDENTITY" ]; then
  codesign --force --sign "$IDENTITY" --identifier dev.0xabde1.maclock "$APP"
  echo "signed with $IDENTITY (permissions persist across rebuilds)"
else
  codesign --force --sign - --identifier dev.0xabde1.maclock "$APP"
  echo "ad-hoc signed: re-enable Accessibility after each rebuild (or run scripts/make-signing-cert.sh)"
fi

mkdir -p "$HOME/.local/bin"
ln -sf "$BIN" "$HOME/.local/bin/maclock"
echo "installed: $APP"
echo "next: open -a \"$APP\" --args --setup   # grant Accessibility"
