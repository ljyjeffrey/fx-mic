#!/bin/sh
# Links this repo into the places the app and the editor look, then builds /Applications/FX MIC.app.
# Never replaces anything that is already there.
set -e
R="$(cd "$(dirname "$0")" && pwd)"
D=~/.local/share/fxmic
mkdir -p "$D" ~/.local/bin
link() { if [ -e "$2" ] || [ -L "$2" ]; then echo "kept $2 (already there)"; else ln -s "$1" "$2" && echo "linked $2"; fi; }
link "$R/app" "$D/app"
link "$R/usbmic" "$D/usbmic"
link "$R/bin/fxmic-config" ~/.local/bin/fxmic-config
"$R/app/build.sh"
