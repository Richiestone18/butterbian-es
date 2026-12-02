#!/usr/bin/env python3
"""Pruebas del traductor en vivo.

Se ejecutan con:  python3 -m unittest discover -s tests -v
No tocan ~/.config/suckless: cada prueba arma su propio paquete y destino.
"""
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

RAIZ = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# El traductor es un solo archivo: el motor y las tablas van embebidos adentro
# del script, y los tests le pasan las suyas con --pkg.
SCRIPT = os.path.join(RAIZ, "traducir-en-vivo.sh")


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="traductor-test-")
        self.pkg = os.path.join(self.tmp, "pkg")
        self.dest = os.path.join(self.tmp, "suckless")
        os.makedirs(os.path.join(self.pkg, "tools"))
        os.makedirs(os.path.join(self.dest, "quickshell"))
        os.makedirs(os.path.join(self.dest, "quickshell-network"))
        os.makedirs(os.path.join(self.dest, "dwm"))
        os.makedirs(os.path.join(self.dest, "rofi"))
        os.makedirs(os.path.join(self.dest, "scripts"))
        self.escribir("tools/ignore.tsv", "Running\nWi-Fi\n")
        self.escribir("tools/revert.tsv", "quickshell/Prueba.qml\tQt\\.Key_\n")
        self.escribir("tools/rules_extra.tsv", "")
        self.escribir("tools/fixes.tsv", "")
        self.escribir("shortcuts.tsv", "")
        self.dic = []

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def escribir(self, rel, texto):
        ruta = os.path.join(self.pkg, rel) if not rel.startswith("/") else rel
        with open(ruta, "w", encoding="utf-8") as f:
            f.write(texto)

    def escribir_dest(self, rel, texto):
        ruta = os.path.join(self.dest, rel)
        with open(ruta, "w", encoding="utf-8") as f:
            f.write(texto)

    def leer_dest(self, rel):
        with open(os.path.join(self.dest, rel), encoding="utf-8") as f:
            return f.read()

    def dic_add(self, arch, en, es, ctx):
        self.dic.append("\t".join([arch, '"%s"' % en, '"%s"' % es, ctx]))
        self.escribir("tools/dictionary.tsv",
                      "# diccionario de prueba\n" + "\n".join(self.dic) + "\n")

    def correr(self, *args):
        """Corre el script con las tablas de prueba (--pkg)."""
        return subprocess.run(
            ["sh", SCRIPT, "--dest", self.dest, "--pkg", self.pkg, *args],
            capture_output=True, text=True,
            env={**os.environ, "HOME": self.tmp,
                 "BUTTERBIAN_ES_RAIZ": self.tmp,
                 "XDG_STATE_HOME": os.path.join(self.tmp, "state")})

    def correr_solo(self, *args, script=None):
        """Corre el script tal como se entrega: sin --pkg, con lo de adentro."""
        env = {**os.environ, "HOME": self.tmp,
               "BUTTERBIAN_ES_RAIZ": self.tmp,
               "XDG_STATE_HOME": os.path.join(self.tmp, "state")}
        return subprocess.run(
            ["sh", script or SCRIPT, "--dest", self.dest, *args],
            capture_output=True, text=True, env=env)


