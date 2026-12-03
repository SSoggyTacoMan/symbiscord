#!/usr/bin/env bash
# Windows runner (Git Bash), after sdk-fetch.sh. The image's three .bat stages
# (qmake -> sbs -> make sis), run natively with full output and a time limit each.
set -uo pipefail
export MSYS2_ARG_CONV_EXCL='*'   # pass C:\ paths and /c to cmd.exe untouched

TOOL=/c/img/opt/toolchain
SDK=/c/QtSDK/Symbian/SDKs/Symbian3Qt474
WORK=/c/work

stage() {  # stage <name> <minutes> <cmd...>
    local name=$1 mins=$2; shift 2
    echo "==> $name (limit ${mins} min)"
    timeout --kill-after=30 "$((mins * 60))" "$@"
    local rc=$?
    [ $rc -eq 124 ] && echo "!! $name timed out after ${mins} min"
    echo "==> $name exit $rc"
    return $rc
}

rm -rf "$WORK"; mkdir -p "$WORK" out
cp -r phone/. "$WORK/"
rm -rf "$WORK/build"
cp -f "$TOOL"/regen.bat "$TOOL"/sbsbuild.bat "$TOOL"/sispack.bat "$WORK/"
sed -i 's/\r*$/\r/' "$WORK"/*.bat
cp -f "$TOOL"/devices.xml "$SDK/devices.xml"
for common in "/c/Program Files/Common Files/Symbian" "/c/Program Files (x86)/Common Files/Symbian"; do
    mkdir -p "$common" && cp -f "$TOOL"/devices.xml "$common/devices.xml"
done
echo "------ devices.xml ------"; cat "$TOOL/devices.xml"
echo "------ env.bat ------"; cat "$SDK/env.bat" 2>/dev/null || echo "(no env.bat)"
echo "------ perl ------"; command -v perl && perl -v | head -2

export PRO_NAME=symbiscord.pro
# Like the image's script: judge each stage by what it produced, except a timeout.
stage "qmake"   5  cmd /c 'C:\work\regen.bat';    [ $? -eq 124 ] && exit 1
[ -f "$WORK/Makefile" ] || { echo "FAILED: qmake made no Makefile"; ls -la "$WORK"; exit 1; }
stage "compile" 12 cmd /c 'C:\work\sbsbuild.bat'; [ $? -eq 124 ] && exit 1
stage "package" 5  cmd /c 'C:\work\sispack.bat';  [ $? -eq 124 ] && exit 1
ls "$WORK"/*.sis >/dev/null 2>&1 || { echo "FAILED: no .sis made"; ls -la "$WORK"; exit 1; }

cp -f "$WORK"/*.sis "$WORK"/*.sisx out/ 2>/dev/null
ls -la out
