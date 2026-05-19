#!/usr/bin/env bash
# Restore the original SWT cocoa.macosx fragment from the .bak created
# by install.sh. Idempotent: missing .bak is a clean no-op.

set -euo pipefail

DESIGNER_HOME="${DESIGNER_HOME:-/Applications/Designer}"

LIVE=$(ls -d "$DESIGNER_HOME"/plugins/org.eclipse.swt.cocoa.macosx.x86_64_*.jar 2>/dev/null | head -1 || true)
if [ -z "$LIVE" ]; then
    echo "ERROR: SWT fragment not found under $DESIGNER_HOME/plugins/" >&2
    exit 1
fi
BAK="${LIVE}.bak"

if pgrep -f "Designer.app/Contents/MacOS/designer" >/dev/null 2>&1 \
   || pgrep -if "Designer/Eclipse/designer" >/dev/null 2>&1; then
    echo "ERROR: Designer appears to be running. Quit it first." >&2
    exit 1
fi

if [ -f "$BAK" ]; then
    echo "Restoring $BAK -> $LIVE"
    cp -p "$BAK" "$LIVE"
else
    echo "Skip: $BAK not present (SWT fragment already pristine, or never patched)"
fi

# Wipe OSGi bundle cache so the original bytecode is read on next launch.
OSGI_CACHE="$DESIGNER_HOME/configuration/org.eclipse.osgi"
if [ -d "$OSGI_CACHE" ]; then
    echo "Clearing OSGi bundle cache: $OSGI_CACHE"
    find "$OSGI_CACHE" -mindepth 1 -maxdepth 1 \
        ! -name '.cp' ! -name '.lock' ! -name '.manager' \
        -exec rm -rf {} +
fi

echo
echo "Done. Launch Designer to confirm the unpatched fragment loads cleanly."