class PruebasTraduccion(Base):
    def setUp(self):
        super().setUp()
        self.qml = (
            'import QtQuick\n'
            'Item {\n'
            '    label: "Appearance & size"\n'
            '    text: "Log out"\n'
            '    name: "Battery"\n'
            '    property bool conectado: d.state === "connected"\n'
            '    property var cmd: ["nmcli", "radio", "wifi", off ? "off" : "on"]\n'
            '    property string ruta: "find -H \\"" + Theme.configDir\n'
            '    property string bt: "\\"$(command -v buttertools >/dev/null && echo buttertools)\\""\n'
            '    property var ipc: ["volume"]\n'
            '}\n'
        )
        self.escribir_dest("quickshell/Prueba.qml", self.qml)
        self.dic_add("quickshell/Prueba.qml", "Appearance & size",
                     "Apariencia y tamaño", 'label: "S"')
        self.dic_add("quickshell/Prueba.qml", "Log out", "Cerrar sesión",
                     'text: "S"')
        self.dic_add("quickshell/Prueba.qml", "Battery", "Batería",
                     'name: "S"')
        # Reglas dañinas a propósito: el motor debe rechazarlas.
        self.dic_add("quickshell/Prueba.qml", "connected", "conectado",
                     'property bool conectado: d.state === "S"')
        self.dic_add("quickshell/Prueba.qml", "off", "apagado",
                     'property var cmd: ["S", "S", "S", off ? "S" : "S"]')
        self.dic_add("quickshell/Prueba.qml", 'find -H \\"', 'find \\"',
                     'property string ruta: "S" + Theme.configDir')
        self.dic_add(
            "quickshell/Prueba.qml",
            '\\"$(command -v buttertools >/dev/null && echo buttertools)\\"',
            '\\"$(command -v timeshift-launcher >/dev/null && echo timeshift)\\"',
            'property string bt: "S"')

    def test_traduce_textos_y_respeta_codigo(self):
        r = self.correr()
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        out = self.leer_dest("quickshell/Prueba.qml")
        self.assertIn('label: "Apariencia y tamaño"', out)
        self.assertIn('text: "Cerrar sesión"', out)
        self.assertIn('name: "Batería"', out)
        # datos y código intactos
        self.assertIn('d.state === "connected"', out)
        self.assertIn('off ? "off" : "on"', out)
        self.assertIn('"find -H \\"" + Theme.configDir', out)
        self.assertIn('command -v buttertools', out)
        self.assertIn('["volume"]', out)
        # el número de líneas no cambia
        self.assertEqual(out.count("\n"), self.qml.count("\n"))

    def test_idempotente(self):
        self.correr()
        primera = self.leer_dest("quickshell/Prueba.qml")
        r = self.correr()
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.leer_dest("quickshell/Prueba.qml"), primera)
        self.assertIn("Nada que traducir", r.stdout)

    def test_check_no_escribe(self):
        antes = self.leer_dest("quickshell/Prueba.qml")
        r = self.correr("--check")
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.leer_dest("quickshell/Prueba.qml"), antes)
        self.assertIn("no se escribió nada", r.stdout)

    def test_backup_y_restore(self):
        r = self.correr()
        self.assertEqual(r.returncode, 0)
        traducido = self.leer_dest("quickshell/Prueba.qml")
        self.assertNotEqual(traducido, self.qml)
        r = self.correr("--restore")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.leer_dest("quickshell/Prueba.qml"), self.qml)


class PruebasShortcuts(Base):
    def test_desc_se_traduce_y_edicion_propia_se_conserva(self):
        self.escribir("shortcuts.tsv",
                      "Close window\tCerrar ventana\n"
                      "Open terminal\tAbrir terminal\n")
        self.escribir_dest(
            "dwm/keybinds.conf",
            'mod=super  key=q  desc="Close window"          do=killclient\n'
            'mod=super  key=Return  desc="Mi atajo propio"  run="kitty"\n'
            'mod=super  key=t  desc="Open terminal"         run="kitty"\n')
        r = self.correr()
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        out = self.leer_dest("dwm/keybinds.conf")
        self.assertIn('desc="Cerrar ventana"', out)
        self.assertIn('desc="Mi atajo propio"', out)
        self.assertIn('desc="Abrir terminal"', out)
        self.assertEqual(out.count("\n"), 3)


