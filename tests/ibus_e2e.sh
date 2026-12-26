#!/bin/sh
# Runs the IBus engine against a private ibus-daemon on a private D-Bus.
#   tests/ibus_e2e.sh ZIG_OUT_DIR
# Needs: ibus-daemon, dbus-run-session, and `zig build -Dibus` output.
set -eu
out=$(cd "${1:-zig-out}" && pwd)
src=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'kill $daemon 2>/dev/null || true; rm -rf "$tmp"' EXIT

mkdir -p "$tmp/component"
sed "s|<exec>.*</exec>|<exec>$out/libexec/ibus-engine-zword --ibus</exec>|" \
    "$out/share/ibus/component/zword.xml" > "$tmp/component/zword.xml"

cc -o "$tmp/ibus-e2e" "$src/ibus_e2e.c" $(pkg-config --cflags --libs ibus-1.0)

export IBUS_COMPONENT_PATH="$tmp/component"
export IBUS_ADDRESS="unix:path=$tmp/ibus.sock"
export ZWORD_DICT="$out/share/zword/zword.dict"
export ZWORD_USER_DICT="$tmp/user.txt"
export XDG_CONFIG_HOME="$tmp/config" XDG_CACHE_HOME="$tmp/cache"

ibus-daemon --address="$IBUS_ADDRESS" --panel=disable --emoji-extension=disable \
    --config=disable --cache=none --single &
daemon=$!
sleep 1
"$tmp/ibus-e2e"
