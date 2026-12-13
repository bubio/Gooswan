#!/bin/sh
# Project-local Goose. Update the version and all checksums together.
# Downloads only on first use; never falls back to a compiler on PATH.
set -eu
goose_version=v2026.5
project_root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
# Keep compiler caches local too, unless the caller explicitly chooses a cache.
export GOOSE_HOME="${GOOSE_HOME:-$project_root/.goose}"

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
case "$(uname -s)/$(uname -m)" in
    Linux/x86_64)
        asset=linux-x64.tar.gz
        checksum=2a35f7bc94b9c1d43c3afd1c411b72dfa40449a9ae5e1d24d9c89eb21a99f9f6 ;;
    Darwin/arm64)
        asset=macos-arm64.tar.gz
        checksum=8da035c6608bec090429b20361308350aa1ca6bb1784928a0c426d78d1e3b3b9 ;;
    Darwin/x86_64)
        asset=macos-x64.tar.gz
        checksum=ce5710dd07c8d5a707cdf5ebdfee14d72b36242908d173d7a20366ace49f2547 ;;
    MINGW*/x86_64|MSYS*/x86_64|CYGWIN*/x86_64)
        asset=windows-x64.zip
        checksum=2dbf66970368896cd02c2f04c1cd0a722d4a0bd11cc30b178aff2e825c2842aa ;;
    *) echo "Unsupported Goose platform: $(uname -s)/$(uname -m)" >&2; exit 1 ;;
esac
archive="goose-${goose_version}-${asset}"
case "$asset" in
    *.zip) release_dir=${archive%.zip}; compiler=goose.exe ;;
    *) release_dir=${archive%.tar.gz}; compiler=goose ;;
esac
toolchain_root="$project_root/.tools/goose/$goose_version"
install_dir="$toolchain_root/$release_dir"
if [ ! -x "$install_dir/$compiler" ]; then
    mkdir -p "$toolchain_root"
    staging=$(mktemp -d "$toolchain_root/.download.XXXXXX")
    trap 'rm -rf "$staging"' EXIT
    trap 'exit 1' HUP INT TERM
    echo "Downloading Goose $goose_version ($asset)..." >&2
    curl --fail --location --retry 3 --connect-timeout 15 --max-time 300 \
        --output "$staging/$archive" \
        "https://github.com/aardappel/goose/releases/download/$goose_version/$archive"
    if command -v sha256sum >/dev/null 2>&1; then
        actual=$(sha256sum "$staging/$archive")
    else
        actual=$(shasum -a 256 "$staging/$archive")
    fi
    actual=${actual%% *}
    if [ "$actual" != "$checksum" ]; then
        echo "Goose checksum mismatch: expected $checksum, got $actual" >&2
        exit 1
    fi
    case "$asset" in
        *.zip) extract_zip "$staging/$archive" "$staging" ;;
        *) tar -xzf "$staging/$archive" -C "$staging" ;;
    esac
    if [ ! -x "$staging/$release_dir/$compiler" ]; then
        echo "Goose archive does not contain $release_dir/$compiler" >&2
        exit 1
    fi
    mv "$staging/$release_dir" "$install_dir"
    rm -rf "$staging"
    trap - EXIT HUP INT TERM
fi
exec "$install_dir/$compiler" "$@"
