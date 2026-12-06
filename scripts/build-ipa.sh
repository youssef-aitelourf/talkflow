#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${ROOT_DIR}/build"
DERIVED_DATA_DIR="${BUILD_DIR}/DerivedData"
PAYLOAD_DIR="${BUILD_DIR}/Payload"
IPA_PATH="${BUILD_DIR}/TalkFlow.ipa"

cd "${ROOT_DIR}"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "Erreur : xcodegen n'est pas installé (brew install xcodegen)." >&2
  exit 1
fi

if ! command -v xcodebuild >/dev/null 2>&1 || ! xcodebuild -version >/dev/null 2>&1; then
  echo "Erreur : Xcode.app complet est requis pour compiler l'IPA en local." >&2
  echo "Astuce : pousse le repo sur GitHub pour générer TalkFlow.ipa automatiquement via GitHub Actions." >&2
  exit 1
fi

echo "==> Génération de TalkFlow.xcodeproj via XcodeGen..."
xcodegen generate --spec project.yml

echo "==> Nettoyage du dossier build/..."
rm -rf "${BUILD_DIR}"
mkdir -p "${PAYLOAD_DIR}"

echo "==> Compilation Release pour iOS (non signé pour SideStore)..."
VERSION_FLAGS=()
if [[ -n "${APP_VERSION:-}" ]]; then
  VERSION_FLAGS+=(MARKETING_VERSION="${APP_VERSION}")
fi
if [[ -n "${BUILD_NUMBER:-}" ]]; then
  VERSION_FLAGS+=(CURRENT_PROJECT_VERSION="${BUILD_NUMBER}")
fi

xcodebuild \
  -project TalkFlow.xcodeproj \
  -scheme TalkFlow \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -derivedDataPath "${DERIVED_DATA_DIR}" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  AD_HOC_CODE_SIGNING_ALLOWED=YES \
  ${VERSION_FLAGS[@]+"${VERSION_FLAGS[@]}"} \
  build

APP_PATH="${DERIVED_DATA_DIR}/Build/Products/Release-iphoneos/TalkFlow.app"
if [[ ! -d "${APP_PATH}" ]]; then
  echo "Erreur : bundle introuvable à ${APP_PATH}" >&2
  exit 1
fi

echo "==> Packaging de ${IPA_PATH}..."
cp -R "${APP_PATH}" "${PAYLOAD_DIR}/TalkFlow.app"

echo "==> Ad-hoc fakesign inside-out (PlugIns puis App pour compatibilité SideStore/iLoader)..."
if [[ -d "${PAYLOAD_DIR}/TalkFlow.app/PlugIns" ]]; then
  find "${PAYLOAD_DIR}/TalkFlow.app/PlugIns" -maxdepth 1 -name "*.appex" -exec \
    codesign --force --sign "-" --timestamp=none {} +
fi
codesign --force --sign "-" --timestamp=none "${PAYLOAD_DIR}/TalkFlow.app"

(
  cd "${BUILD_DIR}"
  zip -qry "${IPA_PATH}" Payload
)

rm -rf "${PAYLOAD_DIR}"

echo "Terminé ! IPA prêt pour SideStore : ${IPA_PATH}"
ls -lh "${IPA_PATH}"
