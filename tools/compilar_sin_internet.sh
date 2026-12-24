#!/bin/zsh
# compilar.sh: compila Henge en esta Mac SIN internet, con lo que el runner "henge" ya tiene descargado y compilado
# (las librerías de Husk, el ícono, y las cachés de ccache y de Xcode). Va en un .zip junto con el código (Henge_*.zip);
# tools/kit_sin_internet.sh arma ese .zip.
#   zsh compilar.sh            compila y deja Henge_<versión>.ipa en el Escritorio
#   zsh compilar.sh --forzar   aunque el runner parezca ocupado
set -e
setopt null_glob
HERE=${0:A:h}
KEEP=$HOME/Library/Caches/henge-build
falla() { print -P "%F{red}✗%f $*" >&2; exit 1; }
paso() { print -P "%F{blue}==>%f $*  %F{8}($(date +%H:%M:%S))%f"; }
INICIO=$SECONDS

WS=$(cat $KEEP/workspace.txt 2>/dev/null) ||
    falla "No encuentro lo que guarda el runner ($KEEP/workspace.txt). Hace falta una compilación con internet en esta Mac primero."
RUN=$WS/henge-ipa
[[ -d $RUN/Husk/build/ios-arm64/sysroot ]] || falla "La carpeta del runner no tiene las librerías de Husk ya compiladas ($RUN/Husk)."
if [[ $1 != --forzar ]] && pgrep -qf Runner.Worker; then
    falla "El runner está compilando ahora mismo y escribiría en los mismos archivos. Espera a que termine, o usa: zsh compilar.sh --forzar"
fi
export PATH=/opt/homebrew/bin:/usr/local/bin:$HOME/.cargo/bin:$PATH
for t in xcodebuild xcodegen git; do command -v $t >/dev/null || falla "Falta $t en esta Mac."; done
command -v ccache >/dev/null || print "  (sin ccache: compilará todo desde cero, tardará más)"
FUENTE=($HERE/Henge_*.zip)
(( $#FUENTE )) || falla "No está el código (Henge_….zip) junto a este script."
FUENTE=$FUENTE[-1]

# El código, en la misma forma relativa que en el runner (henge-ipa/Henge), para que ccache aproveche lo que él compiló.
SRC=$HERE/henge-ipa/Henge
paso "Preparando el código de ${FUENTE:t}"
rm -rf $SRC; mkdir -p $SRC
ditto -x -k $FUENTE $SRC
# Un repositorio de un solo commit: package_ipa.sh reconoce el ícono por el contenido de sus carpetas en git.
git -C $SRC init -q && git -C $SRC add -A && git -C $SRC -c user.name=Henge -c user.email=henge@localhost commit -qm "${FUENTE:t:r}"

export HUSK=$RUN/Husk IOS_DEPS=$RUN/Husk/build/ios-arm64/sysroot HENGE_ICON_CACHE=$RUN/icons
export CCACHE_DIR=$KEEP/ccache CCACHE_BASEDIR=$HERE CCACHE_NOHASHDIR=1 CCACHE_MAXSIZE=5G
export CCACHE_SLOPPINESS=time_macros,include_file_mtime,include_file_ctime
export HENGE_DERIVED_DATA=$KEEP/DerivedData-sin-internet HENGE_XCODE_CAS=$KEEP/xcode-cas
mkdir -p $HERE/salida
export HENGE_IPA_OUT=$HERE/salida/Henge.ipa
rm -f $HENGE_IPA_OUT
cd $SRC
command -v ccache >/dev/null && ccache -z >/dev/null

paso "1/4 Librerías de Husk";              zsh ios/scripts/fetch_deps.sh
paso "2/4 Instalador";                      zsh tools/build_ios_restore.sh
paso "3/4 Motor";                           make ios-lib
paso "4/4 App con Xcode (lo más tardado)";  zsh ios/scripts/package_ipa.sh

[[ -s $HENGE_IPA_OUT ]] || falla "No salió el IPA. Revisa los errores de arriba y mándale captura a Claude."
V=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' ios/Henge/Info.plist)
cp $HENGE_IPA_OUT ~/Desktop/Henge_$V.ipa
command -v ccache >/dev/null && ccache -s | grep -iE "^ *(hits|misses)|cacheable" | head -4
print -P "%F{green}✓%f Listo en $(( (SECONDS - INICIO) / 60 )) min: Henge_$V.ipa está en el Escritorio. Pásalo al iPad por AirDrop."
