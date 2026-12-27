#!/bin/sh
# boxinstall.sh — Rebug: instalación de SISTEMA en un comando:
#   curl -fsSL https://raw.githubusercontent.com/maxgrok6996-cell/BoxsChat/refs/heads/main/boxinstall.sh | sh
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

cat > "$STAGE/rebug" <<'__BOX_PAYLOAD_rebug__'
#!/usr/bin/env bash
# rebug — CLI de agente local sobre Ollama (instalación de sistema:
# `rebug` funciona desde cualquier carpeta; workspace = carpeta actual).
#   rebug run [modelo] [prompt...]  Chat rápido CON todas las herramientas
#                                     (comandos, web, archivos) y permiso
#                                     permanente para ejecutar comandos.
#   rebug agente [flags]            Lo mismo, pasando flags a agente.py.
#   rebug chat <modelo>             `ollama run` puro, sin herramientas.
#   rebug sin argumentos            Equivale a `rebug run` con el modelo por defecto.
#   Modos (como OpenCode): fast|normal|high|xhigh|max — `rebug high <modelo>`,
#   `rebug run --modo high <modelo> ...`, o `/modo high` dentro del chat.
#   rebug fast                      Modo rápido con llama3.2:1b (sin modelo explícito).
#   rebug warm [modelo]             Precargar modelo + caché del prefijo (quita el frío).
#   rebug cli [modelo] [args...]    OpenCode (@opencode/cli) aislado y temporal
#                                     con TODOS tus modelos locales de Ollama
#                                     (proveedor «Rebug»); instala @opencode/cli
#                                     si falta y no toca el OpenCode normal.
#   rebug prompt [ver|restaurar]    Editar/ver/restaurar la descripción del bot (prompt.txt).
#   rebug command                   Listar todos los comandos (comandos.txt).
#   rebug apagar                    Parar el servidor en segundo plano.
# El resto de comandos se delega en el binario Ollama, auto-arrancando el
# servidor local con config.env (sistema: /etc/rebug/config.env) si hace falta.
set -euo pipefail

# Resolver symlinks: en modo sistema /usr/local/bin/rebug apunta a
# /usr/local/share/rebug/rebug y ROOT debe ser la carpeta real.
SOURCE="${BASH_SOURCE[0]}"
if command -v readlink >/dev/null 2>&1; then
  _resolved="$(readlink -f "$SOURCE" 2>/dev/null || true)"
  [ -n "$_resolved" ] && SOURCE="$_resolved"
  unset _resolved
fi
ROOT="$(cd "$(dirname "$SOURCE")" && pwd)"
unset SOURCE

# Binario: sistema primero, luego portable junto a este script, luego PATH.
REBUG_SISTEMA=0
if [ -x /usr/local/lib/ollama/bin/ollama ]; then
  BIN="/usr/local/lib/ollama/bin/ollama"; REBUG_SISTEMA=1
elif [ -x "$ROOT/ollama/bin/ollama" ]; then
  BIN="$ROOT/ollama/bin/ollama"
elif command -v ollama >/dev/null 2>&1; then
  BIN="$(command -v ollama)"
else
  BIN="$ROOT/ollama/bin/ollama"
fi
export REBUG_ROOT="$ROOT"
export REBUG_FAST_MODEL="${REBUG_FAST_MODEL:-llama3.2:1b}"

# Modelo por defecto: el pequeño ya descargable en un paso
# (llama3.2:3b). Sin esto, ./rebug a secas usaba llama3.1:8b y el
# primer mensaje fallaba con HTTP 404 "model ... not found".
export OLLAMA_MODEL="${OLLAMA_MODEL:-llama3.2:3b}"

# Comodín frecuente al iniciar: ./rebug run model | modelo
# Escrito tal cual, Ollama respondía 404 "model 'model' not found".
# Solo se traduce esa palabra en posición de modelo; un nombre real
# de modelo pasa intacto.
if [ $# -gt 0 ]; then
  _args=("$@")
  case "${_args[0]:-}" in
    run|agente|agent|chat|chat-tools|run-puro|cli|opencode)
      case "${_args[1]:-}" in
        model|modelo) _args[1]="$OLLAMA_MODEL" ;;
        --modo|--mode|--effort)
          case "${_args[3]:-}" in
            model|modelo) _args[3]="$OLLAMA_MODEL" ;;
          esac ;;
        normal|default|n|fast|f|rapido|high|hight|alto|h|xhigh|xhight|xh|max|maximo|máximo)
          case "${_args[2]:-}" in
            model|modelo) _args[2]="$OLLAMA_MODEL" ;;
          esac ;;
      esac ;;
    normal|default|n|fast|f|rapido|high|hight|alto|h|xhigh|xhight|xh|max|maximo|máximo)
      case "${_args[1]:-}" in
        model|modelo) _args[1]="$OLLAMA_MODEL" ;;
      esac ;;
    model|modelo)
      _args[0]="$OLLAMA_MODEL" ;;
  esac
  set -- "${_args[@]}"
  unset _args
fi

# Descripción del bot (prompt.txt): no necesita binario ni servidor.
PROMPT_FILE="$ROOT/prompt.txt"
# En modo sistema el de /usr/local/share/rebug lo posee tu usuario tras
# instalar; si aun así no fuera escribible, copia personal en ~/.config.
if [ -z "${AGENTE_PROMPT_FILE:-}" ] && [ -n "${HOME:-}" ]; then
  _up="$HOME/.config/rebug/prompt.txt"
  if [ -f "$_up" ] || { [ -f "$PROMPT_FILE" ] && [ ! -w "$PROMPT_FILE" ] \
       && mkdir -p "$(dirname "$_up")" 2>/dev/null && cp "$PROMPT_FILE" "$_up" 2>/dev/null; }; then
    PROMPT_FILE="$_up"; export AGENTE_PROMPT_FILE="$_up"
  fi
  unset _up
fi
crear_prompt_default() {
  command -v python3 >/dev/null || { echo "ERROR: falta python3 para generar la descripción por defecto" >&2; exit 1; }
  python3 "$ROOT/agente.py" --prompt-default > "$PROMPT_FILE"
}
case "${1:-}" in
  command|commands|comandos)
    if [ -f "$ROOT/comandos.txt" ]; then cat "$ROOT/comandos.txt"; exit 0; fi
    echo "ERROR: no existe $ROOT/comandos.txt" >&2; exit 1 ;;
  prompt)
    if [ "${2:-}" = restaurar ] || [ "${2:-}" = reset ]; then
      crear_prompt_default; echo ">>> Descripción restaurada en $PROMPT_FILE"; exit 0
    fi
    [ -f "$PROMPT_FILE" ] || crear_prompt_default
    if [ "${2:-}" = ver ] || [ "${2:-}" = show ]; then cat "$PROMPT_FILE"; exit 0; fi
    EDITOR_A_USAR="${EDITOR:-${VISUAL:-vi}}"
    echo ">>> Editando la descripción del bot en $PROMPT_FILE con: $EDITOR_A_USAR (aplica en el próximo ./rebug; {workspace} = carpeta de trabajo)" >&2
    exec $EDITOR_A_USAR "$PROMPT_FILE" ;;
esac

[ -x "$BIN" ] || { echo "ERROR: falta $BIN — instala con ./install-sistema.sh (o ./install-nuestro.sh en portable)" >&2; exit 1; }

# Estado (pid/log del servidor autogestionado): junto al script si es
# escribible (portable); en sistema, ~/.local/state/rebug.
if [ -w "$ROOT" ]; then
  STATE_DIR="$ROOT"
elif [ -n "${HOME:-}" ]; then
  STATE_DIR="$HOME/.local/state/rebug"
else
  STATE_DIR="/tmp/rebug-$(id -un)"
fi
mkdir -p "$STATE_DIR" 2>/dev/null || true
LOG_FILE="$STATE_DIR/rebug-server.log"
PID_FILE="$STATE_DIR/rebug-server.pid"

# Config rápida: sistema (/etc/rebug/config.env) o portable (junto al
# script); REBUG_CONFIG la fuerza. Defaults rápidos si no hay ninguna.
CONFIG_FILE=""
if [ -n "${REBUG_CONFIG:-}" ]; then
  CONFIG_FILE="$REBUG_CONFIG"
elif [ "$REBUG_SISTEMA" = 1 ] && [ -f /etc/rebug/config.env ]; then
  CONFIG_FILE="/etc/rebug/config.env"
elif [ -f "$ROOT/config.env" ]; then
  CONFIG_FILE="$ROOT/config.env"
elif [ -f /etc/rebug/config.env ]; then
  CONFIG_FILE="/etc/rebug/config.env"
