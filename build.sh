#!/bin/bash
# Breathy'yi derler, .app paketini oluşturur, imzalar, ~/Applications'a kurar ve başlatır.
#
#   ./build.sh               derle + kur + başlat
#   ./build.sh --no-run      sadece derle ve build/Breathy.app oluştur
#   ./build.sh --universal   Apple Silicon + Intel (başka Mac'e taşımak için)
#   ./build.sh --dev-tools   geliştirici modlarıyla (--report, --snapshot); asla yayınlanmaz
#
# İmza: scripts/setup-signing.sh ile oluşturulan "Breathy Local Signing" sertifikası varsa
# onunla imzalar (macOS, Tam Disk Erişimi iznini derlemeler arasında hatırlar).
# Yoksa geçici (ad-hoc) imza kullanır.
# "--options runtime" (Hardened Runtime): başka bir program bu derlemenin içine kod yükleyemez.
# MIN_BUILD: imzadaki kimlik kuralı yalnızca bu derlemeyi ve sonrasını kapsar. macOS izni bu kuralla
# saklar; izin yenilendiğinde daha eski kopyalar onu kullanamaz. Yalnızca izin kullanan bir koruma
# eklendiğinde yükseltilir (o zaman herkesin izni bir kez yenilemesi gerekir), asla düşürülmez.
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Breathy"
SIGN_ID="${BREATHY_SIGN_ID:-Breathy Local Signing}"
MIN_BUILD=20
APP_DIR="build/${APP_NAME}.app"
INSTALL_DIR="$HOME/Applications"
RUN=1
UNIVERSAL=0
FLAGS=()
for arg in "$@"; do
  case "$arg" in
    --no-run) RUN=0 ;;
    --universal) UNIVERSAL=1 ;;
    --dev-tools) FLAGS=(-Xswiftc -DBREATHY_DEV_TOOLS) ;;
    *) echo "Bilinmeyen seçenek: $arg" >&2; exit 2 ;;
  esac
done

if [[ $UNIVERSAL -eq 1 ]]; then
  echo "▸ Derleniyor (release, Apple Silicon + Intel)…"
  mkdir -p build
  # Yeni SwiftPM iki mimariyi aynı klasöre derleyebiliyor: ilk derlemenin çıktısı ikincisinden önce kopyalanır.
  swift build -c release --arch arm64 ${FLAGS[@]+"${FLAGS[@]}"}
  cp "$(swift build -c release --arch arm64 --show-bin-path)/${APP_NAME}" "build/${APP_NAME}-arm64"
  swift build -c release --arch x86_64 ${FLAGS[@]+"${FLAGS[@]}"}
  cp "$(swift build -c release --arch x86_64 --show-bin-path)/${APP_NAME}" "build/${APP_NAME}-x86_64"
  for arch in arm64 x86_64; do
    [[ "$(lipo -archs "build/${APP_NAME}-${arch}")" == "$arch" ]] || { echo "✗ ${arch} derlemesi beklenen mimaride değil" >&2; exit 1; }
  done
  BIN="build/${APP_NAME}-universal"
  lipo -create "build/${APP_NAME}-arm64" "build/${APP_NAME}-x86_64" -output "$BIN"
else
  echo "▸ Derleniyor (release)…"
  swift build -c release --arch arm64 ${FLAGS[@]+"${FLAGS[@]}"}
  BIN="$(swift build -c release --arch arm64 --show-bin-path)/${APP_NAME}"
fi

echo "▸ Paket oluşturuluyor: ${APP_DIR}"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BIN" "$APP_DIR/Contents/MacOS/${APP_NAME}"
cp Resources/Info.plist "$APP_DIR/Contents/Info.plist"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP_DIR/Contents/Resources/"

if security find-identity -p codesigning 2>/dev/null | grep -q "\"${SIGN_ID}\""; then
  echo "▸ İmzalanıyor: ${SIGN_ID}"
  BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Resources/Info.plist)"
  LEAF="$(security find-certificate -c "$SIGN_ID" -Z | awk '/SHA-1/{print $3; exit}')"
  [[ "$BUILD" =~ ^[0-9]+$ && "$BUILD" -ge "$MIN_BUILD" ]] || { echo "✗ Derleme numarası en az ${MIN_BUILD} olmalı: ${BUILD}" >&2; exit 1; }
  [[ "$LEAF" =~ ^[0-9A-Fa-f]{40}$ ]] || { echo "✗ '${SIGN_ID}' sertifikasının parmak izi okunamadı" >&2; exit 1; }
  RULE="identifier \"com.breathy.app\" and certificate leaf = H\"${LEAF}\" and info[CFBundleVersion] >= \"${MIN_BUILD}\""
  codesign --force --options runtime -r="designated => ${RULE}" --sign "$SIGN_ID" "$APP_DIR"
  codesign --verify --strict -R="$RULE" "$APP_DIR"
else
  echo "⚠︎ '${SIGN_ID}' sertifikası yok; geçici (ad-hoc) imza kullanılıyor."
  echo "  Tam Disk Erişimi her derlemede sıfırlanır. Düzeltmek için: scripts/setup-signing.sh"
  codesign --force --options runtime --sign - "$APP_DIR"
fi

if [[ $RUN -eq 0 ]]; then
  echo "✓ Hazır: ${APP_DIR}"
  exit 0
fi

echo "▸ Kuruluyor: ${INSTALL_DIR}/${APP_NAME}.app"
pkill -x "$APP_NAME" 2>/dev/null && sleep 0.5 || true
mkdir -p "$INSTALL_DIR"
rm -rf "${INSTALL_DIR:?}/${APP_NAME}.app"
cp -R "$APP_DIR" "$INSTALL_DIR/"
open "${INSTALL_DIR}/${APP_NAME}.app"
echo "✓ Breathy çalışıyor — sağ üstteki rüzgâr simgesine bak."
