#!/usr/bin/env bash
# Build the native macOS launcher T850Launcher.app (SwiftUI, arm64, macOS 14)
# with swiftc from the same Xcode/SDK as the other macOS scripts. The app
# bundle gets its Info.plist, the shared scene catalog (scripts/scenes.json),
# an AppIcon.icns generated from Resources/logo.png with sips + iconutil, and
# an ad-hoc signature. No third-party code and no Python in the app.
#
# Usage: BuildMacLauncher.sh [--output PATH] [--configuration Release]
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=ci_env.sh
source "${SCRIPT_DIR}/ci_env.sh"

CONFIG="Release"
OUTPUT="${SOURCE_ROOT}/bin/macOS/Launcher/T850Launcher.app"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --output)
      [[ -n "${2:-}" ]] || t850_die "--output must not be empty."
      OUTPUT="$2"; shift 2 ;;
    --configuration|--config) CONFIG="$2"; shift 2 ;;
    -h|--help)
      cat <<'USAGE'
Usage: BuildMacLauncher.sh [options]
  --output PATH             Output .app bundle (default T850/bin/macOS/Launcher/T850Launcher.app)
  --configuration NAME      Release (default) or Debug
USAGE
      exit 0
      ;;
    *) t850_die "Unknown option: $1" ;;
  esac
