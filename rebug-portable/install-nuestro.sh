#!/usr/bin/env bash
# install-nuestro.sh — versión portable (respaldo). La instalación
# principal ahora es de sistema: ./install-sistema.sh (rebug/ollama en
# PATH desde cualquier carpeta). Este script queda para quien quiera
# el modo carpeta sin tocar /usr/local.
# Diferencias con el instalador oficial (install.sh):
#   * Sin sudo, sin /usr/local, sin systemd, sin instalar drivers de GPU.
#   * Descarga y descomprime en ./ollama (local, borrable con `rm -rf ollama`).
#   * Genera config.env con ajustes de velocidad según CPU/RAM detectadas.
#   * Deja listo ./rebug (chat rápido con herramientas) y ./agente.py.
# Solo Linux; en macOS sigue haciendo falta el instalador oficial (paquete .app).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEST="$ROOT/ollama"
BIN="$DEST/bin/ollama"

status() { echo ">>> $*"; }
error() { echo "ERROR: $*" >&2; exit 1; }

[ "$(uname -s)" = "Linux" ] || error "Esta versión nuestra es para Linux. En macOS usa el install.sh oficial."
ARCH="$(uname -m)"
case "$ARCH" in
  x86_64) ARCH="amd64" ;;
  aarch64|arm64) ARCH="arm64" ;;
  *) error "Arquitectura no soportada: $ARCH" ;;
esac

available() { command -v "$1" >/dev/null 2>&1; }

# Igual que download_and_extract() del script oficial, pero sin $SUDO.
download_and_extract() {
  local url_base="$1" dest_dir="$2" filename="$3"
  if curl --fail --silent --head --location "${url_base}/${filename}.tar.zst" >/dev/null 2>&1; then
    available zstd || error "Falta zstd para descomprimir (sudo apt-get install zstd)."
    status "Descargando ${filename}.tar.zst"
    curl --fail --show-error --location --progress-bar "${url_base}/${filename}.tar.zst" \
      | zstd -d | tar -xf - -C "${dest_dir}"
  else
    status "Descargando ${filename}.tgz"
    curl --fail --show-error --location --progress-bar "${url_base}/${filename}.tgz" \
      | tar -xzf - -C "${dest_dir}"
  fi
}

# El portable v1.0 traía symlinks rotos (p. ej. libllama.so.1 ->
# rebug-portable/libllama.so.1.2.0): llama-server moría con exit 127
# aunque ollama/bin/ollama existiera y se saltara la descarga.
# Reparar cualquier enlace roto apuntándolo al basename en su carpeta.
fix_broken_symlinks() {
  local dir="$1" link target fixed pass
  [ -d "$dir" ] || return 0
  for pass in 1 2 3; do
    while IFS= read -r link; do
      target="$(readlink "$link" || true)"
      fixed="$(basename "$target")"
      if [ -e "$(dirname "$link")/$fixed" ]; then
        ln -sfn "$fixed" "$link"
        status "Reparado enlace roto: $link -> $fixed"
      fi
    done < <(find "$dir" -type l ! -exec test -e {} \; -print 2>/dev/null || true)
  done
}

for tool in curl tar; do available "$tool" || error "Falta $tool"; done

if [ -x "$BIN" ]; then
  status "Ollama ya está descomprimido en $DEST (salto la descarga)"
else
  mkdir -p "$DEST"
  download_and_extract "https://ollama.com/download" "$DEST" "ollama-linux-${ARCH}"
fi
fix_broken_symlinks "$DEST"
if [ -x "$DEST/lib/ollama/llama-server" ] && command -v ldd >/dev/null 2>&1; then
  if ldd "$DEST/lib/ollama/llama-server" 2>/dev/null | grep -q "not found"; then
    error "llama-server sigue sin librerías (ldd: not found). Borra ollama/ y ejecuta de nuevo para descargar el paquete oficial."
  fi
fi

# --- Ajuste rápido según esta máquina -------------------------------------
CORES="$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)"
MEM_GB=8
if [ -r /proc/meminfo ]; then
  MEM_GB="$(( $(awk '/MemTotal/{print $2}' /proc/meminfo) / 1024 / 1024 ))"
fi

PARALLEL=1; LOADED=1; CTX=4096; KV="q4_0"
[ "$CORES" -ge 8 ]  && PARALLEL=2
[ "$CORES" -ge 16 ] && PARALLEL=4
if [ "$MEM_GB" -ge 12 ]; then LOADED=2; fi
if [ "$MEM_GB" -lt 8 ];  then CTX=2048; KV="q4_0"; fi

cat > "$ROOT/config.env" <<EOF
# Generado por install-nuestro.sh (${CORES} cores, ${MEM_GB} GiB RAM). Edítalo a mano cuando quieras.
OLLAMA_HOST=127.0.0.1:11434
OLLAMA_MODELS="\$REBUG_ROOT/models"
OLLAMA_KEEP_ALIVE=24h
OLLAMA_MAX_LOADED_MODELS=$LOADED
OLLAMA_NUM_PARALLEL=$PARALLEL
OLLAMA_FLASH_ATTENTION=1
OLLAMA_KV_CACHE_TYPE=$KV
OLLAMA_CONTEXT_LENGTH=$CTX
OLLAMA_THREADS=$CORES
REBUG_MODO=normal
EOF

mkdir -p "$ROOT/models"
[ -f "$ROOT/rebug" ] && chmod +x "$ROOT/rebug"
[ -f "$ROOT/agente.py" ] && chmod +x "$ROOT/agente.py"
if [ ! -f "$ROOT/prompt.txt" ] && [ -f "$ROOT/agente.py" ] && command -v python3 >/dev/null 2>&1; then
  python3 "$ROOT/agente.py" --prompt-default > "$ROOT/prompt.txt" || true
fi

status "Listo. Binario: $BIN"
"$BIN" --version 2>&1 | grep -i version || true
cat <<USAGE
Uso:
  ./rebug run <modelo> [prompt]     # chat rápido CON herramientas y permiso permanente; también vale ./rebug run model (sin modelo: llama3.2:3b)
  ./rebug high <modelo> [prompt]    # modos: fast|normal|high|xhigh|max (./rebug fast = 1B rápido; o run --modo high)
  ./rebug agente <modelo> [flags]   # lo mismo, con flags de agente.py (--workspace, --confirmar...)
  ./rebug prompt                    # editar la descripción por defecto del bot (prompt.txt)
  ./rebug command                   # ver todos los comandos disponibles (comandos.txt)
  ./rebug chat <modelo>             # ollama run puro, sin herramientas
  python3 agente.py <modelo>        # lo mismo, sin wrapper
Modelos rápidos para CPU (con herramientas): llama3.1:8b · qwen2.5:7b · llama3.2:3b
USAGE
