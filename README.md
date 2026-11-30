# butterbian-es — español para butterdwm (dwm + Quickshell)

Traduce la barra, los paneles, la app de red, los atajos, los menús de rofi y
los scripts de butterdwm en Debian 13. Se usa con una línea de `curl`; no hay
que clonar ni instalar nada.

Las versiones fijas cambian seguido, así que el traductor trabaja sobre lo que
ya tenés instalado, sea la versión que sea: **no reemplaza archivos, no mete
código y conserva lo que hayas editado a mano**. Sólo cambia cadenas de texto.

## Uso

Comprobar sin escribir nada:

```sh
curl -fsSL https://raw.githubusercontent.com/Richiestone18/butterbian-es/main/install-live.sh | bash -s -- --check
```

Ver el diff exacto de lo que cambiaría:

```sh
curl -fsSL https://raw.githubusercontent.com/Richiestone18/butterbian-es/main/install-live.sh | bash -s -- --diff
```

Traducir en sitio (crea backup antes):

```sh
curl -fsSL https://raw.githubusercontent.com/Richiestone18/butterbian-es/main/install-live.sh | bash
```

Ver qué cadenas nuevas no conoce y cuáles no se aplicaron:

```sh
curl -fsSL https://raw.githubusercontent.com/Richiestone18/butterbian-es/main/install-live.sh | bash -s -- --report
```

Enseñarle un texto nuevo y volver a correrlo:

```sh
curl -fsSL https://raw.githubusercontent.com/Richiestone18/butterbian-es/main/install-live.sh | bash -s -- --add quickshell/Clock.qml "Brand new label" "Etiqueta nueva"
curl -fsSL https://raw.githubusercontent.com/Richiestone18/butterbian-es/main/install-live.sh | bash
```

Deshacer el último cambio:

```sh
curl -fsSL https://raw.githubusercontent.com/Richiestone18/butterbian-es/main/install-live.sh | bash -s -- --restore
```

## Qué cubre

- `quickshell/` y `quickshell-network/` (barra, lanzador, ajustes, atajos,
  reglas, pantallas, volumen, clima, radar, energía, monitor, notificaciones).
- `dwm/keybinds.conf` (las descripciones de los atajos).
- `rofi/*.rasi` (el texto «Launch:» de los menús).
- `scripts/power` y `scripts/help` (los menús rofi de respaldo).
- Las notificaciones de `scripts/keybinds-apply`, `scripts/changevolume`,
  `scripts/gtk-theme` y `scripts/wallpaper-theme` (incluida la del volumen,
  que conserva la variable `${volume}`).
- La fecha y la hora: usa `Qt.locale()` para que salgan «lun nov 30» y
  «11:05 A.M.» en vez de «Mon Nov 30» y «11:05 AM».

## Cómo decide qué tocar

- `tools/dictionary.tsv` guarda pares por archivo, cadena y contexto. Una
  frase de dos o más palabras se aplica aunque la línea se haya reformateado;
  una palabra suelta sólo se aplica si el contexto sigue siendo el mismo.
- Antes de escribir, el motor comprueba que la traducción no cambie un
  comando, una ruta, un flag, una variable, un formato de fecha, una tecla o
  una comparación. Si la traducción tocaría código, la descarta y lo informa.
  Esto evita casos reales como `find -H` → `find` o `buttertools` → `timeshift`.
- `tools/rules_extra.tsv` cubre patrones que no son una cadena exacta.
- `tools/revert.tsv` y `tools/ignore.tsv` protegen datos que nunca se traducen
  (teclas, campos de nmcli, sensores, estados de Tailscale, nombres propios).
- `tools/fixes.tsv` aplica los ajustes de código mínimos e imprescindibles para
  que la fecha use el locale del sistema. Si una versión nueva cambia esa
  línea, el ajuste no se aplica y se avisa.
- No se traducen nombres propios ni términos técnicos: `Wi-Fi`, `Bluetooth`,
  `Tailscale`, `Pomodoro`, `Scratchpad`, `Buttertools`, `NVMe`, `CPU`, `RAM`.

## Notas

- No necesita `sudo`: todo queda en `~/.config/suckless`.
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

Las pruebas arman su propio árbol temporal: no tocan `~/.config/suckless`.
