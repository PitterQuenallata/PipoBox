#!/bin/sh
# Arma build/PipoBox.dmg: la app y un atajo a Aplicaciones. Sin notarizar (hace falta una cuenta de Apple).
set -e
cd "$(dirname "$0")"
./empaquetar.sh
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
cp -R build/PipoBox.app "$TMP/"
ln -s /Applications "$TMP/Applications"
hdiutil create -volname PipoBox -srcfolder "$TMP" -format UDZO -ov build/PipoBox.dmg >/dev/null
echo "Listo: $PWD/build/PipoBox.dmg"
