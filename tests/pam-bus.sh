#!/bin/sh
# Build as the normal user. Privileged fixture execution is explicitly opt-in;
# this script never invokes sudo or requests an operator password.
set -eu
repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
[ "$(id -u)" -ne 0 ] || { echo 'SKIP: invoke as the normal build user' >&2; exit 77; }
for command in cargo cc unshare dbus-daemon dbus-send busctl getfacl timeout python3 readlink realpath; do
    command -v "$command" >/dev/null 2>&1 || { echo "SKIP: missing $command" >&2; exit 77; }
done
[ -n "${SEAT_CONTEXTD_TEST_BINARY:-}" ] && [ -x "$SEAT_CONTEXTD_TEST_BINARY" ] || {
    echo 'SKIP: provide explicit SEAT_CONTEXTD_TEST_BINARY' >&2; exit 77;
}
[ -n "${SEAT_DEVICED_TEST_BINARY:-}" ] && [ -x "$SEAT_DEVICED_TEST_BINARY" ] || {
    echo 'SKIP: provide explicit SEAT_DEVICED_TEST_BINARY (test-support build)' >&2; exit 77;
}
[ -n "${LIBSEAT_TEST_PREFIX:-}" ] && [ -d "$LIBSEAT_TEST_PREFIX" ] || {
    echo 'SKIP: provide explicit native C LIBSEAT_TEST_PREFIX' >&2; exit 77;
}
[ -n "${GREETD_TEST_ROOT_RUNNER:-}" ] && [ -x "$GREETD_TEST_ROOT_RUNNER" ] || {
    echo 'SKIP: provide explicit GREETD_TEST_ROOT_RUNNER for disposable root mount/network/PID namespaces' >&2; exit 77;
}
if ! "$GREETD_TEST_ROOT_RUNNER" unshare --mount --net --pid --fork --mount-proc --propagation private -- true; then
    echo 'SKIP: runner cannot create disposable mount/network/PID namespaces' >&2
    exit 77
fi
build=$(mktemp -d /tmp/greetd-pam-build.XXXXXXXX)
trap 'rm -rf "$build"' EXIT HUP INT TERM
cc -shared -fPIC -Wall -Wextra -Werror "$repo/tests/fixtures/pam-seat.c" -lpam -o "$build/pam-seat.so"
cc -Wall -Wextra -Werror -I"$LIBSEAT_TEST_PREFIX/include" \
    "$repo/tests/fixtures/native-seat.c" -L"$LIBSEAT_TEST_PREFIX/lib" \
    -Wl,-rpath,"$LIBSEAT_TEST_PREFIX/lib" -lseat -o "$build/native-client"
CARGO_TARGET_DIR="$repo/target/pam-test" cargo build --manifest-path "$repo/Cargo.toml" \
    --locked -p greetd --features test-support
"$GREETD_TEST_ROOT_RUNNER" env KEEP_FIXTURES="${KEEP_FIXTURES:-0}" \
    GREETD_TEST_PARENT_MNT="$(readlink /proc/self/ns/mnt)" \
    GREETD_TEST_PARENT_NET="$(readlink /proc/self/ns/net)" \
    GREETD_TEST_PARENT_PID="$(readlink /proc/self/ns/pid)" \
    unshare --mount --net --pid --fork --mount-proc --propagation private -- timeout --signal=TERM --kill-after=5 120 \
    sh "$repo/tests/private-pam.sh" "$repo/target/pam-test/debug/greetd" \
    "$(realpath "$SEAT_CONTEXTD_TEST_BINARY")" "$(realpath "$SEAT_DEVICED_TEST_BINARY")" \
    "$build/pam-seat.so" "$repo/tests/fixtures/seat-entry.py" "$repo/tests/pam-bus.py" "$build/native-client"