class PruebasFixes(Base):
    def test_formato_de_fecha_usa_locale(self):
        self.escribir("tools/fixes.tsv",
                      "quickshell/Prueba.qml\t"
                      'Qt.formatDateTime(clock.date, "ddd MMM d")\t'
                      'Qt.locale().toString(clock.date, "ddd MMM d")\n')
        self.escribir_dest(
            "quickshell/Prueba.qml",
            'Item { label: Qt.formatDateTime(clock.date, "ddd MMM d") }\n')
        r = self.correr()
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        out = self.leer_dest("quickshell/Prueba.qml")
        self.assertIn('Qt.locale().toString(clock.date, "ddd MMM d")', out)

    def test_fix_no_se_aplica_si_la_linea_cambio(self):
        self.escribir("tools/fixes.tsv",
                      "quickshell/Prueba.qml\t"
                      'Qt.formatDateTime(clock.date, "ddd MMM d")\t'
                      'Qt.locale().toString(clock.date, "ddd MMM d")\n')
        original = 'Item { label: otraCosa(clock.date) }\n'
        self.escribir_dest("quickshell/Prueba.qml", original)
        r = self.correr()
        self.assertEqual(r.returncode, 0)
        self.assertEqual(self.leer_dest("quickshell/Prueba.qml"), original)

    def test_notificacion_del_fondo_con_comillas_anidadas(self):
        linea = ('notify-send -a "Wallpaper" -t 2500 "Wallpaper theme" '
                 '"Palette from $(basename "$IMG")"\n')
        self.escribir(
            "tools/fixes.tsv",
            'scripts/wallpaper-theme\t'
            + linea.rstrip("\n")
            + '\tnotify-send -a "Wallpaper" -t 2500 "Tema del fondo" '
              '"Paleta de $(basename "$IMG")"\n')
        self.escribir_dest("scripts/wallpaper-theme", linea)
        r = self.correr()
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        out = self.leer_dest("scripts/wallpaper-theme")
        self.assertIn('"Tema del fondo" "Paleta de $(basename "$IMG")"', out)
        self.assertNotIn('"Wallpaper theme"', out)


class PruebasScripts(Base):
    def test_power_traduce_etiquetas_y_case(self):
        self.escribir_dest(
            "scripts/power",
            'chosen=$(printf \'%s\\n\' "[Cancel]" "Logout" "Shutdown" | \\\n'
            '    rofi -dmenu -i -p "Power Menu")\n'
            'case "$chosen" in\n'
            '    "Logout") pkill -x dwm ;;\n'
            '    "Shutdown") systemctl poweroff ;;\n'
            'esac\n')
        self.dic_add("scripts/power", "[Cancel]", "[Cancelar]",
                     'chosen=$(printf \'S\\n\' "S" "S" "S" | \\')
        self.dic_add("scripts/power", "Logout", "Cerrar sesión",
                     'chosen=$(printf \'S\\n\' "S" "S" "S" | \\')
        self.dic_add("scripts/power", "Logout", "Cerrar sesión", '"S") pkill')
        self.dic_add("scripts/power", "Shutdown", "Apagar",
                     'chosen=$(printf \'S\\n\' "S" "S" "S" | \\')
        self.dic_add("scripts/power", "Shutdown", "Apagar", '"S") systemctl')
        self.dic_add("scripts/power", "Power Menu", "Menú de energía",
                     'rofi -dmenu -i -p "S")')
        r = self.correr()
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        out = self.leer_dest("scripts/power")
        self.assertIn('"Cerrar sesión") pkill', out)
        self.assertIn('"Apagar") systemctl', out)
        self.assertIn('-p "Menú de energía"', out)