done
[[ "${CONFIG}" == "Release" || "${CONFIG}" == "Debug" ]] || t850_die "Unsupported configuration '${CONFIG}'; expected Release or Debug."
[[ -n "${OUTPUT}" ]] || t850_die "--output must not be empty."
[[ "${OUTPUT}" != "/" ]] || t850_die "--output must not be / (root): refusing to replace /Contents."
[[ "${OUTPUT}" = /* ]] || OUTPUT="${SOURCE_ROOT}/${OUTPUT}"

t850_require_tools xcrun iconutil sips plutil codesign vtool
t850_select_xcode
SDK_PATH="$(xcrun --sdk macosx --show-sdk-path)"
SWIFTC="$(xcrun --find swiftc)"
t850_require_tools "${SWIFTC}" || true

SOURCE_DIR="${SOURCE_ROOT}/macos/launcher"
CATALOG="${SOURCE_ROOT}/scripts/scenes.json"
ICON_SOURCE="${SOURCE_ROOT}/Resources/logo.png"
DEPLOY="${T850_MACOS_DEPLOYMENT_TARGET}"
[[ -f "${SOURCE_DIR}/Info.plist" ]] || t850_die "Missing ${SOURCE_DIR}/Info.plist"
[[ -f "${CATALOG}" ]] || t850_die "Missing shared scene catalog: ${CATALOG}"
[[ -f "${ICON_SOURCE}" ]] || t850_die "Missing launcher icon source: ${ICON_SOURCE}"

SWIFT_SOURCES=()
while IFS= read -r source; do
  SWIFT_SOURCES+=("${source}")
done < <(find "${SOURCE_DIR}" -maxdepth 1 -name '*.swift' -type f | LC_ALL=C sort)
[[ "${#SWIFT_SOURCES[@]}" -gt 0 ]] || t850_die "No Swift sources found in ${SOURCE_DIR}."

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/t850-mac-launcher.XXXXXX")"
cleanup() {
  rm -rf "${WORK_DIR}"
}
trap cleanup EXIT

# Generate AppIcon.icns from the existing 1024x1024 logo.png (no third-party tooling).
ICONSET="${WORK_DIR}/AppIcon.iconset"
mkdir -p "${ICONSET}"
for spec in "16:16x16" "32:16x16@2x" "32:32x32" "64:32x32@2x" "128:128x128" "256:128x128@2x" "256:256x256" "512:256x256@2x" "512:512x512" "1024:512x512@2x"; do
  size="${spec%%:*}"
  name="${spec#*:}"
  sips -z "${size}" "${size}" "${ICON_SOURCE}" --out "${ICONSET}/icon_${name}.png" >/dev/null
done
iconutil -c icns "${ICONSET}" -o "${WORK_DIR}/AppIcon.icns"

STAGE="${WORK_DIR}/T850Launcher.app"
mkdir -p "${STAGE}/Contents/MacOS" "${STAGE}/Contents/Resources"
cp "${SOURCE_DIR}/Info.plist" "${STAGE}/Contents/Info.plist"
cp "${CATALOG}" "${STAGE}/Contents/Resources/scenes.json"
cp "${WORK_DIR}/AppIcon.icns" "${STAGE}/Contents/Resources/AppIcon.icns"

OPT_FLAG="-O"
if [[ "${CONFIG}" == "Debug" ]]; then
  OPT_FLAG="-Onone"
fi
t850_log "swiftc  $("${SWIFTC}" --version 2>&1 | head -1)"
t850_log "target  arm64-apple-macos${DEPLOY} (${CONFIG}), SDK ${SDK_PATH}"
"${SWIFTC}" \
  -swift-version 5 \
  -sdk "${SDK_PATH}" \
  -target "arm64-apple-macos${DEPLOY}" \
  ${OPT_FLAG} \
  -framework SwiftUI -framework AppKit \
  -o "${STAGE}/Contents/MacOS/T850Launcher" \
  "${SWIFT_SOURCES[@]}"

plutil -lint "${STAGE}/Contents/Info.plist" >/dev/null || t850_die "Info.plist failed plutil -lint."
chmod 755 "${STAGE}/Contents/MacOS/T850Launcher"
codesign --force --deep --sign - "${STAGE}" >/dev/null
codesign --verify --deep --strict "${STAGE}" || t850_die "codesign verification failed for T850Launcher.app."

BUILD_INFO="$(vtool -show-build "${STAGE}/Contents/MacOS/T850Launcher")"
PLATFORM="$(printf '%s\n' "${BUILD_INFO}" | awk '/platform /{print $2}' | sort -u | tr '\n' ' ')"
[[ "${PLATFORM}" == "MACOS " ]] || t850_die "T850Launcher is not built for platform MACOS (${PLATFORM})."
MINOS="$(printf '%s\n' "${BUILD_INFO}" | awk '/minos /{print $2}' | sort -u | tr '\n' ' ')"
[[ "${MINOS}" == "${DEPLOY} " ]] || t850_die "T850Launcher has minos '${MINOS}', expected ${DEPLOY}."

mkdir -p "$(dirname -- "${OUTPUT}")"
if [[ -e "${OUTPUT}" ]]; then
  [[ -d "${OUTPUT}" ]] || t850_die "Output exists and is not a directory: ${OUTPUT}"
  EXPECTED_BUNDLE_ID="$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "${SOURCE_ROOT}/macos/launcher/Info.plist" 2>/dev/null || true)"
  [[ -n "${EXPECTED_BUNDLE_ID}" ]] || t850_die "Cannot read CFBundleIdentifier from ${SOURCE_ROOT}/macos/launcher/Info.plist."
  EXISTING_PLIST="${OUTPUT}/Contents/Info.plist"
  [[ -f "${EXISTING_PLIST}" ]] || \
    t850_die "--output ${OUTPUT}: refusing to replace the Contents of existing output: no bundle Info.plist at ${EXISTING_PLIST}."
  EXISTING_BUNDLE_ID="$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "${EXISTING_PLIST}" 2>/dev/null || true)"
  if [[ "${EXISTING_BUNDLE_ID}" != "${EXPECTED_BUNDLE_ID}" ]]; then
    t850_die "--output ${OUTPUT}: refusing to replace the Contents of existing output: bundle id '${EXISTING_BUNDLE_ID:-<missing>}' is not '${EXPECTED_BUNDLE_ID}'."
  fi
  # Replace only Contents/ inside the output bundle (files beside Contents/
  # in an existing output folder survive).
  t850_remove_dir "${OUTPUT}/Contents"
fi
mkdir -p "${OUTPUT}"
cp -R "${STAGE}/Contents" "${OUTPUT}/Contents"
xattr -cr "${OUTPUT}" 2>/dev/null || true
codesign --verify --deep --strict "${OUTPUT}" || t850_die "codesign verification failed for ${OUTPUT}."
t850_log "Built ${OUTPUT} ($(du -sh "${OUTPUT}" | awk '{print $1}'))"
