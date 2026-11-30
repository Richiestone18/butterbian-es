#!/usr/bin/env python3
"""Pruebas del traductor en vivo.

Se ejecutan con:  python3 -m unittest discover -s tests -v
No tocan ~/.config/suckless: cada prueba arma su propio paquete y destino.
"""
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

RAIZ = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TOOL = os.path.join(RAIZ, "tools", "traducir_en_vivo.py")


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="traductor-test-")
        self.pkg = os.path.join(self.tmp, "pkg")
        self.dest = os.path.join(self.tmp, "suckless")
        os.makedirs(os.path.join(self.pkg, "tools"))
        os.makedirs(os.path.join(self.dest, "quickshell"))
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
        return subprocess.run(
            [sys.executable, TOOL, "--dest", self.dest, "--pkg", self.pkg, *args],
            capture_output=True, text=True,
            env={**os.environ, "HOME": self.tmp,
                 "XDG_STATE_HOME": os.path.join(self.tmp, "state")})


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


if __name__ == "__main__":
    unittest.main()
