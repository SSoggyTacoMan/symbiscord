#!/usr/bin/env bash
# Runs inside the toolchain container (mounted at /ci). Same three stages as the image's
# /opt/toolchain/build-project.sh, but with every stage's FULL output shown and a time
# limit per stage. The image's script filters output through grep, so when its first run
# hung at qmake for 30 minutes the log showed nothing at all.
set -uo pipefail

TOOL=/opt/toolchain
WORK=/opt/wine/drive_c/work
SDK=/opt/wine/drive_c/QtSDK/Symbian/SDKs/Symbian3Qt474
PROJ=/project
OUT=/out

# Wine without a display: never offer to download Gecko/Mono (that dialog waits forever,
# and the container has no network anyway), and keep its debug chatter out of the log.
export WINEDLLOVERRIDES="mscoree=;mshtml=;winemenubuilder.exe=d"
export WINEDEBUG=-all
unset DISPLAY

echo "==> whoami: $(id)   wine prefix owner: $(stat -c '%U(%u)' /opt/wine 2>/dev/null)"
for f in README.md run-regen.sh run-sbs.sh run-sispack.sh regen.bat sbsbuild.bat sispack.bat; do
    echo "------ $f ------"; cat "$TOOL/$f"; echo
done

stage() {  # stage <name> <minutes> <cmd...>
    local name=$1 mins=$2; shift 2
    echo "==> $name (limit ${mins} min)"
    timeout --kill-after=30 "$((mins * 60))" "$@"
    local rc=$?
    [ $rc -eq 124 ] && echo "!! $name timed out after ${mins} min"
    echo "==> $name exit $rc"
    return $rc
}

rm -rf "$WORK"; mkdir -p "$WORK"
tar -C "$PROJ" --exclude='./build' --exclude='./.git' -cf - . | tar -C "$WORK" -xf -
cp -f "$TOOL"/regen.bat "$TOOL"/sbsbuild.bat "$TOOL"/sispack.bat "$WORK/"
sed -i 's/\r*$/\r/' "$WORK"/*.bat
cp -f "$TOOL"/devices.xml "$SDK/devices.xml"

export PRO_NAME=symbiscord.pro
# The image's own script ignores these exit codes (|| true) and checks the outputs
# instead; do the same, except that a timeout always stops the build.
stage "qmake"   6  bash "$TOOL/run-regen.sh";   [ $? -eq 124 ] && exit 1
[ -f "$WORK/Makefile" ] || { echo "FAILED: qmake made no Makefile"; ls -la "$WORK"; exit 1; }
stage "compile" 15 bash "$TOOL/run-sbs.sh";     [ $? -eq 124 ] && exit 1
stage "package" 5  bash "$TOOL/run-sispack.sh"; [ $? -eq 124 ] && exit 1
ls "$WORK"/*.sis >/dev/null 2>&1 || { echo "FAILED: no .sis made"; ls -la "$WORK"; exit 1; }

mkdir -p "$OUT"
cp -f "$WORK"/*.sis "$WORK"/*.sisx "$OUT/" 2>/dev/null
ls -la "$OUT"
