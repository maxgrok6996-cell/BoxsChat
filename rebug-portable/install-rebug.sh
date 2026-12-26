#!/bin/sh
# install-rebug.sh — instalación de Rebug en un solo comando:
#   curl -fsSL https://raw.githubusercontent.com/maxgrok6996-cell/Vortex/main/install-rebug.sh | bash
# Descarga rebug-portable.tar.gz desde la Release de GitHub, lo extrae y
# ejecuta install-nuestro.sh en el destino.
# Variables: REBUG_TAG (def. v1.1), REBUG_HOME (def. $PWD/rebug-portable),
#            REBUG_URL (URL completa del tarball), REBUG_FORCE=1 redesarga.
set -eu

TAG="${REBUG_TAG:-v1.1}"
URL="${REBUG_URL:-https://github.com/maxgrok6996-cell/Vortex/releases/download/${TAG}/rebug-portable.tar.gz}"
DEST="${1:-${REBUG_HOME:-$PWD/rebug-portable}}"
PARENT="$(dirname "$DEST")"

echo ">>> Rebug desde: $URL"
echo ">>> Destino:      $DEST"

if [ "${REBUG_FORCE:-0}" != "1" ] && [ -x "$DEST/rebug" ] && [ -x "$DEST/ollama/bin/ollama" ]; then
  echo ">>> Ya está instalado en $DEST (usa REBUG_FORCE=1 para redescargar)"
else
  mkdir -p "$PARENT"
  TMP="$PARENT/.rebug-portable.download.tar.gz"
  trap 'rm -f "$TMP"' EXIT
  curl --fail --show-error --location --progress-bar -o "$TMP" "$URL"
  if command -v sha256sum >/dev/null 2>&1; then
    echo ">>> SHA-256 del paquete descargado:"
    sha256sum "$TMP"
  fi
  echo ">>> Extrayendo en $PARENT ..."
  tar -xzf "$TMP" -C "$PARENT"
  rm -f "$TMP"; trap - EXIT
fi

cd "$DEST"
./install-nuestro.sh
cat <<EOF

>>> Rebug instalado en $DEST
Uso:
  cd $DEST
  ./rebug pull llama3.2:3b   # solo la primera vez (modelo pequeño)
  ./rebug run model          # o ./rebug run llama3.2:3b
EOF
