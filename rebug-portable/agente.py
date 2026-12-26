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