fi
if [ -n "$CONFIG_FILE" ] && [ -f "$CONFIG_FILE" ]; then set -a; . "$CONFIG_FILE"; set +a; fi
export OLLAMA_HOST="${OLLAMA_HOST:-127.0.0.1:11434}"
export OLLAMA_MODELS="${OLLAMA_MODELS:-$ROOT/models}"
export OLLAMA_KEEP_ALIVE="${OLLAMA_KEEP_ALIVE:-24h}"
export OLLAMA_MAX_LOADED_MODELS="${OLLAMA_MAX_LOADED_MODELS:-1}"
export OLLAMA_NUM_PARALLEL="${OLLAMA_NUM_PARALLEL:-1}"
export OLLAMA_FLASH_ATTENTION="${OLLAMA_FLASH_ATTENTION:-1}"
export OLLAMA_KV_CACHE_TYPE="${OLLAMA_KV_CACHE_TYPE:-q4_0}"
export OLLAMA_CONTEXT_LENGTH="${OLLAMA_CONTEXT_LENGTH:-4096}"
# El servidor es local: nunca pasar por proxies externos (las descargas
# de modelos y la web sí pueden usar el proxy del sistema si existe).
export NO_PROXY="${NO_PROXY:+$NO_PROXY,}127.0.0.1,localhost"
export no_proxy="$NO_PROXY"
mkdir -p "$OLLAMA_MODELS"

HOST_HTTP="${OLLAMA_HOST#http://}"
server_ok() { curl --noproxy '*' -fsS --max-time 1 "http://${HOST_HTTP}/api/version" >/dev/null 2>&1; }

ensure_server() {
  server_ok && return 0
  # flock en subshell: dos `rebug` a la vez no arrancan dos servidores.
  # Poll cada 0,1 s (antes 1 s: hasta ~0,5 s perdidos de media).
  if (
    command -v flock >/dev/null 2>&1 && flock -x 200 || true
    server_ok && exit 0
    echo ">>> Arrancando servidor local rápido en ${OLLAMA_HOST} ..." >&2
    # Rotación simple: el log no debe crecer para siempre.
    if [ -f "$LOG_FILE" ] && [ "$(stat -c%s "$LOG_FILE" 2>/dev/null || echo 0)" -gt 5242880 ]; then
      : > "$LOG_FILE"
    fi
    # Segundo plano desacoplado: sigue corriendo al salir del chat/cerrar la
    # terminal y no consume la entrada del chat.
    if command -v setsid >/dev/null 2>&1; then
      setsid nohup "$BIN" serve >>"$LOG_FILE" 2>&1 </dev/null &
    else
      nohup "$BIN" serve >>"$LOG_FILE" 2>&1 </dev/null &
    fi
    echo $! > "$PID_FILE"
    for _ in $(seq 1 100); do
      server_ok && exit 0
      sleep 0.1
    done
    echo "ERROR: el servidor no arrancó. Últimas líneas del log:" >&2
    tail -20 "$LOG_FILE" >&2 || true
    exit 1
  ) 200>"$STATE_DIR/.server.lock"; then
    return 0
  fi
  echo "ERROR: no se pudo arrancar el servidor (ver $LOG_FILE)" >&2
  exit 1
}

modo_de_arg() {
  local v
  v="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
  case "$v" in
    fast|rapido|f) echo fast ;;
    normal|default|n) echo normal ;;
    high|hight|alto|h) echo high ;;
    xhigh|xhight|xh) echo xhigh ;;
    max|maximo|máximo|maximum) echo max ;;
    *) return 1 ;;
  esac
}

# Chat rápido con herramientas y permiso permanente (--yes siempre).
# Uso interno: run_chat <modo|vacío> <modelo> [prompt...]
run_chat() {
  local modo="${1:-}"
  [ $# -gt 0 ] && shift || true
  local modelo="${1:-${OLLAMA_MODEL:-llama3.2:3b}}"
  [ $# -gt 0 ] && shift || true
  # Workspace = carpeta actual (como OpenCode), nunca la del instalador.
  export AGENTE_WORKSPACE="${AGENTE_WORKSPACE:-$PWD}"
  ensure_server
  command -v python3 >/dev/null || { echo "ERROR: falta python3" >&2; exit 1; }
  local modo_args=()
  [ -n "$modo" ] && modo_args=(--modo "$modo")
  if [ $# -gt 0 ]; then
    exec python3 "$ROOT/agente.py" --yes "${modo_args[@]}" --workspace "$AGENTE_WORKSPACE" --prompt "$*" "$modelo"
  else
    exec python3 "$ROOT/agente.py" --yes "${modo_args[@]}" --workspace "$AGENTE_WORKSPACE" "$modelo"
  fi
}

# ¿Este argumento suelto es un prompt y no un modelo/comando? (estilo
# OpenCode: `rebug fast "hola, ¿qué tal?"` o `rebug "resume el README"`).
# Un modelo nunca lleva espacios; sin tag ni espacios solo es modelo si
# está descargado (manifests/.../library/<nombre>).
_es_prompt() {
  case "$1" in
    *" "*) return 0 ;;
    *:*|*/*|-*) return 1 ;;
  esac
  local _d
  for _d in "$OLLAMA_MODELS"/manifests/registry.ollama.ai/library/*/; do
    [ -d "$_d" ] || continue
    [ "$(basename "$_d")" = "$1" ] && return 1
  done
  return 0
}

# --- rebug cli: OpenCode (@opencode/cli) aislado, temporal y efímero ---
# Solo existe en esta rama: usa el MISMO servidor Ollama local y los
# modelos ya descargados (proveedor «Rebug»: rebug/<modelo>), pero con
# config/datos/sesiones en una carpeta temporal propia (--standalone +
# XDG_* propios) que se borra al salir. El OpenCode normal del usuario
# y el resto de comandos de rebug quedan intactos.
#   rebug cli                  modelo por defecto (o el más reciente descargado)
#   rebug cli latest [args]    el modelo local descargado más recientemente
#   rebug cli ... --modo high  variantes OpenCode normal|high|xhigh|max
#   rebug cli <modelo> [args]  ese modelo local; el resto pasa a opencode
#   rebug cli run "..."        args de opencode tal cual (run, --help...)
run_opencode_cli() {
  # 1) Binario de @opencode/cli: si ya está, se ignora; si falta, se
  #    instala una sola vez con el comando oficial. Un binario `opencode`
  #    suelto solo vale si es V2 (p. ej. instalado por curl); el de V1
  #    (opencode-ai) no entiende esta config, así que manda el paquete npm.
  local oc_bin="" _npm_prefix="" _ver=""
  _npm_prefix="$(command -v npm >/dev/null 2>&1 && npm prefix -g 2>/dev/null || true)"
  if [ -n "${REBUG_OPENCODE_BIN:-}" ] && [ -x "${REBUG_OPENCODE_BIN}" ]; then
    oc_bin="$REBUG_OPENCODE_BIN"
  elif [ -n "$_npm_prefix" ] && npm list -g @opencode/cli --depth=0 2>/dev/null | grep -q '@opencode/cli@'; then
    if command -v opencode >/dev/null 2>&1; then oc_bin="$(command -v opencode)"
    elif [ -x "$_npm_prefix/bin/opencode" ]; then oc_bin="$_npm_prefix/bin/opencode"; fi
  elif command -v opencode >/dev/null 2>&1; then
    _ver="$(opencode --version 2>/dev/null | head -n 1 || true)"
    case "$_ver" in *v[2-9].*) oc_bin="$(command -v opencode)" ;; esac
  fi
  if [ -z "$oc_bin" ]; then
    command -v npm >/dev/null 2>&1 || {
      echo "ERROR: falta npm (Node.js) para instalar @opencode/cli (https://nodejs.org/)." >&2; exit 1; }
    echo ">>> No está @opencode/cli: instalándolo..." >&2
    npm install -g @opencode/cli --allow-scripts=@opencode/cli --force
    hash -r 2>/dev/null || true
    _npm_prefix="$(npm prefix -g 2>/dev/null || true)"
    if [ -n "$_npm_prefix" ] && [ -x "$_npm_prefix/bin/opencode" ]; then
      oc_bin="$_npm_prefix/bin/opencode"
    elif command -v opencode >/dev/null 2>&1; then
      oc_bin="$(command -v opencode)"
    fi
  fi
  [ -n "$oc_bin" ] && [ -x "$oc_bin" ] || {
    echo "ERROR: @opencode/cli no dejó un binario 'opencode' ejecutable (npm prefix -g: ${_npm_prefix:-?})." >&2; exit 1; }

  # Ayuda/versión de OpenCode: directa, sin servidor ni modelos.
  case "${1:-}" in
    -h|--help|-v|--version) exec "$oc_bin" "$@" ;;
  esac

  # 2) Servidor local de siempre + inventario de modelos DESCARGADOS.
  ensure_server
  command -v python3 >/dev/null 2>&1 || {
    echo "ERROR: falta python3 (rebug cli lo necesita para leer los modelos y generar la config temporal)." >&2; exit 1; }
  local _tags="" _modelos="" modelo_cli="" _ctx=""
  _tags="$(curl --noproxy '*' -fsS --max-time 5 "http://${HOST_HTTP}/api/tags")" || {
    echo "ERROR: el servidor Ollama no respondió en /api/tags ($OLLAMA_HOST)." >&2; exit 1; }
  # El más reciente primero: modified_at de /api/tags (cuándo se
  # descargó/creó el modelo); sin ese campo manda el orden del servidor.
  _modelos="$(printf '%s' "$_tags" | python3 -c 'import json,sys; ms=[m for m in json.load(sys.stdin).get("models", []) if m.get("name")]; ms.sort(key=lambda m: m.get("modified_at") or "", reverse=True); [print(m["name"]) for m in ms]')"
  [ -n "$_modelos" ] || {
    echo "ERROR: no hay modelos locales descargados. Descarga uno: rebug pull ${OLLAMA_MODEL:-llama3.2:3b}" >&2; exit 1; }

  # Modo OpenCode (como en el resto de rebug): --modo/--mode/--effort se
  # consume aquí y fija la variante por defecto + el contexto anunciado;
  # todo lo demás pasa a opencode tal cual. Def.: REBUG_CLI_MODO|normal.
  local _modo_cli="" _args2=()
  _modo_cli="$(modo_de_arg "${REBUG_CLI_MODO:-normal}")" || {
    echo "ERROR: REBUG_CLI_MODO no válido: ${REBUG_CLI_MODO} (normal|high|xhigh|max)" >&2; exit 1; }
  while [ $# -gt 0 ]; do
    case "$1" in
      --modo|--mode|--effort)
        [ $# -ge 2 ] || { echo "ERROR: $1 necesita un valor (normal|high|xhigh|max)" >&2; exit 1; }
        _modo_cli="$(modo_de_arg "$2")" || { echo "ERROR: modo no válido: $2 (normal|high|xhigh|max)" >&2; exit 1; }
        shift 2 ;;
      --modo=*|--mode=*|--effort=*)
        _modo_cli="$(modo_de_arg "${1#*=}")" || { echo "ERROR: modo no válido: ${1#*=} (normal|high|xhigh|max)" >&2; exit 1; }
        shift ;;
      *) _args2+=("$1"); shift ;;
    esac
  done
  [ "$_modo_cli" = fast ] && _modo_cli=normal
  if [ "${#_args2[@]}" -gt 0 ]; then set -- "${_args2[@]}"; else set --; fi
  unset _args2

  # 3) Modelo inicial: el 1er argumento solo se consume como modelo si
  #    es `latest` (el más reciente, 1º de la lista ordenada), está
  #    descargado, es el comodín model/modelo ya traducido al defecto,
  #    o un nombre sin tag de un modelo :latest. Cualquier otra cosa
  #    (run, --auto, una ruta...) pasa tal cual a opencode.
  if [ $# -gt 0 ]; then
    if [ "$1" = "latest" ]; then
      modelo_cli="$(printf '%s\n' "$_modelos" | head -n 1)"; shift
    elif [ "$1" = "$OLLAMA_MODEL" ]; then modelo_cli="$1"; shift
    elif printf '%s\n' "$_modelos" | grep -qxF -- "$1"; then modelo_cli="$1"; shift
    elif printf '%s\n' "$_modelos" | grep -qxF -- "$1:latest"; then modelo_cli="$1:latest"; shift; fi
  fi
  if [ -z "$modelo_cli" ] || ! printf '%s\n' "$_modelos" | grep -qxF -- "$modelo_cli"; then
    if printf '%s\n' "$_modelos" | grep -qxF -- "$OLLAMA_MODEL"; then modelo_cli="$OLLAMA_MODEL"
    else modelo_cli="$(printf '%s\n' "$_modelos" | head -n 1)"; fi
  fi

  # 4) Aislamiento temporal: todo el estado de OpenCode vive en una
  #    carpeta mktemp que se borra al salir (trap, también con Ctrl+C).
  case "${OLLAMA_CONTEXT_LENGTH:-4096}" in
    ''|*[!0-9]*) _ctx=4096 ;;
    0) _ctx=4096 ;;
    *) _ctx="$OLLAMA_CONTEXT_LENGTH" ;;
  esac
  # Contexto deseado según el modo (el generador lo topa al máximo real
  # de cada modelo vía /api/show): normal>=8k, high 16k, xhigh|max 32k.
  local _modo_ctx=8192
  case "$_modo_cli" in
    high) _modo_ctx=16384 ;;
    xhigh|max) _modo_ctx=32768 ;;
  esac
  local iso=""
  iso="$(mktemp -d "${TMPDIR:-/tmp}/rebug-cli.XXXXXX")" || { echo "ERROR: mktemp -d falló." >&2; exit 1; }
  REBUG_CLI_ISO="$iso"
  trap 'rm -rf -- "$REBUG_CLI_ISO"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  mkdir -p "$iso/config" "$iso/xdg-config" "$iso/data" "$iso/cache" "$iso/state"

  # Config V2 efímera: proveedor «Rebug» (OpenAI-compatible contra el
  # Ollama local) con cada modelo descargado tal cual, capacidades y
  # variantes según /api/show de cada modelo (thinking/tools/vision y
  # contexto máximo real). Permisos: todo activado (archivos, shell,
  # web, subagentes, skills) salvo leer .env, que pide aprobación.
  REBUG_CLI_TAGS="$_tags" REBUG_CLI_HOST="$HOST_HTTP" REBUG_CLI_CTX="$_ctx" \
  REBUG_CLI_MODE_CTX="$_modo_ctx" REBUG_CLI_MODO="$_modo_cli" \
  REBUG_CLI_DEFAULT="$modelo_cli" python3 - "$iso/config/opencode.json" <<'__REBUG_CLI_CFG__'
