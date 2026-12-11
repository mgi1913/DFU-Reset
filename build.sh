#!/bin/bash
# Construit build/« DFU Reset.app » (SwiftUI) avec macvdmtool (Asahi Linux, version figée + correctifs) embarqué dedans.
set -euo pipefail
cd "$(dirname "$0")"
# Remplacer l'app pendant qu'elle tourne peut la faire planter, et couper une restauration en cours.
if pgrep -x DFUReset >/dev/null; then
  echo "DFU Reset est ouvert : ferme-le avant de recompiler (une restauration est peut-être en cours)." >&2
  exit 1
fi

VERSION=1.2.2
MACVDM_COMMIT=b22ae51eb43a0e1daa21d41616ac899f28e7bf8a
# Sans ça, le binaire exige la version de macOS de la machine qui compile.
export MACOSX_DEPLOYMENT_TARGET=14.0
APP="build/DFU Reset.app/Contents"

if [ ! -d macvdmtool-src ]; then
  git init -q macvdmtool-src
  git -C macvdmtool-src fetch -q --depth 1 https://github.com/AsahiLinux/macvdmtool "$MACVDM_COMMIT"
  git -C macvdmtool-src checkout -q FETCH_HEAD
fi
# Correctifs non fusionnés (appliqués une seule fois) : PR #19 (réponse lente des hôtes M4/M5)
# et PR #20 (utilise le port réellement branché au lieu de toujours RID 0).
for p in macvdmtool-m5.patch macvdmtool-port.patch; do
  git -C macvdmtool-src apply --reverse --check "../$p" 2>/dev/null || git -C macvdmtool-src apply "../$p"
done
# Masque les dépréciations du code amont (kIOMasterPortDefault), pas les autres warnings.
make -B -C macvdmtool-src CPPFLAGS=-Wno-deprecated-declarations

mkdir -p "$APP/MacOS" "$APP/Resources"
cp macvdmtool-src/macvdmtool "$APP/MacOS/"
cp AppIcon.icns "$APP/Resources/"
cp macvdmtool-src/LICENSE "$APP/Resources/macvdmtool-LICENSE.txt"  # Apache-2.0 : la licence accompagne le binaire
swiftc -O -parse-as-library -target arm64-apple-macos14.0 DFUReset.swift -o "$APP/MacOS/DFUReset"
cat > "$APP/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>DFUReset</string>
  <key>CFBundleIdentifier</key><string>local.dfureset</string>
  <key>CFBundleName</key><string>DFU Reset</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
EOF
# Signature ad hoc de tout le paquet (sinon une app téléchargée est déclarée « endommagée »).
codesign --force --deep --sign - "build/DFU Reset.app"
touch "build/DFU Reset.app"  # rafraîchit l'icône dans le Finder

"$APP/MacOS/DFUReset" --selftest

# DMG à joindre à la release GitHub : à l'ouverture, une fenêtre avec fond (dmg-fond.tiff, 660×400) où glisser l'app
# sur le raccourci Applications. dmg-DS_Store contient cette mise en page, enregistrée une fois par le Finder
# (fenêtre 660×428, icônes 112 px à 165,205 et 495,205) : à refaire si le nom du volume, de l'app ou du fond change.
DMG="build/DFU-Reset-$VERSION.dmg"
rm -rf build/dmg "$DMG"
mkdir -p build/dmg/.background
cp -R "build/DFU Reset.app" build/dmg/
cp dmg-fond.tiff build/dmg/.background/fond.tiff
cp dmg-DS_Store build/dmg/.DS_Store
ln -s /Applications build/dmg/Applications
hdiutil create -quiet -volname "DFU Reset" -srcfolder build/dmg -format UDZO "$DMG"
rm -rf build/dmg
echo "Prêt : open \"build/DFU Reset.app\"  —  release : $DMG"
