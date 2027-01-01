#!/bin/sh
# Check the core on its own (scripts/check_core.sh) and lint every entry
# point (scripts/lint.sh: no goose check warnings), then build the
# harness (tools/sst) and the frontend (app/gooswan). The same script
# runs on Linux, macOS and Windows (Git Bash).
# With --test, also run the full regression battery. Expects the
# project-local Goose compiler (downloaded on first use).
set -e
cd "$(dirname "$0")/.."
# Match Swanium's deployment floor instead of inheriting the build host's SDK.
if [ "$(uname -s)" = Darwin ]; then
    export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-13.5}"
fi
sh ./scripts/check_core.sh
sh ./scripts/lint.sh
sh ./scripts/goose.sh build tools/sst.goose
sh ./scripts/goose.sh build tools/audio_test.goose
sh ./scripts/goose.sh build app/gooswan.goose
# Keep the Go link helper's workspace and caches inside the repo
# (.cache/) instead of creating ~/go in the user's home directory.
# Existing GOPATH/GOCACHE/GOMODCACHE settings win.
case "$(uname -s)" in
    MINGW*|MSYS*) _go_cache_root="$(pwd -W)/.cache" ;;
    CYGWIN*) _go_cache_root="$(cygpath -m "$PWD")/.cache" ;;
    *) _go_cache_root="$PWD/.cache" ;;
esac
export GOPATH="${GOPATH:-$_go_cache_root/go}"
export GOCACHE="${GOCACHE:-$_go_cache_root/go-build}"
export GOMODCACHE="${GOMODCACHE:-$_go_cache_root/go-mod}"
unset _go_cache_root
(
    cd app/link
    case "$(uname -s)" in
        MINGW*|MSYS*|CYGWIN*) CGO_ENABLED=0 go build -trimpath -ldflags="-H windowsgui" -o ../gooswan-link.exe ;;
        *) CGO_ENABLED=0 go build -trimpath -o ../gooswan-link ;;
    esac
    if [ "$1" = "--test" ]; then go test ./...; fi
)
if [ "$1" = "--test" ]; then sh ./scripts/run_tests.sh; fi