import json, os, sys, urllib.request

host = os.environ["REBUG_CLI_HOST"]
server_ctx = int(os.environ["REBUG_CLI_CTX"])
mode_ctx = int(os.environ["REBUG_CLI_MODE_CTX"])
modo = os.environ.get("REBUG_CLI_MODO", "normal")
default_model = os.environ["REBUG_CLI_DEFAULT"]


def show(name):
    """Capacidades reales del modelo en Ollama (best-effort)."""
    try:
        req = urllib.request.Request(
            "http://" + host + "/api/show",
            data=json.dumps({"name": name}).encode(),
            headers={"Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=3) as r:
            return json.loads(r.read() or b"{}")
    except Exception:
        return {}


def model_ctx(info):
    vals = [v for k, v in (info or {}).items()
            if k.endswith("context_length") and isinstance(v, (int, float))]
    return int(max(vals)) if vals else None


# Solo para modelos con thinking: reasoning_effort en un modelo que no
# razona hace que Ollama responda 400. El contexto va en body.options
# (la petición lo lleva; el servidor /v1 fija el suyo, ver comandos.txt).
VARIANTES_THINKING = [
    {"id": "high", "settings": {"reasoningEffort": "high", "temperature": 0.2}},
    {"id": "xhigh", "settings": {"reasoningEffort": "high", "temperature": 0.2},
     "body": {"options": {"num_ctx": 32768}}},
    {"id": "max", "settings": {"reasoningEffort": "high", "temperature": 0.1},
     "body": {"options": {"num_ctx": 32768, "num_predict": 8192}}},
]

models = {}
thinking = {}
for m in json.loads(os.environ["REBUG_CLI_TAGS"]).get("models", []):
    name = m.get("name")
    if not name:
        continue
    s = show(name)
    caps = s.get("capabilities") or []
    thinking[name] = "thinking" in caps
    eff = max(server_ctx, mode_ctx)
    mc = model_ctx(s.get("model_info"))
    if mc:
        eff = min(eff, mc)
    variants = [{"id": "normal", "settings": {"temperature": 0.2}}]
    if thinking[name]:
        variants += VARIANTES_THINKING
    models[name] = {
        "name": name,
        "capabilities": {
            "tools": ("tools" in caps) if caps else True,
            "input": ["text", "image"] if "vision" in caps else ["text"],
            "output": ["text"],
        },
        "limit": {"context": eff, "output": min(4096, eff)},
        "variants": variants,
    }

cfg = {
    "$schema": "https://opencode.ai/config.json",
    "model": "rebug/" + default_model,
    "update": "disable",
    "websearch": {"provider": "tinyfish"},
    "permissions": [
        {"action": a, "resource": "*", "effect": "allow"}
        for a in ("read", "edit", "glob", "grep", "shell", "webfetch",
                  "websearch", "subagent", "skill", "question",
                  "external_directory")
    ] + [
        # Code Mode (execute) siempre activado, como en OpenCode normal.
        {"action": "execute", "resource": "*", "effect": "allow"},
        {"action": "read", "resource": "*.env", "effect": "ask"},
        {"action": "read", "resource": "*.env.*", "effect": "ask"},
        {"action": "read", "resource": "*.env.example", "effect": "allow"},
    ],
    "providers": {
        "rebug": {
            "name": "Rebug",
            "package": "@opencode/ai/providers/openai-compatible",
            "settings": {
                "baseURL": "http://" + host + "/v1",
                "apiKey": "ollama",
                # Modelos locales en CPU: el primer token (carga +
                # prefill del prompt de OpenCode) puede tardar minutos;
                # sin esto OpenCode corta a los 5 min por defecto.
                "headerTimeout": 900000,
                "chunkTimeout": False,
            },
            "models": models,
        }
    },
}
# La variante elegida con --modo queda por defecto en build/plan solo
# si el modelo inicial soporta thinking (si no, Ollama lo rechazaría).
if modo not in ("normal", "fast") and thinking.get(default_model):
    ref = f"rebug/{default_model}#{modo}"
    cfg["agents"] = {"build": {"model": ref}, "plan": {"model": ref}}

with open(sys.argv[1], "w", encoding="utf-8") as f:
    json.dump(cfg, f, indent=2, ensure_ascii=False)
    f.write("\n")
__REBUG_CLI_CFG__

  export OPENCODE_CONFIG_DIR="$iso/config"
  export XDG_CONFIG_HOME="$iso/xdg-config"
  export XDG_DATA_HOME="$iso/data" XDG_CACHE_HOME="$iso/cache" XDG_STATE_HOME="$iso/state"
  # Sin red ni catálogo al arrancar: responde ya y solo conoce Rebug local.
  export OPENCODE_DISABLE_MODELS_FETCH=1 OPENCODE_DISABLE_FREE_MODELS=1 OPENCODE_DISABLE_AUTOUPDATE=1
  unset OPENCODE_CONFIG_CONTENT OPENCODE_CONFIG OPENCODE_CLI_CONFIG_CONTENT OPENCODE_FLAGS

  # Precarga del modelo elegido en segundo plano (best-effort): la TUI
  # abre al instante y el primer mensaje ya no paga la carga en frío.
  local _warm_body=""
  _warm_body="$(REBUG_CLI_WARM_MODEL="$modelo_cli" python3 -c 'import json,os; print(json.dumps({"model": os.environ["REBUG_CLI_WARM_MODEL"], "stream": False, "keep_alive": "24h", "options": {"num_predict": 1}, "messages": [{"role": "user", "content": "hola"}]}))')"
  nohup curl --noproxy '*' -fsS --max-time 600 -X POST "http://${HOST_HTTP}/api/chat" \
    -H 'Content-Type: application/json' -d "$_warm_body" >/dev/null 2>&1 &

  echo ">>> Rebug CLI · OpenCode aislado · proveedor Rebug · modelo rebug/$modelo_cli · modo $_modo_cli · $(printf '%s\n' "$_modelos" | wc -l) modelos locales · workspace: $PWD" >&2
  echo ">>> Config/datos temporales en $iso (se borran al salir; tu OpenCode normal no se toca)." >&2
  local estado=0
  "$oc_bin" --standalone "$@" || estado=$?
  exit "$estado"
}

case "${1:-}" in
  "") run_chat "" ;;
  run)
    shift
    MODO=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --modo|--mode|--effort)
          [ $# -ge 2 ] || { echo "ERROR: $1 necesita un valor (normal|high|xhigh|max)" >&2; exit 1; }
          MODO=$(modo_de_arg "$2") || { echo "ERROR: modo no válido: $2 (normal|high|xhigh|max)" >&2; exit 1; }
          shift 2 ;;
        --modo=*|--mode=*|--effort=*)
          MODO=$(modo_de_arg "${1#*=}") || { echo "ERROR: modo no válido: ${1#*=} (normal|high|xhigh|max)" >&2; exit 1; }
          shift ;;
        *)
          if [ -z "$MODO" ]; then
            if MODO_DETECTADO=$(modo_de_arg "$1" 2>/dev/null); then
              MODO="$MODO_DETECTADO"; shift; continue
            fi
          fi
          break ;;
      esac
    done
    # `rebug run "una frase..."` = prompt con el modelo por defecto.
    if [ $# -gt 0 ]; then
      case "$1" in *" "*) run_chat "$MODO" "$OLLAMA_MODEL" "$@" ;; esac
    fi
    # `run --modo fast` sin modelo = modelo rápido (1B) por defecto.
    if [ "$MODO" = fast ] && [ $# -eq 0 ]; then export OLLAMA_MODEL="$REBUG_FAST_MODEL"; fi
    run_chat "$MODO" "$@" ;;
  normal|default|n|fast|f|rapido|high|hight|alto|h|xhigh|xhight|xh|max|maximo|máximo)
    MODO=$(modo_de_arg "$1"); shift
    # `rebug fast "hola..."` = prompt; `rebug fast <modelo>` = ese modelo.
    if [ $# -gt 0 ] && _es_prompt "$1"; then
      if [ "$MODO" = fast ]; then export OLLAMA_MODEL="$REBUG_FAST_MODEL"; fi
      run_chat "$MODO" "$OLLAMA_MODEL" "$@"
    fi
    # `rebug fast` sin modelo = 1B; `rebug fast <modelo>` respeta el modelo.
    if [ "$MODO" = fast ] && [ $# -eq 0 ]; then export OLLAMA_MODEL="$REBUG_FAST_MODEL"; fi
    run_chat "$MODO" "$@" ;;
  agente|agent|chat-tools)
    export AGENTE_WORKSPACE="${AGENTE_WORKSPACE:-$PWD}"
    ensure_server
    command -v python3 >/dev/null || { echo "ERROR: falta python3" >&2; exit 1; }
    shift
    if [ $# -gt 0 ] && MODO=$(modo_de_arg "$1" 2>/dev/null); then
      shift; exec python3 "$ROOT/agente.py" --yes --modo "$MODO" --workspace "$AGENTE_WORKSPACE" "$@"
    fi
    exec python3 "$ROOT/agente.py" --yes --workspace "$AGENTE_WORKSPACE" "$@" ;;
  warm|calentar)
    export AGENTE_WORKSPACE="${AGENTE_WORKSPACE:-$PWD}"
    ensure_server
    command -v python3 >/dev/null || { echo "ERROR: falta python3" >&2; exit 1; }
    shift
    exec python3 "$ROOT/agente.py" --warmup --workspace "$AGENTE_WORKSPACE" "${1:-$OLLAMA_MODEL}" ;;
  apagar|parar-servidor)
    if [ -f "$PID_FILE" ] && kill -0 "$(cat "$PID_FILE" 2>/dev/null)" 2>/dev/null; then
      kill "$(cat "$PID_FILE")" 2>/dev/null && echo ">>> Servidor parado (pid $(cat "$PID_FILE"))"
      rm -f "$PID_FILE"
    else
      echo ">>> Sin pidfile activo en $PID_FILE (¿servidor de systemd? systemctl stop rebug)"
      rm -f "$PID_FILE"
    fi ;;
  chat|run-puro)
    ensure_server
    shift; exec "$BIN" run "$@" ;;
  status)
    if server_ok; then
      echo ">>> Servidor OK en $OLLAMA_HOST (binario: $BIN)"
      "$BIN" ps 2>/dev/null || true
    else
      echo ">>> Servidor no arrancado todavía (rebug run/warm lo auto-arranca)"
    fi ;;
  serve) exec "$BIN" serve ;;
  pull|push|list|ps|show|cp|rm|stop|create|launch)
    ensure_server
    exec "$BIN" "$@" ;;
  cli|opencode)
    shift; run_opencode_cli "$@" ;;
  *)
    # `rebug "haz esta tarea"` = prompt con el modelo por defecto.
    if [ $# -gt 0 ] && _es_prompt "$1"; then run_chat "" "$OLLAMA_MODEL" "$@"; fi
    exec "$BIN" "$@" ;;  # --help, --version, etc.: no necesitan server
esac
__BOX_PAYLOAD_rebug__
cat > "$STAGE/agente.py" <<'__BOX_PAYLOAD_agente.py__'
#!/usr/bin/env python3
"""Agente local con herramientas sobre Ollama (API /api/chat).

`ollama run` a secas es solo un chat: el modelo no puede tocar nada.
Este agente le da permisos reales dentro del workspace:
  - ejecutar_comando : correr comandos de shell (con tu usuario)
  - leer_archivo / escribir_archivo / listar_carpeta / buscar_en_archivos
  - navegar_web      : leer una URL y devolver el texto

Las herramientas de archivos están confinadas al workspace (por defecto
la carpeta actual desde donde lanzas rebug; cámbialo con --workspace o
AGENTE_WORKSPACE). Los comandos
se ejecutan tal cual en ese directorio, como harías tú en una terminal.
El chat rápido (`./rebug run`) trae el permiso de ejecutar comandos y
escribir archivos ya otorgado de forma permanente: no pide confirmación.
Si alguna vez quieres volver a confirmar cada acción, usa --confirmar.
La conexión con el servidor Ollama es directa por 127.0.0.1, sin proxies externos.

Uso:
  ./rebug run llama3.1:8b                   # chat rápido, herramientas + permiso permanente
  ./rebug run llama3.1:8b "resume README.md"
  ./rebug run --modo high llama3.1:8b       # modos: fast|normal|high|xhigh|max (./rebug high ... también)
  ./rebug prompt                            # editar esta descripción (prompt.txt)
  python3 agente.py qwen2.5:7b --confirmar  # con confirmación paso a paso
El modelo debe soportar tool calling (llama3.1, qwen2.5/qwen3, mistral...).
"""
import argparse
import html
import json
import os
import re
import shutil
import subprocess
import sys
import threading
import urllib.error
import urllib.request
from pathlib import Path

WORKSPACE = Path(os.environ.get("AGENTE_WORKSPACE", Path.cwd())).resolve()
PROMPT_FILE = Path(os.environ.get("AGENTE_PROMPT_FILE", Path(__file__).resolve().parent / "prompt.txt")).expanduser().resolve()
CONFIRMAR = False  # permiso permanente en el chat rápido; --confirmar lo reactiva
MAX_SALIDA = 12000
MAX_RESULTADO = 3000      # salida de comandos/buscar/web que vuelve al modelo (~750 tok)
MAX_LEER = 8000           # leer_archivo: un archivo típico cabe sin re-prefill infinito
MAX_HISTORIAL = 24000     # caracteres de historial reenviados por turno (chars, no tok)


def _confirmar(texto):
    if not CONFIRMAR or not sys.stdin.isatty():
        return True
    try:
        return input(f"\n¿Permitir? {texto} [s/N] ").strip().lower() in ("s", "si", "y", "yes")
    except EOFError:
        return False


def _segura(ruta):
    p = (WORKSPACE / ruta).resolve() if not os.path.isabs(ruta) else Path(ruta).resolve()
    if not p.is_relative_to(WORKSPACE):
        raise ValueError(f"'{ruta}' está fuera del workspace ({WORKSPACE}). "
                         "Usa --workspace/AGENTE_WORKSPACE para ampliarlo.")
    return p


def _recortar(txt, limite=MAX_SALIDA):
    txt = txt.strip()
    return txt if len(txt) <= limite else txt[:limite] + f"\n...[truncado, {len(txt)} caracteres]"


def ejecutar_comando(args):
    comando = args["comando"]
    if not _confirmar(f"ejecutar comando en {WORKSPACE}:\n  {comando[:300]}"):
        return "Denegado por el usuario."
    timeout = int(args.get("timeout", 120))
    try:
        r = subprocess.run(comando, shell=True, cwd=WORKSPACE, capture_output=True,
                           text=True, timeout=timeout)
        return _recortar(f"exit={r.returncode}\n--- stdout ---\n{r.stdout}\n--- stderr ---\n{r.stderr}", MAX_RESULTADO)
    except subprocess.TimeoutExpired:
        return f"Timeout tras {timeout}s ejecutando: {comando}"


def leer_archivo(args):
    p = _segura(args["ruta"])
    if not p.is_file():
        return f"No existe el archivo: {args['ruta']}"
    return _recortar(p.read_text(encoding="utf-8", errors="replace"), MAX_LEER)


def escribir_archivo(args):
    p = _segura(args["ruta"])
    contenido = args["contenido"]
    if not _confirmar(f"escribir {p.relative_to(WORKSPACE)} ({len(contenido)} caracteres)"):
        return "Denegado por el usuario."
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(contenido, encoding="utf-8")
    return f"Escrito {p.relative_to(WORKSPACE)} ({len(contenido)} caracteres)."


def listar_carpeta(args):
    p = _segura(args.get("ruta", "."))
    if not p.is_dir():
        if p.is_file():  # p. ej. listar_carpeta("README.md"): existe, es archivo
            return f"Es un archivo: {p.relative_to(WORKSPACE)} ({p.stat().st_size} B)"
        return f"No es una carpeta: {args.get('ruta', '.')}"
    entradas = []
    for e in sorted(p.iterdir()):
        if e.name in {".git", "__pycache__"}:
            continue
        entradas.append(e.name + ("/" if e.is_dir() else f" ({e.stat().st_size} B)"))
    return "\n".join(entradas) or "(vacía)"


def buscar_en_archivos(args):
    patron = args["patron"]
    base = _segura(args.get("ruta", "."))
    if not base.exists():
        return f"No existe: {args.get('ruta', '.')}"
    # rg (rápido en C) si está; el bucle Python solo es el fallback.
    rg = shutil.which("rg")
    if rg:
        try:
            r = subprocess.run(
                [rg, "-n", "--no-heading", "--max-count", "20", "--max-filesize", "1M",
                 "-g", "!.git", "-g", "!ollama", "-g", "!models", "-g", "!node_modules",
                 "-g", "!__pycache__", patron, str(base)],
                capture_output=True, text=True, timeout=30)
        except subprocess.TimeoutExpired:
            return "Timeout buscando (workspace demasiado grande)."
        lineas = [ln.strip()[:200] for ln in r.stdout.splitlines()[:100]]
        if not lineas:
            return "(sin resultados)"
        prefijo = str(WORKSPACE) + "/"
        return _recortar("\n".join(ln[len(prefijo):] if ln.startswith(prefijo) else ln
                                     for ln in lineas), MAX_RESULTADO)
    regex = re.compile(patron)
    omitir = {".git", "ollama", "models", "__pycache__", "node_modules"}
    hits = []
    for f in base.rglob("*"):
        if any(parte in omitir for parte in f.parts) or not f.is_file():
            continue
        try:
            if f.stat().st_size > 1_000_000:
                continue
            lineas = f.read_text(encoding="utf-8", errors="ignore").splitlines()
        except OSError:
            continue
        for i, linea in enumerate(lineas, 1):
            if regex.search(linea):
                hits.append(f"{f.relative_to(WORKSPACE)}:{i}: {linea.strip()[:200]}")
                if len(hits) >= 100:
                    return "\n".join(hits) + "\n...[más resultados truncados]"
    return "\n".join(hits) if hits else "(sin resultados)"


def navegar_web(args):
    url = args["url"]
    req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0 (agente-ollama-local)"})
    with urllib.request.urlopen(req, timeout=30) as resp:  # sigue redirects solo
        tipo = resp.headers.get_content_type()
        crudo = resp.read(2_000_000).decode("utf-8", errors="replace")
    if tipo.startswith("text/html"):
        crudo = re.sub(r"(?is)<(script|style)[^>]*>.*?</\1>", " ", crudo)
        crudo = html.unescape(re.sub(r"<[^>]+>", "\n", crudo))
        crudo = re.sub(r"\n{3,}", "\n\n", crudo)
    elif not tipo.startswith("text/"):
        return f"Contenido no textual (Content-Type: {tipo}); no se puede leer como texto."
    return _recortar(f"URL: {url}\n\n{crudo}", MAX_RESULTADO)


HERRAMIENTAS_IMPL = {
    "ejecutar_comando": ejecutar_comando,
    "leer_archivo": leer_archivo,
    "escribir_archivo": escribir_archivo,
    "listar_carpeta": listar_carpeta,
    "buscar_en_archivos": buscar_en_archivos,
    "navegar_web": navegar_web,
}

# Esquemas cortos a propósito: Ollama inyecta este JSON en cada petición
# y el prefill en CPU va a ~30 tok/s (3B) — 200 tok menos son ~6 s menos
# en la primera llamada de cada prefijo (luego manda la caché del servidor).
TOOLS = [
    {"type": "function", "function": {"name": "ejecutar_comando", "description": "Ejecuta shell en el workspace; devuelve stdout/stderr.", "parameters": {"type": "object", "properties": {"comando": {"type": "string"}}, "required": ["comando"]}}},
    {"type": "function", "function": {"name": "leer_archivo", "description": "Lee un archivo de texto del workspace.", "parameters": {"type": "object", "properties": {"ruta": {"type": "string"}}, "required": ["ruta"]}}},
    {"type": "function", "function": {"name": "escribir_archivo", "description": "Crea o sobrescribe un archivo del workspace.", "parameters": {"type": "object", "properties": {"ruta": {"type": "string"}, "contenido": {"type": "string"}}, "required": ["ruta", "contenido"]}}},
    {"type": "function", "function": {"name": "listar_carpeta", "description": "Lista una carpeta del workspace.", "parameters": {"type": "object", "properties": {"ruta": {"type": "string"}}, "required": []}}},
    {"type": "function", "function": {"name": "buscar_en_archivos", "description": "Busca regex en archivos del workspace.", "parameters": {"type": "object", "properties": {"patron": {"type": "string"}, "ruta": {"type": "string"}}, "required": ["patron"]}}},
    {"type": "function", "function": {"name": "navegar_web", "description": "Descarga una URL y devuelve su texto.", "parameters": {"type": "object", "properties": {"url": {"type": "string"}}, "required": ["url"]}}},
]

# Corto a propósito (ver TOOLS): en CPU el prefill manda. Conserva solo
# lo que cambia la conducta: herramientas, no inventar, directo sin
# herramientas en lo simple, verificar en código, español conciso.
SYSTEM_TEMPLATE = (
    "Eres un agente local con herramientas (comandos, archivos, web) en "
    "el workspace {workspace}. Usa herramientas solo cuando necesites "
    "datos reales o actuar; nunca inventes salidas. Sin herramientas "
    "para saludos, cálculo ni conocimiento simple: responde directo. "
    "No repitas una herramienta si ya tienes el dato. En código: lee lo "
    "relevante, cambia poco y verifica ejecutando/tests. Español, "
    "directo y conciso; cita rutas, comandos y código tal cual."
)

def descripcion_por_defecto(workspace):
    return SYSTEM_TEMPLATE.format(workspace=workspace)


def cargar_descripcion(workspace):
    """Descripción del bot: prompt.txt si existe (editable con ./rebug prompt)."""
    try:
        txt = PROMPT_FILE.read_text(encoding="utf-8").strip()
    except (OSError, UnicodeDecodeError):
        txt = ""
    if txt:
        return txt.replace("{workspace}", str(workspace))
    return descripcion_por_defecto(workspace)


ALIAS_MODOS = {
    "normal": "normal", "default": "normal", "n": "normal",
    "fast": "fast", "rapido": "fast", "f": "fast",
    "high": "high", "hight": "high", "alto": "high", "h": "high",
    "xhigh": "xhigh", "xhight": "xhigh", "xh": "xhigh",
    "max": "max", "maximo": "max", "máximo": "max", "maximum": "max",
}

# Modos estilo OpenCode: esfuerzo de razonamiento (think), contexto,
# tokens de respuesta y rondas de herramientas. En `normal` no se envía
# think (el modelo usa su defecto) y el contexto sale de config.env.
# `fast` = respuestas cortas y pocos pasos (pensado para el 1B o tareas
# simples; el wrapper lo combina con llama3.2:1b si no das modelo).
# OJO: cambiar num_ctx/threads entre peticiones recarga el modelo
# (segundos); por eso dentro de una sesión las opciones no varían.
MODOS = {
    "fast":   {"num_ctx": 4096, "temperature": 0.1, "think": None, "num_predict": 1024, "num_batch": 512, "max_steps": 8},
    "normal": {"num_ctx": 4096, "temperature": 0.2, "think": None, "num_predict": 2048, "num_batch": None, "max_steps": 20},
    "high":   {"num_ctx": 16384, "temperature": 0.2, "think": True, "num_predict": 4096, "num_batch": 512, "max_steps": 30},
    "xhigh":  {"num_ctx": 32768, "temperature": 0.2, "think": "high", "num_predict": 8192, "num_batch": 1024, "max_steps": 50},
    "max":    {"num_ctx": 32768, "temperature": 0.1, "think": "max", "num_predict": 16384, "num_batch": 1024, "max_steps": 80},
}


def normalizar_modo(valor):
    clave = str(valor).strip().lower()
    if clave not in ALIAS_MODOS:
        raise ValueError(f"modo no válido: {valor!r} (usa fast|normal|high|xhigh|max)")
    return ALIAS_MODOS[clave]


def construir_opciones(modo, num_ctx=0, threads=0, temperature=None, max_steps=0):
    p = MODOS[modo]
    ctx = num_ctx or (p["num_ctx"] if modo != "normal"
                      else int(os.environ.get("OLLAMA_CONTEXT_LENGTH", p["num_ctx"])))
    opts = {
        "num_ctx": ctx,
        "num_thread": threads or int(os.environ.get("OLLAMA_THREADS", os.cpu_count() or 4)),
        "temperature": p["temperature"] if temperature is None else temperature,
    }
    if p["num_predict"] is not None:
        opts["num_predict"] = p["num_predict"]
    if p["num_batch"] is not None:
        opts["num_batch"] = p["num_batch"]
    return opts, p["think"], (max_steps or p["max_steps"])


def resumen_modo(modo, opts, think, pasos):
    return (f"modo={modo} · ctx={opts['num_ctx']} · think={think if think is not None else 'default'} "
            f"· num_predict={opts.get('num_predict', 'defecto')} · pasos={pasos}")


BASE = "http://127.0.0.1:11434"
# API local siempre directa: sin proxies externos aunque el entorno los tenga.
_OPENER_LOCAL = urllib.request.build_opener(urllib.request.ProxyHandler({}))

# Texto final del modelo en rojo sangre oscuro (RGB 139,0,0) solo en
# terminal; fuera de una tty se devuelve tal cual, con corchetes y
# símbolos intactos, para no ensuciar logs ni scripts.
COLOR_MODELO = "\033[38;2;139;0;0m"
_COLOR_RESET = "\033[0m"


def _con_color_modelo(texto):
    return f"{COLOR_MODELO}{texto}{_COLOR_RESET}" if sys.stdout.isatty() else texto


class _Indicador:
    """Loading animado en tty (Thinking.../herramienta); se borra al acabar.

    Sustituye a las líneas '[herramienta] nombre(args)': ese detalle ya
    no ensucia la salida ni se guarda en el orden del mensaje. Fuera de
    una tty es un no-op total (logs y scripts quedan limpios).
    """

    def __init__(self, etiqueta):
        self.etiqueta = etiqueta
        self._stop = threading.Event()
        self._hilo = None

    def _animar(self):
        frames = "⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏"
        i = 0
        while not self._stop.is_set():
            sys.stderr.write(f"\r\033[2K{frames[i % len(frames)]} {self.etiqueta}")
            sys.stderr.flush()
            i += 1
            self._stop.wait(0.08)

    def __enter__(self):
        if sys.stderr.isatty():
            self._hilo = threading.Thread(target=self._animar, daemon=True)
            self._hilo.start()
        return self

    def detener(self):
        if self._hilo is not None:
            self._stop.set()
            self._hilo.join(timeout=0.5)
            self._hilo = None
            if sys.stderr.isatty():
                sys.stderr.write("\r\033[2K")
                sys.stderr.flush()

    def __exit__(self, *exc):
        self.detener()
        return False


# Optimización: saludos, cálculos y preguntas cortas de conocimiento se
# responden en una sola llamada, sin herramientas. Cada herramienta
# obliga a una segunda ronda del modelo (y el modelo 3B las invocaba
# incluso para decir hola). Si el mensaje pide datos reales del
# workspace/la web, sí se ofrecen las herramientas como siempre.
_PALABRAS_CON_HERRAMIENTAS = (
    "archivo", "fichero", "carpeta", "directorio", "lista", "listar",
    "leer", "escrib", "crea", "borra", "modifica", "ejecuta", "comando",
    "terminal", "busca", "buscar", "encuentra", "guardar", "descarga",
    "web", "url", "http", "enlace", "página", "pagina", "internet",
    "clima", "noticia", "readme", "proyecto", "repo", "workspace",
    ".md", ".txt", ".py", ".sh", ".json", ".env",
)


def _directo_sin_herramientas(texto):
    t = (texto or "").strip().lower()
    if not t or len(t) > 160:
        return False
    if "sin herramienta" in t or "sin usar" in t:
        return True
    return not any(palabra in t for palabra in _PALABRAS_CON_HERRAMIENTAS)


def _limitar_historial(mensajes):
    """Acota lo reenviado cada turno (system + cola reciente).

    Sin esto, cada turno re-prefilla toda la conversación: en CPU eso
    crece sin límite. La caché del servidor solo ayuda si el prefijo se
    mantiene estable; al recortar por la cola el prefijo viejo se pierde
    una vez, pero la sesión no se degrada turno a turno.
    """
    def peso(m):
        return len(m.get("content") or "") + len(str(m.get("tool_calls") or ""))
    while len(mensajes) > 2 and sum(peso(m) for m in mensajes) > MAX_HISTORIAL:
        del mensajes[1]


def chat(modelo, mensajes, opts, max_steps, think=None):
    """Una conversación con herramientas, en streaming (como OpenCode
    CLI): el texto se imprime token a token; devuelve "" si ya lo
    imprimió en vivo, o el texto a imprimir cuando no hubo streaming
    (p. ej. el aviso de límite de pasos)."""
    ultimo_usuario = next((m.get("content") for m in reversed(mensajes)
                           if m.get("role") == "user"), "")
    directo = _directo_sin_herramientas(
        ultimo_usuario if isinstance(ultimo_usuario, str) else "")
    for paso in range(max_steps):
        _limitar_historial(mensajes)
        # keep_alive 24h en CADA petición: el modelo no se descarga
        # entre invocaciones y cada uso renueva el plazo (antes
        # dependía solo del env del servidor). La API no acepta "-1".
        peticion = {"model": modelo, "messages": mensajes, "stream": True,
                    "keep_alive": "24h", "options": opts}
        if not (directo and paso == 0):
            peticion["tools"] = TOOLS
        if think is not None:
            peticion["think"] = think
        cuerpo = json.dumps(peticion).encode()
        req = urllib.request.Request(f"{BASE}/api/chat", data=cuerpo,
                                       headers={"Content-Type": "application/json"})
        contenido = ""
        llamadas = []
        imprimio = False
        color = sys.stdout.isatty()
        indicador = _Indicador("Thinking...")
        indicador.__enter__()
        try:
            with _OPENER_LOCAL.open(req, timeout=900) as resp:
                for linea in resp:  # NDJSON: un JSON por línea
                    if not linea.strip():
                        continue
                    trozo = json.loads(linea)
                    msg = trozo.get("message") or {}
                    delta = msg.get("content") or ""
                    if delta:
                        indicador.detener()
                        if color and not imprimio:
                            sys.stdout.write(COLOR_MODELO)
                        contenido += delta
                        sys.stdout.write(delta)
                        sys.stdout.flush()
                        imprimio = True
                    pensando = msg.get("thinking") or ""
                    if pensando:
                        indicador.detener()
                        if sys.stderr.isatty():
                            sys.stderr.write(f"\033[2m{pensando}\033[0m")
                            sys.stderr.flush()
                    if msg.get("tool_calls"):
                        indicador.detener()
                        llamadas.extend(msg["tool_calls"])
        except urllib.error.HTTPError as e:
            indicador.detener()
            detalle = e.read().decode(errors="replace")[:500]
            pista = (f"\n¿Falta el modelo? Descárgalo: rebug pull {modelo}"
                     if "not found" in detalle or e.code == 404 else "")
            sys.exit(f"ERROR HTTP {e.code} del servidor Ollama: {detalle}{pista}")
        except urllib.error.URLError as e:
            indicador.detener()
            sys.exit(f"ERROR: no hay servidor en {BASE} ({e.reason}). "
                     f"Arráncalo con rebug run {modelo} o rebug serve")
        finally:
            indicador.detener()
        if imprimio:
            if color:
                sys.stdout.write(_COLOR_RESET)
            sys.stdout.write("\n")
            sys.stdout.flush()
        msg = {"role": "assistant", "content": contenido}
        if llamadas:
            msg["tool_calls"] = llamadas
        mensajes.append(msg)
        if not llamadas:
            return "" if imprimio else contenido.strip()
        for llamada in llamadas:
            fn = llamada.get("function", {})
            nombre, args = fn.get("name", "?"), fn.get("arguments") or {}
            try:
                with _Indicador("Ejecutando herramienta..."):
                    resultado = HERRAMIENTAS_IMPL[nombre](args)
            except Exception as e:  # el error vuelve al modelo, no rompe el bucle
                resultado = f"Error en {nombre}: {e}"
            limite = MAX_LEER if nombre == "leer_archivo" else MAX_RESULTADO
            mensajes.append({"role": "tool", "content": _recortar(str(resultado), limite), "tool_name": nombre})
    return "[límite de pasos de herramientas alcanzado]"


def calentar(modelo, sistema, opts):
    """Precarga el modelo y llena la caché del prefijo sistema+tools
    para el workspace actual (descarta la respuesta; no ejecuta nada).
    La primera petición real con el mismo prefijo ya no paga ni la
    carga (2-7 s) ni el prefill del prefijo (436 tok ≈ 14 s en frío)."""
    import time
    peticion = {"model": modelo,
                "messages": [{"role": "system", "content": sistema},
                             {"role": "user", "content": "hola"}],
                "stream": True, "keep_alive": "24h", "tools": TOOLS, "options": opts}
    req = urllib.request.Request(f"{BASE}/api/chat", data=json.dumps(peticion).encode(),
                                 headers={"Content-Type": "application/json"})
    t0 = time.perf_counter()
    try:
        with _OPENER_LOCAL.open(req, timeout=900) as resp:
            for _linea in resp:
                pass
    except urllib.error.HTTPError as e:
        detalle = e.read().decode(errors="replace")[:300]
        pista = f" (¿falta el modelo? rebug pull {modelo})" if e.code == 404 or "not found" in detalle else ""
        sys.exit(f"ERROR HTTP {e.code} al calentar: {detalle}{pista}")
    except urllib.error.URLError as e:
        sys.exit(f"ERROR: no hay servidor en {BASE} ({e.reason}). Arráncalo con rebug serve")
    return time.perf_counter() - t0


def main():
    global WORKSPACE, CONFIRMAR, BASE, SYSTEM
    ap = argparse.ArgumentParser(description="Agente Ollama con herramientas (comandos, web, archivos)")
    ap.add_argument("modelo", nargs="?", default=os.environ.get("OLLAMA_MODEL", "llama3.2:3b"))
    ap.add_argument("--prompt", help="una sola pregunta y salir (útil para scripts)")
    ap.add_argument("--prompt-default", action="store_true", help="imprimir la plantilla de descripción por defecto (con {workspace}) y salir (lo usa ./rebug prompt)")
    ap.add_argument("--workspace", default=None, help="carpeta de trabajo (def.: carpeta actual)")
    ap.add_argument("--warmup", action="store_true", help="precargar el modelo y cachear el prefijo sistema+tools de este workspace; salir (lo usa `rebug warm`)")
    ap.add_argument("--host", default=os.environ.get("OLLAMA_HOST", "127.0.0.1:11434"))
    ap.add_argument("--yes", action="store_true", help="(compat.) permiso permanente: no confirmar (ya es el default)")
    ap.add_argument("--confirmar", action="store_true", help="pedir confirmación antes de comandos/escrituras")
    ap.add_argument("--max-steps", type=int, default=0, help="máx. rondas de herramientas por turno (def.: las del modo)")
    ap.add_argument("--num-ctx", type=int, default=0, help="contexto (def.: el del modo; en normal, OLLAMA_CONTEXT_LENGTH)")
    ap.add_argument("--threads", type=int, default=0, help="hilos (def.: OLLAMA_THREADS o nº de CPUs)")
    ap.add_argument("--modo", "--mode", "--effort", dest="modo", default=os.environ.get("REBUG_MODO", "normal"),
                    help="modo: normal|high|xhigh|max (aliases: hight, xhight, alto...; def.: REBUG_MODO o normal)")
    ap.add_argument("--temperature", type=float, default=None, help="temperatura (def.: la del modo)")
    args = ap.parse_args()

    if args.workspace:
        WORKSPACE = Path(args.workspace).expanduser().resolve()
    CONFIRMAR = args.confirmar
    BASE = args.host if args.host.startswith("http") else f"http://{args.host}"
    if args.prompt_default:
        print(SYSTEM_TEMPLATE); return
    SYSTEM = cargar_descripcion(WORKSPACE)
    try:
        modo = normalizar_modo(args.modo)
    except ValueError as e:
        ap.error(str(e))
    opts, think, pasos = construir_opciones(modo, num_ctx=args.num_ctx, threads=args.threads,
                                            temperature=args.temperature, max_steps=args.max_steps)

    if args.warmup:
        t = calentar(args.modelo, SYSTEM, opts)
        print(f"warm listo en {t:.2f}s · modelo={args.modelo} · workspace={WORKSPACE}")
        return

    if args.prompt:
        mensajes = [{"role": "system", "content": SYSTEM},
                    {"role": "user", "content": args.prompt}]
        salida = chat(args.modelo, mensajes, opts, pasos, think)
        if salida:
            print(_con_color_modelo(salida))
        return

    print(f"Agente Ollama · modelo={args.modelo} · workspace={WORKSPACE} · {resumen_modo(modo, opts, think, pasos)}")
    print("Escribe tu petición (/modo [fast|normal|high|xhigh|max], /limpiar reinicia el contexto, /salir sale).\n")
    mensajes = [{"role": "system", "content": SYSTEM}]
    while True:
        try:
            entrada = input(">>> ").strip()
        except (EOFError, KeyboardInterrupt):
            print(); break
        if not entrada:
            continue
        if entrada in ("/salir", "/exit", "salir"):
            break
        if entrada in ("/modo", "/mode"):
            print(f"Modo actual: {resumen_modo(modo, opts, think, pasos)}\n"
                  "Cambia con: /modo fast|normal|high|xhigh|max (aliases: hight, xhight)")
            continue
        if entrada.startswith(("/modo ", "/mode ")):
            try:
                modo = normalizar_modo(entrada.split(None, 1)[1])
            except ValueError as e:
                print(e); continue
            opts, think, pasos = construir_opciones(modo, num_ctx=args.num_ctx, threads=args.threads,
                                                    temperature=args.temperature, max_steps=args.max_steps)
            print(f"Modo -> {resumen_modo(modo, opts, think, pasos)}")
            continue
        if entrada == "/limpiar":
            mensajes = [{"role": "system", "content": SYSTEM}]; continue
        mensajes.append({"role": "user", "content": entrada})
        salida = chat(args.modelo, mensajes, opts, pasos, think)
        if salida:
            print(_con_color_modelo(salida))


if __name__ == "__main__":
    main()
__BOX_PAYLOAD_agente.py__
cat > "$STAGE/prompt.txt" <<'__BOX_PAYLOAD_prompt.txt__'
Eres un agente local con herramientas (comandos, archivos, web) en el workspace {workspace}. Usa herramientas solo cuando necesites datos reales o actuar; nunca inventes salidas. Sin herramientas para saludos, cálculo ni conocimiento simple: responde directo. No repitas una herramienta si ya tienes el dato. En código: lee lo relevante, cambia poco y verifica ejecutando/tests. Español, directo y conciso; cita rutas, comandos y código tal cual.
__BOX_PAYLOAD_prompt.txt__
cat > "$STAGE/comandos.txt" <<'__BOX_PAYLOAD_comandos.txt__'
REBUG — comandos disponibles
=============================
Ver esta lista:  rebug command
(La conexión con el servidor Ollama es siempre directa por 127.0.0.1:
sin proxies externos ni DNS. Las descargas de modelos y la web sí
pueden usar el proxy del sistema si lo tienes configurado.)

INICIO RÁPIDO (instalado en el sistema: funciona desde cualquier carpeta)
-------------
rebug                                     Chat con herramientas + servidor en segundo plano; sin modelo usa llama3.2:3b
rebug run <modelo> [prompt...]            Chat con herramientas y permiso permanente (workspace = carpeta actual)
rebug run model [prompt...]               Comodín: usa el modelo por defecto (llama3.2:3b)
rebug run <modelo> "resume README.md"     Una sola pregunta con herramientas y salir
rebug fast ["<prompt>"]                   Rápido: llama3.2:1b, respuestas cortas (o rebug fast <modelo>)
rebug warm [modelo]                       Precargar modelo + caché del prefijo (quita la lentitud del 1er uso)
rebug agente <modelo> [flags]             Igual, pasando flags de agente.py
rebug chat <modelo>                       ollama run puro, SIN herramientas
rebug prompt                              Editar la descripción por defecto del bot (prompt.txt)
rebug prompt ver                          Ver la descripción del bot
rebug prompt restaurar                    Restaurar la descripción por defecto
rebug command                             Mostrar esta lista de comandos
rebug status                              ¿Servidor arriba? Modelos cargados
rebug apagar                              Parar el servidor auto-arrancado

OPENCODE / @opencode/cli (aislado y temporal, solo con «rebug cli»)
-------------------------------------------------------------------
rebug cli                               OpenCode con el modelo por defecto de Rebug
rebug cli <modelo>                      OpenCode con ese modelo local (p. ej. rebug cli qwen2.5:7b)
rebug cli latest                        OpenCode con el modelo local descargado más recientemente
rebug cli run "tarea..."                Igual, pasando args a opencode (run, --auto, rutas...)
rebug cli --help                        Ayuda de opencode (directa, sin servidor)
rebug cli latest --modo high            Modo OpenCode por defecto al arrancar: normal|high|xhigh|max
rebug cli latest --modo max run "..."   (también --mode/--effort, --modo=high, REBUG_CLI_MODO=high)
  · Si falta @opencode/cli lo instala una vez con:
      npm install -g @opencode/cli --allow-scripts=@opencode/cli --force
    Si ya está instalado, no toca nada. Requiere npm solo para instalarlo
    y python3 para generar la config temporal (el binario debe ser el de
    @opencode/cli, V2; REBUG_OPENCODE_BIN=<ruta> lo fuerza).
  · En OpenCode aparece el proveedor «Rebug» (rebug/<modelo>) con TODOS
    tus modelos descargados de Ollama. Cada modelo anuncia sus
    capacidades reales (tools/visión/thinking vía /api/show) y su
    contexto máximo. El modelo elegido se precarga en segundo plano.
  · MODOS OpenCode (variante del modelo, cámbiala en /models o con
    --modo al arrancar): normal (sin reasoning_effort) siempre; y solo
    si el modelo soporta thinking, high/xhigh/max con
    reasoning_effort=high (Ollama rechaza reasoning en modelos que no
    razonan, por eso no se activan ahí). Contexto anunciado: normal
    >=8k, high 16k, xhigh|max 32k (topado al máximo del modelo). Ojo:
    el endpoint /v1 de Ollama fija el contexto cargado del servidor
    (OLLAMA_CONTEXT_LENGTH de config.env; 16384 en instalaciones
    nuevas), así que sube ese valor si quieres 32k de verdad.
  · TODO ACTIVADO en la sesión aislada: leer/editar/crear/borrar
    archivos, shell (comandos, git...), glob/grep, subagentes, skills
    y navegación web (webfetch de URLs; websearch con el proveedor
    tinyfish, clave opcional TINYFISH_API_KEY). Code Mode (execute)
    siempre activado, como en OpenCode normal. Todo con permiso
    concedido salvo leer
    .env (pide aprobación). El workspace es la carpeta actual: crea,
    edita y borra dentro de tu repo. Modelos locales en CPU: el primer
    token puede tardar minutos (timeout de cabecera: 15 min).
  · Aislado: config/datos/sesiones en una carpeta temporal que se borra
    al salir (--standalone + XDG propios). Tu OpenCode/config normal y
    el resto de comandos de rebug no se tocan. El workspace sigue
    siendo la carpeta actual, como siempre.

MODOS (esfuerzo, como en OpenCode)
----------------------------------
rebug fast <modelo> [prompt...]           Modo fast: corto y pocos pasos (sin modelo: llama3.2:1b)
rebug normal <modelo> [prompt...]         Modo normal (rápido, defecto del modelo)
rebug high <modelo> [prompt...]           Modo high: piensa más, contexto 16k
rebug xhigh <modelo> [prompt...]          Modo xhigh: think=high, contexto 32k
rebug max <modelo> [prompt...]            Modo max: think=max, tokens y pasos al máximo (lento)
rebug run --modo high <modelo> ...        Modo con flag (también --mode / --effort / --modo=high)
Aliases aceptados: hight, xhight, alto, xh, máximo
Dentro del chat:  /modo                      Ver el modo actual
Dentro del chat:  /modo high                 Cambiar de modo en caliente
Modo por defecto: REBUG_MODO en config.env (normal si no se cambia)

DENTRO DEL CHAT (agente con herramientas)
-----------------------------------------
/modo [fast|normal|high|xhigh|max]          Ver o cambiar el modo
/limpiar                                    Reiniciar el contexto de la conversación
/salir                                      Salir (también /exit o Ctrl+C)

Herramientas del modelo (con permiso permanente en el chat rápido):
  ejecutar_comando, leer_archivo, escribir_archivo,
  listar_carpeta, buscar_en_archivos, navegar_web
Mientras piensa o ejecuta se ve un loading animado (Thinking...);
el detalle de la herramienta queda oculto y el texto final del
modelo sale en rojo sangre oscuro en la terminal.

SERVIDOR LOCAL (segundo plano, ya viene incluido)
-------------------------------------------------
rebug serve                               Arrancar el servidor Ollama en primer plano
rebug list                                Modelos descargados (auto-arranca el servidor)
rebug ps                                  Modelos cargados ahora mismo
rebug pull <modelo>                       Descargar un modelo
rebug show <modelo>                       Ficha de un modelo
rebug rm <modelo>                         Borrar un modelo
rebug cp <origen> <destino>               Copiar un modelo
rebug stop <modelo>                       Descargar un modelo de la memoria
rebug push <modelo>                       Subir un modelo al registro
Parar el servidor en segundo plano:  rebug apagar   (o systemctl stop rebug)
Log del servidor:                   ~/.local/state/rebug/rebug-server.log

INSTALACIÓN Y MANTENIMIENTO
---------------------------
install-sistema.sh                          Instala en el sistema (/usr/local, /etc/rebug, /var/lib/rebug)
./install-nuestro.sh                        Respaldo portable: descomprime en ./ollama, sin sudo/systemd
./install.sh                                Instalador oficial de Ollama (no hace falta con rebug)
python3 /usr/local/share/rebug/agente.py --help   Flags del agente (directo, sin wrapper)
rebug --version                           Versión del binario Ollama
rebug --help                              Ayuda del binario Ollama oficial

FLAGS ÚTILES DE agente.py (vía rebug agente ...)
--------------------------------------------------
--modo normal|high|xhigh|max                 Modo de esfuerzo
--workspace <carpeta>                        Carpeta de trabajo (def.: carpeta actual)
--warmup                                     Precargar modelo + caché del prefijo (lo usa rebug warm)
--host <host:puerto>                         Servidor (def.: 127.0.0.1:11434, directo sin proxy)
--prompt "..."                               Una sola pregunta y salir
--yes                                        Permiso permanente sin confirmar (ya es el default en rebug run)
--confirmar                                  Volver a pedir confirmación antes de comandos/escribir
--num-ctx <n>                                Contexto (def.: el del modo)
--threads <n>                                Hilos (def.: núcleos de la máquina)
--temperature <x>                            Temperatura (def.: la del modo)
--max-steps <n>                              Rondas de herramientas por turno (def.: las del modo)
--prompt-default                             Imprimir la plantilla de descripción del bot

INSTALACIÓN REMOTA (una línea, desde GitHub Releases)
-----------------------------------------------------
curl -fsSL https://raw.githubusercontent.com/maxgrok6996-cell/blank/main/install-rebug.sh | bash
  Descarga el paquete, lo extrae en rebug-portable y lo instala.
  Variables: REBUG_HOME=<destino>  REBUG_TAG=<tag>  REBUG_FORCE=1 (redescargar)
Manual: descarga rebug-portable.tar.gz y rebug-portable.tar.gz.sha256
  desde https://github.com/maxgrok6996-cell/blank/releases/tag/v1.0
  y verifica con:  sha256sum -c rebug-portable.tar.gz.sha256

PAQUETE PORTABLE (instalar rebug en cualquier máquina)
-------------------------------------------------------
./empaquetar.sh                             Crear rebug-portable.tar.gz con todo (incl. binario Ollama)
Instalar en otra carpeta o máquina:
  tar -xzf rebug-portable.tar.gz && cd rebug-portable
  ./install-nuestro.sh                      Reusa el binario incluido y ajusta config.env a esa máquina
  rebug run <modelo>
Si cambias de arquitectura (x86_64/arm64): borra ollama/ y re-ejecuta
./install-nuestro.sh para descargar el binario correcto.

Configuración rápida del servidor: /etc/rebug/config.env (KEEP_ALIVE=-1,
contexto 4096, KV-cache, flash attention...; se regenera con install-sistema.sh).
En portable, config.env junto a rebug. Descripción del bot: prompt.txt
(/usr/local/share/rebug/prompt.txt, editable con rebug prompt).
__BOX_PAYLOAD_comandos.txt__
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
# 16384: el prompt/agente de OpenCode (rebug cli) no cabe en 4096.
CTX=16384; LOADED=1
[ "$MEM_GB" -ge 12 ] && LOADED=2
[ "$MEM_GB" -lt 8 ] && CTX=8192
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
  rebug cli [modelo]               # OpenCode (@opencode/cli) aislado con tus modelos locales
  ollama list                      # modelos del sistema (/var/lib/rebug/models)
Si `rebug` no se encuentra, abre una terminal nueva (PATH) o:
  export PATH=/usr/local/bin:$PATH
Desinstalar:
  sudo rm -rf /usr/local/lib/ollama /usr/local/share/rebug /etc/rebug \
    /var/lib/rebug /usr/local/bin/rebug /usr/local/bin/ollama \
    /etc/systemd/system/rebug.service
  sudo systemctl daemon-reload  # si usas systemd
EOF
