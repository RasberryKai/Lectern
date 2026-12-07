#!/bin/sh
# Builds Lectern.app from the LecternApp SwiftPM target (release) for local use.
set -eu

ROOT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
APP_DIR="$ROOT_DIR/.build/Lectern.app"

QA_SLOT=
BUNDLE_ID=com.lectern.mac
APP_NAME=Lectern

cd "$ROOT_DIR"
if [ "$#" -ne 0 ]; then
  if [ "$#" -ne 3 ] || [ "$1" != --qa ]; then
    printf 'Usage: %s [--qa a|b PRIVATE-STAGING-DIRECTORY]\n' "$0" >&2
    exit 2
  fi
  case "$2" in
    a) QA_SLOT=a; APP_NAME="Lectern QA A" ;;
    b) QA_SLOT=b; APP_NAME="Lectern QA B" ;;
    *) exit 2 ;;
  esac
  BUNDLE_ID="com.lectern.qa.$QA_SLOT"
  OUTPUT_DIR=$(CDPATH= cd -- "$3" && pwd -P)
  case "$OUTPUT_DIR" in
    */"$QA_SLOT"/work/*/output) ;;
    *) printf 'QA packaging requires a private slot staging directory.\n' >&2; exit 2 ;;
  esac
  REVISION=$(git rev-parse HEAD)
  DIRTY=false
  if [ -n "$(git status --porcelain)" ]; then DIRTY=true; fi
  APP_DIR="$OUTPUT_DIR/$APP_NAME.app"
  [ ! -e "$APP_DIR" ] && [ ! -L "$APP_DIR" ] || exit 1
  set -- --scratch-path "$OUTPUT_DIR/../swift-build"
else
  OUTPUT_DIR="$ROOT_DIR/.build"
  set --
fi

swift build "$@" -c release --product LecternApp
BIN_DIR=$(swift build "$@" -c release --product LecternApp --show-bin-path)
EXECUTABLE="$BIN_DIR/LecternApp"
if [ ! -x "$EXECUTABLE" ]; then
  printf 'Missing app binary in %s\n' "$BIN_DIR" >&2
  exit 1
fi

STAGING_DIR=$(mktemp -d "$OUTPUT_DIR/.lectern-package.XXXXXX")
trap 'rm -rf "$STAGING_DIR"' EXIT
STAGED_APP="$STAGING_DIR/$APP_NAME.app"
CONTENTS_DIR="$STAGED_APP/Contents"
mkdir -p "$CONTENTS_DIR/MacOS" "$CONTENTS_DIR/Resources"
cp "$EXECUTABLE" "$CONTENTS_DIR/MacOS/LecternApp"
if [ -z "$QA_SLOT" ]; then
  # Build the CLI used by both the library MCP and frozen source search.
  swift build -c release --product lectern
  TOOL_BIN_DIR=$(swift build -c release --product lectern --show-bin-path)
  TOOL_EXECUTABLE="$TOOL_BIN_DIR/lectern"
  if [ ! -x "$TOOL_EXECUTABLE" ]; then
    printf 'Missing Lectern source MCP executable in %s\n' "$TOOL_BIN_DIR" >&2
    exit 1
  fi

  # PDFKit may register its process with macOS when it opens a PDF. Give the CLI
  # its own background-only bundle so it cannot inherit Lectern's Dock identity.
  # Keep the old command path as a launcher so existing MCP configs still work.
  HELPER_APP="$CONTENTS_DIR/Helpers/LecternMCP.app"
  mkdir -p "$HELPER_APP/Contents/MacOS"
  cp "$TOOL_EXECUTABLE" "$HELPER_APP/Contents/MacOS/lectern"
  xcrun clang -Os -Wall -Wextra -Werror "$ROOT_DIR/scripts/lectern-launcher.c" -o "$CONTENTS_DIR/MacOS/lectern"
  codesign --force --sign - "$CONTENTS_DIR/MacOS/lectern"
  cat > "$HELPER_APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>lectern</string>
  <key>CFBundleIdentifier</key><string>com.lectern.mac.mcp</string>
  <key>CFBundleName</key><string>Lectern MCP</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSBackgroundOnly</key><true/>
</dict>
</plist>
PLIST
  # The nested CLI is a separate main bundle at runtime.
  CORE_BUNDLE="$TOOL_BIN_DIR/Lectern_LecternCore.bundle"
  if [ ! -d "$CORE_BUNDLE" ]; then
    printf 'Missing LecternCore resources in %s\n' "$TOOL_BIN_DIR" >&2
    exit 1
  fi
  mkdir -p "$HELPER_APP/Contents/Resources"
  cp -R "$CORE_BUNDLE" "$HELPER_APP/Contents/Resources/"
fi

cp "$ROOT_DIR/Assets/Brand/Lectern.icns" "$CONTENTS_DIR/Resources/Lectern.icns"
# SwiftPM resource bundles (MathJax, bundled card rules). Bundle.module finds them via
# Bundle.main.resourceURL; at the .app root the app crashes at launch (checked on macOS).
for bundle in "$BIN_DIR"/Lectern_*.bundle; do
  [ -d "$bundle" ] && cp -R "$bundle" "$CONTENTS_DIR/Resources/"
done
cat > "$CONTENTS_DIR/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>LecternApp</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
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

if [ -n "$QA_SLOT" ]; then
  if [ "$REVISION" != "$(git rev-parse HEAD)" ]; then
    printf 'Checkout revision changed during QA packaging.\n' >&2
    exit 1
  fi
  /usr/libexec/PlistBuddy -c "Add :LecternQARevision string $REVISION" "$CONTENTS_DIR/Info.plist"
  /usr/libexec/PlistBuddy -c "Add :LecternQASourceDirty bool $DIRTY" "$CONTENTS_DIR/Info.plist"
  codesign --force --sign - "$STAGED_APP"
else
  codesign --force --sign - "$HELPER_APP"
  /usr/libexec/PlistBuddy -c "Add :NSCameraUsageDescription string Lectern uses your built-in camera for the opt-in screen-facing reminder during flashcard study. It processes video on this Mac and never saves or sends it." "$CONTENTS_DIR/Info.plist"
  # Identify Continuity cameras separately so the reminder can select only a built-in camera.
  /usr/libexec/PlistBuddy -c "Add :NSCameraUseContinuityCameraDeviceType bool true" "$CONTENTS_DIR/Info.plist"
  cat > "$STAGING_DIR/Camera.entitlements" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.security.device.camera</key><true/>
</dict>
</plist>
PLIST
  codesign --force --sign - --entitlements "$STAGING_DIR/Camera.entitlements" "$STAGED_APP"
fi
codesign --verify --deep --strict "$STAGED_APP"

if [ -z "$QA_SLOT" ]; then rm -rf "$APP_DIR"; fi
mv "$STAGED_APP" "$OUTPUT_DIR/"
printf 'Created %s\n' "$APP_DIR"
