#!/bin/sh
# Compila "HDR Lock.app" e gera o dist/HDR-Lock-macos.dmg (arrastar para Aplicações).
# Uso: scripts/pack-macos.sh   (a partir de qualquer pasta)
#
# Assinatura:
# · Com MACOS_SIGN_IDENTITY ("Developer ID Application: Nome (TEAMID)", no keychain):
#   assina a app e o DMG com hardened runtime e timestamp.
# · Com NOTARY_KEY_PATH, NOTARY_KEY_ID e NOTARY_ISSUER_ID (chave da App Store Connect
#   API): notariza na Apple a app (via um zip temporário, que não fica em dist/) e depois
#   o DMG, e agrafa o ticket a cada um.
# · Sem nada disto (build local): assinatura ad-hoc na app e DMG sem assinar; na
#   primeira abertura o Gatekeeper pede «Abrir mesmo assim» (Definições do Sistema →
#   Privacidade e Segurança).
#
# O aspecto da janela do DMG vem de icons/dmg.DS_Store (gerado por scripts/dmg-layout.sh).
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/dist"
APP="$OUT/HDR Lock.app"
mkdir -p "$OUT"

rm -rf "$APP" && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$ROOT/Info.plist" "$APP/Contents/Info.plist"
# Traduções: Resources/<língua>.lproj (inglês por defeito, ver CFBundleDevelopmentRegion).
ditto "$ROOT/Resources" "$APP/Contents/Resources"

# Só Apple Silicon: as APIs de modo de saída que a app usa são das GPUs da Apple.
swiftc -O -swift-version 5 -target arm64-apple-macos13.0 \
  -framework AppKit -framework IOKit -framework ServiceManagement \
  "$ROOT"/Sources/*.swift -o "$APP/Contents/MacOS/HDRLock"

# Ícone .icns a partir do ícone da app (iconutil e sips vêm com o macOS)
ICONSET="$(mktemp -d)/icon.iconset" && mkdir -p "$ICONSET"
SRC="$ROOT/icons/app-icon.png"
for s in 16 32 128 256; do
  sips -z $s $s "$SRC" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$SRC" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
sips -z 512 512 "$SRC" --out "$ICONSET/icon_512x512.png" >/dev/null
cp "$SRC" "$ICONSET/icon_512x512@2x.png"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/icon.icns"
rm -rf "$(dirname "$ICONSET")"

# O notarytool não aceita uma .app solta: a app vai num zip temporário, fora de dist/,
# que só serve para a submissão.
ZIPDIR="$(mktemp -d)"
ZIP="$ZIPDIR/HDR-Lock-macos.zip"
trap 'rm -rf "$ZIPDIR"' EXIT
make_zip() {
  rm -f "$ZIP" && ditto -c -k --keepParent "$APP" "$ZIP"
}

if [ -n "${MACOS_SIGN_IDENTITY:-}" ]; then
  # Um só executável no bundle: assinar o bundle assina-o (sem --deep, que a
  # Apple desaconselha). Hardened runtime e timestamp são obrigatórios para notarizar.
  codesign --force --options runtime --timestamp --sign "$MACOS_SIGN_IDENTITY" "$APP"
  codesign --verify --strict --verbose=2 "$APP"
  echo "assinada com Developer ID"
else
  codesign --force --sign - "$APP" >/dev/null 2>&1 && echo "assinatura ad-hoc aplicada"
fi

# Envia FICHEIRO à Apple e espera. O notarytool sai com 0 mesmo quando a Apple recusa:
# confirma-se o estado.
notarize() {
  RESULT="$(xcrun notarytool submit "$1" --key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" \
    --issuer "$NOTARY_ISSUER_ID" --wait --output-format json)"
  echo "$RESULT"
  case "$RESULT" in
    *'"status":"Accepted"'*) ;;
    *)
      ID="$(printf '%s' "$RESULT" | sed -n 's/.*"id":"\([^"]*\)".*/\1/p')"
      [ -n "$ID" ] && xcrun notarytool log "$ID" --key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" \
        --issuer "$NOTARY_ISSUER_ID" || true
      echo "a notarização de $(basename "$1") falhou"; exit 1
      ;;
  esac
}

NOTARIZE=0
if [ -n "${NOTARY_KEY_PATH:-}" ]; then
  : "${NOTARY_KEY_ID:?falta NOTARY_KEY_ID}" "${NOTARY_ISSUER_ID:?falta NOTARY_ISSUER_ID}"
  [ -n "${MACOS_SIGN_IDENTITY:-}" ] || { echo "notarizar exige MACOS_SIGN_IDENTITY"; exit 1; }
  NOTARIZE=1
  make_zip
  notarize "$ZIP"
  # O ticket fica dentro da app: abre sem rede na primeira vez. O DMG leva-a já agrafada.
  xcrun stapler staple "$APP"
  spctl --assess --type execute --verbose=2 "$APP"
  echo "app notarizada e agrafada"
fi

# DMG: a app, o atalho para Aplicações e o fundo, com a janela do modelo. O nome do
# volume e o caminho do fundo têm de ser os de scripts/dmg-layout.sh (o .DS_Store
# guarda-os). Sem hdiutil/AppleScript no CI: tudo vem da pasta de staging.
DMG="$OUT/HDR-Lock-macos.dmg"
VOLNAME="HDR Lock"
STAGE="$(mktemp -d)/dmg"
mkdir -p "$STAGE/.background"
ditto "$APP" "$STAGE/HDR Lock.app"
ln -s /Applications "$STAGE/Applications"
tiffutil -cathidpicheck "$ROOT/icons/dmg-background.png" "$ROOT/icons/dmg-background@2x.png" \
  -out "$STAGE/.background/background.tiff" >/dev/null 2>&1
cp "$ROOT/icons/dmg.DS_Store" "$STAGE/.DS_Store"
rm -f "$DMG"
# O hdiutil falha de vez em quando com «Resource busy» nos runners do CI: tenta-se de novo.
n=0
until hdiutil create -quiet -srcfolder "$STAGE" -volname "$VOLNAME" -fs HFS+ -format UDZO \
  -imagekey zlib-level=9 "$DMG"; do
  n=$((n + 1)); [ $n -lt 4 ] || { echo "o hdiutil falhou"; exit 1; }
  sleep 5
done
rm -rf "$(dirname "$STAGE")"

if [ -n "${MACOS_SIGN_IDENTITY:-}" ]; then
  codesign --force --timestamp --sign "$MACOS_SIGN_IDENTITY" "$DMG"
  codesign --verify --verbose=2 "$DMG"
  echo "DMG assinado com Developer ID"
fi
if [ "$NOTARIZE" = 1 ]; then
  notarize "$DMG"
  xcrun stapler staple "$DMG"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
  echo "DMG notarizado e agrafado"
fi

echo "pronto: $DMG"
