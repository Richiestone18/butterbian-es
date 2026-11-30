# Traductor en vivo (para cualquier versión de butterdwm)

Traduce los textos de la instalación ya existente **sin copiar archivos de otra
versión**. No usa `manifest.txt` ni `payload/`: trabaja sobre
`~/.config/suckless` y sustituye únicamente cadenas de texto conocidas.

## Uso

    ./traducir-en-vivo.sh --check        # ver qué cambiaría, sin escribir nada
    ./traducir-en-vivo.sh --diff         # ver el diff exacto, sin escribir
    ./traducir-en-vivo.sh                # traducir en sitio (crea backup)
    ./traducir-en-vivo.sh --report       # cadenas sin traducir y omitidas
    ./traducir-en-vivo.sh --verbose      # lo mismo, con más detalle
    ./traducir-en-vivo.sh --restore      # volver al estado anterior
    ./traducir-en-vivo.sh --add ARCHIVO "texto en inglés" "texto en español"

Ejemplo para un texto nuevo que trajo una actualización:

    ./traducir-en-vivo.sh --add quickshell/Clock.qml "Brand new label" "Etiqueta nueva"
    ./traducir-en-vivo.sh

`--add` guarda el contexto real de la línea, así que la regla nueva no se
aplica a otra cadena parecida. Si el texto a traducir parece un comando, una
ruta o un flag, se niega a agregarlo.

## Cómo decide qué tocar

- `tools/dictionary.tsv` guarda pares por archivo, cadena y contexto.
  - Una frase de dos o más palabras se aplica aunque la línea se haya
    reformateado (así una actualización no deja media interfaz en inglés).
  - Una palabra suelta sólo se aplica si el contexto sigue siendo el mismo.
  - Si hay varias traducciones para la misma cadena, se usa la del contexto
    exacto; si no coincide, no se toca y se informa.
- Antes de escribir, el motor comprueba que la traducción no cambie:
  comandos, rutas, flags, variables, escapes, comillas, URLs, formatos de
  fecha, unidades, comparaciones (`=== "connected"`), claves de objeto ni
  argumentos de comandos (`["nmcli", ..., "off"]`).
  Si la traducción tocaría código, la descarta y muestra el motivo con
  `--report`. Esto evita casos reales como `find -H` → `find` (rompía la
  grilla de fondos) o `buttertools` → `timeshift` (rompía el menú de
  herramientas).
- `tools/rules_extra.tsv` cubre patrones que no son una cadena exacta.
- `tools/revert.tsv` y `tools/ignore.tsv` protegen los datos que no se
  traducen: nombres de teclas, campos de nmcli, sensores, estados de
  Tailscale, nombres propios, etc.
- `tools/fixes.tsv` aplica los ajustes imprescindibles que no son texto: la
  fecha y la hora usan `Qt.locale().toString()` en vez de
  `Qt.formatDateTime()`, porque este último devuelve los nombres en inglés
  aunque el locale sea `es_MX`. También cambia la línea completa de la
  notificación del fondo, que lleva comillas anidadas de bash. Si una versión
  nueva cambia esa línea, el ajuste no se aplica y se avisa; nunca se
  reemplaza el archivo.

No se traducen los nombres propios ni los términos técnicos: `Wi-Fi`,
`Bluetooth`, `Tailscale`, `Pomodoro`, `Scratchpad`, `Buttertools`, `NVMe`,
`CPU`, `RAM`. Tampoco se traduce lo que el programa usa como dato.

## Si actualizás butterdwm

1. Corré `--check`.
2. Si dice `Nada que traducir`, ya está en español.
3. Si quedaron textos nuevos, corré `--report`, copiá las cadenas que falten y
   agregalas con `--add`. Después volvé a correr el traductor.
4. Si `--report` muestra «No aplicadas», mirá el motivo: puede ser un dato
   (correcto) o una línea que cambió (agregá la entrada nueva).

El traductor no inventa traducciones: lo que no conoce lo deja como viene y lo
reporta, para que no se rompa nada.

## Respaldos

Antes de escribir guarda `~/butterbian-es-vivo-backup-FECHA.tar.gz` y anota la
ruta en `~/.local/state/traducir-en-vivo.last`. `--restore` usa ese backup.
Cada corrida queda registrada en `~/.local/state/traducir-en-vivo.log`.

Después de aplicar, presioná **Super+Ctrl+R** para recargar la barra (el script
no la reinicia solo cuando corre desde SSH, para no romper los diálogos de
contraseña).

## Pruebas

    python3 -m unittest discover -s tests -v

Cubren: traducción de textos, protección de código, comparaciones y argumentos,
idempotencia, `--check` sin escritura, backup/restore, atajos con edición
propia, `--add` con contexto y el ajuste de fecha. No tocan la instalación
real: usan un árbol temporal.
