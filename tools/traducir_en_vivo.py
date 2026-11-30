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
import os
import re
import stat
import subprocess
import sys
import tarfile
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
# de bash que el lector de cadenas no puede separar con seguridad).
FIX_ONLY = ("scripts/wallpaper-theme",)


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
        subprocess.run(["tar", "xzf", bak, "-C", dest], check=True)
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

    tr_short, ya, edit = stats.get("shortcuts", (0, 0, 0))
    print("Textos traducidos: %d en %d archivo(s)" % (stats["qml"], stats["files"]))
    if tr.fixes_aplicados:
        print("Ajustes de localización aplicados: %d" % tr.fixes_aplicados)
        stats["fixes"] = tr.fixes_aplicados
    if stats.get("shortcuts"):
        print("Atajos: %d por traducir, %d ya en español, %d con texto propio "
              "(se conservan)" % (tr_short, ya, edit))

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
        print("\n%s: no se escribió nada." % ("--diff" if a.diff else "--check"))
        return 0
    if not changes:
        print("Nada que traducir: ya está todo en español.")
        return 0

    stamp = time.strftime("%Y%m%d-%H%M%S")
    bak = os.path.join(os.path.expanduser("~"),
                       "butterbian-es-vivo-backup-%s.tar.gz" % stamp)
    with tarfile.open(bak, "w:gz") as tar:
        for rel in sorted(changes):
            tar.add(os.path.join(dest, rel), arcname=rel)
    os.makedirs(os.path.dirname(state_path()), exist_ok=True)
    with open(state_path(), "w", encoding="utf-8") as f:
        f.write(bak + "\n")
    with open(log_path(), "a", encoding="utf-8") as f:
        f.write("%s  %d textos en %d archivos  backup=%s\n"
                % (stamp, stats["qml"], stats["files"], bak))

    for rel, content in changes.items():
        write_atomic(os.path.join(dest, rel), content)
    print("Backup:", bak)
    print("Archivos modificados en sitio:", ", ".join(sorted(changes)))
    print("No se reemplazó ningún archivo: sólo cambiaron las cadenas de texto.")
    print("Presiona Super+Ctrl+R para recargar la barra.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
