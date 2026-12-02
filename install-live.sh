#!/bin/sh
# install-live.sh — baja el traductor (un solo archivo) y lo ejecuta.
#
#   curl -fsSL https://raw.githubusercontent.com/Richiestone18/butterbian-es/main/install-live.sh | bash -s -- --check
#   curl -fsSL https://raw.githubusercontent.com/Richiestone18/butterbian-es/main/install-live.sh | bash
#
# El traductor ya trae adentro el motor y las tablas, asi que esto solo lo baja
# a un temporal y lo corre. Para ensenarle textos nuevos (--add) hay que
# guardarlo en un archivo, porque --add reescribe el propio script:
#
#   curl -fsSL https://raw.githubusercontent.com/Richiestone18/butterbian-es/main/traducir-en-vivo.sh -o ~/traducir-en-vivo.sh
#   sh ~/traducir-en-vivo.sh --add quickshell/Clock.qml "Brand new label" "Etiqueta nueva"
set -eu

REPO="${BUTTERBIAN_ES_REPO:-Richiestone18/butterbian-es}"
BRANCH="${BUTTERBIAN_ES_BRANCH:-main}"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT INT TERM

printf 'Downloading %s/%s traducir-en-vivo.sh...\n' "$REPO" "$BRANCH"
curl -fsSL "https://raw.githubusercontent.com/${REPO}/${BRANCH}/traducir-en-vivo.sh" \
    -o "$TMP/traducir-en-vivo.sh" \
    || { echo "ERROR: no se pudo bajar el traductor" >&2; exit 1; }

exec sh "$TMP/traducir-en-vivo.sh" "$@"
