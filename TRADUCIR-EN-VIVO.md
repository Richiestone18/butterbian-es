# Traductor en vivo (para cualquier versión de butterdwm)

Traduce los textos de la instalación ya existente **sin copiar archivos de otra
versión**. No usa `manifest.txt` ni `payload/`: trabaja sobre
`~/.config/suckless` y sustituye únicamente cadenas de texto conocidas.

Es **un solo archivo**: `traducir-en-vivo.sh`. Adentro van el motor y las
tablas, así que no descarga nada, no necesita ningún archivo al lado y correrlo
dos veces seguidas no cambia nada la segunda (idempotente).

## Uso

    ./traducir-en-vivo.sh --check        # ver qué cambiaría, sin escribir nada
    ./traducir-en-vivo.sh --diff         # ver el diff exacto, sin escribir
    ./traducir-en-vivo.sh                # traducir en sitio (crea backup)
    ./traducir-en-vivo.sh --report       # cadenas sin traducir y omitidas
    ./traducir-en-vivo.sh --verbose      # lo mismo, con más detalle
    ./traducir-en-vivo.sh --restore      # volver al estado anterior
    ./traducir-en-vivo.sh --help
    ./traducir-en-vivo.sh --add ARCHIVO "texto en inglés" "texto en español"

Ejemplo para un texto nuevo que trajo una actualización:

    ./traducir-en-vivo.sh --add quickshell/Clock.qml "Brand new label" "Etiqueta nueva"
    ./traducir-en-vivo.sh

`--add` guarda el contexto real de la línea, así que la regla nueva no se aplica
a otra cadena parecida, **y escribe la regla dentro de este mismo archivo**: por
eso hace falta tener el script guardado en disco (no sirve ejecutarlo desde un
pipe) y por eso el proyecto sigue siendo un solo archivo. Si el texto a traducir
parece un comando, una ruta o un flag, se niega a agregarlo.

`--dest DIR` cambia la instalación objetivo y `--pkg DIR` usa las tablas de un
directorio en lugar de las embebidas (lo usan las pruebas).

## Cómo está armado

- El bloque `# --- el motor, embebido ---` tiene el motor en Python; se extrae a
  un directorio temporal y se ejecuta con el `python3` del sistema.
- Debajo, los heredocs `__BUTTERBIAN_*__` son las tablas: diccionario, reglas
  extra, revertir, ignorar, ajustes de línea, cadenas dentro de binarios
  (`binarios.tsv`) y el diccionario de atajos.
- El script se limpia solo: el temporal se borra al salir (`trap`).
- Para cambiar una tabla a mano se edita el script; `--add` lo hace por vos
  insertando la fila al final del diccionario.

## Cómo decide qué tocar

- El diccionario guarda pares por archivo, cadena y contexto.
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
- Las reglas extra cubren patrones que no son una cadena exacta.
- Las listas de revertir/ignorar protegen los datos que no se traducen: nombres
  de teclas, campos de nmcli, sensores, estados de Tailscale, nombres propios,
  etc.
- Los ajustes de línea aplican lo imprescindible que no es texto:
  - la fecha y la hora usan `Qt.locale().toString()` en vez de
    `Qt.formatDateTime()`, porque este último devuelve los nombres en inglés
    aunque el locale sea `es_MX`;
  - la notificación del fondo, que lleva comillas anidadas de bash;
  - **el panel de ajustes abre cada pestaña al tamaño que necesita**, no al 80%
    de la pantalla. Es un ajuste de código sobre `quickshell/SettingsPopup.qml`
    (`tabSizes` + `tabSize()` entre marcadores `>>> butterbian-es` /
    `<<< butterbian-es`): la ventana toma el tamaño del panel de la pestaña
    abierta y se reajusta al cambiar de pestaña. Si cambian los números, el
    bloque se reescribe; si el archivo no tiene la forma esperada, no se toca y
    queda anotado en `--report`;
  - **los títulos de las dos ventanas de Quickshell, junto con la regla que dwm
    usa para reconocerlas**. Las ventanas de Quickshell no traen `WM_CLASS`:
    dwm las flota y las centra matcheando el título (`strstr`) contra
    `dwm/rules.conf` y `scripts/rules-gen`. Si la traducción cambiara un solo
    lado, la ventana de ajustes o la app de red dejarían de ser un popup
    centrado y dwm las pondría en mosaico. Por eso esos dos archivos de reglas
    están en la lista de «sólo ajustes de línea» (nunca traducción libre) y los
    títulos se fijan en `fixes`.
  - Si una versión nueva cambia la línea que un ajuste busca, el ajuste **no se
    aplica y se avisa**; nunca se reemplaza el archivo.

### Después de traducir: dwm compilado

