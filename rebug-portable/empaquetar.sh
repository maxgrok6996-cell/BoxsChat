#!/usr/bin/env bash
# empaquetar.sh — genera boxinstall.sh (raíz del repo), el instalador de
# SISTEMA en un solo archivo, listo para subir a git y usar con:
#   curl -fsSL https://raw.githubusercontent.com/maxgrok6996-cell/BoxsChat/main/boxinstall.sh | sh
#
# boxinstall.sh es POSIX sh (vale `| sh` y `| bash`) y lleva incrustados
# rebug + agente.py + prompt.txt + comandos.txt desde esta carpeta
# (rebug-portable/). Al instalar:
#   * descarga Ollama oficial solo si falta (o BOXINSTALL_FORCE_OLLAMA=1)
#     y lo deja en /usr/local/lib/ollama (+ symlink en /usr/local/bin);
#   * instala rebug/agente en /usr/local/share/rebug y config en
#     /etc/rebug/config.env (ctx 4096, keep-alive 24h, modelos en
#     /var/lib/rebug/models), con servicio systemd si está activo;
#   * descarga el modelo por defecto (BOXINSTALL_MODEL, llama3.2:3b;
#     `none` para saltar) y lo precarga con warm desde /.
# Con --tar genera además rebug-sistema.tar.gz (+ .sha256) en la raíz
# del repo: paquete para GitHub Release (como el portable de Vortex)
# con las fuentes, boxinstall.sh y Ollama ya descomprimido (sin
# modelos), para instalar offline con ./install-sistema.sh. Ese
# tarball NO se commitea (2 GB; está en .gitignore): solo se sube
# como asset de una Release.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(dirname "$ROOT")"
TAR=0; OUT=""
for _a in "$@"; do
  case "$_a" in
    --tar) TAR=1 ;;
    --*) echo "ERROR: flag no reconocido: $_a (usa --tar)" >&2; exit 1 ;;
    *) [ -z "$OUT" ] || { echo "ERROR: salida repetida: $_a" >&2; exit 1; }; OUT="$_a" ;;
  esac
