#!/bin/sh
# Only in caller-authorized disposable root mount/network/PID namespaces.
set -eu
[ "$(id -u)" -eq 0 ] || exit 77
[ "$#" -eq 7 ] || { echo 'usage: private-pam.sh GREETD CONTEXTD DEVICED MODULE ENTRY DRIVER NATIVE_CLIENT' >&2; exit 2; }
isolated() {
    [ -n "$2" ] && [ "$(readlink "/proc/self/ns/$1")" != "$2" ] || {
        printf 'SKIP: fixture requires a new %s namespace\n' "$1" >&2
        exit 77
    }
}
isolated mnt "${GREETD_TEST_PARENT_MNT:-}"
isolated net "${GREETD_TEST_PARENT_NET:-}"
isolated pid "${GREETD_TEST_PARENT_PID:-}"
base=$(mktemp -d /tmp/greetd-pam-bus.XXXXXXXX)
chmod 755 "$base"
bus_pid= daemon_a= daemon_b=
cleanup() {
    status=$?
    trap - EXIT HUP INT TERM
    for pid in "$daemon_a" "$daemon_b" "$bus_pid"; do
        if [ -n "$pid" ]; then
            kill -CONT "$pid" 2>/dev/null || :
            kill -TERM "$pid" 2>/dev/null || :
            # Wait for actual graceful exit, but never hang fixture teardown.
            # PID isolation additionally kills every descendant on harness exit.
            (sleep 10; if kill -0 "$pid" 2>/dev/null; then
                echo "ERROR: fixture process $pid did not stop gracefully" >&2
                kill -KILL "$pid" 2>/dev/null || :
            fi) &
            watchdog=$!
            if wait "$pid"; then :; else status=1; fi
            kill "$watchdog" 2>/dev/null || :
            wait "$watchdog" 2>/dev/null || :
        fi
    done
    if [ "${KEEP_FIXTURES:-0}" = 1 ]; then echo "fixtures: $base" >&2; else rm -rf "$base"; fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir -m 700 "$base/pam"
mkdir -m 1777 "$base/reports"
printf 'not for the application\n' > "$base/unrelated-secret"
cp "$4" "$base/pam-seat.so"
cp "$5" "$base/entry.py"
cp "$7" "$base/native-client"
chmod 755 "$base/native-client"
for service in seat-test seat-optional; do
    printf 'auth required %s/pam-seat.so\naccount required %s/pam-seat.so\n' "$base" "$base" > "$base/pam/$service"
done
printf 'session required %s/pam-seat.so\n' "$base" >> "$base/pam/seat-test"
printf 'session optional %s/pam-seat.so\nsession required pam_permit.so\n' "$base" >> "$base/pam/seat-optional"
# Minimal private accounts, never copies or edits of operator configuration.
printf 'root:x:0:0:fixture:/root:/bin/sh\nnobody:x:65534:65534:fixture:/nonexistent:/bin/sh\n' > "$base/passwd"
printf 'root:x:0:\nnobody:x:65534:\n' > "$base/group"
mount --bind "$base/passwd" /etc/passwd
mount --bind "$base/group" /etc/group
mount --bind "$base/pam" /etc/pam.d
mount -t tmpfs -o mode=755 tmpfs /run
mkdir -p /run/seat-contextd/manifest /run/seat-deviced
chmod 700 /run/seat-deviced
mkdir /run/greetd-device-fixture
chmod 755 /run/greetd-device-fixture
: > /run/greetd-device-fixture/node-a
: > /run/greetd-device-fixture/node-b
chmod 600 /run/greetd-device-fixture/node-a /run/greetd-device-fixture/node-b
printf 'seat-test\tnode-a\nseat-other\tnode-b\n' > /run/greetd-device-fixture/inventory
printf '/run/seat-deviced/control.sock\n' > /run/seat-contextd/manifest/seat-deviced
address="unix:abstract=greetd-pam-bus-$$"
printf '%s\n' '<busconfig>' "<listen>$address</listen>" '<auth>EXTERNAL</auth>' \
    '<policy context="default"><allow user="*"/><allow send_destination="*"/><allow receive_sender="*"/><allow own="*"/></policy>' \
    '</busconfig>' > "$base/bus.conf"
dbus-daemon --config-file="$base/bus.conf" --nofork > "$base/bus.log" 2>&1 &
bus_pid=$!
export DBUS_SYSTEM_BUS_ADDRESS="$address"
"$3" --control-socket /run/seat-deviced/control.sock --fixture-root /run/greetd-device-fixture > "$base/daemon-b.log" 2>&1 &
daemon_b=$!
# No claimed VTs and no device discovery in either process.
"$2" --manifest-directory /run/seat-contextd/manifest --lock-file /run/seat-contextd.lock \
    --bus-address "$address" > "$base/daemon-a.log" 2>&1 &
daemon_a=$!
export GREETD_TEST_DAEMON_PID="$daemon_a"
if ! python3 "$6" "$base" "$1" "$base/entry.py" "$base/native-client"; then
    python3 - "$base" <<'PY'
from pathlib import Path
import sys
for path in sorted(Path(sys.argv[1]).glob('*.log')) + sorted(Path(sys.argv[1]).glob('*.stderr')):
    print(f'--- {path.name} ---', file=sys.stderr)
    print(path.read_text(errors='replace'), file=sys.stderr)
PY
    exit 1
fi
