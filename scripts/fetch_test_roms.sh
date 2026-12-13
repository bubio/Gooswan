#!/bin/sh
# Fetch and build FluBBa's WonderSwan test ROMs into tests/roms/.
# The sources are pinned by commit so CI builds exactly the ROMs
# the framebuffer goldens in tests/fb_check.sh were recorded with.
# Needs: curl, nasm, and unzip or PowerShell (Windows runner).
# WSCpuTest is an optional developer check. See docs/testing.md.
set -e
cd "$(dirname "$0")/.."
mkdir -p tests/roms
tmp=$(mktemp -d)

# unzip vanished from the GitHub Windows runner image (20261207.335);
# fall back to PowerShell's Expand-Archive, which ships with Windows.
extract_zip() {
    if command -v unzip >/dev/null 2>&1; then
        unzip -q "$1" -d "$2"
    elif command -v powershell.exe >/dev/null 2>&1; then
        archive_win=$(cygpath -w "$1")
        dest_win=$(cygpath -w "$2")
        powershell.exe -NoProfile -NonInteractive -Command \
            "Expand-Archive -LiteralPath '$archive_win' -DestinationPath '$dest_win' -Force"
    else
        echo "Need unzip or powershell.exe to extract $1" >&2
        exit 1
    fi
}
trap 'rm -rf "$tmp"' EXIT
WSHWTEST_SHA=34e33d5bfaaabb8b09fa5a557e409efe9fbfd979
WSTIMING_SHA=025e606fc3b6615160ffdae485d992ffcad0c024
fetch() {
    if [ ! -d "tests/roms/$3" ]; then
        curl -fsSL -o "$tmp/$1.zip" "https://codeload.github.com/FluBBaOfWard/$1/zip/$2"
        rm -rf "$tmp/$1-$2"
        extract_zip "$tmp/$1.zip" "$tmp"
        mv "$tmp/$1-$2" "tests/roms/$3"
    fi
}
fetch WSHWTest "$WSHWTEST_SHA" WSHWTest-src
fetch WSTimingTest "$WSTIMING_SHA" WSTimingTest-src
(cd tests/roms/WSHWTest-src && nasm -f bin -o ../WSHWTest.wsc WSHWTest.asm)
(cd tests/roms/WSTimingTest-src && nasm -f bin -o ../WSTimingTest.ws timingtest.asm)
echo "test ROMs ready"
