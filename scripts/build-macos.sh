#!/usr/bin/env bash
set -euo pipefail

# Build, sign, optionally notarize, and optionally package Less Limitless.
# Credentials are deliberately supplied through the keychain/arguments, never this file.

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Less Limitless"
EXECUTABLE="LessLimitlessApp"
CLI="lesslimitless"
CONFIGURATION="release"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
VERSION="${VERSION:-}"
BUILD_NUMBER="${BUILD_NUMBER:-}"
MAKE_DMG=0
NOTARIZE=0
RUN_TESTS=0
SKIP_WHISPER=0

usage() {
  cat <<'EOF'
Usage: scripts/build-macos.sh [options]

Options:
  --debug                 Build debug instead of release.
  --release               Build release (default).
  --identity IDENTITY     Developer ID Application signing identity. Default: ad-hoc (-).
  --version VERSION       Override CFBundleShortVersionString in the built bundle.
  --build BUILD           Override CFBundleVersion in the built bundle.
  --dmg                   Create dist/Less-Limitless.dmg.
  --notarize              Submit the app/DMG with xcrun notarytool and staple it.
  --notary-profile NAME   notarytool keychain profile (or set NOTARY_PROFILE).
  --test                  Run swift test before building.
  --skip-whisper          Do not bundle whisper.cpp (faster local iteration).
  --help                  Show this help.

Environment:
  SIGN_IDENTITY, NOTARY_PROFILE, VERSION, BUILD_NUMBER.

Examples:
  ./scripts/build-macos.sh --debug
  ./scripts/build-macos.sh --identity 'Developer ID Application: Name (TEAMID)' --dmg
  ./scripts/build-macos.sh --identity 'Developer ID Application: Name (TEAMID)' \
      --notary-profile lesslimitless-notary --notarize --dmg
EOF
}

while (($#)); do
  case "$1" in
    --debug) CONFIGURATION="debug" ;;
    --release) CONFIGURATION="release" ;;
    --identity) SIGN_IDENTITY="${2:?missing signing identity}"; shift ;;
    --version) VERSION="${2:?missing version}"; shift ;;
    --build) BUILD_NUMBER="${2:?missing build number}"; shift ;;
    --dmg) MAKE_DMG=1 ;;
    --notarize) NOTARIZE=1 ;;
    --notary-profile) NOTARY_PROFILE="${2:?missing profile}"; shift ;;
    --test) RUN_TESTS=1 ;;
    --skip-whisper) SKIP_WHISPER=1 ;;
    --help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

[[ "$(uname -s)" == "Darwin" ]] || { echo "This script must run on macOS." >&2; exit 1; }
command -v swift >/dev/null || { echo "Swift/Xcode Command Line Tools are required." >&2; exit 1; }
command -v pkg-config >/dev/null || { echo "pkg-config is required; install libopus with brew install opus." >&2; exit 1; }
command -v install_name_tool >/dev/null || { echo "Xcode Command Line Tools are required." >&2; exit 1; }
command -v codesign >/dev/null || { echo "codesign is required." >&2; exit 1; }
pkg-config --exists opus || { echo "libopus is required: brew install opus" >&2; exit 1; }
if (( ! SKIP_WHISPER )); then
  command -v brew >/dev/null || { echo "Homebrew is required to bundle whisper.cpp (or pass --skip-whisper)." >&2; exit 1; }
  brew --prefix whisper.cpp >/dev/null 2>&1 || { echo "whisper.cpp is required: brew install whisper.cpp (or pass --skip-whisper)." >&2; exit 1; }
  brew --prefix ggml >/dev/null 2>&1 || { echo "ggml is required: brew install ggml (or pass --skip-whisper)." >&2; exit 1; }
  brew --prefix libomp >/dev/null 2>&1 || { echo "libomp is required: brew install libomp (or pass --skip-whisper)." >&2; exit 1; }
fi

if (( NOTARIZE )); then
  [[ "$SIGN_IDENTITY" != "-" ]] || { echo "Notarization requires a Developer ID identity." >&2; exit 1; }
  [[ -n "$NOTARY_PROFILE" ]] || { echo "--notarize requires --notary-profile or NOTARY_PROFILE." >&2; exit 1; }
  command -v xcrun >/dev/null || { echo "xcrun is required for notarization." >&2; exit 1; }
fi

# Every file rewritten here is signed again below, so that one warning is noise. Errors still show and still fail.
install_name_tool() {
  { command install_name_tool "$@" 2>&1 1>&3 | { grep -v 'will invalidate the code signature' >&2 || true; }; } 3>&1
}