done
unset _a
OUT="${OUT:-$REPO_ROOT/boxinstall.sh}"
case "$OUT" in /*) ;; *) OUT="$PWD/$OUT" ;; esac

status() { echo ">>> $*"; }
error() { echo "ERROR: $*" >&2; exit 1; }

PAYLOAD=(rebug agente.py prompt.txt comandos.txt)
for f in "${PAYLOAD[@]}"; do
  [ -f "$ROOT/$f" ] || error "falta la fuente $ROOT/$f"
done
OUTDIR="$(dirname "$OUT")"
mkdir -p "$OUTDIR"
TMP="$(mktemp "$OUTDIR/.boxinstall.XXXXXX")"
trap 'rm -f "$TMP"' EXIT

# --- Cabecera + lógica (parte 1): stage y extracción de la carga ----------
cat > "$TMP" <<'__BOX_HEAD__'
#!/bin/sh
# boxinstall.sh — Rebug: instalación de SISTEMA en un comando:
#   curl -fsSL https://raw.githubusercontent.com/maxgrok6996-cell/BoxsChat/main/boxinstall.sh | sh
# Generado por empaquetar.sh desde rebug-portable/ — no editar a mano;
# edita las fuentes y regenera con ./empaquetar.sh.
# Hace: Ollama en /usr/local/lib/ollama, `rebug`/`ollama` en PATH,
# config en /etc/rebug, modelos en /var/lib/rebug, servicio systemd si
# está activo, y descarga+precarga el modelo por defecto.
# Variables: BOXINSTALL_MODEL (def. llama3.2:3b; `none` salta el modelo),
#   BOXINSTALL_NO_WARM=1 (no precargar), BOXINSTALL_FORCE_OLLAMA=1
#   (redescargar Ollama aunque ya esté).
set -eu

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT INT TERM

__BOX_HEAD__

# --- Carga incrustada: cada fuente como heredoc con delimitador único -----
for f in "${PAYLOAD[@]}"; do
  delim="__BOX_PAYLOAD_${f}__"
  if grep -qxF "$delim" "$ROOT/$f"; then
    error "el delimitador $delim colisiona con el contenido de $f"
  fi
  {
    printf 'cat > "$STAGE/%s" <<'\''%s'\''\n' "$f" "$delim"
    cat "$ROOT/$f"
    # El delimitador debe ir en su propia línea sin añadir línea en blanco.
    [ -n "$(tail -c1 "$ROOT/$f")" ] && printf '\n'
    printf '%s\n' "$delim"
  } >> "$TMP"
done

# --- Lógica (parte 2): instalar desde $STAGE --------------------------------
cat >> "$TMP" <<'__BOX_TAIL__'
chmod +x "$STAGE/rebug" "$STAGE/agente.py"

LIB="/usr/local/lib/ollama"
BINDIR="/usr/local/bin"
SHARE="/usr/local/share/rebug"
ETC="/etc/rebug"
VARLIB="/var/lib/rebug"

status() { echo ">>> $*"; }
error() { echo "ERROR: $*" >&2; exit 1; }

[ "$(uname -s)" = "Linux" ] || error "Esto es para Linux."
command -v python3 >/dev/null 2>&1 || error "Falta python3 (sudo apt-get install python3)."
for _t in curl tar mktemp; do
  command -v "$_t" >/dev/null 2>&1 || error "Falta $_t."
done

if [ "$(id -u)" -eq 0 ]; then
  SUDO=""
  ACTUAL_USER="${SUDO_USER:-$(id -un)}"
else
  command -v sudo >/dev/null 2>&1 || error "Falta sudo (o ejecuta como root)."
  SUDO="sudo"
  ACTUAL_USER="${SUDO_USER:-${USER:-$(id -un)}}"
fi
ACTUAL_GROUP="$(id -gn "$ACTUAL_USER" 2>/dev/null || echo "$ACTUAL_USER")"
ACTUAL_HOME="$(getent passwd "$ACTUAL_USER" 2>/dev/null | cut -d: -f6 || true)"

# Parar servidores previos (no extraer sobre un binario en uso).
stop_pidfile() {
  [ -f "$1" ] || return 0
  _pid="$(cat "$1" 2>/dev/null || true)"
  if [ -n "$_pid" ] && kill -0 "$_pid" 2>/dev/null \
     && grep -qa ollama "/proc/$_pid/cmdline" 2>/dev/null; then
    $SUDO kill "$_pid" 2>/dev/null || true
    status "Servidor anterior parado (pid $_pid)"
  fi
  $SUDO rm -f "$1" 2>/dev/null || true
}
if command -v systemctl >/dev/null 2>&1 && systemctl cat rebug >/dev/null 2>&1; then
  $SUDO systemctl stop rebug 2>/dev/null || true
fi
[ -n "${HOME:-}" ] && stop_pidfile "$HOME/.local/state/rebug/rebug-server.pid"
[ -n "$ACTUAL_HOME" ] && stop_pidfile "$ACTUAL_HOME/.local/state/rebug/rebug-server.pid"
if command -v pgrep >/dev/null 2>&1; then
  _pids="$(pgrep -f "$LIB/bin/ollama serve" 2>/dev/null || true)"
  [ -n "$_pids" ] && $SUDO kill $_pids 2>/dev/null || true
fi

# Ollama oficial solo si falta (o si se fuerza): paquete a /usr/local/lib/ollama.
fix_broken_symlinks() {
  [ -d "$1" ] || return 0
  _pass=1
  while [ "$_pass" -le 3 ]; do
    find "$1" -type l ! -exec test -e {} \; -print 2>/dev/null | while IFS= read -r _link; do
      _fixed="$(basename "$(readlink "$_link" || true)")"
      if [ -e "$(dirname "$_link")/$_fixed" ]; then ln -sfn "$_fixed" "$_link"; fi
    done
    _pass=$((_pass + 1))
  done
}

ARCH="$(uname -m)"
case "$ARCH" in
  x86_64) ARCH="amd64" ;;
  aarch64|arm64) ARCH="arm64" ;;
  *) error "Arquitectura no soportada: $ARCH" ;;
esac

if [ "${BOXINSTALL_FORCE_OLLAMA:-0}" = "1" ] || [ ! -x "$LIB/bin/ollama" ]; then
  status "Descargando Ollama oficial (ollama-linux-$ARCH) a $LIB ..."
  $SUDO mkdir -p "$LIB"
  _file="ollama-linux-$ARCH"
  _url="https://ollama.com/download/${_file}"
  if command -v zstd >/dev/null 2>&1 \
     && curl --fail --silent --head --location "${_url}.tar.zst" >/dev/null 2>&1; then
    curl --fail --show-error --location --progress-bar -o "$STAGE/ollama.tar.zst" "${_url}.tar.zst"
    zstd -dc "$STAGE/ollama.tar.zst" | $SUDO tar -xf - -C "$LIB"
  else
    curl --fail --show-error --location --progress-bar -o "$STAGE/ollama.tgz" "${_url}.tgz"
    $SUDO tar -xzf "$STAGE/ollama.tgz" -C "$LIB"
  fi
  fix_broken_symlinks "$LIB"
else
  status "Ollama ya está en $LIB (salto la descarga; BOXINSTALL_FORCE_OLLAMA=1 para forzar)"
fi
$SUDO chmod +x "$LIB/bin/ollama"
[ -x "$LIB/bin/ollama" ] || error "sigue sin aparecer $LIB/bin/ollama tras extraer."
$SUDO mkdir -p "$BINDIR"
$SUDO ln -sfn "$LIB/bin/ollama" "$BINDIR/ollama"

# Rebug: wrapper + agente + ayuda; prompt.txt se conserva si ya existe.
status "Instalando rebug en $SHARE ..."
$SUDO mkdir -p "$SHARE"
$SUDO cp -a "$STAGE/rebug" "$STAGE/agente.py" "$STAGE/comandos.txt" "$SHARE/"
if [ -f "$SHARE/prompt.txt" ]; then
  status "prompt.txt ya existía en $SHARE: se conserva (el tuyo)."
else
  $SUDO cp -a "$STAGE/prompt.txt" "$SHARE/prompt.txt"
fi
$SUDO chmod +x "$SHARE/rebug" "$SHARE/agente.py"
$SUDO chown "$ACTUAL_USER:$ACTUAL_GROUP" "$SHARE/prompt.txt" 2>/dev/null || true
$SUDO chmod 664 "$SHARE/prompt.txt" 2>/dev/null || true
$SUDO ln -sfn "$SHARE/rebug" "$BINDIR/rebug"

# Config rápida de sistema según esta máquina.
CORES="$(nproc 2>/dev/null || echo 4)"
MEM_GB=8
if [ -r /proc/meminfo ]; then
  MEM_GB="$(( $(awk '/MemTotal/{print $2}' /proc/meminfo) / 1024 / 1024 ))"
fi
CTX=4096; LOADED=1
[ "$MEM_GB" -ge 12 ] && LOADED=2
[ "$MEM_GB" -lt 8 ] && CTX=2048
cat > "$STAGE/config.env" <<EOF
# Generado por boxinstall.sh (${CORES} cores, ${MEM_GB} GiB RAM). Edítalo a mano.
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
$SUDO install -m644 "$STAGE/config.env" "$ETC/config.env"

# Modelos del sistema.
$SUDO mkdir -p "$VARLIB/models"
$SUDO chown "$ACTUAL_USER:$ACTUAL_GROUP" "$VARLIB" "$VARLIB/models"
$SUDO chmod 775 "$VARLIB" && $SUDO chmod 755 "$VARLIB/models"

# Servicio systemd (se activa solo si systemd está corriendo aquí).
cat > "$STAGE/rebug.service" <<EOF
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
$SUDO install -m644 "$STAGE/rebug.service" /etc/systemd/system/rebug.service
if command -v systemctl >/dev/null 2>&1; then
  $SUDO systemctl daemon-reload >/dev/null 2>&1 || true
  case "$(systemctl is-system-running 2>/dev/null || true)" in
    running|degraded)
      $SUDO systemctl enable --now rebug >/dev/null 2>&1 \
        && status "Servicio rebug activado (systemd)"
      ;;
    *)
      status "systemd no activo aquí: rebug auto-arrancará el servidor al usarlo."
      ;;
  esac
fi

hash -r 2>/dev/null || true
status "Ollama: $($BINDIR/ollama --version 2>&1 | grep -i version | head -1)"

# Modelo por defecto: descargar si falta y precargar desde / (quita el frío).
MODEL="${BOXINSTALL_MODEL:-llama3.2:3b}"
if [ -n "$MODEL" ] && [ "$MODEL" != "none" ]; then
  status "Asegurando el modelo $MODEL (descarga solo si falta) ..."
  "$BINDIR/rebug" pull "$MODEL" \
    || status "Aviso: no se pudo descargar $MODEL ahora; luego: rebug pull $MODEL"
  if [ "${BOXINSTALL_NO_WARM:-0}" != "1" ]; then
    status "Precargando $MODEL y cacheando el prefijo desde / ..."
    (cd / && "$BINDIR/rebug" warm "$MODEL") \
      || status "Aviso: warm falló; luego: rebug warm $MODEL"
  fi
fi

cat <<'EOF'

>>> Rebug instalado en el sistema.
Uso desde cualquier carpeta (raíz incluida):
  rebug run <modelo> [prompt...]   # chat con herramientas (workspace = carpeta actual)
  rebug "tarea en lenguaje natural"  # prompt suelto, modelo por defecto
  rebug fast                       # rápido: llama3.2:1b, respuestas cortas
  rebug warm [modelo]              # precargar modelo + caché (quita el frío)
  ollama list                      # modelos del sistema (/var/lib/rebug/models)
Si `rebug` no se encuentra, abre una terminal nueva (PATH) o:
  export PATH=/usr/local/bin:$PATH
Desinstalar:
  sudo rm -rf /usr/local/lib/ollama /usr/local/share/rebug /etc/rebug \
    /var/lib/rebug /usr/local/bin/rebug /usr/local/bin/ollama \
    /etc/systemd/system/rebug.service
  sudo systemctl daemon-reload  # si usas systemd
EOF
__BOX_TAIL__

chmod +x "$TMP"
sh -n "$TMP" || error "boxinstall.sh generado no pasa sh -n"
mv "$TMP" "$OUT"
trap - EXIT

status "Generado: $OUT ($(du -h "$OUT" | cut -f1))"
command -v sha256sum >/dev/null 2>&1 && sha256sum "$OUT" || true
cat <<EOF
Instalación en otra máquina (una línea):
  curl -fsSL https://raw.githubusercontent.com/maxgrok6996-cell/BoxsChat/main/boxinstall.sh | sh
Subir este instalador a git:
  git add boxinstall.sh rebug-portable/empaquetar.sh rebug-portable/rebug \\
    rebug-portable/agente.py rebug-portable/prompt.txt rebug-portable/comandos.txt \\
    rebug-portable/install-sistema.sh
  git commit -m "..." && git push
Variables en destino: BOXINSTALL_MODEL=none | BOXINSTALL_NO_WARM=1 | BOXINSTALL_FORCE_OLLAMA=1
EOF

# --- Opcional (--tar): paquete offline para GitHub Release -----------------
if [ "$TAR" = 1 ]; then
  TAR_OUT="$REPO_ROOT/rebug-sistema.tar.gz"
  PREFIX="rebug-sistema"
  SRC_OLLAMA="${BOX_OLLAMA_DIR:-/usr/local/lib/ollama}"
  if [ ! -x "$SRC_OLLAMA/bin/ollama" ] && [ -x "$ROOT/ollama/bin/ollama" ]; then
    SRC_OLLAMA="$ROOT/ollama"
  fi
  [ -x "$SRC_OLLAMA/bin/ollama" ] \
    || error "falta el binario Ollama ($SRC_OLLAMA/bin/ollama): instala el sistema primero (./install-sistema.sh)"
  TAR_STAGE="$(mktemp -d)"
  trap 'rm -rf "$TAR_STAGE"' EXIT
  mkdir -p "$TAR_STAGE/$PREFIX/ollama"
  for f in rebug agente.py prompt.txt comandos.txt empaquetar.sh \
           install-sistema.sh install-nuestro.sh install-rebug.sh \
           install.sh .gitignore; do
    cp -a "$ROOT/$f" "$TAR_STAGE/$PREFIX/$f"
  done
  cp -a "$OUT" "$TAR_STAGE/$PREFIX/boxinstall.sh"
  status "Copiando Ollama ya descomprimido desde $SRC_OLLAMA ..."
  cp -a "$SRC_OLLAMA/." "$TAR_STAGE/$PREFIX/ollama/"
  BROKEN="$(find "$TAR_STAGE/$PREFIX/ollama" -type l ! -exec test -e {} \; -print | head -n 5)"
  [ -z "$BROKEN" ] || error "symlinks rotos dentro del paquete: $BROKEN"
  status "Comprimiendo $TAR_OUT (gzip -1; puede tardar) ..."
  tar -cf - -C "$TAR_STAGE" "$PREFIX" | gzip -1 > "$TAR_OUT.tmp"
  mv "$TAR_OUT.tmp" "$TAR_OUT"
  if tar -tvzf "$TAR_OUT" | grep -q " -> $PREFIX/"; then
    error "el paquete contiene symlinks con destino $PREFIX/... (rotos); no publicar"
  fi
  SIZE="$(stat -c%s "$TAR_OUT")"
  [ "$SIZE" -lt 2147483648 ] \
    || error "$TAR_OUT pesa $SIZE bytes (>= 2 GiB, límite de asset de GitHub); hace falta compresión más fuerte"
  (cd "$REPO_ROOT" && sha256sum "$(basename "$TAR_OUT")" > "$(basename "$TAR_OUT").sha256")
  rm -rf "$TAR_STAGE"; trap - EXIT
  status "Generado: $TAR_OUT ($(du -h "$TAR_OUT" | cut -f1), $SIZE bytes)"
  sha256sum "$TAR_OUT"
  echo "--- primeras entradas del paquete ---"
  tar -tzf "$TAR_OUT" | head -n 15 || true
  cat <<EOF2
Paquete offline (asset de Release, no commitear el .tar.gz):
  tar -xzf rebug-sistema.tar.gz && cd rebug-sistema
  ./install-sistema.sh        # usa el Ollama incluido, sin descargar binario
  rebug pull llama3.2:3b      # modelos no incluidos (a propósito)
Subir a GitHub Release:
  gh release create vX.Y.Z rebug-sistema.tar.gz rebug-sistema.tar.gz.sha256 \\
    -R maxgrok6996-cell/BoxsChat --title "..." --notes "..."
EOF2
fi
