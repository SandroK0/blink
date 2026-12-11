#!/bin/sh
# Builds "Blink.app" next to this script. Pass --install to copy it to /Applications.
# Pass "test" to build and run the tests instead.
set -eu
cd "$(dirname "$0")"

if [ "${1:-}" = "test" ]; then
    mkdir -p build
    swiftc -swift-version 5 -target arm64-apple-macos14 -parse-as-library Sources/Spaces.swift Sources/Windows.swift Tests/*.swift -o build/tests
    exec build/tests
fi

APP="build/Blink.app"
INSTALLED="/Applications/Blink.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Icon/Blink.icns "$APP/Contents/Resources/"   # drawn by Icon/make-icon.swift

swiftc -O -swift-version 5 -target arm64-apple-macos14 Sources/*.swift -o "$APP/Contents/MacOS/Blink"

# The bundle identifier keeps the app's old name: macOS ties the Accessibility grant to it.
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>local.spaceyeeter</string>
    <key>CFBundleName</key><string>Blink</string>
    <key>CFBundleDisplayName</key><string>Blink</string>
    <key>CFBundleExecutable</key><string>Blink</string>
    <key>CFBundleIconFile</key><string>Blink</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

# Sign with a self-made certificate kept in a private keychain (never added to your keychain list).
# A stable identity means macOS keeps the Accessibility grant across rebuilds; ad-hoc signing would
# make every build look like a new app. It lives outside the repo so clones, worktrees and
# `git clean` all reuse it.
SIGN_DIR="$HOME/Library/Application Support/Blink/signing"
KC="$SIGN_DIR/Blink.keychain-db"
KC_PASS=blink-local
if [ ! -f "$KC" ]; then
    echo "Creating a new signing identity. macOS will ask for Accessibility again after install."
    mkdir -p "$SIGN_DIR"
    openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=Blink Local Signing" \
        -addext "keyUsage=critical,digitalSignature" -addext "extendedKeyUsage=critical,codeSigning" \
        -keyout "$SIGN_DIR/key.pem" -out "$SIGN_DIR/cert.pem" 2>/dev/null
    openssl pkcs12 -export -legacy -inkey "$SIGN_DIR/key.pem" -in "$SIGN_DIR/cert.pem" -out "$SIGN_DIR/id.p12" -passout pass:$KC_PASS 2>/dev/null \
        || openssl pkcs12 -export -inkey "$SIGN_DIR/key.pem" -in "$SIGN_DIR/cert.pem" -out "$SIGN_DIR/id.p12" -passout pass:$KC_PASS
    security create-keychain -p $KC_PASS "$KC"
    security set-keychain-settings "$KC"
    security import "$SIGN_DIR/id.p12" -k "$KC" -P $KC_PASS -T /usr/bin/codesign
    security set-key-partition-list -S apple-tool:,apple: -s -k $KC_PASS "$KC" >/dev/null
    rm -f "$SIGN_DIR/key.pem" "$SIGN_DIR/id.p12"
fi
security unlock-keychain -p $KC_PASS "$KC"
CERT_HASH=$(openssl x509 -in "$SIGN_DIR/cert.pem" -noout -fingerprint -sha1 | cut -d= -f2 | tr -d :)
# codesign only finds identities on the keychain search list: add ours for the signing step only.
ORIG_KEYCHAINS=$(security list-keychains -d user | xargs)
restore_keychains() { security list-keychains -d user -s $ORIG_KEYCHAINS; }
trap restore_keychains EXIT
security list-keychains -d user -s $ORIG_KEYCHAINS "$KC"
codesign --force --sign "$CERT_HASH" "$APP"
restore_keychains
trap - EXIT
echo "Built $APP"

if [ "${1:-}" = "--install" ]; then
    pkill -x Blink 2>/dev/null || true
    rm -rf "$INSTALLED"
    cp -R "$APP" /Applications/
    echo "Installed $INSTALLED"

    # Launch it and read its own verdict from the log (only the app can ask macOS about itself).
    LOG="$HOME/Library/Logs/Blink.log"
    launched_trust() {
        sleep 3
        PID=$(pgrep -x Blink | head -1)
        grep -A1 "pid $PID," "$LOG" 2>/dev/null | grep -o "trusted: [a-z]*" | tail -1
    }
    open "$INSTALLED"
    if [ "$(launched_trust)" = "trusted: true" ]; then
        echo "Running, Accessibility already granted."
    else
        # Usually a leftover entry for an older signature: it looks enabled but no longer matches.
        # Clear it and relaunch so macOS asks again.
        echo "Accessibility not granted. Clearing any stale entry and asking again..."
        pkill -x Blink 2>/dev/null || true
        tccutil reset Accessibility local.spaceyeeter >/dev/null 2>&1 || true
        sleep 1
        open "$INSTALLED"
        echo "Allow Blink in the prompt (or turn it on in the Accessibility list). No relaunch needed after."
    fi
fi
