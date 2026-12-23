#!/bin/bash
# Build LEOBOG.app (macOS GUI). Requires Xcode command line tools + libusb (brew install libusb).
set -euo pipefail
cd "$(dirname "$0")"

LIBUSB_PREFIX="$(brew --prefix libusb 2>/dev/null || echo /opt/homebrew)"

swiftc -O main.swift \
    -import-objc-header bridge.h \
    -I"$LIBUSB_PREFIX/include/libusb-1.0" \
    -L"$LIBUSB_PREFIX/lib" -lusb-1.0 \
    -o LEOBOG

rm -rf LEOBOG.app
mkdir -p LEOBOG.app/Contents/MacOS
cp LEOBOG LEOBOG.app/Contents/MacOS/LEOBOG
cp Info.plist LEOBOG.app/Contents/Info.plist

# Bundle libusb inside the app so it runs without a global libusb install
LIBUSB_DYLIB="$(ls "$LIBUSB_PREFIX"/lib/libusb-1.0.*.dylib 2>/dev/null | tail -1 || true)"
if [ -n "$LIBUSB_DYLIB" ]; then
    mkdir -p LEOBOG.app/Contents/Frameworks
    cp "$LIBUSB_DYLIB" LEOBOG.app/Contents/Frameworks/
    BASE="$(basename "$LIBUSB_DYLIB")"
    install_name_tool -change "$LIBUSB_DYLIB" "@executable_path/../Frameworks/$BASE" \
        LEOBOG.app/Contents/MacOS/LEOBOG 2>/dev/null || true
    install_name_tool -id "@executable_path/../Frameworks/$BASE" \
        "LEOBOG.app/Contents/Frameworks/$BASE" 2>/dev/null || true
fi

codesign --force --deep --sign - LEOBOG.app >/dev/null 2>&1 || true
echo "built $PWD/LEOBOG.app"
