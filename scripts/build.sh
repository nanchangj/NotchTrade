#!/usr/bin/env bash
# Build NotchTrade from source. Default: build into build/ and install to ~/Applications.
# BUILD_ONLY=1 ./scripts/build.sh -> build only; NO_OPEN=1 -> don't launch after install.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="NotchTrade"
BUILD_DIR="$ROOT/build"
APP="$BUILD_DIR/$APP_NAME.app"
BIN="$APP/Contents/MacOS/$APP_NAME"
SDK="${MACOS_SDK:-}"
ARCH="$(uname -m)"
echo "==> Building $APP_NAME ($ARCH, macOS 13+)"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
ARGS=(-O -framework Cocoa -target "$ARCH-apple-macos13.0")
if [[ -n "$SDK" && -d "$SDK" ]]; then ARGS+=(-sdk "$SDK")
elif [[ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX15.4.sdk" ]]; then ARGS+=(-sdk "/Library/Developer/CommandLineTools/SDKs/MacOSX15.4.sdk"); fi
swiftc "${ARGS[@]}" "$ROOT/main.swift" -o "$BIN"
chmod +x "$BIN"
cp "$ROOT/Support/Info.plist" "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" >/dev/null 2>&1 || true
codesign --verify --deep --strict "$APP" >/dev/null 2>&1 || true
echo "==> Built: $APP"
if [[ "${BUILD_ONLY:-0}" == "1" ]]; then echo "==> BUILD_ONLY=1: skipped install"; exit 0; fi
DEST="$HOME/Applications/$APP_NAME.app"
echo "==> Installing to $DEST"
mkdir -p "$(dirname "$DEST")"
rm -rf "$DEST"
ditto "$APP" "$DEST"
if [[ "${NO_OPEN:-0}" != "1" ]]; then open "$DEST"; fi
echo "==> Done."
