#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MAC_PKG_DIR="$ROOT_DIR/TalkFlowMac"
BUILD_DIR="$ROOT_DIR/build/macos"
APP_BUNDLE="$BUILD_DIR/TalkFlow.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
ICON_SRC="$ROOT_DIR/TalkFlowApp/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
INSTALL_TO_APPS=false

for arg in "$@"; do
  case "$arg" in
    --install) INSTALL_TO_APPS=true ;;
  esac
done

PROJECT_YML="$ROOT_DIR/project.yml"
DEFAULT_VERSION="0.2.0"
DEFAULT_BUILD="1"
if [[ -f "$PROJECT_YML" ]]; then
  PARSED_VERSION="$(awk -F'"' '/MARKETING_VERSION:/ { print $2; exit }' "$PROJECT_YML")"
  PARSED_BUILD="$(awk -F'"' '/CURRENT_PROJECT_VERSION:/ { print $2; exit }' "$PROJECT_YML")"
  if [[ -n "$PARSED_VERSION" ]]; then DEFAULT_VERSION="$PARSED_VERSION"; fi
  if [[ -n "$PARSED_BUILD" ]]; then DEFAULT_BUILD="$PARSED_BUILD"; fi
fi
APP_VERSION="${APP_VERSION:-$DEFAULT_VERSION}"
BUILD_NUMBER="${BUILD_NUMBER:-$DEFAULT_BUILD}"

SWIFT_EXTRA_FLAGS=()
DEVELOPER_DIR_PATH="$(xcode-select -p 2>/dev/null || true)"
if [[ -n "$DEVELOPER_DIR_PATH" ]]; then
  XCODE_MACOS_PLUGINS="$DEVELOPER_DIR_PATH/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins"
  if [[ -d "$XCODE_MACOS_PLUGINS" ]]; then
    SWIFT_EXTRA_FLAGS+=(-Xswiftc -plugin-path -Xswiftc "$XCODE_MACOS_PLUGINS")
  fi
fi

echo "→ Building TalkFlowMac (release)..."
swift build --package-path "$MAC_PKG_DIR" -c release "${SWIFT_EXTRA_FLAGS[@]}"

BIN_PATH="$(swift build --package-path "$MAC_PKG_DIR" -c release "${SWIFT_EXTRA_FLAGS[@]}" --show-bin-path)/TalkFlowMac"
if [[ ! -f "$BIN_PATH" ]]; then
  echo "ERROR: Built binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "→ Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$BIN_PATH" "$MACOS_DIR/TalkFlow"
chmod +x "$MACOS_DIR/TalkFlow"

# Convert existing TalkFlow iOS AppIcon.png into a crisp macOS .icns bundle
if [[ -f "$ICON_SRC" ]] && command -v iconutil >/dev/null 2>&1 && command -v sips >/dev/null 2>&1; then
  ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
  rm -rf "$ICONSET_DIR"
  mkdir -p "$ICONSET_DIR"
  for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$ICON_SRC" --out "$ICONSET_DIR/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" "$ICON_SRC" --out "$ICONSET_DIR/icon_${size}x${size}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns"
  rm -rf "$ICONSET_DIR"
fi

