# butterbian-es — español para butterdwm (dwm + Quickshell)

Traduce la barra, los paneles, la app de red, los atajos, los menús de rofi y
los scripts de butterdwm en Debian 13.

Todo el proyecto es **un solo archivo**: `traducir-en-vivo.sh`. Adentro lleva el
motor y todas las tablas, así que no baja nada, no necesita ningún archivo al
lado y correrlo dos veces no cambia nada la segunda (idempotente). Trabaja sobre
lo que ya tenés instalado, sea la versión que sea: **no reemplaza archivos, no
mete código y conserva lo que hayas editado a mano**. Sólo cambia cadenas de
texto.

## Uso

Guardalo una vez y usá siempre ese archivo:

```sh
curl -fsSL https://raw.githubusercontent.com/Richiestone18/butterbian-es/main/traducir-en-vivo.sh -o ~/traducir-en-vivo.sh

sh ~/traducir-en-vivo.sh --check      # qué cambiaría, sin escribir nada
sh ~/traducir-en-vivo.sh --diff       # el diff exacto, sin escribir nada
sh ~/traducir-en-vivo.sh              # traducir en sitio (crea backup antes)
sh ~/traducir-en-vivo.sh --report     # cadenas sin traducir y omitidas
sh ~/traducir-en-vivo.sh --verbose    # lo mismo, con más detalle
sh ~/traducir-en-vivo.sh --restore    # volver al estado anterior
sh ~/traducir-en-vivo.sh --help
```

Enseñarle un texto nuevo que trajo una actualización (queda escrito dentro del
propio script, que sigue siendo uno solo):

```sh
sh ~/traducir-en-vivo.sh --add quickshell/Clock.qml "Brand new label" "Etiqueta nueva"
sh ~/traducir-en-vivo.sh
```

Si preferís no guardar nada, `install-live.sh` baja el script y lo corre:

```sh
curl -fsSL https://raw.githubusercontent.com/Richiestone18/butterbian-es/main/install-live.sh | bash -s -- --check
curl -fsSL https://raw.githubusercontent.com/Richiestone18/butterbian-es/main/install-live.sh | bash
```

Ese atajo no sirve para `--add`: para agregar una regla hace falta el script en
un archivo, porque se reescribe a sí mismo.

## Qué cubre

- `quickshell/` y `quickshell-network/` (barra, lanzador, ajustes, atajos,
  reglas, pantallas, volumen, clima, radar, energía, monitor, notificaciones).
- `dwm/keybinds.conf` (las descripciones de los atajos).
- `dwm/rules.conf` y `scripts/rules-gen` (las reglas de ventana: sólo reciben
  los ajustes de línea completa, nunca traducción libre).
- `rofi/*.rasi` (el texto «Launch:» de los menús).
- `scripts/power` y `scripts/help` (los menús rofi de respaldo).
- Las notificaciones de `scripts/keybinds-apply`, `scripts/changevolume`,
  `scripts/gtk-theme` y `scripts/wallpaper-theme` (incluida la del volumen,
  que conserva la variable `${volume}`).
- Las notificaciones de **flameshot**: las cadenas que el programa lleva dentro
  del binario, que ningún archivo de traducción puede tocar (ver
  `binarios.tsv` más abajo).
- La fecha y la hora: usa `Qt.locale()` para que salgan «lun nov 30» y
  «11:05 A.M.» en vez de «Mon Nov 30» y «11:05 AM».

## Cómo decide qué tocar

Todo esto está dentro del script (`--help` lo dice; las tablas son las mismas
que antes, ahora embebidas):

- El diccionario guarda pares por archivo, cadena y contexto. Una frase de dos o
  más palabras se aplica aunque la línea se haya reformateado; una palabra
  suelta sólo se aplica si el contexto sigue siendo el mismo.
- Antes de escribir, el motor comprueba que la traducción no cambie un comando,
  una ruta, un flag, una variable, un formato de fecha, una tecla, una clave de
  objeto ni una comparación. Si tocaría código, la descarta y lo informa. Esto
  evita casos reales como `find -H` → `find` o `buttertools` → `timeshift`.
- Las reglas extra cubren patrones que no son una cadena exacta.
- Las listas de revertir/ignorar protegen datos que nunca se traducen (teclas,
  campos de nmcli, sensores, estados de Tailscale, nombres propios).
- Los ajustes de línea (`fixes`) mantienen la fecha con el locale del sistema y
  **el título de las ventanas junto con la regla que dwm usa para flotarlas**:
  las ventanas de Quickshell no traen `WM_CLASS`, así que dwm las reconoce por
  título (`title=Red`, `title="ajustes de butterdwm"`); si la traducción cambiara
  un solo lado, la ventana dejaría de ser un popup centrado y caería en mosaico.
- La tabla `binarios.tsv` cambia cadenas que están **dentro de un binario
  instalado** (por ejemplo las notificaciones de flameshot): busca el inglés
  terminado y solo (un NUL antes y otro después), escribe el español en el mismo
  hueco rellenando con NUL —el archivo nunca cambia de tamaño— y si el español no
  entra o el original ya no está, no toca nada y avisa. El original queda en el
  backup, así que `--restore` lo devuelve.
- No se traducen nombres propios ni términos técnicos: `Wi-Fi`, `Bluetooth`,
  `Tailscale`, `Pomodoro`, `Scratchpad`, `Buttertools`, `NVMe`, `CPU`, `RAM`.

## Notas

- Para el escritorio no necesita `sudo`: todo queda en `~/.config/suckless`. Para
  las cadenas dentro de binarios usa `sudo -n` si hay que escribir fuera de tu
  carpeta; si no puede, avisa y sigue con el resto.
- Necesita `python3` (viene en Debian); el motor va embebido en el script.
- Backup: `~/butterbian-es-vivo-backup-FECHA.tar.gz`; la ruta se anota en
  `~/.local/state/traducir-en-vivo.last` y cada corrida se registra en
  `~/.local/state/traducir-en-vivo.log`.
- Después de aplicar, presioná **Super+Ctrl+R** para recargar la barra. Desde
  SSH no se reinicia sola, para no romper los diálogos de contraseña.
- Detalle completo: `TRADUCIR-EN-VIVO.md`.

## Pruebas

```sh
python3 -m unittest discover -s tests -v
```

Las pruebas arman su propio árbol temporal: no tocan `~/.config/suckless` ni
`/usr` (con `BUTTERBIAN_ES_RAIZ` apuntan la tabla de binarios a su temporal).
Cubren la traducción, la protección de código, la idempotencia, el backup,
`--add` reescribiendo el script, que los títulos de ventana queden iguales a
las reglas de dwm y las cadenas dentro de binarios (mismo hueco, idempotencia,
lo que no cabe, lo que ya no está, prefijos compartidos y `--restore`).
