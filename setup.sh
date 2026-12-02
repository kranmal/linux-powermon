#!/usr/bin/env bash
# One-step setup, no sudo needed (useful where pip install --user is blocked, PEP 668):
#   1. builds a Python virtual environment in .venv with PySide6 + psutil
#   2. supplies libxcb-cursor0 inside .venv if the system lacks it (Qt 6 needs it on X11)
#   3. runs install.sh (launcher, app-menu entry, optional autostart)
#   4. points the installed launcher at .venv's Python so it finds PySide6
#   5. restarts Powermon if it was already running
#
#   ./setup.sh [install.sh options] [powermon options]
#       e.g. ./setup.sh --autostart --pin bottom-right
#   ./setup.sh --uninstall             (same as ./install.sh --uninstall)
#
# Re-run it after changing powermon.py: install.sh overwrites the launcher, and this
# script re-applies the .venv fix.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
VENV="$here/.venv"
PY="$VENV/bin/python"
BIN="$HOME/.local/bin/powermon"

if [[ "${1:-}" == "--uninstall" ]]; then
  exec "$here/install.sh" --uninstall
fi

# Options for powermon itself (used to restart it); install.sh-only flags left out.
run_opts=()
for a in "$@"; do
  case "$a" in --autostart|--system-helper) ;; *) run_opts+=("$a") ;; esac
done

# Ubuntu-based distros ship python3 without venv/ensurepip, and `sudo apt install
# python3-venv` needs a password. Fall back to the pip wheel that Flatpak runtimes
# bundle (same file ensurepip would use), already on disk, nothing downloaded.
find_pip_wheel() {
  { find "$HOME/.local/share/flatpak/runtime" /var/lib/flatpak/runtime \
         -path '*/ensurepip/_bundled/pip-*-py3-none-any.whl' 2>/dev/null || true; } \
    | awk -F/ '{print $NF "\t" $0}' | sort -V | tail -1 | cut -f2
}

if ! "$PY" -m pip --version >/dev/null 2>&1; then
  echo "==> Creating virtual environment in $VENV"
  rm -rf "$VENV"
  if ! python3 -m venv "$VENV" >/dev/null 2>&1; then
    echo "    (python3-venv not installed; using a pip wheel from a Flatpak runtime)"
    rm -rf "$VENV"
    python3 -m venv --without-pip "$VENV"
    whl="$(find_pip_wheel)"
    if [[ -z "$whl" ]]; then
      echo "No pip available. Run: sudo apt install python3-venv   then re-run $0" >&2
      exit 1
    fi
    echo "==> Installing pip from local wheel: $(basename "$whl")"
    "$PY" -I "$whl/pip" install -q --disable-pip-version-check "$whl"
  fi
fi

echo "==> Installing requirements"
"$PY" -m pip install -q --disable-pip-version-check -r "$here/requirements.txt"
"$PY" -c "import PySide6, psutil" || { echo "PySide6/psutil import failed" >&2; exit 1; }

# Qt 6's X11 plugin needs libxcb-cursor.so.0. If the system lacks it, unpack the
# distro's own (signed) package into PySide6's Qt/lib, which the plugin searches.
qtlib="$("$PY" -c 'import os, PySide6; print(os.path.join(os.path.dirname(PySide6.__file__), "Qt", "lib"))')"
if ! ldconfig -p 2>/dev/null | grep -q 'libxcb-cursor\.so\.0' && [[ ! -e "$qtlib/libxcb-cursor.so.0" ]]; then
  if command -v apt-get >/dev/null && command -v dpkg-deb >/dev/null; then
    echo "==> libxcb-cursor0 missing: unpacking it into .venv (no sudo)"
    tmp="$(mktemp -d)"
    if (cd "$tmp" && apt-get download libxcb-cursor0 >/dev/null 2>&1) \
       && dpkg-deb -x "$tmp"/libxcb-cursor0_*.deb "$tmp/x"; then
      cp -P "$tmp"/x/usr/lib/*/libxcb-cursor.so.0* "$qtlib/"
    else
      echo "    could not download it. Run: sudo apt install libxcb-cursor0" >&2
    fi
    rm -rf "$tmp"
  else
    echo "Note: install your distro's libxcb-cursor package (Qt 6 needs it on X11)." >&2
  fi
fi

echo "==> Installing launcher"
# install.sh warns that the *system* python3 lacks PySide6; that's expected here.
"$here/install.sh" "$@" | grep -v '^WARNING: run: pip install'
sed -i "1s|.*|#!$PY|" "$BIN"
echo "Launcher uses: $(head -1 "$BIN" | cut -c3-)"

# Restart a running instance so it picks up the new code (usage is saved every 60 s).
pids="$(pgrep -f -- '(/\.local/bin/powermon|[ /]powermon\.py)( |$)' || true)"
if [[ -n "$pids" ]]; then
  echo "==> Restarting running Powermon"
  kill $pids 2>/dev/null || true
  sleep 1
  setsid -f "$BIN" "${run_opts[@]+"${run_opts[@]}"}" >/dev/null 2>&1
fi
echo "Done. Start it from the app menu (Linux Powermon) or run: $BIN"
