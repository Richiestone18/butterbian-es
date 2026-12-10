#!/bin/sh
# traducir-en-vivo.sh — traductor de butterdwm, en un solo archivo.
#
# Traduce los textos de la instalacion que ya esta en ~/.config/suckless sin
# copiar archivos de otra version: sustituye solo cadenas conocidas. Tambien
# cambia cadenas conocidas dentro de binarios instalados (tabla binarios.tsv:
# mismo hueco de bytes, relleno con NUL, el archivo nunca cambia de tamano).
# El motor y las tablas van embebidos aca adentro, asi que no baja nada, no
# necesita ningun archivo al lado, y correrlo dos veces no cambia nada la
# segunda.
#
#   ./traducir-en-vivo.sh --check        # ver que cambiaria, sin escribir nada
#   ./traducir-en-vivo.sh --diff         # ver el diff exacto, sin escribir
#   ./traducir-en-vivo.sh                # traducir en sitio (crea backup)
#   ./traducir-en-vivo.sh --report       # cadenas sin traducir y omitidas
#   ./traducir-en-vivo.sh --verbose      # lo mismo, con mas detalle
#   ./traducir-en-vivo.sh --restore      # volver al estado anterior
#   ./traducir-en-vivo.sh --add ARCHIVO "texto en ingles" "texto en espanol"
#
# --add escribe la regla nueva adentro de este mismo archivo (sigue siendo uno
# solo) y despues hay que volver a correrlo para aplicarla. --dest DIR cambia la
# instalacion objetivo; --pkg DIR usa las tablas de un directorio en lugar de
# las embebidas (para el repo y las pruebas).
set -eu

AYUDA=$(cat <<'__AYUDA__'
Uso: traducir-en-vivo.sh [opciones]

  (sin opciones)   traducir en sitio (crea un backup antes)
  --check          decir que cambiaria, sin escribir nada
  --diff           mostrar el diff exacto, sin escribir nada
  --report         listar las cadenas sin traducir y las omitidas
  --verbose        igual que --report, con mas detalle
  --restore        volver al estado anterior (usa el ultimo backup)
  --add ARCHIVO "texto en ingles" "texto en espanol"
                   agregar una regla: la escribe dentro de este mismo script
  --dest DIR       instalacion a traducir (por defecto ~/.config/suckless)
  --pkg DIR        usar las tablas de DIR en vez de las embebidas (pruebas)
  -h, --help       esta ayuda

Ademas de los textos del escritorio, cambia las cadenas conocidas dentro de
binarios instalados (tabla binarios.tsv): escribe el espanol en el mismo hueco
de bytes, sin cambiar el tamano del archivo. Si hay que escribir fuera de tu
carpeta de usuario lo hace con sudo -n (sin preguntar) y deja el original
dentro del backup, asi que --restore tambien lo devuelve.

Tambien deja el panel de ajustes (Super+? / la tecla de ajustes) abriendo cada
pestana al tamano que necesita, en vez de ocupar casi toda la pantalla: es un
ajuste de codigo sobre quickshell/SettingsPopup.qml, entre marcadores, que se
reescribe si cambian los numeros y no se aplica si el archivo no tiene la forma
esperada. Como dwm reconoce esa ventana por el titulo, al terminar regenera las
reglas y recompila dwm solo (scripts/keybinds-apply) si el titulo cambio; si no
puede, lo avisa y no toca nada.
__AYUDA__
)
case "${1:-}" in
    -h|--help) printf '%s\n' "$AYUDA"; exit 0 ;;
esac

SELF=""
if [ -f "$0" ]; then
    SELF=$(cd "$(dirname "$0")" && pwd)/$(basename "$0")
fi

# con --pkg se usan las tablas de ese directorio (el repo, las pruebas); sin
# --pkg se extraen las que vienen embebidas aqui abajo
PKG=""
esperando=0
for arg in "$@"; do
    if [ "$esperando" = 1 ]; then PKG="$arg"; esperando=0; continue; fi
    if [ "$arg" = "--pkg" ]; then esperando=1; fi
done

TMP=$(mktemp -d "${TMPDIR:-/tmp}/butterbian-es.XXXXXX")
trap 'rm -rf "$TMP"' EXIT INT TERM
mkdir -p "$TMP/tools"

# --- el motor, embebido (siempre el de este archivo) ---
cat > "$TMP/tools/traducir_en_vivo.py" <<'__BUTTERBIAN_PY__'
#!/usr/bin/env python3
"""Traductor en vivo para butterdwm — v2.

Traduce los textos de la instalación ya existente **sin reemplazar archivos**:
trabaja sobre ~/.config/suckless y sustituye únicamente cadenas literales que
el diccionario conoce. Nunca toca código: si una traducción cambiaría un
comando, una ruta, una variable, una tecla o un formato, la descarta.

Uso:
  traducir_en_vivo.py [--dest DIR] [--pkg DIR] [--check] [--diff]
                      [--restore] [--verbose] [--report]
                      [--add ARCHIVO "texto en inglés" "texto en español"]
"""
from __future__ import annotations

import argparse
import collections
import difflib
import io
import os
import re
import stat
import subprocess
import sys
import tarfile
import tempfile
import time

STR = re.compile(r'"(?:[^"\\]|\\.)*"')
LET = re.compile(r"[A-Za-zÁÉÍÓÚáéíóúÑñ]{2}")
DATA = re.compile(r"^[\w./:%@-]+$")
ESC = re.compile(r"\\.")
TEC = re.compile(
    r"((?<![\w-])-{1,2}[A-Za-z][\w-]*"   # flags (no el guion de wi-fi)
    r"|\$\w+|\$\{[^}]*\}"             # variables
    r"|/[\w./-]+"                     # rutas
    r"|\b[\w-]+\.(?:qml|sh|py|conf|h|c|desktop|tsv|md)\b"
    r"|\b[A-Z][A-Z0-9_]{3,}\b"        # constantes / atomos
    r"|&&|\|\||[<>]{1,2}"
    r"|\b\d+(?:\.\d+)?\s?(?:px|ms|s|min|h|Hz|W|V|A|KB|MB|GB|TB|%|°)\b)")
CMP = re.compile(r"(={2,3}|!={1,2}|\.includes\(\s*|\.indexOf\(\s*"
                 r"|\.startsWith\(\s*|\.endsWith\(\s*|case\s+)\s*$")
CMDARRAY = re.compile(r'\[\s*"([^"]+)"\s*,')
CMDCALL = re.compile(r"\b(run|execDetached|exec|cmd\.push|ipcCall|ipcNames"
                     r"|runRandr|argsFor|env)\s*\(")
TEXTLABEL = re.compile(r"\b(label|text|title|name|note|placeholder|tooltip"
                       r"|desc|description|message|summary|body"
                       r"|displayText|headerName)\s*:\s*[^,]*$")
FORMATO_RE = re.compile(r"^[dMyHhmsAPap:/.\\ -]+$")
URL = re.compile(r"^(?:https?://|www\.|/|~/)")


def es_formato(t: str) -> bool:
    t = t.strip()
    if not FORMATO_RE.fullmatch(t):
        return False
    return bool(re.search(r"[:/.\\ -]|[dM]{2,}|yyyy|hh|mm|ss", t))


def parece_comando(texto: str) -> bool:
    """True si la cadena es un comando de shell, no una frase."""
    t = texto.strip()
    if re.search(r"\$\(|\$\{|`|&&|\|\|", t):
        return True
    m = re.match(r"(?:sudo\s+)?([A-Za-z_][\w-]*)\b(.*)", t, re.S)
    if not m or m.group(1) not in COMANDOS:
        return False
    resto = m.group(2).strip()
    return bool(resto and re.match(r"(?:-{1,2}\S|[\"'])", resto))
UNIDAD = re.compile(r"^\s*\d+(?:[.,]\d+)?\s*(?:px|ms|s|min|h|Hz|W|V|A|KB|MB|GB|TB|%|°)\s*$")
COMANDOS = {
    "apt", "bash", "basename", "bluetoothctl", "brightnessctl", "btop",
    "busctl",
    "butterpal", "buttertools", "command", "curl", "dunstify", "echo",
    "exec", "fastfetch", "find", "flameshot", "git", "gsettings", "grim",
    "install", "kitty", "nmcli", "notify-send", "pactl", "pamixer",
    "pkill", "playerctl", "pkexec", "printf", "qs", "read", "redshift",
    "rfkill", "rofi", "sed", "sh", "slurp", "sudo", "systemctl",
    "tailscale", "timeshift", "timeshift-launcher", "upower", "wg",
    "wl-copy", "wpctl", "xclip", "xdotool", "xmodmap", "xprop", "xrandr",
    "xset", "xdg-open",
}

# Archivos fuera de quickshell que también llevan texto de interfaz.
EXTRA_QML = ("quickshell", "quickshell-network")
EXTRA_TXT = (
    "dwm/keybinds.conf",
    "rofi/config.rasi",
    "rofi/keybinds.rasi",
    "rofi/power.rasi",
    "scripts/power",
    "scripts/help",
    "scripts/keybinds-apply",
    "scripts/changevolume",
    "scripts/gtk-theme",
)
# En estos archivos el diccionario es curado y cubre todas las apariciones,
# incluso las que parecen datos (`case "Logout")`).
PERMITIR_DATOS = {"scripts/power", "scripts/help"}

# Archivos que sólo reciben fixes de línea completa (tienen comillas anidadas
# de bash que el lector de cadenas no puede separar con seguridad, o llevan
# reglas que dwm usa como clave y no deben recibir traducción libre).
FIX_ONLY = ("scripts/wallpaper-theme", "scripts/rules-gen", "dwm/rules.conf")

# Los binarios instalados viven fuera de --dest: el original viaja dentro del
# backup con este prefijo para que --restore pueda devolverlo.
BIN_PREFIX = "fuera-de-arbol/"


def norm(line: str) -> str:
    """Normaliza una línea: cada cadena literal pasa a ser "S"."""
    return STR.sub('"S"', line).strip()


def read_tsv(path: str, ncol: int, skip_comment: str = "#"):
    rows = []
    if not os.path.exists(path):
        return rows
    with open(path, encoding="utf-8") as f:
        for raw in f:
            line = raw.rstrip("\n")
            if not line or line.startswith(skip_comment):
                continue
            parts = line.split("\t")
            if len(parts) == ncol:
                rows.append(parts)
    return rows


def tokens_tecnicos(texto: str) -> collections.Counter:
    t = texto.strip()
    if t.isupper() and len(t.split()) == 1:
        return collections.Counter()      # PROGRAM, MEM, KILL: texto en caja
    toks = collections.Counter(TEC.findall(texto))
    # Un comando sólo cuenta si la cadena lo parece: "tailscale down..." es un
    # mensaje, "tailscale up" sería un comando.
    if parece_comando(texto):
        m = re.match(r"(?:sudo\s+)?([A-Za-z_][\w-]*)", t)
        if m and m.group(1) in COMANDOS:
            toks[m.group(1)] += 1
        for m in re.finditer(r"(?:[;|&(]\s*|\bsudo\s+)([A-Za-z_][\w-]*)", texto):
            if m.group(1) in COMANDOS:
                toks[m.group(1)] += 1
    # El binario al que apunta `command -v`, `which`, `sudo` o `exec` es parte
    # del código aunque no sea la primera palabra: buttertools != timeshift.
    for m in re.finditer(
            r"\b(?:command\s+-v|which|sudo|exec)\s+[\"']?([A-Za-z_][\w.-]*)",
            texto):
        toks["CMD:" + m.group(1)] += 1
    return toks


def cambia_codigo(en: str, es: str) -> bool:
    """True si la traducción perdería un token técnico del original."""
    faltan = tokens_tecnicos(en) - tokens_tecnicos(es)
    return bool(faltan)


def motivo_dato(lit: str, trad: str, linea: str, inicio: int):
    """Devuelve el motivo por el que una cadena no debe traducirse, o None."""
    t, e = lit[1:-1], trad[1:-1]
    if not e.strip():
        return "traducción vacía"
    for marca in ("$(", "${", "`"):
        if t.count(marca) != e.count(marca):
            return "cambiaría código de shell"
    if cambia_codigo(t, e):
        return "cambiaría un comando, ruta, flag o variable"
    if ESC.findall(t) != ESC.findall(e):
        return "cambiaría los escapes"
    if t.count('\\"') != e.count('\\"'):
        return "cambiaría las comillas escapadas"
    if URL.match(t):
        return "es una URL o ruta"
    if es_formato(t):
        return "es un formato de fecha/hora"
    if UNIDAD.fullmatch(t):
        return "es un número con unidad"
    antes = linea[:inicio]
    despues = linea[inicio + len(lit):]
    if CMP.search(antes):
        return "es una comparación"
    if re.match(r"\s*:", despues):
        # clave de objeto (`"power-saver": ...`), no un ternario
        cola = antes.rsplit("{", 1)[-1].rsplit(",", 1)[-1]
        if "?" not in cola:
            return "es una clave"
    if CMDCALL.search(linea) and not TEXTLABEL.search(antes):
        if len(t.split()) < 2 and not t.endswith("..."):
            return "es un argumento de comando"
    m = CMDARRAY.search(linea)
    if m and m.group(1) in COMANDOS and not TEXTLABEL.search(antes):
        if len(t.split()) < 2:
            return "es un argumento de comando"
    return None


def es_dato(lit: str, trad: str, linea: str, inicio: int) -> bool:
    return motivo_dato(lit, trad, linea, inicio) is not None


def load_rules(pkg: str):
    """Devuelve el diccionario por (archivo, "cadena") y el resto de reglas."""
    dic = collections.defaultdict(list)          # (arch, "en") -> [(es, ctx)]
    for arch, en, es, ctx in read_tsv(os.path.join(pkg, "tools/dictionary.tsv"), 4):
        dic[(arch, en)].append((es, ctx))

    extra = collections.defaultdict(list)        # arch -> [(ancla, en, es)]
    for arch, ancla, en, es in read_tsv(os.path.join(pkg, "tools/rules_extra.tsv"), 4):
        try:
            extra[arch].append((re.compile(ancla), re.compile(en), es))
        except re.error:
            print("AVISO: regla inválida en rules_extra.tsv para", arch,
                  file=sys.stderr)

    revert = collections.defaultdict(list)
    for arch, pat in read_tsv(os.path.join(pkg, "tools/revert.tsv"), 2):
        try:
            revert[arch].append(re.compile(pat))
        except re.error:
            pass

    short = {}
    for row in read_tsv(os.path.join(pkg, "shortcuts.tsv"), 2):
        short[row[0]] = row[1]

    ignore = set()
    for row in read_tsv(os.path.join(pkg, "tools/ignore.tsv"), 1):
        ignore.add(row[0])

    known_es = set()
    for (arch, en), pares in dic.items():
        for es, _ in pares:
            known_es.add(es.strip('"'))
    for reglas in extra.values():
        for _, _, es in reglas:
            known_es.add(es.strip('"'))

    fixes = collections.defaultdict(list)
    for arch, buscar, reemplazar in read_tsv(os.path.join(pkg, "tools/fixes.tsv"), 3):
        fixes[arch].append((buscar, reemplazar))
    return dic, extra, revert, short, ignore, known_es, fixes