El dwm instalado lleva el título del panel de ajustes **dentro del binario**
(lo escribe `scripts/rules-gen` en `rules.h`). Al traducir ese título, el dwm
que está corriendo sigue esperando el viejo y la ventana saldría en mosaico.
Por eso, al terminar de aplicar, el script comprueba si `rules.h` tiene el
título que quedó en el archivo y, cuando no coincide, corre
`scripts/keybinds-apply` (regenera reglas y atajos, recompila dwm, lo reinstala
y lo reinicia con SIGHUP, que conserva ventanas y etiquetas). Si la compilación
falla, avisa y el dwm anterior sigue funcionando.

No se traducen los nombres propios ni los términos técnicos: `Wi-Fi`,
`Bluetooth`, `Tailscale`, `Pomodoro`, `Scratchpad`, `Buttertools`, `NVMe`,
`CPU`, `RAM`. Tampoco se traduce lo que el programa usa como dato.

## Cadenas dentro de binarios (tabla `binarios.tsv`)

Algunos textos no están en ningún archivo de texto: viven dentro de un binario
ya compilado (las notificaciones de flameshot son el caso que lo motivó). El
`.qm` en español de flameshot traduce la mayor parte, pero el título de la
notificación se arma en el código (`"Flameshot " + info/warning/error`) y varios
mensajes van como literal sin traducir. La tabla los cambia así:

- Formato: `ruta<TAB>texto en inglés<TAB>texto en español`. La ruta puede ser
  absoluta o relativa a la raíz (`BUTTERBIAN_ES_RAIZ`, por defecto `/`).
- Sólo se reemplaza la cadena que está **terminada y sola** (un NUL antes y otro
  después). Eso deja afuera a un literal que sea prefijo o parte de otro más
  largo: por ejemplo `Unable to get current screen` comparte bytes con un mensaje
  más largo de Qt y no se toca.
- El español se escribe en el mismo hueco y se rellena con NUL: **el archivo
  nunca cambia de tamaño** y nada se mueve. Si el español no entra en ese
  espacio, no se aplica y se avisa (acortá el texto).
- Si la versión nueva ya no trae esa cadena, no se toca nada y se avisa.
- Dos cambios en el mismo binario van juntos: se arma un solo plan por archivo.
- Si hay que escribir fuera de tu carpeta, usa `sudo -n`; si no puede, avisa y
  sigue con el resto.
- El original entra al backup con el prefijo `fuera-de-arbol/`, así que
  `--restore` lo deja como estaba (se puede comprobar con `dpkg -V`).

En flameshot, el título queda como `Flameshot Info` / `Flameshot Aviso` /
`Flameshot Error`: el prefijo es el nombre del programa y «Info» y «Error» se
usan así en español (la palabra `warning` sí se traduce a `aviso`, que es la que
arma ese rótulo).

## Si actualizás butterdwm

1. Corré `--check`.
2. Si dice `Nada que traducir`, ya está en español.
3. Si quedaron textos nuevos, corré `--report`, copiá las cadenas que falten y
   agregalas con `--add`. Después volvé a correr el traductor.
4. Si `--report` muestra «No aplicadas», mirá el motivo: puede ser un dato
   (correcto) o una línea que cambió (agregá la entrada nueva).
5. Si el reporte avisa de un ajuste pendiente (`fixes`), revisá esa línea: el
   ajuste no se aplicó porque la línea cambió de forma.

El traductor no inventa traducciones: lo que no conoce lo deja como viene y lo
reporta, para que no se rompa nada.

## Respaldos

Antes de escribir guarda `~/butterbian-es-vivo-backup-FECHA.tar.gz` y anota la
ruta en `~/.local/state/traducir-en-vivo.last`. `--restore` usa ese backup: los
archivos del escritorio vuelven a su lugar y los binarios originales (que viajan
adentro con el prefijo `fuera-de-arbol/`) se escriben de vuelta en su ruta
absoluta. Cada corrida queda registrada en `~/.local/state/traducir-en-vivo.log`.

Después de aplicar, presioná **Super+Ctrl+R** para recargar la barra (el script
no la reinicia solo cuando corre desde SSH, para no romper los diálogos de
contraseña).

## Pruebas

    python3 -m unittest discover -s tests -v

Cubren: traducción de textos, protección de código, comparaciones y argumentos,
idempotencia, `--check` sin escritura, backup/restore, atajos con edición
propia, `--add` con contexto, `--add` reescribiendo el propio script, el modo
autocontenido (sin `--pkg`), que los títulos de ventana queden iguales a las
reglas de dwm, el ajuste de fecha y las cadenas dentro de binarios (mismo hueco,
idempotencia, lo que no cabe, lo que ya no está, prefijos compartidos y el
`--restore` del binario). No tocan la instalación real: usan un árbol temporal y
apuntan la tabla de binarios a su temporal con `BUTTERBIAN_ES_RAIZ`.