class PruebasNotificaciones(Base):
    def test_notificaciones_de_scripts(self):
        self.escribir_dest(
            "scripts/keybinds-apply",
            'if ! make >/dev/null 2>make.err; then\n'
            '    notify-send -a dwm -u critical "dwm build failed" "$(tail -c 400 make.err)"\n'
            'fi\n'
            'notify-send -a dwm "Keybinds applied" "dwm rebuilt and restarted"\n')
        self.escribir_dest(
            "scripts/changevolume",
            'notify-send -a changevolume -u low -t 2000 "Volume ${volume}%"\n'
            'notify-send -a changevolume -u low -t 2000 "Volume Muted"\n')
        self.dic_add("scripts/keybinds-apply", "dwm build failed",
                     "falló la compilación de dwm",
                     'notify-send -a dwm -u critical "S" "S"')
        self.dic_add("scripts/keybinds-apply", "Keybinds applied",
                     "Atajos aplicados", 'notify-send -a dwm "S" "S"')
        self.dic_add("scripts/changevolume", "Volume ${volume}%",
                     "Volumen ${volume}%", '"S"')
        self.dic_add("scripts/changevolume", "Volume Muted",
                     "Volumen silenciado", '"S"')
        r = self.correr()
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        kb = self.leer_dest("scripts/keybinds-apply")
        vol = self.leer_dest("scripts/changevolume")
        self.assertIn('"falló la compilación de dwm"', kb)
        self.assertIn('"Atajos aplicados"', kb)
        self.assertIn('"Volumen ${volume}%"', vol)
        self.assertIn('"Volumen silenciado"', vol)

    def test_no_cambia_una_variable_de_shell(self):
        self.escribir_dest(
            "scripts/changevolume",
            'notify-send "Volume ${volume}%"\n')
        # traducción que perdería la variable: debe rechazarse
        self.dic_add("scripts/changevolume", "Volume ${volume}%",
                     "Volumen", '"S"')
        r = self.correr()
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        self.assertIn('"Volume ${volume}%"',
                      self.leer_dest("scripts/changevolume"))


class PruebasAdd(Base):
    def test_add_guarda_contexto_real(self):
        self.escribir_dest("quickshell/Prueba.qml",
                           'Item { label: "Brand new" }\n')
        r = self.correr("--add", "quickshell/Prueba.qml", "Brand new", "Nuevo")
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        dic = open(os.path.join(self.pkg, "tools/dictionary.tsv"),
                   encoding="utf-8").read()
        self.assertIn('"Brand new"\t"Nuevo"\tItem { label: "S" }', dic)

    def test_add_rechaza_codigo(self):
        self.escribir_dest("quickshell/Prueba.qml", 'Item { }\n')
        r = self.correr("--add", "quickshell/Prueba.qml", "--force", "--forzar")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("código", r.stderr)