cd "$ROOT"
if (( RUN_TESTS )); then swift test -c "$CONFIGURATION"; fi
swift package resolve
swift build -c "$CONFIGURATION" --product "$EXECUTABLE"
swift build -c "$CONFIGURATION" --product "$CLI"
BIN_DIR="$(swift build -c "$CONFIGURATION" --show-bin-path)"

DIST="$ROOT/dist"
APP="$DIST/$APP_NAME.app"
CONTENTS="$APP/Contents"
FRAMEWORKS="$CONTENTS/Frameworks"
rm -rf "$APP"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources" "$FRAMEWORKS"
cp "$BIN_DIR/$EXECUTABLE" "$CONTENTS/MacOS/$EXECUTABLE"
cp "$BIN_DIR/$CLI" "$CONTENTS/MacOS/$CLI"
cp "$ROOT/Resources/Info.plist" "$CONTENTS/Info.plist"
# Icon Composer bundle -> Assets.car (macOS 26 icon) plus a fallback AppIcon.icns.
xcrun actool "$ROOT/Resources/AppIcon.icon" --compile "$CONTENTS/Resources" \
  --platform macosx --minimum-deployment-target 26.0 --app-icon AppIcon \
  --output-partial-info-plist "$DIST/icon-partial.plist" >/dev/null
rm -f "$DIST/icon-partial.plist"
printf 'APPL????' > "$CONTENTS/PkgInfo"

if [[ -n "$VERSION" ]]; then /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$CONTENTS/Info.plist"; fi
if [[ -n "$BUILD_NUMBER" ]]; then /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$CONTENTS/Info.plist"; fi

OPUS_LIBDIR="$(pkg-config --variable=libdir opus)"
OPUS_DYLIB="$(find "$OPUS_LIBDIR" -maxdepth 1 -type f -name 'libopus*.dylib' -print -quit)"
[[ -n "$OPUS_DYLIB" ]] || { echo "Could not locate libopus dylib in $OPUS_LIBDIR" >&2; exit 1; }
OPUS_NAME="$(basename "$OPUS_DYLIB")"
cp "$OPUS_DYLIB" "$FRAMEWORKS/$OPUS_NAME"

# Make the executable self-contained rather than referring to a Homebrew path.
for binary in "$EXECUTABLE" "$CLI"; do
  while IFS= read -r dependency; do
    [[ "$dependency" == *libopus* ]] || continue
    install_name_tool -change "$dependency" "@executable_path/../Frameworks/$OPUS_NAME" "$CONTENTS/MacOS/$binary"
  done < <(otool -L "$CONTENTS/MacOS/$binary" | awk 'NR > 1 {print $1}')
done
install_name_tool -id "@rpath/$OPUS_NAME" "$FRAMEWORKS/$OPUS_NAME"

SIGN_TARGETS=("$FRAMEWORKS/$OPUS_NAME" "$CONTENTS/MacOS/$CLI")

# Sparkle (in-app updates). ditto keeps the framework's symlinks; nested code is signed inside-out.
SPARKLE="$FRAMEWORKS/Sparkle.framework"
ditto "$BIN_DIR/Sparkle.framework" "$SPARKLE"
install_name_tool -add_rpath "@executable_path/../Frameworks" "$CONTENTS/MacOS/$EXECUTABLE"
SIGN_TARGETS+=("$SPARKLE/Versions/B/XPCServices/Installer.xpc" "$SPARKLE/Versions/B/XPCServices/Downloader.xpc"
  "$SPARKLE/Versions/B/Autoupdate" "$SPARKLE/Versions/B/Updater.app" "$SPARKLE")

