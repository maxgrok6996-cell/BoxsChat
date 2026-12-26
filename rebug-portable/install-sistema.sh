#!/usr/bin/env bash
# install-sistema.sh — instala Rebug en el SISTEMA (deja de ser portable):
#   * /usr/local/lib/ollama/        binario y librerías de Ollama
#   * /usr/local/bin/ollama         -> lib/ollama/bin/ollama
#   * /usr/local/bin/rebug          -> /usr/local/share/rebug/rebug
#   * /usr/local/share/rebug/       agente.py, prompt.txt, comandos.txt
#   * /etc/rebug/config.env         config rápida (ctx 4096, keep-alive 24h…)
#   * /var/lib/rebug/models/        modelos (se migran los del portable si hay)
#   * /etc/systemd/system/rebug.service  (si systemctl está activo: enable --now)
# Uso desde cualquier carpeta:  rebug run <modelo> · rebug fast · ollama list
# Requiere sudo solo para copiar a /usr/local, /etc y /var/lib.
# Flags: --sin-warm (no precargar el modelo al terminar).
# Desinstalar: sudo rm -rf /usr/local/lib/ollama /usr/local/share/rebug
#   /etc/rebug /var/lib/rebug /usr/local/bin/rebug /usr/local/bin/ollama
#   /etc/systemd/system/rebug.service && sudo systemctl daemon-reload
set -euo pipefail

WARM=1
for a in "$@"; do
  case "$a" in
    --sin-warm|--no-warm) WARM=0 ;;
    *) echo "ERROR: flag no reconocido: $a (usa --sin-warm)" >&2; exit 1 ;;
  esac
done

LIB="/usr/local/lib/ollama"
BINDIR="/usr/local/bin"
SHARE="/usr/local/share/rebug"
ETC="/etc/rebug"
VARLIB="/var/lib/rebug"

status() { echo ">>> $*"; }
error() { echo "ERROR: $*" >&2; exit 1; }

# Carpeta real de este script (resolviendo el symlink de /usr/local/bin).
SOURCE="${BASH_SOURCE[0]}"
if command -v readlink >/dev/null 2>&1; then
  _r="$(readlink -f "$SOURCE" 2>/dev/null || true)"
  [ -n "$_r" ] && SOURCE="$_r"
  unset _r
fi
ROOT_SRC="$(cd "$(dirname "$SOURCE")" && pwd)"
unset SOURCE

[ "$(uname -s)" = "Linux" ] || error "Esto es para Linux."
command -v python3 >/dev/null || error "Falta python3 (sudo apt-get install python3)."

if [ "$(id -u)" -eq 0 ]; then
  SUDO=""
  ACTUAL_USER="${SUDO_USER:-$(id -un)}"
else
  command -v sudo >/dev/null || error "Falta sudo (o ejecuta como root)."
  SUDO="sudo"
  ACTUAL_USER="${SUDO_USER:-${USER:-$(id -un)}}"
fi
ACTUAL_GROUP="$(id -gn "$ACTUAL_USER" 2>/dev/null || echo "$ACTUAL_USER")"

# --- Parar servidores previos (no copiar sobre un binario en uso) ----------
stop_pidfile() {
  local f="$1" pid
  [ -f "$f" ] || return 0
  pid="$(cat "$f" 2>/dev/null || true)"
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    if grep -qa ollama "/proc/$pid/cmdline" 2>/dev/null; then
      $SUDO kill "$pid" 2>/dev/null || true
      status "Servidor anterior parado (pid $pid, $f)"
    fi
  fi
  $SUDO rm -f "$f" 2>/dev/null || true
}
if command -v systemctl >/dev/null 2>&1 && systemctl cat rebug >/dev/null 2>&1; then
  # (sin salida: en contenedores systemctl avisa de que no corre)
  $SUDO systemctl stop rebug 2>/dev/null || true
fi
stop_pidfile "$ROOT_SRC/rebug-server.pid"
stop_pidfile "${HOME:-/nonexistent}/.local/state/rebug/rebug-server.pid"
if command -v pgrep >/dev/null 2>&1; then
  _pids="$(pgrep -f "$LIB/bin/ollama serve" 2>/dev/null || true)"
  [ -n "$_pids" ] && $SUDO kill $_pids 2>/dev/null || true
  _pids="$(pgrep -f "$ROOT_SRC/ollama/bin/ollama serve" 2>/dev/null || true)"
  [ -n "$_pids" ] && $SUDO kill $_pids 2>/dev/null || true
