#!/usr/bin/env bash
# Build the Designer Mac XML / text selection fix.
#
# Backports Eclipse SWT PR #2694 (fix for issue #2621) into the
# 2017-vintage SWT cocoa.macosx fragment Designer 4.10.x ships.
#
# Outputs:
#   dist/swt.cocoa.macosx.x86_64.jar         - patched fragment (drop-in)
#   dist/swt.cocoa.macosx.x86_64.jar.sha256  - checksum
#
# Prereqs:
#   JDK 8 (zulu-8 from /Users/$USER/Library/Java or /Library/Java,
#          or override with JAVA_HOME_8).
#   Designer installed at /Applications/Designer (override with DESIGNER_HOME).
#     The SWT fragment vendored at lib/swt.cocoa.macosx.x86_64.original.jar
#     is sha-checked against the live install to catch stale vendors after
#     a Designer version change.

set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
DESIGNER_HOME="${DESIGNER_HOME:-/Applications/Designer}"

# ----- locate JDK 8 -----------------------------------------------------
if [ -z "${JAVA_HOME_8:-}" ]; then
    for cand in \
        "$HOME/Library/Java/JavaVirtualMachines/zulu-8.jdk/Contents/Home" \
        "/Library/Java/JavaVirtualMachines/zulu-8.jdk/Contents/Home"; do
        if [ -x "$cand/bin/javac" ]; then JAVA_HOME_8="$cand"; break; fi
    done
fi
if [ -z "${JAVA_HOME_8:-}" ] || [ ! -x "$JAVA_HOME_8/bin/javac" ]; then
    echo "ERROR: JDK 8 not found. Set JAVA_HOME_8 to a JDK 8 install." >&2
    exit 1
fi
JAVAC="$JAVA_HOME_8/bin/javac"
JAVA="$JAVA_HOME_8/bin/java"
echo "Using JDK: $($JAVAC -version 2>&1)"

# ----- vendored pristine SWT fragment -----------------------------------
PRISTINE_VENDOR="$PROJECT_DIR/lib/swt.cocoa.macosx.x86_64.original.jar"
LIVE_SWT=$(ls -d "$DESIGNER_HOME"/plugins/org.eclipse.swt.cocoa.macosx.x86_64_*.jar 2>/dev/null | head -1 || true)
LIVE_SWT_BAK=""
if [ -n "$LIVE_SWT" ] && [ -f "${LIVE_SWT}.bak" ]; then
    LIVE_SWT_BAK="${LIVE_SWT}.bak"
fi

if [ -f "$PRISTINE_VENDOR" ]; then
    SRC_JAR="$PRISTINE_VENDOR"
elif [ -n "$LIVE_SWT_BAK" ]; then
    cp "$LIVE_SWT_BAK" "$PRISTINE_VENDOR"
    SRC_JAR="$PRISTINE_VENDOR"
    echo "Vendored pristine SWT from $LIVE_SWT_BAK -> $PRISTINE_VENDOR"
elif [ -n "$LIVE_SWT" ]; then
    cp "$LIVE_SWT" "$PRISTINE_VENDOR"
    SRC_JAR="$PRISTINE_VENDOR"
    echo "Vendored pristine SWT from $LIVE_SWT -> $PRISTINE_VENDOR"
else
    echo "ERROR: no SWT fragment found under $DESIGNER_HOME/plugins/" >&2
    exit 1
fi

# Sanity check: warn if the vendored pristine doesn't match the live install.
# Mirrors the fast-import pattern: catches a Designer upgrade that shipped a
# new SWT fragment without us re-vendoring lib/.
if [ -n "$LIVE_SWT" ] && [ "$SRC_JAR" = "$PRISTINE_VENDOR" ]; then
    PRISTINE_SHA=$(shasum -a 256 "$PRISTINE_VENDOR" | awk '{print $1}')
    LIVE_SHA=$(shasum -a 256 "$LIVE_SWT" | awk '{print $1}')
    if [ "$PRISTINE_SHA" != "$LIVE_SHA" ]; then
        if [ -n "$LIVE_SWT_BAK" ]; then
            BAK_SHA=$(shasum -a 256 "$LIVE_SWT_BAK" | awk '{print $1}')
            if [ "$PRISTINE_SHA" != "$BAK_SHA" ]; then
                cat >&2 <<EOM
WARNING: Vendored pristine SWT sha differs from the live install's pristine .bak.
         lib/swt.cocoa.macosx.x86_64.original.jar  sha=$PRISTINE_SHA
         $LIVE_SWT_BAK
                                                   sha=$BAK_SHA
         The patched output may not match what's installed. To re-vendor:
             cp "$LIVE_SWT_BAK" "$PRISTINE_VENDOR"
EOM
            fi
        else
            cat >&2 <<EOM
WARNING: Vendored pristine SWT sha differs from the live install.
         lib/swt.cocoa.macosx.x86_64.original.jar  sha=$PRISTINE_SHA
         $LIVE_SWT
                                                   sha=$LIVE_SHA
         If the live jar is already patched the diff is expected; otherwise
         to re-vendor:  cp "$LIVE_SWT" "$PRISTINE_VENDOR"
EOM
        fi
    fi
fi

# ----- compile patcher --------------------------------------------------
ASM_CP="$PROJECT_DIR/lib/asm-9.7.jar:$PROJECT_DIR/lib/asm-tree-9.7.jar"
BUILD_DIR="$PROJECT_DIR/build"
DIST_DIR="$PROJECT_DIR/dist"
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR" "$DIST_DIR"
"$JAVAC" -source 1.8 -target 1.8 -Xlint:-options \
    -d "$BUILD_DIR" -cp "$ASM_CP" \
    "$PROJECT_DIR"/src/build/java/com/pointblue/designer/macfix/TextLayoutPatcher.java

# ----- run patcher ------------------------------------------------------
OUT_JAR="$DIST_DIR/swt.cocoa.macosx.x86_64.jar"
rm -f "$OUT_JAR"
"$JAVA" -cp "$BUILD_DIR:$ASM_CP" \
    com.pointblue.designer.macfix.TextLayoutPatcher \
    "$SRC_JAR" "$OUT_JAR"

# ----- checksum + report ------------------------------------------------
shasum -a 256 "$OUT_JAR" | tee "$OUT_JAR.sha256"
echo
echo "Built $OUT_JAR"
echo "Install with: ./install.sh"