if (( ! SKIP_WHISPER )); then
  WHISPER_PREFIX="$(brew --prefix whisper.cpp)"
  GGML_PREFIX="$(brew --prefix ggml)"
  LIBOMP_PREFIX="$(brew --prefix libomp)"
  RESOURCES="$CONTENTS/Resources"

  # Homebrew bumps these sonames (ggml 0.28 shipped libggml.0.dylib, 1.x ships
  # libggml.1.dylib), so find them by pattern instead of hardcoding a version.
  soname() { local match; match=("$1"/$2.[0-9].dylib); [[ -e "${match[0]}" ]] || { echo "error: no $2 dylib in $1" >&2; exit 1; }; echo "${match[0]}"; }
  bundle_dylib() { cp "$(readlink -f "$1")" "$FRAMEWORKS/$(basename "$1")"; }

  cp "$WHISPER_PREFIX/bin/whisper-cli" "$RESOURCES/whisper-cli"
  bundle_dylib "$(soname "$WHISPER_PREFIX/lib" libwhisper)"
  bundle_dylib "$(soname "$GGML_PREFIX/lib" libggml)"
  bundle_dylib "$(soname "$GGML_PREFIX/lib" libggml-base)"
  bundle_dylib "$LIBOMP_PREFIX/lib/libomp.dylib"

  # ggml loads its compute backends (CPU variants, Metal, BLAS) as plugins from
  # the executable's directory; without them whisper-cli finds no backend
  # unless Homebrew's ggml happens to be installed at its original path.
  cp "$GGML_PREFIX"/libexec/*.so "$RESOURCES/"

  # Point every bundled Mach-O at its siblings instead of Homebrew. $2 is the
  # path prefix that reaches Frameworks/ from the file being rewritten.
  rewire() {
    local file="$1" prefix="$2" dep base
    while IFS= read -r dep; do
      base="$(basename "$dep")"
      if [[ -e "$FRAMEWORKS/$base" && "$dep" != "$prefix"* ]]; then
        install_name_tool -change "$dep" "$prefix/$base" "$file"
      fi
    done < <(otool -L "$file" | awk 'NR > 1 {print $1}')
  }

  WHISPER_DYLIBS=()
  for lib in "$FRAMEWORKS"/libwhisper.*.dylib "$FRAMEWORKS"/libggml*.dylib "$FRAMEWORKS"/libomp.dylib; do
    install_name_tool -id "@loader_path/$(basename "$lib")" "$lib"
    WHISPER_DYLIBS+=("$lib")
  done
  for lib in "${WHISPER_DYLIBS[@]}"; do rewire "$lib" "@loader_path"; done
  rewire "$RESOURCES/whisper-cli" "@executable_path/../Frameworks"
  for backend in "$RESOURCES"/*.so; do rewire "$backend" "@loader_path/../Frameworks"; done

  # Fail the build rather than ship a bundle that only works where Homebrew is installed.
  for file in "$RESOURCES/whisper-cli" "$RESOURCES"/*.so "${WHISPER_DYLIBS[@]}"; do
    if otool -L "$file" | awk 'NR > 1 {print $1}' | grep -E '^(/opt/homebrew|/usr/local|@@HOMEBREW|@rpath)'; then
      echo "error: $file still references a non-bundled library (listed above)." >&2; exit 1
    fi
  done

  SIGN_TARGETS+=("${WHISPER_DYLIBS[@]}" "$RESOURCES"/*.so "$RESOURCES/whisper-cli")
fi

if [[ "$SIGN_IDENTITY" == "-" ]]; then
  for target in "${SIGN_TARGETS[@]}"; do codesign --force --preserve-metadata=entitlements --sign - "$target"; done
  codesign --force --entitlements "$ROOT/Resources/LessLimitless.entitlements" --sign - "$APP"
else
  for target in "${SIGN_TARGETS[@]}"; do codesign --force --options runtime --timestamp --preserve-metadata=entitlements --sign "$SIGN_IDENTITY" "$target"; done
  codesign --force --options runtime --timestamp --entitlements "$ROOT/Resources/LessLimitless.entitlements" --sign "$SIGN_IDENTITY" "$APP"
fi
codesign --verify --deep --strict --verbose=2 "$APP"

OUTPUT="$APP"
if (( MAKE_DMG )); then
  DMG="$DIST/Less-Limitless.dmg"
  STAGE="$DIST/dmg-stage"
  rm -rf "$STAGE" "$DMG"
  mkdir -p "$STAGE"
  cp -R "$APP" "$STAGE/"
  ln -s /Applications "$STAGE/Applications"
  hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
  rm -rf "$STAGE"
  # Gatekeeper checks the disk image's own signature when it is opened, not just the app inside.
  if [[ "$SIGN_IDENTITY" != "-" ]]; then
    codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"
    codesign --verify --verbose=2 "$DMG"
  fi
  OUTPUT="$DMG"
fi

if (( NOTARIZE )); then
  xcrun notarytool submit "$OUTPUT" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$OUTPUT"
  xcrun stapler validate "$OUTPUT"
fi

printf '\nBuilt: %s\n' "$OUTPUT"
printf 'Signing identity: %s\n' "$SIGN_IDENTITY"
