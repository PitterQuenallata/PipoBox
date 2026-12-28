#!/bin/sh
# Compila y arma build/PipoBox.app
set -e
cd "$(dirname "$0")"
MOTOR=../../engine
[ -f "$MOTOR/build/CMakeCache.txt" ] || cmake -S "$MOTOR" -B "$MOTOR/build"
cmake --build "$MOTOR/build" --target pipobox_engine -j 8
swift build -c release -j 8
APP="${APP:-build/PipoBox.app}"
BIN="$APP/Contents/MacOS/PipoBox"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp .build/release/PipoBox "$BIN"
cp "$MOTOR/build/libPipoBoxEngine.dylib" "$APP/Contents/Frameworks/"
cp Resources/Info.plist "$APP/Contents/"
cp Resources/PipoBox.icns "$APP/Contents/Resources/"
# Fuera el rpath a engine/build: la app usa el dylib que lleva adentro.
otool -l "$BIN" | sed -n 's/^ *path \(.*\/engine\/build\) (offset.*/\1/p' | while IFS= read -r r; do install_name_tool -delete_rpath "$r" "$BIN"; done
codesign --force -s "${FIRMA:--}" "$APP/Contents/Frameworks/libPipoBoxEngine.dylib"
codesign --force -s "${FIRMA:--}" "$APP"
echo "Listo: $PWD/$APP"