cat > "$CONTENTS_DIR/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>fr</string>
  <key>CFBundleDisplayName</key>
  <string>TalkFlow</string>
  <key>CFBundleExecutable</key>
  <string>TalkFlow</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>com.youssef.talkflow.mac</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>TalkFlow</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${APP_VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${BUILD_NUMBER}</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSMicrophoneUsageDescription</key>
  <string>TalkFlow utilise votre microphone pour transcrire et nettoyer votre voix sur Mac.</string>
</dict>
</plist>
EOF

# CI signs from a temporary keychain and must never publish an ad-hoc build (TALKFLOW_REQUIRE_SIGNING=1).
SIGN_KEYCHAIN="${TALKFLOW_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"
BUNDLE_ID="com.youssef.talkflow.mac"
LOCAL_IDENTITY="TalkFlow Local Dev"

# An Apple Development certificate comes first: macOS then ties Keychain access to the Apple team, so
# "Always Allow" survives rebuilds. A self-signed certificate ties it to each build, which prompts every time.
# The certificate name contains the Apple ID email, so only its hash and team are used, never its name.
SIGN_IDENTITY="${TALKFLOW_CODESIGN_IDENTITY:-}"
SIGN_LABEL="$SIGN_IDENTITY"
SIGN_REQUIREMENT=()
if [[ -z "$SIGN_IDENTITY" ]]; then
  APPLE_HASH="$(security find-identity -v -p codesigning "$SIGN_KEYCHAIN" 2>/dev/null \
    | awk '/"Apple Development: / { print $2; exit }')"
  if [[ -n "$APPLE_HASH" ]]; then
    TEAM_ID="$(security find-certificate -a -Z -p -c "Apple Development" "$SIGN_KEYCHAIN" \
      | awk -v hash="$APPLE_HASH" '/^SHA-1 hash:/ { keep = ($3 == hash) } keep && /^-----BEGIN/, /^-----END/' \
      | openssl x509 -noout -subject -nameopt multiline | awk -F' = ' '/organizationalUnitName/ { print $2; exit }')"
    if [[ ! "$TEAM_ID" =~ ^[A-Z0-9]{10}$ ]]; then
      echo "ERROR: could not read the Apple team of the signing certificate" >&2
      exit 1
    fi
    SIGN_IDENTITY="$APPLE_HASH"
    SIGN_LABEL="Apple Development (team $TEAM_ID)"
    # Pinned to the team, not to one certificate: permissions and updates survive its yearly renewal.
    SIGN_REQUIREMENT=("-r=designated => identifier \"$BUNDLE_ID\" and anchor apple generic and certificate leaf[subject.OU] = \"$TEAM_ID\"")
  else
    SIGN_IDENTITY="$LOCAL_IDENTITY"
    SIGN_LABEL="$LOCAL_IDENTITY"
  fi
fi

if security find-identity -p codesigning "$SIGN_KEYCHAIN" 2>/dev/null | grep -qF -e "\"$SIGN_IDENTITY\"" -e " $SIGN_IDENTITY "; then
  echo "→ Signing TalkFlow.app with $SIGN_LABEL..."
  codesign --force --deep --sign "$SIGN_IDENTITY" --keychain "$SIGN_KEYCHAIN" --identifier "$BUNDLE_ID" \
    ${SIGN_REQUIREMENT[@]+"${SIGN_REQUIREMENT[@]}"} "$APP_BUNDLE"
elif [[ "${TALKFLOW_REQUIRE_SIGNING:-0}" == "1" ]]; then
  echo "ERROR: signing identity \"$SIGN_LABEL\" not found in $SIGN_KEYCHAIN" >&2
  exit 1
else
  echo "→ Ad-hoc signing TalkFlow.app (tip: create an Apple Development certificate in Xcode to keep permissions across rebuilds)..."
  codesign --force --deep --sign - --identifier "$BUNDLE_ID" "$APP_BUNDLE"
fi

echo "✓ Built $APP_BUNDLE"

if [[ "$INSTALL_TO_APPS" == "true" ]]; then
  echo "→ Installing to /Applications/TalkFlow.app..."
  if pgrep -x TalkFlow >/dev/null 2>&1; then
    pkill -x TalkFlow 2>/dev/null || true
    for _ in $(seq 1 30); do
      if ! pgrep -x TalkFlow >/dev/null 2>&1; then
        break
      fi
      sleep 0.1
    done
    if pgrep -x TalkFlow >/dev/null 2>&1; then
      pkill -9 -x TalkFlow 2>/dev/null || true
      for _ in $(seq 1 10); do
        if ! pgrep -x TalkFlow >/dev/null 2>&1; then
          break
        fi
        sleep 0.1
      done
    fi
  fi
  rm -rf "/Applications/TalkFlow.app"
  cp -R "$APP_BUNDLE" "/Applications/TalkFlow.app"
  echo "✓ Installed /Applications/TalkFlow.app"
fi