class PruebasUnSoloArchivo(Base):
    """El script se entrega solo: sin --pkg usa el motor y las tablas de adentro.

    Los títulos de estas dos ventanas son la clave con la que dwm las flota y
    las centra (no hay WM_CLASS): si la traducción deja el título de un lado
    distinto del de la regla, la ventana se va al mosaico.
    """

    def setUp(self):
        super().setUp()
        self.escribir_dest(
            "quickshell/SettingsPopup.qml",
            'FloatingWindow {\n    title: "butterdwm settings"\n}\n')
        self.escribir_dest(
            "quickshell-network/shell.qml",
            'FloatingWindow {\n    title: "Network"\n}\n')
        self.escribir_dest(
            "dwm/rules.conf",
            '#   class=discord    tag=8\n'
            '#   title=Network    float=yes  center=yes\n'
            'title=Network        float=yes  center=yes  desc="the bar\'s app"\n')
        self.escribir_dest(
            "scripts/rules-gen",
            '    print "\\t{ NULL,  NULL,  \\"butterdwm settings\\", 0, 1, 1, -1, 0 },"\n')

    def titulo(self, rel):
        m = re.search(r'title:\s*"(.*?)"', self.leer_dest(rel))
        self.assertIsNotNone(m, "no encontré el título en " + rel)
        return m.group(1)

    def test_traduce_los_titulos_y_las_reglas_juntos(self):
        r = self.correr_solo()
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        # los dos lados quedan iguales: el título que muestra la ventana y la
        # regla que dwm matchea (subcadena) tienen que coincidir
        ajustes = self.titulo("quickshell/SettingsPopup.qml")
        red = self.titulo("quickshell-network/shell.qml")
        self.assertEqual(ajustes, "ajustes de butterdwm")
        self.assertEqual(red, "Red")
        self.assertIn(ajustes, self.leer_dest("scripts/rules-gen"))
        self.assertIn("title=" + red, self.leer_dest("dwm/rules.conf"))
        # el comentario de ejemplo del archivo no se toca
        self.assertIn("#   title=Network", self.leer_dest("dwm/rules.conf"))

    def test_sin_pkg_es_idempotente(self):
        self.correr_solo()
        copia = {rel: self.leer_dest(rel) for rel in (
            "quickshell/SettingsPopup.qml", "quickshell-network/shell.qml",
            "dwm/rules.conf", "scripts/rules-gen")}
        r = self.correr_solo()
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        self.assertIn("Nada que traducir", r.stdout)
        for rel, texto in copia.items():
            self.assertEqual(self.leer_dest(rel), texto, rel)

    def test_add_reescribe_el_propio_script(self):
        mio = os.path.join(self.tmp, "traducir-en-vivo.sh")
        shutil.copy2(SCRIPT, mio)
        self.escribir_dest("quickshell/Prueba.qml",
                           'Item { label: "Brand new label" }\n')
        r = self.correr_solo("--add", "quickshell/Prueba.qml",
                             "Brand new label", "Etiqueta nueva", script=mio)
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        with open(mio, encoding="utf-8") as f:
            dentro = f.read()
        self.assertIn('quickshell/Prueba.qml\t"Brand new label"\t"Etiqueta nueva"',
                      dentro)
        self.assertEqual(subprocess.run(["sh", "-n", mio]).returncode, 0)
        r = self.correr_solo(script=mio)
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        self.assertIn('label: "Etiqueta nueva"',
                      self.leer_dest("quickshell/Prueba.qml"))
        # repetir no duplica la regla
        self.correr_solo("--add", "quickshell/Prueba.qml",
                         "Brand new label", "Etiqueta nueva", script=mio)
        with open(mio, encoding="utf-8") as f:
            despues = f.read()
        self.assertEqual(dentro.count("Brand new label"),
                         despues.count("Brand new label"))


