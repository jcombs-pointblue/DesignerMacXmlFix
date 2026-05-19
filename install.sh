#!/usr/bin/env bash
# Install the patched SWT cocoa.macosx fragment into Designer.
#
# Idempotent: existing .bak is preserved, not overwritten -- the first
# backup is authoritative. Refuses to run if Designer is currently
# running (would either be ignored by Equinox or produce strange state).
# Wipes the Equinox bundle cache after copy so the new bytecode is read
# cleanly on next launch.
#
# Variables:
#   DESIGNER_HOME       - default /Applications/Designer

set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
DESIGNER_HOME="${DESIGNER_HOME:-/Applications/Designer}"
PATCHED="$PROJECT_DIR/dist/swt.cocoa.macosx.x86_64.jar"

if [ ! -f "$PATCHED" ]; then
    echo "ERROR: $PATCHED not found. Run ./build.sh first." >&2
    exit 1
fi

LIVE=$(ls -d "$DESIGNER_HOME"/plugins/org.eclipse.swt.cocoa.macosx.x86_64_*.jar 2>/dev/null | head -1 || true)
if [ -z "$LIVE" ]; then
    echo "ERROR: SWT fragment not found under $DESIGNER_HOME/plugins/" >&2
    exit 1
fi
BAK="${LIVE}.bak"

# Refuse to clobber a running install.
if pgrep -f "Designer.app/Contents/MacOS/designer" >/dev/null 2>&1 \
   || pgrep -if "Designer/Eclipse/designer" >/dev/null 2>&1; then
    echo "ERROR: Designer appears to be running. Quit it first." >&2
    exit 1
fi

echo "Designer:    $DESIGNER_HOME"
echo "  source:    $PATCHED"
echo "  target:    $LIVE"
echo "  backup:    $BAK"
echo

# Back up -- but only once. The first backup is the only authoritative one.
if [ -f "$BAK" ]; then
    echo "Backup already exists: $BAK (preserving)"
else
    echo "Creating backup: $BAK"
    cp -p "$LIVE" "$BAK"
fi

echo "Installing patched SWT fragment..."
cp -p "$PATCHED" "$LIVE"
chmod 644 "$LIVE"

# Wipe OSGi bundle cache so the new bytecode is read on next launch.
# Same pattern the designer-fast-import installer uses.
OSGI_CACHE="$DESIGNER_HOME/configuration/org.eclipse.osgi"
if [ -d "$OSGI_CACHE" ]; then
    echo "Clearing OSGi bundle cache: $OSGI_CACHE"
    find "$OSGI_CACHE" -mindepth 1 -maxdepth 1 \
        ! -name '.cp' ! -name '.lock' ! -name '.manager' \
        -exec rm -rf {} +
fi

echo
echo "Done. Launch Designer to test."
echo
echo "Quick verification (after Designer starts):"
echo "  1. Open any project. Right-click a driver -> Properties -> Global"
echo "     Configuration Values -> Edit XML..."
echo "  2. Cmd-A should now highlight the entire XML, not just one line."
echo "  3. Drag-select across lines should also highlight correctly."
echo
echo "To roll back:   ./uninstall.sh"
