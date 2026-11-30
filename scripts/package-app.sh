#!/bin/sh
# Builds Lectern.app from the LecternApp SwiftPM target (release) for local use.
set -eu

ROOT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
APP_DIR="$ROOT_DIR/.build/Lectern.app"

cd "$ROOT_DIR"
swift build -c release --product LecternApp
BIN_DIR=$(swift build -c release --product LecternApp --show-bin-path)
EXECUTABLE="$BIN_DIR/LecternApp"
if [ ! -x "$EXECUTABLE" ]; then
  printf 'Missing app binary in %s\n' "$BIN_DIR" >&2
  exit 1
fi

# Claude Code launches this frozen-scope stdio server for source search.
swift build -c release --product lectern
TOOL_BIN_DIR=$(swift build -c release --product lectern --show-bin-path)
TOOL_EXECUTABLE="$TOOL_BIN_DIR/lectern"
if [ ! -x "$TOOL_EXECUTABLE" ]; then
  printf 'Missing Lectern source MCP executable in %s\n' "$TOOL_BIN_DIR" >&2
  exit 1
fi

STAGING_DIR=$(mktemp -d "$ROOT_DIR/.build/.lectern-package.XXXXXX")
trap 'rm -rf "$STAGING_DIR"' EXIT
STAGED_APP="$STAGING_DIR/Lectern.app"
CONTENTS_DIR="$STAGED_APP/Contents"
mkdir -p "$CONTENTS_DIR/MacOS" "$CONTENTS_DIR/Resources"
cp "$EXECUTABLE" "$CONTENTS_DIR/MacOS/LecternApp"
cp "$TOOL_EXECUTABLE" "$CONTENTS_DIR/MacOS/lectern"
cp "$ROOT_DIR/Assets/Brand/Lectern.icns" "$CONTENTS_DIR/Resources/Lectern.icns"
# SwiftPM resource bundles (MathJax, bundled card rules). Bundle.module finds them via
# Bundle.main.resourceURL; at the .app root the app crashes at launch (checked on macOS).
for bundle in "$BIN_DIR"/Lectern_*.bundle; do
  [ -d "$bundle" ] && cp -R "$bundle" "$CONTENTS_DIR/Resources/"
done

cat > "$CONTENTS_DIR/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>LecternApp</string>
  <key>CFBundleIdentifier</key><string>com.lectern.mac</string>
  <key>CFBundleName</key><string>Lectern</string>
  <key>CFBundleDisplayName</key><string>Lectern</string>
  <key>CFBundleIconFile</key><string>Lectern</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.education</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$STAGED_APP"
codesign --verify --deep --strict "$STAGED_APP"

rm -rf "$APP_DIR"
mv "$STAGED_APP" "$ROOT_DIR/.build/"
printf 'Created %s\n' "$APP_DIR"