def escribir_binario(ruta: str, datos: bytes):
    """Reescribe un archivo instalado que está fuera del árbol.

    Intenta escribirlo como usuario; si no puede, lo hace con `sudo -n`
    (sin pedir contraseña). Si tampoco, avisa en vez de romper la corrida.
    """
    try:
        modo = stat.S_IMODE(os.stat(ruta).st_mode)
    except OSError:
        modo = 0o755
    carpeta = os.path.dirname(ruta) or "."
    if os.access(carpeta, os.W_OK) and os.access(ruta, os.W_OK):
        tmp = ruta + ".vivo-tmp"
        with open(tmp, "wb") as f:
            f.write(datos)
        os.chmod(tmp, modo)
        os.replace(tmp, ruta)
        return True, ""
    tmp = tempfile.NamedTemporaryFile(prefix="butterbian-es-", suffix=".bin",
                                      delete=False).name
    try:
        with open(tmp, "wb") as f:
            f.write(datos)
        os.chmod(tmp, 0o600)
        p = subprocess.run(
            ["sudo", "-n", "install", "-m", "%o" % modo, tmp, ruta],
            capture_output=True, text=True)
        if p.returncode == 0:
            return True, ""
        motivo = (p.stderr.strip().splitlines() or [""])[-1]
        return False, motivo or "sudo -n no pudo escribir"
    except OSError as e:
        return False, str(e)
    finally:
        try:
            os.unlink(tmp)
        except OSError:
            pass


class Binarios:
    """Cambia cadenas dentro de un binario instalado (tabla binarios.tsv).

    Escribe el español en el mismo hueco de bytes que ocupaba el inglés
    (rellena con NUL): el archivo nunca cambia de tamaño y nada se mueve.
    Cada cadena se busca terminada y sola (un NUL antes y otro después), por
    eso no toca un literal que sea prefijo, sufijo o parte de otro más largo.
    Si el original ya no está, no se toca nada y se informa. Si el español no
    entra en el mismo espacio, tampoco se aplica.
    """

    def __init__(self, filas, raiz="/"):
        # la ruta puede venir absoluta o relativa a la raíz (se puede cambiar
        # la raíz por entorno: lo usan las pruebas para no tocar /usr)
        self.filas = [(p if os.path.isabs(p) else os.path.join(raiz, p), en, cs)
                      for p, en, cs in filas]
        self.ya = []          # (ruta, en)  ya está en español
        self.no_esta = []     # (ruta, en, motivo)
        self.no_cabe = []     # (ruta, en, es, bytes_en, bytes_es)
        self.planes = []      # (ruta, datos, nuevo, n, [(en, es)])

    @staticmethod
    def _huecos(datos: bytes, aguja: bytes):
        """Posiciones donde `aguja` aparece sola, terminada por NUL."""
        if not aguja:
            return []
        return [m.start() for m in re.finditer(re.escape(aguja), datos)
                if datos[m.start() - 1:m.start()] == b"\x00"
                and datos[m.start() + len(aguja):m.start() + len(aguja) + 1]
                == b"\x00"]

    def revisar(self):
        # Un solo plan por archivo: las cadenas se aplican sobre el mismo
        # buffer, así dos cambios en el mismo binario no se pisan al escribir.
        pendientes = {}       # ruta -> [original, buffer, n, [(en, es)]]
        for ruta, en, cs in self.filas:
            try:
                with open(ruta, "rb") as f:
                    datos = f.read()
            except OSError as e:
                self.no_esta.append((ruta, en, str(e)))
                continue
            if ruta not in pendientes:
                pendientes[ruta] = [datos, datos, 0, []]
            buf = pendientes[ruta][1]
            eb, sb = en.encode("utf-8"), cs.encode("utf-8")
            huecos = self._huecos(buf, eb)
            if not huecos:
                if self._huecos(buf, sb):
                    self.ya.append((ruta, en))
                else:
                    self.no_esta.append((ruta, en, None))
                continue
            if len(sb) > len(eb):
                self.no_cabe.append((ruta, en, cs, len(eb), len(sb)))
                continue
            for o in huecos:
                buf = (buf[:o] + sb + b"\x00" * (len(eb) - len(sb))
                       + buf[o + len(eb):])
            pendientes[ruta][1] = buf
            pendientes[ruta][2] += len(huecos)
            pendientes[ruta][3].append((en, cs))
        for ruta, (datos, buf, n, pares) in pendientes.items():
            if buf != datos:
                self.planes.append((ruta, datos, buf, n, pares))
        return self.planes


class Traductor:
    def __init__(self, dic, extra, revert, ignore, known_es, fixes,
                 verbose=False):
        self.dic = dic
        self.extra = extra
        self.revert = revert
        self.ignore = ignore
        self.known_es = known_es
        self.fixes = fixes
        self.verbose = verbose
        self.pendientes = collections.defaultdict(list)
        self.ambiguas = collections.defaultdict(list)
        self.omitidas = collections.defaultdict(list)
        self.fixes_aplicados = 0
        self.fixes_pendientes = []

    def aplicar_fixes(self, texto: str, rel: str) -> str:
        """Aplica los ajustes de código verificados de fixes.tsv."""
        for buscar, reemplazar in self.fixes.get(rel, []):
            if buscar in texto:
                texto = texto.replace(buscar, reemplazar)
                self.fixes_aplicados += 1
            elif reemplazar not in texto:
                self.fixes_pendientes.append((rel, buscar))
        return texto

    # --- el panel de ajustes: cada pestaña al tamaño que necesita -----------
    VENTANAS_REL = "quickshell/SettingsPopup.qml"
    VENTANAS_INI = "    // >>> butterbian-es: ventanas al tamaño que necesitan"
    VENTANAS_FIN = "    // <<< butterbian-es: ventanas al tamaño que necesitan\n"
    VENTANAS_BLOQUE = '''    // >>> butterbian-es: ventanas al tamaño que necesitan
    // Cada pestaña abre con el tamaño que su contenido pide, no con el 80% de
    // la pantalla. Los números van en unidades de 1080p y se escalan con s.
    readonly property var tabSizes: ({
        appearance: Qt.size(620, 480),
        keybinds:   Qt.size(1000, 680),
        rules:      Qt.size(1000, 680),
        layout:     Qt.size(620, 680),
        bar:        Qt.size(620, 560),
        wallpaper:  Qt.size(900, 640),
        displays:   Qt.size(940, 640)
    })
    property string sizedFor: ""
    function tabSize(key, sw, sh) {
        const body = tabSizes[key] ?? Qt.size(620, 560)
        return Qt.size(
            Math.round(Math.min(root.stripWidth + 24 + body.width + 28, sw / s - 64) * s),
            Math.round(Math.min(body.height + 28, sh / s - 80) * s))
    }
    // <<< butterbian-es: ventanas al tamaño que necesitan
'''
    VENTANAS_ONTAB = '''    onTabChanged: {
        takeFocus()
        if (visible) {
            sync(true)
            root.sizedFor = ""
            root.wanted = Qt.size(0, 0)
            root.visible = false
            Qt.callLater(root.show)
        }
    }'''

    def ajustar_ventanas(self, texto: str, rel: str) -> str:
        """Que el panel de ajustes no abra a pantalla casi completa.

        El tamaño sale del panel de la pestaña abierta (tabSizes), y al cambiar
        de pestaña la ventana se reabre para tomar el nuevo. Son ajustes de
        código: van entre marcadores, se reescriben si cambian los números, y
        sólo se aplican si el archivo tiene la forma esperada; si no, no se
        toca nada y queda anotado en --report.
        """
        if rel != self.VENTANAS_REL:
            return texto
        original = texto

        if self.VENTANAS_INI in texto:
            ini = texto.index(self.VENTANAS_INI)
            fin = texto.index(self.VENTANAS_FIN) + len(self.VENTANAS_FIN)
            texto = texto[:ini] + self.VENTANAS_BLOQUE + texto[fin:]
        else:
            ancla = "    property size applied: Qt.size(0, 0)\n"
            if texto.count(ancla) != 1:
                self.fixes_pendientes.append(
                    (rel, "ventanas al tamaño que necesitan: no encontré el ancla"))
                return texto
            texto = texto.replace(ancla, ancla + self.VENTANAS_BLOQUE, 1)

        # tamaño inicial: de la pestaña, no del 80% de la pantalla
        viejo = ("        if (wanted.width === 0)\n"
                 "            wanted = Qt.size(Math.round(Math.min(1560, sw / s - 64) * s),"
                 " Math.round(sh * 0.8))")
        nuevo = ("        if (wanted.width === 0 || root.sizedFor !== root.current)\n"
                 "            wanted = root.tabSize(root.current, sw, sh)")
        if viejo in texto:
            texto = texto.replace(viejo, nuevo, 1)
        elif nuevo not in texto:
            self.fixes_pendientes.append(
                (rel, "ventanas: no encontré el tamaño inicial (¿versión nueva?)"))

        # al cambiar de pestaña, reabrir para que tome su tamaño
        for viejo_tab in (
            "    onTabChanged: {\n        takeFocus()\n"
            "        if (visible)\n            sync(true)\n    }",
            "    onTabChanged: {\n        takeFocus()\n"
            "        if (visible) {\n            sync(true)\n            root.fitTab()\n        }\n    }",
        ):
            if viejo_tab in texto:
                texto = texto.replace(viejo_tab, self.VENTANAS_ONTAB, 1)
                break
        else:
            if self.VENTANAS_ONTAB not in texto:
                self.fixes_pendientes.append(
                    (rel, "ventanas: no encontré onTabChanged (¿versión nueva?)"))

        texto = texto.replace("minimumSize: Qt.size(760 * s, 480 * s)",
                              "minimumSize: Qt.size(560 * s, 380 * s)", 1)

        # recordar para qué pestaña se calculó (así el cambio se nota y un
        # redimensionado a mano se respeta al reabrir la misma pestaña)
        aplicado = ("        applied = Qt.size(Math.min(wanted.width, sw - 64 * s),"
                    " Math.min(wanted.height, Math.round(sh * 0.9)))")
        if aplicado in texto and "        root.sizedFor = root.current\n" not in texto:
            texto = texto.replace(aplicado, "        root.sizedFor = root.current\n" + aplicado, 1)

        if texto != original:
            self.fixes_aplicados += 1
        return texto

    def traduccion(self, rel, lit, linea, inicio):
        """Elige la traducción de un literal, o None."""
        pares = self.dic.get((rel, lit))
        if not pares:
            return None
        contexto = norm(linea)
        elegido = None
        for es, ctx in pares:
            if ctx and ctx == contexto and es != lit:
                elegido = es
                break
        if elegido is None:
            distintas = {es for es, _ in pares if es != lit}
            if len(distintas) > 1:
                self.ambiguas[(rel, lit)].append(contexto)
                return None
            if distintas:
                unica = next(iter(distintas))
                # Una sola palabra sólo se acepta con su contexto exacto o en
                # archivos de diccionario curado; las frases se aceptan aunque
                # la línea se haya reformateado.
                if (len(lit[1:-1].split()) >= 2 or len(lit[1:-1]) >= 12
                        or rel in PERMITIR_DATOS):
                    elegido = unica
                else:
                    self.omitidas[(rel, lit)].append(
                        (contexto, "necesita contexto y la línea cambió"))
                    return None
        if elegido is None or elegido == lit:
            return None
        motivo = motivo_dato(lit, elegido, linea, inicio)
        if motivo:
            self.omitidas[(rel, lit)].append((contexto, motivo))
            return None
        return elegido

    def qml(self, texto: str, rel: str):
        lineas = texto.split("\n")
        salida = []
        cambios = 0
        rev = self.revert.get(rel, [])
        reglas = self.extra.get(rel, [])
        for linea in lineas:
            if linea.lstrip().startswith("//"):
                salida.append(linea)
                continue
            if any(p.search(linea) for p in rev):
                salida.append(linea)
                continue

            def rep(m, linea=linea):
                nonlocal cambios
                lit = m.group(0)
                t = lit[1:-1]
                if not LET.search(t) or t in self.ignore:
                    return lit
                nueva = self.traduccion(rel, lit, linea, m.start())
                if nueva is None:
                    return lit
                cambios += 1
                return nueva

            nuevo = STR.sub(rep, linea)

            for ancla, en_re, es in reglas:
                if ancla.search(nuevo) and en_re.search(nuevo):
                    m = en_re.search(nuevo)
                    nuevo = nuevo[:m.start()] + es + nuevo[m.end():]
                    cambios += 1

            self._anotar_pendientes(nuevo, rel)
            salida.append(nuevo)
        return "\n".join(salida), cambios

    def _anotar_pendientes(self, linea, rel):
        for m in STR.finditer(linea):
            lit = m.group(0)
            t = lit[1:-1]
            if not LET.search(t) or (rel, lit) in self.dic:
                continue
            if t in self.ignore or t in self.known_es:
                continue
            if DATA.fullmatch(t) and not re.search(r"[A-Z ]", t):
                continue
            if re.search(r"[áéíóúÁÉÍÓÚñÑ¿¡]", t):
                continue
            if re.search(r"[/=$;|{}%\\]", t):
                continue
            self.pendientes[t].append(rel)

    def texto_plano(self, texto: str, rel: str):
        """Para keybinds.conf, rofi y scripts: literales entre comillas."""
        lineas = texto.split("\n")
        salida, cambios = [], 0
        for linea in lineas:
            if linea.lstrip().startswith("#"):
                salida.append(linea)
                continue

            def rep(m, linea=linea):
                nonlocal cambios
                lit = m.group(0)
                t = lit[1:-1]
                if not LET.search(t) or t in self.ignore:
                    return lit
                nueva = self.traduccion(rel, lit, linea, m.start())
                if nueva is None:
                    return lit
                cambios += 1
                return nueva

            salida.append(STR.sub(rep, linea))
        return "\n".join(salida), cambios


def translate_shortcuts(text, short, stats):
    """Traduce las descripciones desc=; conserva las ediciones del usuario."""
    values = set(short.values())
    translated = already = edited = 0
    out = []
    for line in text.split("\n"):
        if line.lstrip().startswith("#") or "desc=" not in line:
            out.append(line)
            continue
        m = re.search(r'desc=("[^"]*"|[^\t ]+)', line)
        if not m:
            out.append(line)
            continue
        ini, end = m.start(), m.end()
        val = line[ini + 5:end]
        txt = val
        quoted = False
        if txt.startswith('"'):
            txt = txt[1:-1]
            quoted = True
        if txt not in short:
            if txt in values:
                already += 1
            else:
                edited += 1
            out.append(line)
            continue
        nuevo = short[txt]
        if nuevo == txt:
            already += 1
            out.append(line)
            continue
        translated += 1
        rep = 'desc="%s"' % nuevo if (quoted or " " in nuevo) else "desc=" + nuevo
        resto = line[end:]
        sp = len(resto) - len(resto.lstrip(" \t"))
        tail = resto[sp:]
        if tail == "":
            out.append(line[:ini] + rep)
            continue
        ancho = len((line[ini:end] + resto[:sp]).encode("utf-8"))
        pad = max(1, ancho - len(rep))
        out.append(line[:ini] + rep + " " * pad + tail)

    stats["shortcuts"] = (translated, already, edited)
    return "\n".join(out)


def state_path():
    base = os.environ.get("XDG_STATE_HOME") or os.path.join(
        os.path.expanduser("~"), ".local/state")
    return os.path.join(base, "traducir-en-vivo.last")


def log_path():
    return os.path.join(os.path.dirname(state_path()), "traducir-en-vivo.log")


def write_atomic(path, content):
    tmp = path + ".vivo-tmp"
    mode = stat.S_IMODE(os.stat(path).st_mode)
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(content)
    os.chmod(tmp, mode)
    os.replace(tmp, path)


