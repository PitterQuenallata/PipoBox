#!/bin/bash
# Arma en macOS el instalador de Windows: motor (clang-cl + SDK de Microsoft), app WPF e instalador NSIS.
# Hace falta: brew install llvm lld cmake makensis · .NET SDK 10 · cargo install xwin --locked (solo la primera vez).
set -euo pipefail
AQUI="$(cd "$(dirname "$0")" && pwd)"
RAIZ="$(cd "$AQUI/../.." && pwd)"
export PB_LLVM="${PB_LLVM:-$(brew --prefix llvm)/bin}"
export PATH="$PATH:$PB_LLVM:$HOME/.cargo/bin"
export DOTNET_CLI_TELEMETRY_OPTOUT=1
DOTNET="$(command -v dotnet || echo "$HOME/.dotnet/dotnet")"
SDK="$AQUI/.sdk"
SALIDA="$AQUI/build"
APP="$SALIDA/app"

# 1. SDK y runtime de C de Microsoft (acepta su licencia).
if [ ! -d "$SDK/crt" ]; then
  xwin --accept-license --arch x86_64 --cache-dir "$SALIDA/xwin-cache" splat --output "$SDK"
  rm -rf "$SALIDA/xwin-cache"
fi

# 2. Motor.
MOTOR="$RAIZ/engine/build-win"
JUCE="$RAIZ/engine/build/_deps/juce-src" # si ya lo bajó la compilación de Mac, se reusa
cmake -S "$RAIZ/engine" -B "$MOTOR" -DCMAKE_TOOLCHAIN_FILE="$RAIZ/engine/windows-x64.cmake" -DCMAKE_BUILD_TYPE=Release \
  $([ -d "$JUCE" ] && echo "-DFETCHCONTENT_SOURCE_DIR_JUCE=$JUCE")
cmake --build "$MOTOR" --target pipobox_engine -j "$(sysctl -n hw.ncpu)"

# 3. App, con su .NET incluido.
rm -rf "$APP"
"$DOTNET" publish "$AQUI/PipoBox/PipoBox.csproj" -c Release -r win-x64 --self-contained -p:DebugType=none -o "$APP" --nologo -v q
cp "$MOTOR/PipoBoxEngine.dll" "$APP/"

# 4. Instalador.
LISTA="$SALIDA/desinstalar.nsh"
(cd "$APP" && find . -type f | sed 's#^\./##; s#/#\\#g; s#.*#Delete "$INSTDIR\\&"#') > "$LISTA"
(cd "$APP" && find . -mindepth 1 -type d | sort -r | sed 's#^\./##; s#/#\\#g; s#.*#RMDir "$INSTDIR\\&"#') >> "$LISTA"
makensis -V2 -INPUTCHARSET UTF8 -DAPP="$APP" -DLISTA="$LISTA" -DICONO="$AQUI/PipoBox/App/PipoBox.ico" \
  -DSALIDA="$SALIDA/PipoBox-Instalador.exe" "$AQUI/instalador.nsi"
ls -lh "$SALIDA/PipoBox-Instalador.exe"
