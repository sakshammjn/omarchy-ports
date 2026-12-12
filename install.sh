#!/usr/bin/env bash
# Install the ports plugin into ~/.config/omarchy/plugins/.
#
#   ./install.sh              symlink this folder (edits here apply live)
#   ./install.sh --copy       copy the plugin files instead
#   ./install.sh --bind       also add the SUPER + ALT + P keybind
#   ./install.sh --uninstall  remove the plugin (and nothing else)
set -euo pipefail

ID="saksham.ports"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEST="${XDG_CONFIG_HOME:-$HOME/.config}/omarchy/plugins/$ID"
BINDINGS="${XDG_CONFIG_HOME:-$HOME/.config}/hypr/bindings.lua"
BIND_LINE='o.bind("SUPER + ALT + P", "Ports", { panel = "saksham.ports" })'
FILES=(manifest.json Ports.qml BarWidget.qml Model.js ports.py i18n LICENSE README.md)

mode=link bind=false uninstall=false
for arg in "$@"; do
  case "$arg" in
    --copy) mode=copy ;;
    --bind) bind=true ;;
    --uninstall) uninstall=true ;;
    -h|--help) sed -n '2,7p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "install.sh: unknown option: $arg" >&2; exit 2 ;;
  esac
done

if $uninstall; then
  omarchy plugin disable "$ID" >/dev/null 2>&1 || true
  rm -rf "$DEST"
  echo "Removed $DEST"
  echo "If you added the keybind, delete the 'Ports' line from $BINDINGS."
  exit 0
fi

for dep in python3 ss wl-copy xdg-open omarchy; do
  command -v "$dep" >/dev/null 2>&1 || echo "warning: '$dep' not found; some features will not work" >&2
done

omarchy plugin validate "$HERE"

mkdir -p "$(dirname "$DEST")"
if [[ -L $DEST || -e $DEST ]]; then
  rm -rf "$DEST"
fi

if [[ $mode == link ]]; then
  ln -s "$HERE" "$DEST"
  echo "Linked $DEST -> $HERE"
else
  mkdir -p "$DEST"
  for f in "${FILES[@]}"; do cp -r "$HERE/$f" "$DEST/"; done
  echo "Copied plugin files to $DEST"
fi

omarchy plugin enable "$ID"

if $bind; then
  if grep -qF "$BIND_LINE" "$BINDINGS" 2>/dev/null; then
    echo "Keybind already present in $BINDINGS"
  else
    printf '\n-- Ports: what is listening on localhost, and a way to stop it\n%s\n' "$BIND_LINE" >> "$BINDINGS"
    echo "Added SUPER + ALT + P to $BINDINGS"
  fi
else
  echo "Add this line to $BINDINGS for the keybind (or re-run with --bind):"
  echo "  $BIND_LINE"
fi