class PruebasBinarios(Base):
    """Cadenas dentro de binarios instalados (tabla binarios.tsv).

    Se prueba con un archivo falso que imita un binario: la cadena inglesa
    entre dos NUL. Nada de esto toca /usr/bin de verdad.
    """

    def setUp(self):
        super().setUp()
        self.bin = os.path.join(self.tmp, "falso-bin")
        self.datos_originales = b"\x00Screenshot aborted.\x00otra cadena\x00"
        with open(self.bin, "wb") as f:
            f.write(self.datos_originales)
        self.regla(self.bin, "Screenshot aborted.", "Captura cancelada.")

    def regla(self, ruta, en, es):
        self.escribir("tools/binarios.tsv",
                      "# prueba\n%s\t%s\t%s\n" % (ruta, en, es))

    def leer_bin(self):
        with open(self.bin, "rb") as f:
            return f.read()

    def test_check_no_escribe(self):
        r = self.correr("--check")
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        self.assertIn("no se escribió nada", r.stdout)
        self.assertIn("Binarios fuera del árbol: 1 cadena", r.stdout)
        self.assertEqual(self.leer_bin(), self.datos_originales)

    def test_diff_muestra_el_cambio_sin_escribir(self):
        r = self.correr("--diff")
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        self.assertIn('- "Screenshot aborted."', r.stdout)
        self.assertIn('+ "Captura cancelada."', r.stdout)
        self.assertEqual(self.leer_bin(), self.datos_originales)

    def test_aplica_en_el_mismo_hueco(self):
        r = self.correr()
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        self.assertIn("Binario en español: " + self.bin, r.stdout)
        nuevo = self.leer_bin()
        # mismo tamaño, mismo resto del archivo, español rellenado con NUL
        self.assertEqual(len(nuevo), len(self.datos_originales))
        self.assertEqual(nuevo, b"\x00Captura cancelada.\x00\x00otra cadena\x00")

    def test_idempotente(self):
        self.correr()
        copia = self.leer_bin()
        r = self.correr()
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        self.assertIn("Nada que traducir", r.stdout)
        self.assertIn("Binarios ya en español: 1 cadena", r.stdout)
        self.assertEqual(self.leer_bin(), copia)

    def test_no_cabe_no_se_aplica(self):
        self.regla(self.bin, "Screenshot aborted.",
                   "Captura cancelada, se descartó la imagen entera.")
        r = self.correr()
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        self.assertIn("no cabe", r.stderr)
        self.assertEqual(self.leer_bin(), self.datos_originales)

    def test_cadena_que_ya_no_esta_no_se_toca(self):
        self.regla(self.bin, "Unable to capture screen", "No se pudo capturar")
        r = self.correr()
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        self.assertIn("ya no contiene", r.stderr)
        self.assertEqual(self.leer_bin(), self.datos_originales)

    def test_no_toca_una_cadena_compartida_con_otra_mas_larga(self):
        # Como pasa en flameshot: la cadena corta es el principio de una larga.
        largo = b"\x00Unable to capture screen, starting elsewhere\x00"
        with open(self.bin, "wb") as f:
            f.write(largo)
        self.regla(self.bin, "Unable to capture screen", "No se pudo capturar")
        r = self.correr()
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        self.assertIn("ya no contiene", r.stderr)
        self.assertEqual(self.leer_bin(), largo)

    def test_restore_devuelve_el_binario(self):
        self.escribir_dest("quickshell/Prueba.qml",
                           'Item { label: "Appearance" }\n')
        self.dic_add("quickshell/Prueba.qml", "Appearance", "Apariencia", "")
        r = self.correr()
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        self.assertNotEqual(self.leer_bin(), self.datos_originales)
        r = self.correr("--restore")
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        self.assertIn("Binario restaurado: " + self.bin, r.stdout)
        self.assertEqual(self.leer_bin(), self.datos_originales)
        # y los textos del árbol también vuelven
        self.assertIn('label: "Appearance"', self.leer_dest("quickshell/Prueba.qml"))

    def test_sin_tabla_no_dice_nada(self):
        os.unlink(os.path.join(self.pkg, "tools/binarios.tsv"))
        r = self.correr("--check")
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        self.assertNotIn("Binarios", r.stdout)

    def test_dos_cadenas_en_el_mismo_archivo(self):
        # las dos tienen que quedar: un plan por archivo, no uno por cadena
        self.escribir("tools/binarios.tsv",
                      "# prueba\n%s\tScreenshot aborted.\tCaptura cancelada.\n"
                      "%s\totra cadena\totro texto\n" % (self.bin, self.bin))
        r = self.correr()
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        self.assertIn("2 cadena(s)", r.stdout)
        self.assertEqual(self.leer_bin(),
                         b"\x00Captura cancelada.\x00\x00otro texto\x00\x00")
        # y al volver a correrlo ya no queda nada pendiente
        r = self.correr()
        self.assertIn("Nada que traducir", r.stdout)

    def test_ruta_relativa_se_resuelve_con_la_raiz(self):
        os.makedirs(os.path.join(self.tmp, "usr/bin"), exist_ok=True)
        ruta = os.path.join(self.tmp, "usr/bin/falso")
        with open(ruta, "wb") as f:
            f.write(self.datos_originales)
        self.regla("usr/bin/falso", "Screenshot aborted.", "Captura cancelada.")
        r = self.correr()
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
        with open(ruta, "rb") as f:
            self.assertEqual(f.read(),
                             b"\x00Captura cancelada.\x00\x00otra cadena\x00")


if __name__ == "__main__":
    unittest.main()