def añadir_al_script(ruta, fila):
    """Inserta la regla en el diccionario embebido del propio script.

    El script es un solo archivo: sus tablas viven en heredocs. La regla nueva
    se escribe antes del cierre del heredoc del diccionario, así sigue siendo
    autocontenido y no hace falta ningún archivo al lado.
    """
    marca = "__BUTTERBIAN_DIC__"
    with open(ruta, encoding="utf-8") as f:
        texto = f.read()
    ini = texto.find("<<'%s'" % marca)
    if ini < 0:
        print("ERROR: no encuentro el diccionario embebido en", ruta, file=sys.stderr)
        return 2
    fin = texto.find("\n%s\n" % marca, ini)
    if fin < 0:
        print("ERROR: el diccionario embebido está incompleto en", ruta, file=sys.stderr)
        return 2
    for linea in texto[ini:fin].split("\n"):
        if linea.split("\t")[:2] == fila[:2]:
            print("La regla ya existe:", " | ".join(fila[:3]))
            return 0
    contenido = "\t".join(fila)
    if cambia_codigo(fila[1].strip('"'), fila[2].strip('"')):
        print("ERROR: la traducción cambiaría código; no se agregó.", file=sys.stderr)
        return 2
    write_atomic(ruta, texto[:fin] + "\n" + contenido + texto[fin:])
    print("Regla agregada al script:", " | ".join(fila[:3]))
    print("Vuelve a correr el traductor para aplicarla.")
    return 0


