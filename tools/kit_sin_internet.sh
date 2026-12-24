#!/bin/bash
# Arma HengeSinInternet_<versión>.zip: compilar.sh, el código de este commit y LEEME.txt, para compilar en una Mac sin
# internet que ya compiló Henge antes como runner. Uso: tools/kit_sin_internet.sh [carpeta de salida]
set -euo pipefail
cd "$(dirname "$0")/.."
V=$(python3 -c "import plistlib;print(plistlib.load(open('ios/Henge/Info.plist','rb'))['CFBundleShortVersionString'])")
OUT=${1:-.}/HengeSinInternet_$V
rm -rf "$OUT" "$OUT.zip"; mkdir -p "$OUT"
git archive --format=zip -9 -o "$OUT/Henge_$V.zip" HEAD
cp tools/compilar_sin_internet.sh "$OUT/compilar.sh"
cat > "$OUT/LEEME.txt" <<T
Henge $V, para compilar sin internet ($(git rev-parse --short HEAD))

1. Copia esta carpeta a la Mac en ~/HengeSinInternet (no dentro de actions-runner).
2. En Terminal:  cd ~/HengeSinInternet  y luego  zsh compilar.sh
3. Al terminar, Henge_$V.ipa queda en el Escritorio. Pásalo al iPad por AirDrop.

Necesita que esa Mac ya haya compilado Henge antes como runner, con internet: de ahí toma las librerías de Husk,
el ícono y lo ya compilado. No lo corras mientras el runner esté compilando.
T
(cd "$(dirname "$OUT")" && zip -qr -X "$(basename "$OUT").zip" "$(basename "$OUT")")
rm -rf "$OUT"
ls -la "$OUT.zip"