fi

# --- Copiar Ollama a /usr/local/lib/ollama ---------------------------------
if [ -x "$ROOT_SRC/ollama/bin/ollama" ]; then
  SRC_OLLAMA="$ROOT_SRC/ollama"
elif [ -x "$LIB/bin/ollama" ]; then
  SRC_OLLAMA="$LIB"
else
  error "No encuentro el binario Ollama incluido (ollama/bin/ollama). Ejecuta antes ./install-nuestro.sh o instala Ollama oficial."
fi
if [ "$SRC_OLLAMA" != "$LIB" ]; then
  status "Copiando Ollama desde $SRC_OLLAMA a $LIB ..."
  $SUDO mkdir -p "$LIB"
  $SUDO cp -a "$SRC_OLLAMA/." "$LIB/"
fi
$SUDO chmod +x "$LIB/bin/ollama"
$SUDO mkdir -p "$BINDIR"
$SUDO ln -sfn "$LIB/bin/ollama" "$BINDIR/ollama"

# --- Copiar Rebug a /usr/local/share/rebug ---------------------------------
status "Instalando rebug/agente en $SHARE ..."
$SUDO mkdir -p "$SHARE"
for f in rebug agente.py comandos.txt install-sistema.sh; do
  [ -f "$ROOT_SRC/$f" ] || error "falta $ROOT_SRC/$f"
  if [ "$ROOT_SRC" != "$SHARE" ]; then $SUDO cp -a "$ROOT_SRC/$f" "$SHARE/$f"; fi
done
# prompt.txt: se conserva el del sistema si ya existía (personalizado).
if [ "$ROOT_SRC" != "$SHARE" ] && [ ! -f "$SHARE/prompt.txt" ] && [ -f "$ROOT_SRC/prompt.txt" ]; then
  $SUDO cp -a "$ROOT_SRC/prompt.txt" "$SHARE/prompt.txt"
fi
$SUDO chmod +x "$SHARE/rebug" "$SHARE/agente.py" "$SHARE/install-sistema.sh" 2>/dev/null || true
$SUDO chown "$ACTUAL_USER:$ACTUAL_GROUP" "$SHARE/prompt.txt" 2>/dev/null || true
$SUDO chmod 664 "$SHARE/prompt.txt" 2>/dev/null || true
$SUDO ln -sfn "$SHARE/rebug" "$BINDIR/rebug"

# --- Config de sistema /etc/rebug/config.env (ajuste rápido por máquina) ---
CORES="$(nproc 2>/dev/null || echo 4)"
MEM_GB=8
if [ -r /proc/meminfo ]; then
  MEM_GB="$(( $(awk '/MemTotal/{print $2}' /proc/meminfo) / 1024 / 1024 ))"
fi
CTX=4096; LOADED=1
# Con >=12 GiB caben 3B+1B cargados a la vez: cambiar de modelo no
# descarga el runner ni pierde su caché de prompt (recargar = 2-7 s).
[ "$MEM_GB" -ge 12 ] && LOADED=2
[ "$MEM_GB" -lt 8 ] && CTX=2048
TMP="$(mktemp)"
cat > "$TMP" <<EOF
# Generado por install-sistema.sh (${CORES} cores, ${MEM_GB} GiB RAM). Edítalo a mano.
OLLAMA_HOST=127.0.0.1:11434
OLLAMA_MODELS=$VARLIB/models
OLLAMA_KEEP_ALIVE=24h
OLLAMA_MAX_LOADED_MODELS=$LOADED
OLLAMA_NUM_PARALLEL=1
OLLAMA_FLASH_ATTENTION=1
OLLAMA_KV_CACHE_TYPE=q4_0
OLLAMA_CONTEXT_LENGTH=$CTX
OLLAMA_THREADS=$CORES
REBUG_MODO=normal
EOF
$SUDO mkdir -p "$ETC"
$SUDO install -m644 "$TMP" "$ETC/config.env"
rm -f "$TMP"