def añadir_regla(pkg, dest, rel, en_txt, es_txt):
    """Añade una regla al diccionario, con el contexto real si se encuentra."""
    en = en_txt if en_txt.startswith('"') else '"' + en_txt + '"'
    es = es_txt if es_txt.startswith('"') else '"' + es_txt + '"'
    if en_txt in COMANDOS or cambia_codigo(en_txt, es_txt):
        print("ERROR: la traducción cambiaría código; no se agregó.", file=sys.stderr)
        return 2
    if '"' in en_txt or '"' in es_txt:
        print("ERROR: las comillas dobles no se permiten; escapalas.", file=sys.stderr)
        return 2
    ctx = ""
    ruta_dest = os.path.join(dest, rel)
    if os.path.exists(ruta_dest):
        for linea in open(ruta_dest, encoding="utf-8"):
            if en in linea:
                ctx = norm(linea.rstrip("\n"))
                break
    fila = [rel, en, es, ctx or "-"]
    # sin --pkg el script vive solo: sus tablas están dentro de él mismo
    propio = os.environ.get("BUTTERBIAN_ES_SELF", "")
    if os.environ.get("BUTTERBIAN_ES_EMBEDDED") == "1" and propio:
        return añadir_al_script(propio, fila)
    ruta = os.path.join(pkg, "tools/dictionary.tsv")
    existe = os.path.exists(ruta)
    if existe:
        for linea in open(ruta, encoding="utf-8"):
            if linea.rstrip("\n").split("\t")[:2] == fila[:2]:
                print("La regla ya existe:", " | ".join(fila[:3]))
                return 0
    with open(ruta, "a", encoding="utf-8") as f:
        if not existe:
            f.write("# diccionario acumulado en->es por (archivo, cadena, contexto)\n")
        f.write("\t".join(fila) + "\n")
    print("Regla agregada:", " | ".join(fila[:3]))
    print("Vuelve a correr el traductor para aplicarla.")
    return 0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dest", default=os.environ.get("BUTTERBIAN_ES_DEST")
                    or os.path.join(os.path.expanduser("~"), ".config/suckless"))
    ap.add_argument("--pkg", default=os.path.dirname(
        os.path.dirname(os.path.abspath(__file__))))
    ap.add_argument("--check", action="store_true",
                    help="no escribe nada; sólo informa")
    ap.add_argument("--diff", action="store_true",
                    help="muestra el diff de lo que cambiaría, sin escribir")
    ap.add_argument("--restore", action="store_true")
    ap.add_argument("--verbose", action="store_true")
    ap.add_argument("--report", action="store_true",
                    help="lista las cadenas que quedan sin traducir")
    ap.add_argument("--add", nargs=3, metavar=("ARCHIVO", "EN", "ES"),
                    help='agregar un par: --add quickshell/Clock.qml "New" "Nuevo"')
    a = ap.parse_args()

    dest, pkg = a.dest, a.pkg
    if not os.path.isdir(dest):
        print("ERROR: no existe el destino:", dest, file=sys.stderr)
        return 2

    if a.add:
        return añadir_regla(pkg, dest, *a.add)

    if a.restore:
        last = state_path()
        if not os.path.exists(last):
            print("ERROR: no hay aplicación registrada en", last, file=sys.stderr)
            return 2
        bak = open(last, encoding="utf-8").readline().strip()
        if not os.path.exists(bak):
            print("ERROR: no existe el backup:", bak, file=sys.stderr)
            return 2
        with tarfile.open(bak) as tar:
            miembros = tar.getmembers()
            texto = [m for m in miembros if not m.name.startswith(BIN_PREFIX)]
            bines_bak = [m for m in miembros if m.name.startswith(BIN_PREFIX)]
            try:
                tar.extractall(dest, members=texto, filter="data")
            except TypeError:
                tar.extractall(dest, members=texto)
            for m in bines_bak:
                ruta = "/" + m.name[len(BIN_PREFIX):]
                fich = tar.extractfile(m)
                if fich is None:
                    continue
                ok, err = escribir_binario(ruta, fich.read())
                if ok:
                    print("Binario restaurado:", ruta)
                else:
                    print("AVISO: no pude restaurar %s: %s" % (ruta, err),
                          file=sys.stderr)
        print("Restaurado desde", bak)
        print("Presiona Super+Ctrl+R para recargar la barra.")
        return 0

    dic, extra, revert, short, ignore, known_es, fixes = load_rules(pkg)
    tr = Traductor(dic, extra, revert, ignore, known_es, fixes, a.verbose)
    changes = {}
    stats = {"qml": 0, "files": 0, "fixes": 0}

    for carpeta in EXTRA_QML:
        root = os.path.join(dest, carpeta)
        if not os.path.isdir(root):
            continue
        for basedir, _, files in os.walk(root):
            for name in sorted(files):
                if not name.endswith(".qml"):
                    continue
                path = os.path.join(basedir, name)
                rel = os.path.relpath(path, dest).replace(os.sep, "/")
                text = open(path, encoding="utf-8").read()
                new, n = tr.qml(text, rel)
                new = tr.aplicar_fixes(new, rel)
                new = tr.ajustar_ventanas(new, rel)
                if n or new != text:
                    changes[rel] = new
                    stats["qml"] += n
                    stats["files"] += 1

    for rel in EXTRA_TXT:
        path = os.path.join(dest, rel)
        if not os.path.exists(path):
            continue
        text = open(path, encoding="utf-8").read()
        if rel == "dwm/keybinds.conf":
            new = translate_shortcuts(text, short, stats)
        else:
            new, n = tr.texto_plano(text, rel)
            if n:
                stats["qml"] += n
                stats["files"] += 1
        new = tr.aplicar_fixes(new, rel)
        if new != text:
            changes[rel] = new

    for rel in FIX_ONLY:
        path = os.path.join(dest, rel)
        if not os.path.exists(path):
            continue
        text = open(path, encoding="utf-8").read()
        new = tr.aplicar_fixes(text, rel)
        if new != text:
            changes[rel] = new

    bines = Binarios(read_tsv(os.path.join(pkg, "tools/binarios.tsv"), 3),
                     os.environ.get("BUTTERBIAN_ES_RAIZ") or "/")
    planes_bin = bines.revisar()

    tr_short, ya, edit = stats.get("shortcuts", (0, 0, 0))
    print("Textos traducidos: %d en %d archivo(s)" % (stats["qml"], stats["files"]))
    if tr.fixes_aplicados:
        print("Ajustes de localización y ventana aplicados: %d" % tr.fixes_aplicados)
        stats["fixes"] = tr.fixes_aplicados
    if stats.get("shortcuts"):
        print("Atajos: %d por traducir, %d ya en español, %d con texto propio "
              "(se conservan)" % (tr_short, ya, edit))

    if planes_bin:
        print("Binarios fuera del árbol: %d cadena(s) por cambiar en %d archivo(s)"
              % (sum(p[3] for p in planes_bin),
                 len({p[0] for p in planes_bin})))
    if bines.ya:
        print("Binarios ya en español: %d cadena(s)" % len(bines.ya))
    for ruta, en, cs, le, ls_ in bines.no_cabe:
        print("AVISO: no cabe en %s: %r -> %r (%d bytes en español donde hay "
              "%d); acortá el texto" % (ruta, en, cs, ls_, le), file=sys.stderr)
    for ruta, en, motivo in bines.no_esta:
        if motivo is None:
            print("AVISO: %s ya no contiene %r (¿versión nueva?)" % (ruta, en),
                  file=sys.stderr)
        else:
            print("AVISO: no pude leer %s: %s" % (ruta, motivo), file=sys.stderr)

    if tr.pendientes:
        print("Cadenas sin cobertura en el diccionario: %d" % len(tr.pendientes))
    if tr.omitidas:
        print("Entradas que no se aplicaron (contexto cambiado o dato): %d"
              % len(tr.omitidas))
    if tr.ambiguas:
        print("Cadenas ambiguas (varias traducciones): %d" % len(tr.ambiguas))

    if a.verbose or a.report:
        if tr.pendientes:
            print("\n-- Sin traducir --")
            for txt, where in sorted(tr.pendientes.items(), key=lambda x: x[0].lower()):
                print("   %-52r %s" % (txt[:50], ", ".join(sorted(set(where))[:3])))
        if tr.omitidas:
            print("\n-- No aplicadas --")
            for (rel, lit), ctxs in sorted(tr.omitidas.items()):
                ctx, motivo = ctxs[-1]
                print("   %-40s %-34s %s  [%s]" % (rel, lit, ctx[:70], motivo))
        if tr.ambiguas:
            print("\n-- Ambiguas --")
            for (rel, lit), ctxs in sorted(tr.ambiguas.items()):
                print("   %-40s %-34s %d contextos" % (rel, lit, len(ctxs)))

    if a.check or a.diff:
        for rel in sorted(changes):
            if not a.diff:
                continue
            viejo = open(os.path.join(dest, rel), encoding="utf-8").read().split("\n")
            nuevo = changes[rel].split("\n")
            print("\n--- %s" % rel)
            print("\n".join(difflib.unified_diff(
                viejo, nuevo, "antes", "después", lineterm="", n=1)))
        for ruta, datos, nuevo, n, pares in planes_bin:
            if not a.diff:
                continue
            print("\n--- %s" % ruta)
            for en, cs in pares:
                print('- "%s"' % en)
                print('+ "%s"' % cs)
        print("\n%s: no se escribió nada." % ("--diff" if a.diff else "--check"))
        return 0
    if not changes and not planes_bin:
        print("Nada que traducir: ya está todo en español.")
        return 0

    stamp = time.strftime("%Y%m%d-%H%M%S")
    bak = os.path.join(os.path.expanduser("~"),
                       "butterbian-es-vivo-backup-%s.tar.gz" % stamp)
    with tarfile.open(bak, "w:gz") as tar:
        for rel in sorted(changes):
            tar.add(os.path.join(dest, rel), arcname=rel)
        for ruta, datos, nuevo, n, pares in planes_bin:
            info = tarfile.TarInfo(BIN_PREFIX + ruta.lstrip("/"))
            info.size = len(datos)
            try:
                info.mode = stat.S_IMODE(os.stat(ruta).st_mode)
            except OSError:
                info.mode = 0o755
            info.mtime = int(time.time())
            tar.addfile(info, io.BytesIO(datos))
    os.makedirs(os.path.dirname(state_path()), exist_ok=True)
    with open(state_path(), "w", encoding="utf-8") as f:
        f.write(bak + "\n")
    with open(log_path(), "a", encoding="utf-8") as f:
        f.write("%s  %d textos en %d archivos  %d binarios  backup=%s\n"
                % (stamp, stats["qml"], stats["files"], len(planes_bin), bak))

    for rel, content in changes.items():
        write_atomic(os.path.join(dest, rel), content)
    print("Backup:", bak)
    if changes:
        print("Archivos modificados en sitio:", ", ".join(sorted(changes)))
        print("No se reemplazó ningún archivo: sólo cambiaron las cadenas de texto.")
    for ruta, datos, nuevo, n, pares in planes_bin:
        ok, err = escribir_binario(ruta, nuevo)
        if ok:
            print("Binario en español: %s (%d cadena(s); el original está en el "
                  "backup)" % (ruta, n))
        else:
            print("AVISO: no pude escribir %s: %s" % (ruta, err), file=sys.stderr)
    print("Presiona Super+Ctrl+R para recargar la barra.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
__BUTTERBIAN_PY__

# --- las tablas, embebidas: se escriben solo si no pidieron --pkg ---
if [ -z "$PKG" ]; then
    cat > "$TMP/tools/dictionary.tsv" <<'__BUTTERBIAN_DIC__'
# cumulative en->es dictionary by (file, phrase, context)
# generated by dict_v6.py: do not edit by hand; it regenerates
quickshell-network/shell.qml	" online"	" en línea"	? win.tsIp + "S" + win.tsOnline + "S"
quickshell-network/shell.qml	" online"	" en línea"	label: win.tsOnline + "S" + (win.tsPeersOpen ? "S" : "S")
quickshell-network/shell.qml	" · exit "	" · salida "	+ (win.tsExit !== "S" ? "S" + win.tsExit : "S")
quickshell-network/shell.qml	"Couldn't read the saved password for "	"No se pudo leer la contraseña guardada de "	win.shareError = "S" + ssid
quickshell-network/shell.qml	"Ethernet"	"Cable (Ethernet)"	: "S"
quickshell-network/shell.qml	"Gateway"	"Puerta de enlace"	label: "S"
quickshell-network/shell.qml	"Install qrencode to share: sudo apt install qrencode"	"Instala qrencode para compartir: sudo apt install qrencode"	win.shareError = "S"
quickshell-network/shell.qml	"Known networks"	"Redes conocidas"	model: ["S", "S"]
quickshell-network/shell.qml	"Not connected to Wi-Fi"	"No hay conexión Wi-Fi"	shareError = "S"
quickshell-network/shell.qml	"Not connected"	"Sin conexión"	readonly property string headerName: !primary ? "S"
quickshell-network/shell.qml	"Other networks"	"Otras redes"	model: ["S", "S"]
quickshell-network/shell.qml	"Packet loss"	"Pérdida de paquetes"	label: "S"
quickshell-network/shell.qml	"Receiving"	"Recibiendo"	label: "S"
quickshell-network/shell.qml	"Sending"	"Enviando"	label: "S"
quickshell-network/shell.qml	"Wi-Fi is off"	"el Wi-Fi está apagado"	: wifiOn ? "S" : "S"
quickshell-network/shell.qml	"Wi-Fi off"	"Apagar Wi-Fi"	win.wifiOn ? "S" : "S")
quickshell-network/shell.qml	"Wi-Fi on"	"Encender Wi-Fi"	win.wifiOn ? "S" : "S")
quickshell-network/shell.qml	"\\npress enter to close "	"\\npulsa enter para cerrar "	'ssh "S"; [ $? -ne 255 ] || { printf "S"; read _; }',
quickshell-network/shell.qml	"advanced"	"avanzado"	label: "S"
quickshell-network/shell.qml	"back"	"volver"	label: "S"
quickshell-network/shell.qml	"bluetooth off"	"apagar bluetooth"	win.btOn ? "S" : "S")
quickshell-network/shell.qml	"bluetooth on"	"encender bluetooth"	win.btOn ? "S" : "S")
quickshell-network/shell.qml	"cancel"	"cancelar"	label: win.hiddenOpen ? "S" : "S"
quickshell-network/shell.qml	"clearing exit node…"	"quitando el nodo de salida…"	exitRow.modelData.name === "S" ? "S"
quickshell-network/shell.qml	"connected · click to disconnect"	"conectada · clic para desconectar"	text: "S"
quickshell-network/shell.qml	"connected · no internet"	"conectado · sin internet"	return "S"
quickshell-network/shell.qml	"connected"	"conectado"	const bits = ["S"]
quickshell-network/shell.qml	"connecting "	"conectando "	"S" + d.name + "S")
quickshell-network/shell.qml	"connecting "	"conectando "	(active ? "S" : "S") + name + "S")
quickshell-network/shell.qml	"connecting to "	"conectando a "	"S" + net.ssid + "S")
quickshell-network/shell.qml	"connecting to "	"conectando a "	"S" + ssid + "S")
quickshell-network/shell.qml	"connecting to "	"conectando a "	run(cmd, "S" + ssid + "S")
quickshell-network/shell.qml	"devices"	"dispositivos"	text: "S"
quickshell-network/shell.qml	"disconnecting "	"desconectando "	"S" + d.name + "S")
quickshell-network/shell.qml	"disconnecting "	"desconectando "	(active ? "S" : "S") + name + "S")
quickshell-network/shell.qml	"disconnecting…"	"desconectando..."	run(["S", "S", "S", wifiDev], "S")
quickshell-network/shell.qml	"done"	"hecho"	win.status = code === 0 ? "S" : err
quickshell-network/shell.qml	"enter the password for "	"escribe la contraseña de "	status = "S" + net.ssid
quickshell-network/shell.qml	"exit node"	"nodo de salida"	text: "S"
quickshell-network/shell.qml	"exit via "	"salir por "	: "S" + exitRow.modelData.name + "S")
quickshell-network/shell.qml	"external"	"externa"	text: vr.active ? "S" : "S"
quickshell-network/shell.qml	"forgetting "	"olvidando "	"S" + d.name + "S")
quickshell-network/shell.qml	"hidden…"	"ocultas…"	label: win.hiddenOpen ? "S" : "S"
quickshell-network/shell.qml	"hide password"	"ocultar contraseña"	label: win.shareShowPw ? "S" : "S"
quickshell-network/shell.qml	"join"	"unirse"	text: "S"
quickshell-network/shell.qml	"network name"	"nombre de la red"	text: "S"
quickshell-network/shell.qml	"no network cable or Wi-Fi"	"sin cable de red ni Wi-Fi"	return wifiDev === "S" ? "S"
quickshell-network/shell.qml	"no reply"	"sin respuesta"	: win.lossPct === 100 ? "S" : "S"
quickshell-network/shell.qml	"none found"	"ninguna encontrada"	text: win.scanning ? "S" : netSection.index ? "S" : "S"
quickshell-network/shell.qml	"none in range"	"ninguna al alcance"	text: win.scanning ? "S" : netSection.index ? "S" : "S"
quickshell-network/shell.qml	"none"	"ninguno"	label: (win.tsExit !== "S" ? win.tsExit : "S") + (win.tsPick ? "S" : "S")
quickshell-network/shell.qml	"not logged in — click to log in"	"sin sesión — clic para iniciar sesión"	: win.tsState === "S" ? "S"
quickshell-network/shell.qml	"off"	"apagado"	: "S"
quickshell-network/shell.qml	"offline"	"sin conexión"	: "S"
quickshell-network/shell.qml	"offline"	"sin conexión"	note: modelData.online ? "S" : "S"
quickshell-network/shell.qml	"on · external"	"activa · externa"	text: vr.active ? "S" : "S"
quickshell-network/shell.qml	"opening tailscale login…"	"abriendo el inicio de sesión de Tailscale…"	'printf "S" "S" >&2; exit 1'], "S")
quickshell-network/shell.qml	"pair new"	"emparejar nuevo"	label: win.btScanning ? "S" : "S"
quickshell-network/shell.qml	"pair"	"emparejar"	note: "S"
quickshell-network/shell.qml	"pairing "	"emparejando "	"S" + d.name + "S")
quickshell-network/shell.qml	"password needed for "	"se necesita la contraseña de "	win.status = "S" + win.trying.ssid
quickshell-network/shell.qml	"password"	"contraseña"	label: win.shareShowPw ? "S" : "S"
quickshell-network/shell.qml	"password"	"contraseña"	property string placeholder: "S"
quickshell-network/shell.qml	"password, if any"	"contraseña, si tiene"	placeholder: "S"
quickshell-network/shell.qml	"pick a network below"	"elige una red abajo"	: wifiOn ? "S" : "S"
quickshell-network/shell.qml	"point a phone camera here to join"	"apunta la cámara del teléfono aquí para unirte"	text: "S"
quickshell-network/shell.qml	"rescan"	"reescanear"	label: win.scanning ? "S" : "S"
quickshell-network/shell.qml	"scanning…"	"escaneando…"	label: win.btScanning ? "S" : "S"
quickshell-network/shell.qml	"scanning…"	"escaneando…"	label: win.scanning ? "S" : "S"
quickshell-network/shell.qml	"scanning…"	"escaneando…"	text: win.scanning ? "S" : netSection.index ? "S" : "S"
quickshell-network/shell.qml	"share"	"compartir"	label: "S"
quickshell-network/shell.qml	"sign-in required · click to open the login page"	"hay que iniciar sesión · clic para abrir la página"	return "S"
quickshell-network/shell.qml	"tailscale down…"	"desconectando Tailscale…"	: win.tsState === "S" ? win.tsRun(["S"], "S")
quickshell-network/shell.qml	"tailscale up…"	"conectando Tailscale…"	: win.tsRun(["S"], "S")
quickshell-network/shell.qml	"type the network's name"	"escribe el nombre de la red"	status = "S"
quickshell/BarTweaks.qml	"Bar"	"Barra"	SectionLabel { text: "S" }
quickshell/BarTweaks.qml	"Hide empty"	"Ocultar vacías"	{ icon: "S", label: "S", active: Theme.tagsHideEmpty,
quickshell/BarTweaks.qml	"Modules"	"Módulos"	SectionLabel { text: "S" }
quickshell/BarTweaks.qml	"Tag icons"	"Iconos de etiquetas"	{ icon: "S", label: "S", active: Theme.tagIcons,
quickshell/BarTweaks.qml	"bar height"	"alto de la barra"	label: "S"
quickshell/BarTweaks.qml	"element scale"	"escala de elementos"	label: "S"
quickshell/BarTweaks.qml	"nothing here"	"No hay nada aquí"	text: "S"
quickshell/BarTweaks.qml	"popup size"	"tamaño de las ventanas"	label: "S"
quickshell/BarTweaks.qml	"reset to the default layout"	"Restablecer diseño predeterminado"	text: "S"
quickshell/BarTweaks.qml	"tags shown"	"etiquetas visibles"	label: "S"
quickshell/BarTweaks.qml	"three zones, each left to right · a switch hides a module, L C R moves it to another zone, the arrows reorder it · the launcher stays first and the command menu last"	"tres zonas, cada una de izquierda a derecha · un interruptor oculta un módulo, L C R lo pasa a otra zona, las flechas lo reordenan · el lanzador va siempre primero y el menú de comandos al final"	text: "S"
quickshell/Batteries.qml	" battery low"	": batería baja"	d.name + "S", charge(d) + "S"])
quickshell/Batteries.qml	" left — plug in now"	" restante — conéctalo ya"	"S", charge(d) + "S"])
quickshell/Batteries.qml	" left"	" restante"	d.name + "S", charge(d) + "S"])
quickshell/Batteries.qml	" left"	" restante"	else if (d.laptop && d.timeLeft) bits.push(fmtTime(d.timeLeft) + "S")
quickshell/Batteries.qml	"Battery almost empty"	"Batería casi vacía"	"S", charge(d) + "S"])
quickshell/Batteries.qml	"Battery low"	"Batería baja"	"S", "S"])
quickshell/Batteries.qml	"Critical"	"Crítico"	const words = { full: "S", high: "S", normal: "S", low: "S", critical: "S" }
quickshell/Batteries.qml	"Full"	"Completo"	const words = { full: "S", high: "S", normal: "S", low: "S", critical: "S" }
quickshell/Batteries.qml	"Good"	"Bueno"	const words = { full: "S", high: "S", normal: "S", low: "S", critical: "S" }
quickshell/Batteries.qml	"High"	"Alto"	const words = { full: "S", high: "S", normal: "S", low: "S", critical: "S" }
quickshell/Batteries.qml	"Low"	"Bajo"	const words = { full: "S", high: "S", normal: "S", low: "S", critical: "S" }
quickshell/Batteries.qml	"Switched to power saver until you plug in"	"Cambiado a ahorro de energía hasta que lo conectes"	"S", "S"])
quickshell/Batteries.qml	"charged"	"cargada"	if (d.charging) bits.push(d.state === "S" ? "S" : "S")
quickshell/Batteries.qml	"charging"	"cargando"	if (d.charging) bits.push(d.state === "S" ? "S" : "S")
quickshell/Batteries.qml	"health "	"salud "	if (d.laptop && d.health) bits.push("S" + Math.round(parseFloat(d.health)) + "S")
quickshell/Batteries.qml	"no reading"	"sin lectura"	return words[d.level] ?? "S"
quickshell/CapsLock.qml	"Caps"	"Mayús"	label: "S"
quickshell/ChordField.qml	"press a chord… (esc stops)"	"pulsa una combinación… (esc cancela)"	label: root.recording ? "S" : "S"
quickshell/ChordField.qml	"󰌌 Record"	"󰌌 Grabar"	label: root.recording ? "S" : "S"
quickshell/Commands.qml	" left"	" restante"	state: Pomodoro.running ? Pomodoro.fmt(Pomodoro.remaining) + "S"
quickshell/Commands.qml	"Balanced"	"Equilibrado"	readonly property var profileNames: ({ performance: "S", balanced: "S", "S": "S" })
quickshell/Commands.qml	"Batteries"	"Baterías"	text: "S"
quickshell/Commands.qml	"Check updates"	"Buscar actualizaciones"	{ icon: "S", label: "S",
quickshell/Commands.qml	"Do not disturb"	"No molestar"	{ icon: Sys.dndOn ? "S" : "S", name: "S",
quickshell/Commands.qml	"Focus timer"	"Temporizador de enfoque"	{ icon: "S", name: "S",
quickshell/Commands.qml	"Keep awake"	"Mantener despierto"	{ icon: "S", name: "S",
quickshell/Commands.qml	"Keybindings"	"Atajos de teclado"	{ icon: "S", label: "S",
quickshell/Commands.qml	"Microphone"	"Micrófono"	{ icon: Sys.micMuted ? "S" : "S", name: "S",
quickshell/Commands.qml	"Muted"	"Silenciado"	state: Sys.micMuted ? "S" : "S",
quickshell/Commands.qml	"Night light"	"Luz nocturna"	{ icon: "S", name: "S",
quickshell/Commands.qml	"Notifications"	"Notificaciones"	{ icon: "S", label: "S",
quickshell/Commands.qml	"Off"	"Apagado"	state: Sys.dndOn ? "S" : "S",
quickshell/Commands.qml	"Off"	"Apagado"	state: root.btOn ? "S" : "S",
quickshell/Commands.qml	"Off"	"Apagado"	state: root.caffeine ? "S" : "S",
quickshell/Commands.qml	"Off"	"Apagado"	state: root.nightLight ? "S" : "S",
quickshell/Commands.qml	"On"	"Encendido"	state: Sys.dndOn ? "S" : "S",
quickshell/Commands.qml	"On"	"Activo"	state: Sys.micMuted ? "S" : "S",
quickshell/Commands.qml	"On"	"Encendido"	state: root.btOn ? "S" : "S",
quickshell/Commands.qml	"On"	"Encendido"	state: root.caffeine ? "S" : "S",
quickshell/Commands.qml	"On"	"Encendido"	state: root.nightLight ? "S" : "S",
quickshell/Commands.qml	"Performance"	"Rendimiento"	readonly property var profileNames: ({ performance: "S", balanced: "S", "S": "S" })
quickshell/Commands.qml	"Power menu"	"Menú de energía"	{ icon: "S", label: "S",
quickshell/Commands.qml	"Power profile"	"Perfil de energía"	name: "S",
quickshell/Commands.qml	"Power saver"	"Ahorro de energía"	readonly property var profileNames: ({ performance: "S", balanced: "S", "S": "S" })
quickshell/Commands.qml	"Quick settings"	"Configuración rápida"	text: "S"
quickshell/Commands.qml	"Restart bar"	"Reiniciar la barra"	{ icon: "S", label: "S",
quickshell/Commands.qml	"Settings"	"Configuración"	{ icon: "S", label: "S",
quickshell/Commands.qml	"Snapshots"	"Instantáneas"	root.hasTimeshift ? { icon: "S", label: "S",
quickshell/Commands.qml	"System"	"Sistema"	SectionLabel { text: "S" }
quickshell/Commands.qml	"Update setup"	"Actualizar butterdwm"	{ icon: "S", label: "S",
quickshell/Commands.qml	"brightness"	"brillo"	label: "S"
quickshell/Commands.qml	"printf '\\ndone - press enter to close '; read _"	"printf '\\nlisto - pulsa enter para cerrar '; read _"	"S",
quickshell/DisplaysPane.qml	" · off"	" · apagada"	text: "S" + modelData.o.name + "S"
quickshell/DisplaysPane.qml	"Enabled"	"Habilitado"	Label { anchors.left: parent.left; anchors.verticalCenter: parent.verticalCenter; text: "S" }
quickshell/DisplaysPane.qml	"Refresh rate"	"Tasa de actualización"	label: "S"
quickshell/DisplaysPane.qml	"Resolution"	"Resolución"	label: "S"
quickshell/DisplaysPane.qml	"Rotation"	"Rotación"	Label { text: "S" }
quickshell/DisplaysPane.qml	"apply"	"aplicar"	text: "S"
quickshell/DisplaysPane.qml	"applying…"	"aplicando..."	: root.busy ? "S" : root.status
quickshell/DisplaysPane.qml	"at "	"en "	text: "S" + mon.modelData.x + "S" + mon.modelData.y
quickshell/DisplaysPane.qml	"drag a display to arrange"	"arrastra una pantalla para ordenarlas"	["S", root.live.length > 1 ? "S" : "S"]
quickshell/DisplaysPane.qml	"identify"	"identificar"	text: "S"
quickshell/DisplaysPane.qml	"keep these settings?  reverting in "	"¿mantener estos ajustes?  se revierte en "	text: root.keepLeft > 0 ? "S" + root.keepLeft + "S"
quickshell/DisplaysPane.qml	"keep"	"mantener"	text: "S"
quickshell/DisplaysPane.qml	"kept · restored on every start"	"guardado · se restaura en cada arranque"	status = "S"
quickshell/DisplaysPane.qml	"max resolution"	"resolución máxima"	["S", root.cur.maxRes.w + "S" + root.cur.maxRes.h],
quickshell/DisplaysPane.qml	"revert"	"revertir"	text: "S"
quickshell/DisplaysPane.qml	"xrandr failed"	"xrandr falló"	root.status = root._err.length ? root._err[root._err.length - 1] : "S"
quickshell/DisplaysPane.qml	"xrandr gave nothing to read"	"xrandr no devolvió nada"	try { j = JSON.parse(text) } catch (e) { status = "S"; return }
quickshell/EditorPanel.qml	"Cancel"	"Cancelar"	EditButton { label: "S"; onClicked: panel.cancel() }
quickshell/EditorPanel.qml	"Delete"	"Eliminar"	EditButton { visible: panel.editing && !panel.editing.isNew; label: "S"; ink: Theme.red; onClicked: panel.remove() }
quickshell/EditorPanel.qml	"Save"	"Guardar"	EditButton { label: "S"; primary: true; onClicked: panel.save() }
quickshell/KeybindsPane.qml	"  ·  line "	"  ·  línea "	: "S" + root.editing.title + "S" + root.editing.line
quickshell/KeybindsPane.qml	"All"	"Todo"	readonly property var kinds: ["S", "S", "S"]
quickshell/KeybindsPane.qml	"Apps"	"Aplicaciones"	readonly property var kinds: ["S", "S", "S"]
quickshell/KeybindsPane.qml	"Description"	"Descripción"	EditorPanel.Lbl { text: "S" }
quickshell/KeybindsPane.qml	"Does"	"Hace"	EditorPanel.Lbl { text: "S" }
quickshell/KeybindsPane.qml	"Editing: "	"Editando: "	: "S" + root.editing.title + "S" + root.editing.line
quickshell/KeybindsPane.qml	"Keys"	"Teclas"	EditorPanel.Lbl { text: "S" }
quickshell/KeybindsPane.qml	"No keybinds match \""	"Ningún atajo coincide con \""	text: "S" + root.query + "S"
quickshell/KeybindsPane.qml	"Search keybinds"	"Buscar atajos de teclado"	text: "S"
quickshell/KeybindsPane.qml	"action and argument, e.g. focusstack next"	"acción y argumento, p.ej. focusstack next"	: "S"
quickshell/KeybindsPane.qml	"click a bind to edit it · a header folds its section · + adds one · ctrl+tab "	"haz clic en un atajo para editar · un encabezado pliega su sección · + añade uno · ctrl+tab "	: "S" + root.kinds[(root.kindFilter + 1) % root.kinds.length].toLowerCase()
quickshell/KeybindsPane.qml	"command line, e.g. firefox-esr -private-window  (terminal programs: kitty -e nvim)"	"línea de comandos, p.ej. firefox-esr -private-window  (programas de terminal: kitty -e nvim)"	placeholder: root.editKind === "S" ? "S"
quickshell/KeybindsPane.qml	"dwm action"	"acción de dwm"	model: [["S", "S"], ["S", "S"]]
quickshell/KeybindsPane.qml	"removed · Apply rebuilds dwm without it"	"eliminado · Aplicar recompila dwm sin él"	setStatus("S", false)
quickshell/KeybindsPane.qml	"run a command"	"ejecutar un comando"	model: [["S", "S"], ["S", "S"]]
quickshell/KeybindsPane.qml	"saved · Apply rebuilds dwm with it"	"guardado · Aplicar recompila dwm con él"	setStatus("S", false)
quickshell/KeybindsPane.qml	"the chord needs a key"	"la combinación necesita una tecla"	if (ck[1] === "S") { setStatus("S", true); return }
quickshell/KeybindsPane.qml	"what should it run?"	"¿qué debería ejecutar?"	setStatus(editKind === "S" ? "S" : "S", true)
quickshell/KeybindsPane.qml	"what the help should say (optional; ! first pins it)"	"lo que dirá la ayuda (opcional; ! al inicio la fija)"	placeholder: "S"
quickshell/KeybindsPane.qml	"which action? (see the file's header)"	"¿qué acción? (ver la cabecera del archivo)"	setStatus(editKind === "S" ? "S" : "S", true)
quickshell/LauncherPopup.qml	" · esc close"	" · esc cerrar"	+ "S" + root.chips[(root.chip + 1) % root.chips.length].toLowerCase() + "S"
quickshell/LauncherPopup.qml	"About this system"	"Acerca de este sistema"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"Actions"	"Acciones"	readonly property var chips: ["S", "S", "S", "S", "S"]
quickshell/LauncherPopup.qml	"All"	"Todo"	readonly property var chips: ["S", "S", "S", "S", "S"]
quickshell/LauncherPopup.qml	"Apps"	"Aplicaciones"	readonly property var chips: ["S", "S", "S", "S", "S"]
quickshell/LauncherPopup.qml	"Check for updates"	"Buscar actualizaciones"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"Command menu"	"Menú de comandos"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"Displays"	"Pantallas"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"Keybindings"	"Atajos de teclado"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"Layout & tweaks"	"Diseño y ajustes"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"Network"	"Red"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"Network"	"Red"	{ key: "S", label: "S" },
quickshell/LauncherPopup.qml	"No apps match \""	"Ninguna aplicación coincide con \""	: root.apps.length === 0 ? "S" : "S" + root.query + "S"
quickshell/LauncherPopup.qml	"No open windows"	"No hay ventanas abiertas"	? (root.windows.length === 0 ? "S" : "S" + root.query + "S")
quickshell/LauncherPopup.qml	"No windows match \""	"Ninguna ventana coincide con \""	? (root.windows.length === 0 ? "S" : "S" + root.query + "S")
quickshell/LauncherPopup.qml	"Power menu"	"Menú de energía"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"Restart bar"	"Reiniciar la barra"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"Restart dwm"	"Reiniciar dwm"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"Screen off"	"Apagar pantalla"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"Screenshot (full screen)"	"Captura (pantalla completa)"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"Screenshot (region to clipboard)"	"Captura (región al portapapeles)"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"Screenshot (region)"	"Captura (región)"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"Screenshots"	"Capturas"	{ key: "S", label: "S" },
quickshell/LauncherPopup.qml	"Search apps and actions"	"Buscar aplicaciones y acciones"	text: root.chip === root.windowsChip ? "S" : "S"
quickshell/LauncherPopup.qml	"Search open windows"	"Buscar ventanas abiertas"	text: root.chip === root.windowsChip ? "S" : "S"
quickshell/LauncherPopup.qml	"Session"	"Sesión"	{ key: "S",   label: "S" }
quickshell/LauncherPopup.qml	"Settings"	"Configuración"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"Settings"	"Configuración"	readonly property var chips: ["S", "S", "S", "S", "S"]
quickshell/LauncherPopup.qml	"Share Wi-Fi"	"Compartir Wi-Fi"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"System"	"Sistema"	{ key: "S",  label: "S" },
quickshell/LauncherPopup.qml	"Update setup"	"Actualizar butterdwm"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"Wallpaper & weather"	"Fondo de pantalla y clima"	{ key: "S",   label: "S" },
quickshell/LauncherPopup.qml	"Wallpaper"	"Fondo de pantalla"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"Weather"	"Clima"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"Windows"	"Ventanas"	readonly property var chips: ["S", "S", "S", "S", "S"]
quickshell/LauncherPopup.qml	"background theme colors colors"	"fondo tema colores background theme colors"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"butterdwm git pull install upgrade config"	"actualizar configuración butterdwm git pull install upgrade config"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"capture grab snip copy paste clipboard"	"captura recorte copiar portapapeles capture grab snip copy paste clipboard"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"capture grab snip select"	"captura recorte región capture grab snip select"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"capture grab whole screen"	"captura pantalla completa capture grab whole screen"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"configure rules floating scratchpad bar height scale tweaks preferences"	"configurar reglas flotante scratchpad barra alto escala ajustes preferencias"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"forecast temperature location"	"pronóstico temperatura ubicación clima forecast"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"keys shortcuts hotkeys help cheatsheet"	"teclas atajos ayuda shortcuts hotkeys cheatsheet"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"loading apps…"	"cargando aplicaciones…"	: root.apps.length === 0 ? "S" : "S" + root.query + "S"
quickshell/LauncherPopup.qml	"monitor display blank"	"monitor pantalla apagar blank"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"monitor screen output resolution rotate refresh rate arrange"	"monitor pantalla salida resolución rotar refresco organizar arrange"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"printf '\\ndone - press enter to close '; read _"	"printf '\\nlisto - pulsa enter para cerrar '; read _"	"S",
quickshell/LauncherPopup.qml	"printf '\\npress enter to close '; read _"	"printf '\\npulsa enter para cerrar '; read _"	"S"]))
quickshell/LauncherPopup.qml	"qr code password guest phone join wifi wi-fi"	"código qr contraseña invitado teléfono compartir wifi wi-fi qr code password guest phone join"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"quick settings night light keep awake caffeine dnd do not disturb pomodoro timer brightness power profile"	"ajustes rápidos luz nocturna mantener despierto no molestar pomodoro temporizador brillo perfil energía"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"quickshell panel reload"	"barra panel recargar quickshell panel reload"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"shut down reboot restart log out logout power off"	"apagar reiniciar cerrar sesión salir energía power off shut down reboot"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"system info fastfetch neofetch version specs hardware"	"información del sistema fastfetch versión hardware specs"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"tiling gaps borders blur shadows animations opacity bar height scale effects"	"mosaico huecos bordes desenfoque sombras animaciones opacidad barra alto escala efectos"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"upgrade apt packages software"	"actualizar apt paquetes software upgrade"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"wifi wi-fi vpn bluetooth ethernet internet"	"wifi vpn bluetooth ethernet internet red conexión"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"window manager wm config.h reload"	"gestor de ventanas wm config.h recargar reload"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"↵ open · arrows move · "	"↵ abrir · flechas mueven · "	text: (root.windowsMode ? "S" : "S")
quickshell/LauncherPopup.qml	"↵ or release super to raise · tab cycles · "	"↵ o soltar super para levantar · tab cambia · "	text: (root.windowsMode ? "S" : "S")
quickshell/LayoutTweaks.qml	"Animate"	"Animar"	{ icon: "S", label: "S", active: Wm.animations,
quickshell/LayoutTweaks.qml	"Desktop"	"Escritorio"	SectionLabel { text: "S" }
quickshell/LayoutTweaks.qml	"Effects"	"Efectos"	SectionLabel { text: "S" }
quickshell/LayoutTweaks.qml	"Layout"	"Diseño"	SectionLabel { text: "S" }
quickshell/LayoutTweaks.qml	"Shadows"	"Sombras"	{ icon: "S", label: "S", active: Wm.shadows,
quickshell/LayoutTweaks.qml	"border width"	"ancho del borde"	label: "S"
quickshell/LayoutTweaks.qml	"master count (this tag)"	"conteo del maestro (esta etiqueta)"	label: "S"
quickshell/LayoutTweaks.qml	"master width (this tag)"	"ancho del maestro (esta etiqueta)"	label: "S"
quickshell/LayoutTweaks.qml	"unfocused opacity"	"opacidad sin enfoque"	label: "S"
quickshell/LayoutTweaks.qml	"window gap"	"espacio entre ventanas"	label: "S"
quickshell/MetricsPopup.qml	"  ·  write "	"  ·  escritura "	text: "S" + root.rate(root.ioRead) + "S" + root.rate(root.ioWrite)
quickshell/MetricsPopup.qml	"End "	"¿Terminar "	text: row.armed ? "S" + row.modelData.name + "S" : row.modelData.name
quickshell/MetricsPopup.qml	"Force quit"	"Forzar salida"	text: "S"
quickshell/MetricsPopup.qml	"PROGRAM"	"PROGRAMA"	text: "S"
quickshell/MetricsPopup.qml	"System monitor (btop)"	"Monitor del sistema (btop)"	text: "S"
quickshell/MetricsPopup.qml	"System"	"Sistema"	title: "S"
quickshell/MetricsPopup.qml	"checking…"	"comprobando…"	: netRow.modelData.state === "S" ? "S" : "S"
quickshell/MetricsPopup.qml	"click again to quit it"	"Haz clic de nuevo para salir"	text: "S"
quickshell/MetricsPopup.qml	"disk  read "	"Disco  lectura "	text: "S" + root.rate(root.ioRead) + "S" + root.rate(root.ioWrite)
quickshell/MetricsPopup.qml	"load "	"carga "	: root.load !== "S" ? "S" + root.load : "S"
quickshell/MetricsPopup.qml	"load "	"carga "	detail: root.load !== "S" ? "S" + root.load : "S"
quickshell/MetricsPopup.qml	"not reachable"	"sin respuesta"	: netRow.modelData.state === "S" ? "S" : "S"
quickshell/MetricsPopup.qml	"notify-send -a quickshell 'btop is not installed' 'sudo apt install btop'"	"notify-send -a quickshell 'btop no está instalado' 'sudo apt install btop'"	"S"])
quickshell/MetricsPopup.qml	"quitting…"	"Saliendo…"	text: "S"
quickshell/MetricsPopup.qml	"sampling…"	"Muestreando…"	text: "S"
quickshell/MicMute.qml	"Mic"	"Micrófono"	label: "S"
quickshell/Network.qml	"no internet"	"sin internet"	label: Sys.signInNeeded ? "S" : Sys.noInternet ? "S" : "S"
quickshell/Network.qml	"sign in"	"inicia sesión"	label: Sys.signInNeeded ? "S" : Sys.noInternet ? "S" : "S"
quickshell/NotifyPopup.qml	" missed"	" pendientes"	subtitle: root.notifs.length === 0 ? "S" : root.notifs.length + "S"
quickshell/NotifyPopup.qml	"Notifications"	"Notificaciones"	title: "S"
quickshell/NotifyPopup.qml	"clear all"	"Limpiar todo"	text: "S"
quickshell/NotifyPopup.qml	"nothing missed"	"nada pendiente"	subtitle: root.notifs.length === 0 ? "S" : root.notifs.length + "S"
quickshell/Pomodoro.qml	"Time's up — take a break"	"Tiempo agotado — tómate un descanso"	"S", "S"])
quickshell/PowerPopup.qml	"Reboot"	"Reiniciar"	{ key: "S", icon: "S", label: "S", confirm: "S",
quickshell/PowerPopup.qml	"Reboot?"	"¿Reiniciar?"	{ key: "S", icon: "S", label: "S", confirm: "S",
quickshell/PowerPopup.qml	"again to confirm"	"confirmar"	text: row.armed ? "S" : row.modelData.key.toUpperCase()
quickshell/RadarView.qml	" · updating"	" · actualizando"	+ (view.loading ? "S" : "S")
quickshell/RadarView.qml	"couldn't load the radar"	"no se pudo cargar el radar"	view.error = view._err !== "S" ? view._err.replace(/^radar: /, "S") : "S"
quickshell/RadarView.qml	"loading radar…"	"cargando radar…"	text: view.error !== "S" ? "S" + view.error : "S"
quickshell/RulesPane.qml	"  ·  line "	"  ·  línea "	: "S" + root.editing.title + "S" + root.editing.line
quickshell/RulesPane.qml	" showing "	" muestra "	setStatus(term + "S" + prog + "S" + prog + "S" + pickedCmd, false)
quickshell/RulesPane.qml	"+ New rule"	"+ Nueva regla"	label: "S"
quickshell/RulesPane.qml	", opened by "	", abierto por "	setStatus(term + "S" + prog + "S" + prog + "S" + pickedCmd, false)
quickshell/RulesPane.qml	": matched by instance "	": coincide por instancia "	setStatus(term + "S" + prog + "S" + prog + "S" + pickedCmd, false)
quickshell/RulesPane.qml	"Editing: "	"Editando: "	: "S" + root.editing.title + "S" + root.editing.line
quickshell/RulesPane.qml	"Floating windows"	"Ventanas flotantes"	readonly property var sectionTitles: ({ floating: "S", tags: "S", scratchpads: "S" })
quickshell/RulesPane.qml	"New rule"	"Nueva regla"	title: !root.editing ? "S" : root.editing.isNew ? "S"
quickshell/RulesPane.qml	"No rules yet. New rule → pick a window → say what it should do."	"Sin reglas aún. Nueva regla → elige una ventana → indica qué debe hacer."	text: "S"
quickshell/RulesPane.qml	"Note"	"Nota"	EditorPanel.Lbl { text: "S" }
quickshell/RulesPane.qml	"On monitor"	"En monitor"	EditorPanel.Lbl { text: "S" }
quickshell/RulesPane.qml	"Opens on a tag"	"Se abre en etiqueta"	readonly property var sectionTitles: ({ floating: "S", tags: "S", scratchpads: "S" })
quickshell/RulesPane.qml	"Opens on tag"	"Se abre en etiqueta"	EditorPanel.Lbl { text: "S" }
quickshell/RulesPane.qml	"Toggle key"	"Tecla de alternancia"	EditorPanel.Lbl { text: "S" }
quickshell/RulesPane.qml	"Window is"	"La ventana es"	EditorPanel.Lbl { text: "S" }
quickshell/RulesPane.qml	"Window"	"Ventana"	EditorPanel.Lbl { text: "S" }
quickshell/RulesPane.qml	"a scratchpad needs a one-letter id"	"un scratchpad necesita un id de una letra"	if (scratch && scratchField.text.trim() === "S") { setStatus("S", true); return }
quickshell/RulesPane.qml	"a scratchpad needs the command that opens it"	"un scratchpad necesita el comando que lo abre"	if (scratch && runField.text.trim() === "S") { setStatus("S", true); return }
quickshell/RulesPane.qml	"a scratchpad: a key shows and hides it"	"un scratchpad: una tecla lo muestra y lo oculta"	label: root.scratch ? "S" : "S"
quickshell/RulesPane.qml	"centered"	"centrada"	Switch { label: "S"; on: root.centered; enabled: root.floating; onToggled: root.centered = !root.centered }
quickshell/RulesPane.qml	"class"	"clase"	EditField { id: classField; width: 200; placeholder: "S"; onAccepted: root.save(); onEscaped: root.cancelEdit() }
quickshell/RulesPane.qml	"click a rule to edit it · right-click opens the file"	"clic en una regla para editarla · clic derecho abre el archivo"	text: root.status !== "S" ? root.status : "S"
quickshell/RulesPane.qml	"command that opens it, e.g. kitty --name notes"	"comando que lo abre, p.ej. kitty --name notes"	EditField { id: runField; width: 420; placeholder: "S"; onAccepted: root.save(); onEscaped: root.cancelEdit() }
quickshell/RulesPane.qml	"current"	"actual"	Pill { text: "S"; active: root.monitor === "S"; onClicked: root.monitor = "S" }
quickshell/RulesPane.qml	"edit match"	"editar coincidencia"	text: root.showMatch ? "S" : (root.matchText === "S" ? "S" : "S")
quickshell/RulesPane.qml	"floating"	"flotante"	Switch { label: "S"; on: root.floating; onToggled: { root.floating = !root.floating; if (!root.floating) root.centered = false } }
quickshell/RulesPane.qml	"hide match fields"	"ocultar campos de coincidencia"	text: root.showMatch ? "S" : (root.matchText === "S" ? "S" : "S")
quickshell/RulesPane.qml	"id (a letter)"	"id (una letra)"	EditField { id: scratchField; width: 110; placeholder: "S"; onAccepted: root.save(); onEscaped: root.cancelEdit() }
quickshell/RulesPane.qml	"instance"	"instancia"	EditField { id: instField; width: 200; placeholder: "S"; onAccepted: root.save(); onEscaped: root.cancelEdit() }
quickshell/RulesPane.qml	"make it a scratchpad"	"convertirla en scratchpad"	label: root.scratch ? "S" : "S"
quickshell/RulesPane.qml	"none: the current tag"	"ninguna: la etiqueta actual"	Txt { anchors.verticalCenter: parent.verticalCenter; leftPadding: 6; text: root.tags.length ? "S" : "S"; color: Qt.alpha(Theme.fg, 0.4) }
quickshell/RulesPane.qml	"optional"	"opcional"	EditField { id: descField; width: 420; placeholder: "S"; onAccepted: root.save(); onEscaped: root.cancelEdit() }
quickshell/RulesPane.qml	"or type its class"	"o escribe su clase"	text: root.showMatch ? "S" : (root.matchText === "S" ? "S" : "S")
quickshell/RulesPane.qml	"pick a window first, or type its class"	"elige una ventana primero, o escribe su clase"	setStatus("S", true); return
quickshell/RulesPane.qml	"removed · Apply rebuilds dwm without it"	"eliminado · Aplicar recompila dwm sin él"	setStatus("S", false)
quickshell/RulesPane.qml	"rule saved, but the key: "	"regla guardada, pero la tecla: "	if (rc !== 0) { setStatus("S" + out.trim().replace(/^keybinds-gen: \S+:\d+: /gm, "S"), true); dirty = true; loader.running = true; return }
quickshell/RulesPane.qml	"saved · Apply rebuilds dwm with it"	"guardado · Aplicar recompila dwm con él"	setStatus("S", false)
quickshell/RulesPane.qml	"that wasn't a window (the desktop has no class or title)"	"eso no era una ventana (el escritorio no tiene clase ni título)"	setStatus("S", true)
quickshell/RulesPane.qml	"title"	"título"	EditField { id: titleField; width: 260; placeholder: "S"; onAccepted: root.save(); onEscaped: root.cancelEdit() }
quickshell/RulesPane.qml	"written to keybinds.conf on save"	"se escribe en keybinds.conf al guardar"	Txt { anchors.verticalCenter: parent.verticalCenter; text: root.bindLine ? "S" : "S"; color: Qt.alpha(Theme.fg, 0.4) }
quickshell/RulesPane.qml	"xprop: WM_CLASS is instance, class; WM_NAME the title"	"xprop: WM_CLASS es instancia, clase; WM_NAME es el título"	Txt { anchors.verticalCenter: parent.verticalCenter; text: "S"; color: Qt.alpha(Theme.fg, 0.4); font.pixelSize: 10 }
quickshell/RulesPane.qml	"󰆞 Pick a window"	"󰆞 Elegir ventana"	EditButton { anchors.verticalCenter: parent.verticalCenter; label: "S"; primary: root.matchText === "S"; onClicked: root.pick() }
quickshell/RulesPane.qml	"󰖲  Window rules and scratchpads"	"󰖲  Reglas de ventana y scratchpads"	text: "S"
quickshell/SettingsPopup.qml	"Bar"	"Barra"	{ key: "S",      label: "S",      icon: "S" },
quickshell/SettingsPopup.qml	"Displays"	"Pantallas"	{ key: "S", label: "S", icon: "S" }
quickshell/SettingsPopup.qml	"Keybinds"	"Atajos"	{ key: "S", label: "S", icon: "S" },
quickshell/SettingsPopup.qml	"Layout"	"Diseño"	{ key: "S",   label: "S",   icon: "S" },
quickshell/SettingsPopup.qml	"Rules"	"Reglas"	{ key: "S",    label: "S",    icon: "S" },
quickshell/SettingsPopup.qml	"Wallpaper"	"Fondo"	{ key: "S", label: "S", icon: "S" },
quickshell/SettingsPopup.qml	"󰅖  close · esc"	"󰅖  cerrar · esc"	text: "S"
quickshell/SettingsPopup.qml	"󰑓  Apply"	"󰑓  Aplicar"	text: "S"
quickshell/Sys.qml	"notify-send -a dunst -t 2000 'Notifications' 'History is empty'; "	"notify-send -a dunst -t 2000 'Notificaciones' 'El historial está vacío'; "	"S" +
quickshell/Theme.qml	"CPU · RAM · disk"	"CPU · RAM · disco"	{ key: "S",    label: "S", zone: "S" },
quickshell/Theme.qml	"Caps lock"	"Bloq Mayús"	{ key: "S",   label: "S",      zone: "S" },
quickshell/Theme.qml	"Clock"	"Reloj"	{ key: "S",      label: "S",          zone: "S" },
quickshell/Theme.qml	"Follow"	"Seguir"	{ key: "S",     label: "S",         zone: "S" },
quickshell/Theme.qml	"Layout button"	"Botón de diseño"	{ key: "S",     label: "S",  zone: "S" },
quickshell/Theme.qml	"Mic mute"	"Micrófono silenciado"	{ key: "S",    label: "S",       zone: "S" },
quickshell/Theme.qml	"Network"	"Red"	{ key: "S",    label: "S",        zone: "S" },
quickshell/Theme.qml	"Notifications"	"Notificaciones"	{ key: "S",       label: "S",  zone: "S" },
quickshell/Theme.qml	"Now playing"	"Reproduciendo ahora"	{ key: "S",      label: "S",    zone: "S" },
quickshell/Theme.qml	"Screenshot"	"Captura"	{ key: "S", label: "S",     zone: "S" }
quickshell/Theme.qml	"Tags"	"Etiquetas"	{ key: "S",       label: "S",           zone: "S" },
quickshell/Theme.qml	"Tray"	"Bandeja del sistema"	{ key: "S",       label: "S",           zone: "S" },
quickshell/Theme.qml	"Updates"	"Actualizaciones"	{ key: "S",    label: "S",        zone: "S" },
quickshell/Theme.qml	"Volume"	"Volumen"	{ key: "S",     label: "S",         zone: "S" },
quickshell/Theme.qml	"Weather"	"Clima"	{ key: "S",    label: "S",        zone: "S" },
quickshell/Theme.qml	"Window title"	"Título de ventana"	{ key: "S",      label: "S",   zone: "S" },
quickshell/Updates.qml	"printf '\\ndone - press enter to close '; read _"	"printf '\\nlisto - pulsa enter para cerrar '; read _"	"S",
quickshell/VolumePopup.qml	"Apps"	"Aplicaciones"	text: "S"
quickshell/VolumePopup.qml	"Input"	"Entrada"	text: "S"
quickshell/VolumePopup.qml	"Mixer (pavucontrol)"	"Mezclador (pavucontrol)"	text: "S"
quickshell/VolumePopup.qml	"Output"	"Salida"	SectionLabel { text: "S" }
quickshell/VolumePopup.qml	"Profile · "	"Perfil · "	SectionLabel { text: root.cards.length > 1 ? "S" + cardCol.modelData.desc : "S" }
quickshell/VolumePopup.qml	"Profile"	"Perfil"	SectionLabel { text: root.cards.length > 1 ? "S" + cardCol.modelData.desc : "S" }
quickshell/VolumePopup.qml	"Volume"	"Volumen"	text: "S"
quickshell/VolumePopup.qml	"app"	"aplicación"	return n.properties?.["S"] || n.name || "S"
quickshell/VolumePopup.qml	"microphone"	"micrófono"	label: "S"
quickshell/VolumePopup.qml	"muted"	"silenciado"	+ "S" + (root.audio?.muted ? "S" : root.pct(root.audio) + "S")
quickshell/VolumePopup.qml	"no output"	"sin salida"	text: (root.current ? root.label(root.current) : "S")
quickshell/VolumePopup.qml	"no outputs"	"Sin salidas"	text: "S"
quickshell/VolumePopup.qml	"volume"	"volumen"	label: "S"
quickshell/WallpaperPane.qml	" (is butterpal installed? Run the installer)"	" (¿está instalado butterpal? Ejecuta el instalador)"	+ "S"])
quickshell/WallpaperPane.qml	"From wallpaper"	"Desde el fondo"	// "S" (the colors butterpal reads from the image), then
quickshell/WallpaperPane.qml	"From wallpaper"	"Desde el fondo"	// the themes beside "S" (scripts/themes list) and the one
quickshell/WallpaperPane.qml	"From wallpaper"	"Desde el fondo"	model: [{ id: "S", name: "S", colors: [] }].concat(root.themes)
quickshell/WallpaperPane.qml	"No palette from "	"Sin paleta de "	"S" + root.applyingPath.split("S").pop()
quickshell/WallpaperPane.qml	"Open wallpaper folder"	"Abrir carpeta de fondos de pantalla"	text: "S"
quickshell/WallpaperPane.qml	"Wallpaper theme"	"Tema del fondo"	Quickshell.execDetached(["S", "S", "S", "S", "S", "S",
quickshell/WeatherData.qml	"Clear"	"Despejado"	0: "S", 1: "S", 2: "S", 3: "S",
quickshell/WeatherData.qml	"Drizzle"	"Llovizna"	51: "S", 53: "S", 55: "S",
quickshell/WeatherData.qml	"Fog"	"Niebla"	45: "S", 48: "S",
quickshell/WeatherData.qml	"Freezing drizzle"	"Llovizna helada"	56: "S", 57: "S",
quickshell/WeatherData.qml	"Freezing fog"	"Niebla helada"	45: "S", 48: "S",
quickshell/WeatherData.qml	"Freezing rain"	"Lluvia helada"	66: "S", 67: "S",
quickshell/WeatherData.qml	"Heavy drizzle"	"Llovizna fuerte"	51: "S", 53: "S", 55: "S",
quickshell/WeatherData.qml	"Heavy rain"	"Lluvia fuerte"	61: "S", 63: "S", 65: "S",
quickshell/WeatherData.qml	"Heavy showers"	"Chubascos fuertes"	80: "S", 81: "S", 82: "S",
quickshell/WeatherData.qml	"Heavy snow showers"	"Chubascos de nieve fuertes"	85: "S", 86: "S",
quickshell/WeatherData.qml	"Heavy snow"	"Nieve fuerte"	71: "S", 73: "S", 75: "S", 77: "S",
quickshell/WeatherData.qml	"Light drizzle"	"Llovizna ligera"	51: "S", 53: "S", 55: "S",
quickshell/WeatherData.qml	"Light rain"	"Lluvia ligera"	61: "S", 63: "S", 65: "S",
quickshell/WeatherData.qml	"Light showers"	"Chubascos ligeros"	80: "S", 81: "S", 82: "S",
quickshell/WeatherData.qml	"Light snow"	"Nieve ligera"	71: "S", 73: "S", 75: "S", 77: "S",
quickshell/WeatherData.qml	"Mostly clear"	"Mayormente despejado"	0: "S", 1: "S", 2: "S", 3: "S",
quickshell/WeatherData.qml	"Overcast"	"Nublado"	0: "S", 1: "S", 2: "S", 3: "S",
quickshell/WeatherData.qml	"Partly cloudy"	"Parcialmente nublado"	0: "S", 1: "S", 2: "S", 3: "S",
quickshell/WeatherData.qml	"Rain"	"Lluvia"	61: "S", 63: "S", 65: "S",
quickshell/WeatherData.qml	"Showers"	"Chubascos"	80: "S", 81: "S", 82: "S",
quickshell/WeatherData.qml	"Snow grains"	"Granos de nieve"	71: "S", 73: "S", 75: "S", 77: "S",
quickshell/WeatherData.qml	"Snow showers"	"Chubascos de nieve"	85: "S", 86: "S",
quickshell/WeatherData.qml	"Snow"	"Nieve"	71: "S", 73: "S", 75: "S", 77: "S",
quickshell/WeatherData.qml	"Thunderstorm"	"Tormenta eléctrica"	95: "S", 96: "S", 99: "S"
quickshell/WeatherData.qml	"Thunderstorm, hail"	"Tormenta eléctrica con granizo"	95: "S", 96: "S", 99: "S"
quickshell/WeatherData.qml	"Today"	"Hoy"	const names = ["S"]
quickshell/WeatherData.qml	"no forecast"	"sin pronóstico"	throw new Error("S")
quickshell/WeatherPopup.qml	" for \""	" de \""	? "S" + (root.location !== "S" ? "S" + root.location + "S" : "S")
quickshell/WeatherPopup.qml	"Auto location"	"Ubicación automática"	text: (root.location !== "S" ? root.location : "S")
quickshell/WeatherPopup.qml	"Next hours"	"Próximas horas"	text: "S"
quickshell/WeatherPopup.qml	"No weather"	"Sin clima"	text: root.failed ? "S" : root.condition
quickshell/WeatherPopup.qml	"This week"	"Esta semana"	text: "S"
quickshell/WeatherPopup.qml	"auto (by IP) · type a city or zip"	"Automático (por IP) · escribe una ciudad o código postal"	text: "S"
quickshell/WeatherPopup.qml	"auto · "	"automático · "	{ value: "S", label: "S" + (root.localeF ? "S" : "S") },
quickshell/WeatherPopup.qml	"auto"	"automático"	text: "S"
quickshell/WeatherPopup.qml	"couldn't get it"	"no se pudo obtener"	? "S" + (root.location !== "S" ? "S" + root.location + "S" : "S")
quickshell/WeatherPopup.qml	"feels like"	"sensación térmica"	Stat { glyph: "S"; value: root.feels + "S"; name: "S" }
quickshell/WeatherPopup.qml	"humidity"	"humedad"	Stat { glyph: "S"; value: WeatherData.humidity; name: "S" }
quickshell/WeatherPopup.qml	"weather by open-meteo.com"	"clima por open-meteo.com"	text: "S"
quickshell/WeatherPopup.qml	"wind"	"viento"	Stat { glyph: "S"; value: root.wind; name: "S" }
quickshell/Wm.qml	"Sent windows are followed"	"Las ventanas enviadas se siguen"	"S", f ? "S" : "S"])
quickshell/Wm.qml	"Sent windows stay put"	"Las ventanas enviadas se quedan"	"S", f ? "S" : "S"])
quickshell/Wm.qml	"Window follow"	"Seguir ventana"	"S", f ? "S" : "S"])
quickshell/Wm.qml	"bstack horiz"	"pila inf. horiz."	{ name: "S",   glyph: "S", mfact: true,  nmaster: true  },
quickshell/Wm.qml	"bstack"	"pila inferior"	{ name: "S",         glyph: "S", mfact: true,  nmaster: true  },
quickshell/Wm.qml	"centered float"	"flotante centrada"	{ name: "S", glyph: "S", mfact: true,  nmaster: true  },
quickshell/Wm.qml	"centered"	"centrada"	{ name: "S",       glyph: "S", mfact: true,  nmaster: true  },
quickshell/Wm.qml	"columns"	"columnas"	{ name: "S",        glyph: "S", mfact: false, nmaster: false },
quickshell/Wm.qml	"deck"	"baraja"	{ name: "S",           glyph: "S", mfact: true,  nmaster: true  },
quickshell/Wm.qml	"floating"	"flotante"	{ name: "S",       glyph: "S", mfact: false, nmaster: false },
quickshell/Wm.qml	"gapless grid"	"rejilla sin huecos"	{ name: "S",   glyph: "S", mfact: false, nmaster: false },
quickshell/Wm.qml	"grid"	"rejilla"	{ name: "S",           glyph: "S", mfact: false, nmaster: false },
quickshell/Wm.qml	"horiz grid"	"rejilla horiz."	{ name: "S",     glyph: "S", mfact: false, nmaster: false }
quickshell/Wm.qml	"monocle"	"monóculo"	{ name: "S",        glyph: "S", mfact: false, nmaster: false },
quickshell/Wm.qml	"n-row grid"	"rejilla de n filas"	{ name: "S",     glyph: "S", mfact: false, nmaster: true  },
quickshell/Wm.qml	"spiral"	"espiral"	{ name: "S",         glyph: "S", mfact: true,  nmaster: false },
quickshell/Wm.qml	"tile"	"mosaico"	{ name: "S",           glyph: "S", mfact: true,  nmaster: true  },
quickshell/AppearanceTweaks.qml	"Size"	"Tamaño"	SectionLabel { text: "S" }
quickshell/AppearanceTweaks.qml	"text and icons grow with their size · a menu that runs off the screen wants a smaller menu size"	"el texto y los iconos crecen con su tamaño · un menú que se sale de la pantalla pide un tamaño menor"	text: "S"
quickshell/AppearanceTweaks.qml	"menus and popups"	"menús y ventanas emergentes"	label: "S"
quickshell/AppearanceTweaks.qml	"bar size"	"tamaño de la barra"	label: "S"
quickshell/Batteries.qml	"Battery"	"Batería"	name: laptop ? "S" : (f.model || kind.replace(/-/g, "S")),
quickshell/KeybindsPane.qml	"New bind in "	"Nuevo atajo en "	: root.editing.isNew ? "S" + root.editing.section
quickshell/LauncherPopup.qml	"Appearance & size"	"Apariencia y tamaño"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"size font text bigger smaller larger zoom scale too small too big bar height popup menu"	"tamaño fuente texto más grande más pequeño zoom escala barra alto menú"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"configure rules floating scratchpad tweaks preferences"	"configurar reglas flotantes scratchpad ajustes preferencias"	action("S", "S", "S", "S",
quickshell/LauncherPopup.qml	"tiling gaps borders blur shadows animations opacity effects"	"mosaico huecos bordes desenfoque sombras animaciones opacidad efectos"	action("S", "S", "S", "S",
quickshell/PowerPopup.qml	"Screen off"	"Apagar pantalla"	{ key: "S", icon: "S", label: "S",
quickshell/PowerPopup.qml	"Log out"	"Cerrar sesión"	{ key: "S", icon: "S", label: "S", confirm: "S",
quickshell/PowerPopup.qml	"Log out?"	"¿Cerrar sesión?"	{ key: "S", icon: "S", label: "S", confirm: "S",
quickshell/PowerPopup.qml	"Shut down"	"Apagar equipo"	{ key: "S", icon: "S", label: "S", confirm: "S",
quickshell/PowerPopup.qml	"Shut down?"	"¿Apagar equipo?"	{ key: "S", icon: "S", label: "S", confirm: "S",
quickshell/SettingsPopup.qml	"butterdwm settings"	"ajustes de butterdwm"	title: "S"
quickshell/SettingsPopup.qml	"Appearance"	"Apariencia"	{ key: "S", label: "S", icon: "S" },
quickshell-network/shell.qml	"Network"	"Red"	title: "S"
quickshell-network/shell.qml	"paired "	"emparejado "	win.status = code === 0 ? "S" + win._btPairName
quickshell-network/shell.qml	"type "	"escribe "	win.status = "S" + key[1] + "S" + win._btPairName
quickshell-network/shell.qml	" on "	" en "	win.status = "S" + key[1] + "S" + win._btPairName
quickshell-network/shell.qml	", then Enter"	", luego Intro"	+ "S"
quickshell-network/shell.qml	" failed"	" falló"	: (win._btPairErr || "S" + win._btPairName + "S")
quickshell-network/shell.qml	"connected"	"conectado"	note: active ? "S" + (battery >= 0 ? "S" + battery + "S" : "S") : "S"
quickshell-network/shell.qml	"none"	"ninguno"	label: modelData.name === "S" ? "S" : modelData.name
quickshell-network/shell.qml	"pairing "	"emparejando "	: (win._btPairErr || "S" + win._btPairName + "S")
quickshell-network/shell.qml	"pairing "	"emparejando "	status = "S" + d.name + "S"
quickshell/VolumePopup.qml	"muted"	"silenciado"	text: active ? "S" : "S"
rofi/config.rasi	"Launch:"	"Lanzar:"	display-drun: "S";
rofi/keybinds.rasi	"Launch:"	"Lanzar:"	display-drun: "S";
rofi/power.rasi	"Launch:"	"Lanzar:"	display-drun: "S";
scripts/power	"[Cancel]"	"[Cancelar]"	chosen=$(printf '%s\n' "S" "S" "S" "S" | \
scripts/power	"Logout"	"Cerrar sesión"	chosen=$(printf '%s\n' "S" "S" "S" "S" | \
scripts/power	"Logout"	"Cerrar sesión"	"S") pkill -x dwm ;;
scripts/power	"Shutdown"	"Apagar"	chosen=$(printf '%s\n' "S" "S" "S" "S" | \
scripts/power	"Shutdown"	"Apagar"	"S") systemctl poweroff ;;
scripts/power	"Reboot"	"Reiniciar"	chosen=$(printf '%s\n' "S" "S" "S" "S" | \
scripts/power	"Reboot"	"Reiniciar"	"S") systemctl reboot ;;
scripts/power	"Power Menu"	"Menú de energía"	rofi -dmenu -i -p "S" -line-padding 4 -hide-scrollbar -theme "S")
scripts/help	"Keybindings"	"Atajos de teclado"	| rofi -dmenu -markup-rows -i -p "S" -line-padding 4 -hide-scrollbar \
quickshell-network/shell.qml	"paired"	"emparejado"	note: active ? "S" + (battery >= 0 ? "S" + battery + "S" : "S") : "S"
quickshell/VolumePopup.qml	"mute"	"silenciar"	text: active ? "S" : "S"
quickshell/WeatherData.qml	"now"	"ahora"	label: i === i0 ? "S"
scripts/keybinds-apply	"dwm build failed"	"falló la compilación de dwm"	notify-send -a dwm -u critical "S" "S"
scripts/keybinds-apply	"Keybinds applied"	"Atajos aplicados"	notify-send -a dwm "S" "S"
scripts/keybinds-apply	"dwm rebuilt and restarted"	"dwm recompilado y reiniciado"	notify-send -a dwm "S" "S"
scripts/changevolume	"Volume ${volume}%"	"Volumen ${volume}%"	"S"
scripts/changevolume	"Volume Muted"	"Volumen silenciado"	"S"
scripts/gtk-theme	"GTK not themed"	"GTK sin tema"	$LIVE && notify-send -a "S" -u critical "S" \
scripts/gtk-theme	"Orchis-Nord-Template is missing."	"Falta Orchis-Nord-Template."	[ -d "S" ] || problem "S"
scripts/gtk-theme	"Orchis-Nord-Template is not the plain-Nord build."	"Orchis-Nord-Template no es la compilación plain-Nord."	|| problem "S"
scripts/gtk-theme	"$1 Rerun the theme installer:\ntheming/install_wallpaper_theme.sh"	"$1 Vuelve a ejecutar el instalador del tema:\ntheming/install_wallpaper_theme.sh"	"S"
__BUTTERBIAN_DIC__
    cat > "$TMP/tools/rules_extra.tsv" <<'__BUTTERBIAN_RULES__'
# extra rules from build_v6.py: file\tanchor regex\ten regex\tes text
quickshell/MetricsPopup.qml	title:\s*"System"	"System"	"Sistema"
quickshell/MetricsPopup.qml	"System monitor \(btop\)"	"System monitor \(btop\)"	"Monitor del sistema (btop)"
quickshell/NotifyPopup.qml	title:\s*"Notifications"	"Notifications"	"Notificaciones"
quickshell/NotifyPopup.qml	"nothing missed"	"nothing missed"	"nada pendiente"
quickshell/NotifyPopup.qml	\s" missed"	" missed"	" pendientes"
quickshell/WeatherPopup.qml	root\.failed \?	"No weather"	"Sin clima"
quickshell/WeatherPopup.qml	name:\s*"feels like"	"feels like"	"sensación térmica"
quickshell/WeatherPopup.qml	text:\s*"Next hours"	"Next hours"	"Próximas horas"
quickshell/WeatherPopup.qml	text:\s*"This week"	"This week"	"Esta semana"
quickshell/WeatherPopup.qml	"Auto location"	"Auto location"	"Ubicación automática"
quickshell/WeatherPopup.qml	"weather by open-meteo\.com"	"weather by open-meteo\.com"	"clima por open-meteo.com"
quickshell/WeatherPopup.qml	"couldn\'t get it"	"couldn\'t get it"	"no se pudo obtener"
quickshell/MetricsPopup.qml	"load "\s*\+ root\.load	"load "	"carga "
quickshell-network/shell.qml	"disconnecting "\s*\+ d\.name	"disconnecting "	"desconectando "
quickshell-network/shell.qml	"connecting "\s*\+ d\.name	"connecting "	"conectando "
quickshell-network/shell.qml	"forgetting "\s*\+ d\.name	"forgetting "	"olvidando "
quickshell-network/shell.qml	"pairing "\s*\+ d\.name	"pairing "	"emparejando "
quickshell-network/shell.qml	\(active \? "disconnecting "	"disconnecting "	"desconectando "
quickshell-network/shell.qml	\+\s*name\s*\+\s*"\.\.\."	"connecting "	"conectando "
quickshell/WeatherData.qml	0:\s*"Clear"	"Clear"	"Despejado"
quickshell/WeatherData.qml	1:\s*"Mostly clear"	"Mostly clear"	"Mayormente despejado"
quickshell/WeatherData.qml	2:\s*"Partly cloudy"	"Partly cloudy"	"Parcialmente nublado"
quickshell/WeatherData.qml	3:\s*"Overcast"	"Overcast"	"Nublado"
quickshell/WeatherData.qml	45:\s*"Fog"	"Fog"	"Niebla"
quickshell/WeatherData.qml	"Freezing fog"	"Freezing fog"	"Niebla helada"
quickshell/WeatherData.qml	"Light drizzle"	"Light drizzle"	"Llovizna ligera"
quickshell/WeatherData.qml	"Drizzle"	"Drizzle"	"Llovizna"
quickshell/WeatherData.qml	"Heavy drizzle"	"Heavy drizzle"	"Llovizna fuerte"
quickshell/WeatherData.qml	"Freezing drizzle"	"Freezing drizzle"	"Llovizna helada"
quickshell/WeatherData.qml	"Light rain"	"Light rain"	"Lluvia ligera"
quickshell/WeatherData.qml	"Rain"	"Rain"	"Lluvia"
quickshell/WeatherData.qml	"Heavy rain"	"Heavy rain"	"Lluvia fuerte"
quickshell/WeatherData.qml	"Freezing rain"	"Freezing rain"	"Lluvia helada"
quickshell/WeatherData.qml	"Light snow"	"Light snow"	"Nieve ligera"
quickshell/WeatherData.qml	"Snow"	"Snow"	"Nieve"
quickshell/WeatherData.qml	"Heavy snow"	"Heavy snow"	"Nieve fuerte"
quickshell/WeatherData.qml	"Snow grains"	"Snow grains"	"Granos de nieve"
quickshell/WeatherData.qml	"Light showers"	"Light showers"	"Chubascos ligeros"
quickshell/WeatherData.qml	"Showers"	"Showers"	"Chubascos"
quickshell/WeatherData.qml	"Heavy showers"	"Heavy showers"	"Chubascos fuertes"
quickshell/WeatherData.qml	"Snow showers"	"Snow showers"	"Chubascos de nieve"
quickshell/WeatherData.qml	"Heavy snow showers"	"Heavy snow showers"	"Chubascos de nieve fuertes"
quickshell/WeatherData.qml	"Thunderstorm"	"Thunderstorm"	"Tormenta eléctrica"
quickshell/WeatherData.qml	"Thunderstorm, hail"	"Thunderstorm, hail"	"Tormenta eléctrica con granizo"
quickshell/WeatherData.qml	new Error	"no forecast"	"sin pronóstico"
quickshell/WallpaperPane.qml	From wallpaper	"From wallpaper"	"Desde el fondo"
quickshell/WallpaperPane.qml	critical", "Wallpaper theme	"Wallpaper theme"	"Tema del fondo"
quickshell/WeatherData.qml	const names = 	"Today"	"Hoy"
quickshell/DisplaysPane.qml	busy ? 	applying…	aplicando...
quickshell/Commands.qml	Pomodoro.remaining	" left"	" restante"
quickshell/Updates.qml	press enter to close	done - press enter to close 	listo - pulsa enter para cerrar 
quickshell/LauncherPopup.qml	press enter to close	done - press enter to close 	listo - pulsa enter para cerrar 
quickshell/Commands.qml	press enter to close	done - press enter to close 	listo - pulsa enter para cerrar 
quickshell/LauncherPopup.qml	press enter to close	press enter to close 	pulsa enter para cerrar 
quickshell-network/shell.qml	nmcli", "d", "disconnect"	disconnecting…	desconectando...
quickshell-network/shell.qml	tsOnline	" online"	" en línea"
quickshell-network/shell.qml	modelData.online	"offline"	"sin conexión"
quickshell-network/shell.qml	: "offline"	"offline"	"sin conexión"
quickshell-network/shell.qml	text: "devices"	"devices"	"dispositivos"
quickshell-network/shell.qml	press enter to close	press enter to close 	pulsa enter para cerrar 
quickshell/DisplaysPane.qml	text: "identify"	"identify"	"identificar"
quickshell/DisplaysPane.qml	text: "apply"	"apply"	"aplicar"
quickshell/DisplaysPane.qml	text: "revert"	"revert"	"revertir"
quickshell/DisplaysPane.qml	text: "keep"	"keep"	"mantener"
quickshell-network/shell.qml	placeholder: "password"	"password"	"contraseña"
quickshell-network/shell.qml	note: "pair"	"pair"	"emparejar"
quickshell/RulesPane.qml	Pill { text: "current"	"current"	"actual"
quickshell/WeatherPopup.qml	name: "humidity"	"humidity"	"humedad"
quickshell/WeatherPopup.qml	name: "wind"	"wind"	"viento"
__BUTTERBIAN_RULES__
    cat > "$TMP/tools/revert.tsv" <<'__BUTTERBIAN_REVERT__'
# never translate lines matching these regexes: file\tregex
quickshell/ChordField.qml	Qt\.Key_
quickshell/MetricsPopup.qml	"(Package id 0|Composite|KILL)"
quickshell/NotifyPopup.qml	urgency ===
quickshell/Sys.qml	IN-USE,SIGNAL
quickshell/LauncherPopup.qml	categories\.includes
quickshell/DisplaysPane.qml	!== "Unknown"
quickshell-network/shell.qml	indexOf\("(fail|Error)"\)
__BUTTERBIAN_REVERT__
    cat > "$TMP/tools/ignore.tsv" <<'__BUTTERBIAN_IGNORE__'
# Textos que NO se traducen a proposito (datos, estados, teclas, nombres).
# Uno por linea; se comparan literales, sin las comillas.
# Ojo: no poner aqui texto de interfaz. Las comparaciones (=== "Running")
# ya quedan protegidas por el motor; esta lista es para lo que nunca es UI.
Running
NeedsLogin
IN-USE,SIGNAL
KILL
Package id 0
Composite
Unknown
DisplayDevice
Access denied
fail
Error
Return
KP_Enter
Left
Right
Up
Down
Prior
Next
Space
Escape
Tab
BackSpace
Super
Wi-Fi
VPN
IP
Ping
Bluetooth
Tailscale
NVMe
CPU
GPU
RAM
MEM
Tctl
Tdie
Esri
RainViewer
RobotoMono Nerd Font
Pomodoro
Buttertools
butterpal
__BUTTERBIAN_IGNORE__
    cat > "$TMP/tools/fixes.tsv" <<'__BUTTERBIAN_FIXES__'
# Ajustes de localizacion que no son sustitucion de texto.
# Solo se aplican si la cadena original sigue estando tal cual; si una version
# nueva la cambia, no se toca nada. Formato: archivo<TAB>buscar<TAB>reemplazar
#
# Qt.formatDateTime/formatDate/formatTime usan el locale C para los nombres
# (Mon, Nov, AM), aunque Qt.locale() sea es_MX. locale().toString si los traduce.
quickshell/Clock.qml	Qt.formatDateTime(clock.date, "ddd MMM d")	Qt.locale().toString(clock.date, "ddd MMM d")
quickshell/Clock.qml	Qt.formatDateTime(clock.date, "h:mm AP")	Qt.locale().toString(clock.date, "h:mm AP")
quickshell/RadarView.qml	Qt.formatTime(new Date(view.frames[view.frame].t * 1000), "h:mm AP")	Qt.locale().toString(new Date(view.frames[view.frame].t * 1000), "h:mm AP")
quickshell/CalendarPopup.qml	Qt.formatDate(root.shown, "MMMM yyyy")	Qt.locale().toString(root.shown, "MMMM yyyy")
# La notificacion del fondo lleva comillas anidadas de bash; se cambia la linea
# completa para no partir la cadena.
scripts/wallpaper-theme	notify-send -a "Wallpaper" -t 2500 "Wallpaper theme" "Palette from $(basename "$IMG")"	notify-send -a "Wallpaper" -t 2500 "Tema del fondo" "Paleta de $(basename "$IMG")"
#
# El titulo de estas dos ventanas ES la clave con la que dwm las reconoce: las
# ventanas de quickshell no traen WM_CLASS, asi que dwm las flota y las centra
# matcheando el titulo (strstr) contra dwm/rules.conf y scripts/rules-gen. Si
# la traduccion cambia un solo lado, la ventana deja de ser un popup centrado y
# dwm la pone en mosaico. Estos fixes mantienen los dos lados iguales: los dos
# archivos de reglas solo reciben fixes (no traduccion libre).
quickshell/SettingsPopup.qml	title: "butterdwm settings"	title: "ajustes de butterdwm"
quickshell-network/shell.qml	title: "Network"	title: "Red"
scripts/rules-gen	\"butterdwm settings\"	\"ajustes de butterdwm\"
dwm/rules.conf	title=Network        float=yes  center=yes	title=Red            float=yes  center=yes
__BUTTERBIAN_FIXES__
    cat > "$TMP/tools/binarios.tsv" <<'__BUTTERBIAN_BIN__'
# Cadenas que viven DENTRO de un binario ya instalado (fuera de ~/.config).
# Formato: ruta<TAB>texto en ingles<TAB>texto en espanol
# La ruta puede ser absoluta o relativa a la raiz de la instalacion (se puede
# cambiar la raiz con BUTTERBIAN_ES_RAIZ; lo usan las pruebas).
#
# Se busca la cadena terminada y sola (un NUL antes y otro despues) y se escribe
# el espanol en el mismo hueco, rellenando con NUL: el archivo nunca cambia de
# tamano y nada se mueve. Por eso el espanol tiene que entrar en el mismo
# espacio: si no cabe, no se aplica y se avisa. Si la version nueva del programa
# ya no trae esa cadena, no se toca nada y tambien se avisa. El original queda
# guardado dentro del backup del dia, asi que --restore lo devuelve.
#
# flameshot: el titulo de la notificacion se arma en el codigo ("Flameshot " +
# info/warning/error) y estos mensajes van como literal sin tr() o con un tr()
# que el .qm en espanol todavia no traduce. El resto de la interfaz sale del
# .qm /usr/share/flameshot/translations/Internationalization_es.qm, que ya
# traduce "Capture saved as " y "Path copied to clipboard as ".
usr/bin/flameshot	Screenshot aborted.	Captura cancelada.
usr/bin/flameshot	Screenshot cancelled	Captura cancelada.
usr/bin/flameshot	Unable to capture screen	No se pudo capturar
usr/bin/flameshot	Crop rect is empty, returning full screenshot	Área vacía; se captura toda la pantalla
usr/bin/flameshot	No DBus System Notification service found	No hay servicio de notificaciones en DBus
usr/bin/flameshot	Screenshot already in progress, please wait for the current screenshot to complete	Ya hay una captura en curso; esperá a que termine
usr/bin/flameshot	warning	aviso
# "Unable to get current screen" queda afuera a proposito: el enlazador comparte
# esos bytes con un mensaje mas largo de Qt ("... , starting to use primary
# screen ...") y no se puede acortar sin romper el otro texto.
#
# El titulo de la notificacion no esta en la tabla a proposito: el codigo lo arma
# como "Flameshot " + info/warning/error, o sea "Flameshot Info", "Flameshot
# Aviso" (por la fila de warning) y "Flameshot Error". El prefijo es el nombre
# del programa, y "Info" y "Error" se usan tal cual en espanol.
__BUTTERBIAN_BIN__
    cat > "$TMP/shortcuts.tsv" <<'__BUTTERBIAN_SHORTCUTS__'
# original description (English)	description in Spanish   · butterdwm e3f995870d37
!Terminal	!Terminal
!App launcher (the bar's; rofi when the bar is down)	!Lanzador de apps (rofi si no hay barra)
Browser	Browser
Browser (private window)	Navegador (ventana privada)
File manager	Gestor de archivos
Editor	Editor
Keybindings	Keybindings
!Window switcher (the bar's; rofi when the bar is down)	!Cambiar de ventana (rofi si no hay barra)
Wallpaper picker (re-themes the desktop from the image)	Elegir fondo (y los colores del escritorio)
Command menu	Menú de comandos
Layout settings	Ajustes de diseño
Network app (Super+n is window-follow)	App de red (Super+n es seguir ventana)
Power menu	Menú de energía
!Close window	!Cerrar ventana
Focus next window	Enfocar ventana siguiente
Focus previous window	Enfocar ventana anterior
Move window down the stack	Bajar ventana en la pila
Move window up the stack	Subir ventana en la pila
Fullscreen	Fullscreen
Toggle floating	Alternar flotante
Sticky (show on all tags)	Fijar (mostrar en todas las etiquetas)
Window follows on tag / monitor send	Seguir la ventana al enviarla a otra etiqueta o monitor
Hide or show the bar	Ocultar o mostrar la barra
Tab attach: focused window into a tab group on this monitor	Pestañas: unir la ventana enfocada a un grupo de pestañas
Tab detach: focused window out of its tab group	Pestañas: sacar la ventana enfocada de su grupo
!Shrink master (or column)	!Reducir maestro (o columna)
!Grow master (or column)	!Agrandar maestro (o columna)
Shrink master (or column)	Reducir maestro (o columna)
Grow master (or column)	Agrandar maestro (o columna)
Reset master and column factors	Restablecer tamaños de maestro y columnas
Master count +1	Ventanas maestras +1
Master count -1	Ventanas maestras -1
Previously viewed tag	Etiqueta vista antes
Previous tag	Etiqueta anterior
Next tag	Etiqueta siguiente
Send window to previous tag	Enviar ventana a la etiqueta anterior
Send window to next tag	Enviar ventana a la etiqueta siguiente
Focus previous monitor	Enfocar monitor anterior
Focus next monitor	Enfocar monitor siguiente
Send window to previous monitor	Enviar ventana al monitor anterior
Send window to next monitor	Enviar ventana al monitor siguiente
!Drop-down terminal	!Terminal desplegable
Pulsemixer	Pulsemixer
Make this window the drop-down terminal	Usar esta ventana como terminal desplegable
Take this window out of its slot	Sacar esta ventana de su ranura
!Toggle gaps	!Alternar huecos
Reset gaps to defaults	Restablecer huecos
All gaps +1	Todos los huecos +1
All gaps -1	Todos los huecos -1
Inner gaps +1	Huecos internos +1
Inner gaps -1	Huecos internos -1
Outer gaps +1	Huecos externos +1
Outer gaps -1	Huecos externos -1
Inner horizontal gaps +1	Huecos internos horizontales +1
Inner horizontal gaps -1	Huecos internos horizontales -1
Inner vertical gaps +1	Huecos internos verticales +1
Inner vertical gaps -1	Huecos internos verticales -1
Outer horizontal gaps +1	Huecos externos horizontales +1
Outer horizontal gaps -1	Huecos externos horizontales -1
Outer vertical gaps +1	Huecos externos verticales +1
Outer vertical gaps -1	Huecos externos verticales -1
Volume up	Subir volumen
Volume down	Bajar volumen
Mute	Silenciar
Brightness up	Subir brillo
Brightness down	Bajar brillo
Screenshot: region (flameshot's editor)	Captura: región (editor de flameshot)
Screenshot: full screen	Captura: pantalla completa
!Apply this file: regenerate, rebuild and restart dwm in place	!Aplicar este archivo: regenerar, recompilar y reiniciar dwm
Restart dwm (keeps windows and tags)	Reiniciar dwm (conserva ventanas y etiquetas)
Restart the bar	Reiniciar la barra
Quit dwm	Salir de dwm
__BUTTERBIAN_SHORTCUTS__
    PKG="$TMP"
    BUTTERBIAN_ES_EMBEDDED=1
    export BUTTERBIAN_ES_EMBEDDED
    if [ -n "$SELF" ]; then
        BUTTERBIAN_ES_SELF="$SELF"
        export BUTTERBIAN_ES_SELF
    fi
fi

exec_ok=1
python3 "$TMP/tools/traducir_en_vivo.py" --pkg "$PKG" "$@" || exec_ok=0

# --- dwm: el título de las ventanas de Quickshell es la regla que las flota ---
# Si el diccionario tradujo el título del panel de ajustes, dwm (ya compilado)
# lo sigue flotando por el título viejo y la ventana saldría en mosaico. Cuando
# rules.h no tiene el título que quedó en el archivo, se regeneran las reglas y
# se recompila dwm; si eso falla, el dwm anterior sigue funcionando.
DEST_ARG=""
esperando_dest=0
for arg in "$@"; do
    if [ "$esperando_dest" = 1 ]; then DEST_ARG="$arg"; esperando_dest=0; continue; fi
    if [ "$arg" = "--dest" ]; then esperando_dest=1; fi
done

ajustar_dwm() {
    dest="${DEST_ARG:-$HOME/.config/suckless}"
    titulo=$(sed -n 's/^    title: "\(.*\)"/\1/p' "$dest/quickshell/SettingsPopup.qml" 2>/dev/null | head -n1)
    [ -n "$titulo" ] || return 0
    [ -f "$dest/dwm/rules.h" ] || return 0
    grep -qF "$titulo" "$dest/dwm/rules.h" && return 0
    echo
    echo "El panel de ajustes quedó titulado «$titulo», y el dwm instalado todavía lo"
    echo "flota por el título anterior: sin recompilar, esa ventana saldría en mosaico"
    echo "en vez de centrada a su tamaño."
    if [ -x "$dest/scripts/keybinds-apply" ]; then
        echo "Regenerando reglas y recompilando dwm..."
        if "$dest/scripts/keybinds-apply" >/dev/null 2>&1; then
            xprop -root -f _DWM_WAKE 32c -set _DWM_WAKE 1 >/dev/null 2>&1 || true
            echo "dwm actualizado (Super+Ctrl+R si querés recargar la barra)."
        else
            echo "AVISO: no se pudo recompilar dwm; el anterior sigue funcionando." >&2
            echo "Ejecutá a mano: $dest/scripts/keybinds-apply" >&2
        fi
    else
        echo "Ejecutá a mano: $dest/scripts/keybinds-apply" >&2
    fi
}

solo_leer=0
for arg in "$@"; do
    case "$arg" in
        --check|--diff|--report|--verbose|--add|-h|--help) solo_leer=1 ;;
    esac
done
if [ "$solo_leer" = 0 ] && [ "$exec_ok" = 1 ]; then
    ajustar_dwm
fi
[ "$exec_ok" = 1 ] || exit 1
