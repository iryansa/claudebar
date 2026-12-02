#!/bin/bash
# Build ClaudeBar.
#   ./build.sh         build into ~/Applications and (re)start it
#   ./build.sh login   same, plus start at login (LaunchAgent)
#   ./build.sh dist    universal (Apple Silicon + Intel) zip for sharing: dist/ClaudeBar.zip
#   ./build.sh screenshot  redraw the README images (docs/touchbar*.png)
#   ./build.sh remove  stop it and remove the app + LaunchAgent
set -euo pipefail
cd "$(dirname "$0")"
APP="$HOME/Applications/ClaudeBar.app"
AGENT="$HOME/Library/LaunchAgents/local.claudebar.plist"
FLAGS=(-O -swift-version 5 -file-prefix-map "$PWD=.")   # keep local paths out of the binary

if [ "${1:-}" = screenshot ]; then   # README images, drawn by the app's own views with demo data
  T=$(mktemp -d); swiftc "${FLAGS[@]}" main.swift -o "$T/cb"; mkdir -p docs
  CLAUDEBAR_RENDER="$PWD/docs" "$T/cb"; rm -rf "$T"
  echo "wrote docs/touchbar.png docs/touchbar-approve.png"; exit 0
fi

if [ "${1:-}" = remove ]; then
  launchctl bootout "gui/$(id -u)" "$AGENT" 2>/dev/null || true
  pkill -x ClaudeBar || true
  rm -rf "$APP" "$AGENT"
  echo "removed"; exit 0
fi

# icon (re-made only when missing)
if [ ! -f AppIcon.icns ]; then
  T=$(mktemp -d); swiftc -O icon.swift -o "$T/icongen"; "$T/icongen" "$T/AppIcon.iconset"
  iconutil -c icns "$T/AppIcon.iconset" -o AppIcon.icns; rm -rf "$T"
fi

# Sign with a stable local certificate, not ad-hoc. Ad-hoc signatures change on every
# build, so macOS forgets the Accessibility/Automation permissions after each rebuild.
IDENTITY="ClaudeBar Local Signing"
ensure_identity() {
  security find-certificate -c "$IDENTITY" >/dev/null 2>&1 && return
  echo "one-time: creating code-signing certificate '$IDENTITY' in your login keychain"
  local t; t=$(mktemp -d)
  cat > "$t/c.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $IDENTITY
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF
  openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$t/c.cnf" -keyout "$t/k.pem" -out "$t/c.pem" 2>/dev/null
  openssl pkcs12 -export -inkey "$t/k.pem" -in "$t/c.pem" -out "$t/c.p12" -passout pass:claudebar
  security import "$t/c.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P claudebar -T /usr/bin/codesign >/dev/null
  rm -rf "$t"
}

bundle() {   # $1 = .app path, $2.. = binaries to merge
  local app="$1"; shift
  rm -rf "$app"; mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  lipo -create "$@" -output "$app/Contents/MacOS/ClaudeBar"
  cp Info.plist "$app/Contents/Info.plist"
  cp AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
  ensure_identity
  codesign -s "$IDENTITY" --force "$app"
}

if [ "${1:-}" = dist ]; then
  T=$(mktemp -d)
  swiftc "${FLAGS[@]}" -target arm64-apple-macos13 main.swift -o "$T/arm64"
  swiftc "${FLAGS[@]}" -target x86_64-apple-macos13 main.swift -o "$T/x86_64"
  mkdir -p dist; rm -rf dist/ClaudeBar.app dist/ClaudeBar.zip
  bundle dist/ClaudeBar.app "$T/arm64" "$T/x86_64"
  cp INSTALL.txt "dist/How to install.txt"
  (cd dist && ditto -c -k --keepParent ClaudeBar.app ClaudeBar.zip && zip -q ClaudeBar.zip "How to install.txt")
  rm -rf "$T" dist/ClaudeBar.app "dist/How to install.txt"
  echo "built $(pwd)/dist/ClaudeBar.zip"; exit 0
fi

T=$(mktemp -d)
swiftc "${FLAGS[@]}" main.swift -o "$T/ClaudeBar"
pkill -x ClaudeBar || true
bundle "$APP" "$T/ClaudeBar"; rm -rf "$T"
touch "$APP"   # refresh the Finder icon
sleep 0.3

if [ "${1:-}" = login ]; then
  cat > "$AGENT" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>local.claudebar</string>
  <key>ProgramArguments</key><array><string>$APP/Contents/MacOS/ClaudeBar</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
</dict></plist>
EOF
  launchctl bootout "gui/$(id -u)" "$AGENT" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$AGENT"
  echo "started at login via $AGENT"
else
  open "$APP"
fi
echo "built $APP"