# --- Modelos en /var/lib/rebug (migración desde el portable si aplica) ----
$SUDO mkdir -p "$VARLIB/models"
$SUDO chown "$ACTUAL_USER:$ACTUAL_GROUP" "$VARLIB" "$VARLIB/models"
$SUDO chmod 775 "$VARLIB" && $SUDO chmod 755 "$VARLIB/models"
if [ -d "$ROOT_SRC/models/blobs" ] && [ "$ROOT_SRC/models" != "$VARLIB/models" ]; then
  if [ -n "$(find "$VARLIB/models/blobs" -type f -print -quit 2>/dev/null)" ]; then
    status "Modelos ya presentes en $VARLIB/models (no se recopian)"
  elif [ -n "$(find "$ROOT_SRC/models/blobs" -type f -print -quit 2>/dev/null)" ]; then
    status "Migrando modelos desde $ROOT_SRC/models a $VARLIB/models ..."
    $SUDO cp -a "$ROOT_SRC/models/." "$VARLIB/models/"
    $SUDO chown -R "$ACTUAL_USER:$ACTUAL_GROUP" "$VARLIB/models"
  fi
fi

# --- Servicio systemd (solo se activa si systemd está corriendo aquí) -----
TMP="$(mktemp)"
cat > "$TMP" <<EOF
[Unit]
Description=Rebug server (Ollama local)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=$ACTUAL_USER
EnvironmentFile=$ETC/config.env
ExecStart=$LIB/bin/ollama serve
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
$SUDO install -m644 "$TMP" /etc/systemd/system/rebug.service
rm -f "$TMP"
if command -v systemctl >/dev/null 2>&1; then
  $SUDO systemctl daemon-reload 2>/dev/null || true
  case "$(systemctl is-system-running 2>/dev/null || true)" in
    running|degraded)
      $SUDO systemctl enable --now rebug 2>/dev/null && status "Servicio rebug activado (systemd)"
      ;;
    *)
      status "systemd no está activo en esta máquina: rebug auto-arrancará el servidor al usarlo (sin systemd)."
      ;;
  esac
fi

hash -r 2>/dev/null || true

# --- Verificación y warm (precarga + caché del prefijo desde /) ------------
status "Verificando: $($BINDIR/ollama --version 2>&1 | grep -i version | head -1)"
command -v rebug >/dev/null || status "Aviso: $BINDIR no está en tu PATH; export PATH=$BINDIR:\$PATH"
if [ "$WARM" = 1 ]; then
  MODEL=""
  for cand in llama3.2:3b llama3.2:1b; do
    if [ -d "$VARLIB/models/manifests/registry.ollama.ai/library/${cand%%:*}" ]; then MODEL="$cand"; break; fi
  done
  if [ -n "$MODEL" ]; then
    status "Precargando $MODEL y cacheando el prefijo (desde /, puede tardar ~15-30 s la 1ª vez) ..."
    if [ "$(id -u)" -eq 0 ] && [ "$ACTUAL_USER" != "root" ]; then
      (cd / && $SUDO -u "$ACTUAL_USER" env HOME="${HOME:-/home/$ACTUAL_USER}" "$BINDIR/rebug" warm "$MODEL") \
        || status "warm falló (puedes hacerlo luego con: rebug warm $MODEL)"
    else
      (cd / && "$BINDIR/rebug" warm "$MODEL") \
        || status "warm falló (puedes hacerlo luego con: rebug warm $MODEL)"
    fi
  else
    status "Sin modelos aún: descárgalos cuando quieras con: rebug pull llama3.2:3b (y rebug warm)"
  fi
fi

cat <<'EOF'

>>> Rebug instalado en el sistema.
Uso desde cualquier carpeta (raíz incluida):
  rebug run <modelo> [prompt...]   # chat con herramientas (workspace = carpeta actual)
  rebug fast                       # rápido: llama3.2:1b, respuestas cortas
  rebug warm [modelo]              # precargar modelo + caché (quita el frío)
  rebug run model                  # modelo por defecto llama3.2:3b
  ollama list                      # modelos del sistema (/var/lib/rebug/models)
Servidor: systemd (rebug.service) si está activo; si no, auto-arranque
con rebug (log en ~/.local/state/rebug/rebug-server.log, `rebug apagar`).
EOF
