# Native seat-contextd integration

This fork keeps upstream greetd authentication, PAM workers, greeter IPC,
command execution and ordinary child supervision. An opt-in `[multiseatd]`
section selects seat-contextd for context/VT policy and seat-deviced for device
access. The configuration section retains its historical name; no Multiseatd
service or compatibility protocol is used. Without it,
upstream `[terminal]` behavior is unchanged.

## Configuration

```toml
[general]
service = "greetd"
source_profile = false
runfile = "/run/greetd-seat0-vt7.run"

[multiseatd]
seat = "seat0"
vt = 7

[default_session]
command = "/usr/bin/cage -s -- /usr/bin/without-seat -- /usr/bin/regreet"
user = "greeter"
service = "greetd-greeter"
```

`seat` and `vt` are required. VT is a positive number from 1 through 63, or
`"none"` for a non-VT context; numeric zero is not configuration syntax. For
example, an independent second controller can use seat="seat1", vt="none" and
runfile="/run/greetd-seat1.run". The VT must belong to the daemon's startup set.
Do not combine `[multiseatd]` with `[terminal]` or `--vt`; use `--config` to
select an instance's configuration. There is no `run_directory` or `--seat`.

Upstream PID-qualified `/run/greetd-<PID>.sock` paths and GREETD_SOCK routing are
retained; Cage forwards that ordinary environment to ReGreet. The fresh
`without-seat` worker strips capability descriptors and markers before ReGreet;
the greeter UI receives no raw seat authority. Its later login request still
launches a separate trusted entrypoint through greetd's own PAM host. `general.runfile` remains
an empty boot marker controlling `[initial_session]`, not a singleton/PID lock.
Use distinct runfiles for independent instances. No new ReGreet protocol or
runtime-directory discovery is needed.

## Lifecycle and PAM

See the [greeter seat contract](https://github.com/shaitan-machine1/multiseatd/blob/master/docs/greeter-seat-contract.md)
for the roles and handoff shared by display-manager integrations.

The privileged, exec'd PAM worker connects to the explicitly configured seat,
pins seat-contextd's root-owned bus owner and creates a fresh context before PAM. Trusted
XDG_SEAT and, when bound, XDG_VTNR/PAM TTY metadata are supplied to PAM. A non-VT
session has no XDG_VTNR or greetd-supplied VT TTY. Greetd does not configure,
attach, switch or reset Linux terminals in this mode.

After overall PAM success, Start opens the ACL seat service for the final PAM
UID, retains its FD in the worker, and activates the context. Only the initial
VT-backed greeter requests foreground switching.
Replacement greeters and user sessions do not steal foreground. Greeter and
desktop launches receive fresh contexts and the same authority-delivery mechanism.

On completion, cancellation or setup failure, the worker calls
`CloseContextById` while it still owns both FDs. Its checked result is sent
before PAM close; no separate ACL removal/deactivation or main-process cleanup
RPC is used. The ACL lifetime FD is not inherited by the launched command. A normal successor
requires positive completed removal. Pending, timeout, daemon owner loss, worker
death or a missing result stops that controller's normal handoff rather than
forcing takeover. Later PAM-close errors are separate from device-removal proof.
To let an uncooperative compositor be killed without losing that proof, the
seat-contextd-associated PAM host is not killed alongside its command during escalation.

Greetd has no sessiond dependency, config reader, containment/runtime check,
session ID bookkeeping or session cleanup fallback. PAM policy decides whether
a session-management module is required or optional. Optional module failure
can permit command execution if the overall stack succeeds; it does not guarantee
that a compositor works without its usual runtime directory. Worker death can
leave residual sessions/processes; greetd does not discover or sweep them.

## Authority and FD handling

The trusted configured command receives LIBSEAT_BACKEND=seat-contextd and
SEAT_CONTEXTD_AUTHORITY_FD. Unrelated nonstandard descriptors are close-on-exec;
only this capability is deliberately allowed through. Linux console standard
streams are sanitized; safe supervisor logging/PTY streams may remain. This
Linux integration uses close_range(CLOSE_RANGE_CLOEXEC), requiring Linux 5.11+.

There is no executable allowlist or mandatory wrapper. The entrypoint is trusted
and may deliberately delegate its capability to selected trusted services. The
maintained native C libseat backend retains the original authority and its
environment marker, marking the descriptor close-on-exec; its independent broker
connection is also close-on-exec. Other trusted SDKs in that same process may use
the retained authority. Launchers must explicitly strip both descriptor and marker
from ordinary applications, helpers and activation environments; CLOEXEC alone
does not remove an environment marker. Existing direct FDs and same-UID access are
not generally revoked or isolated by ACL removal.

## Validation

```sh
cargo fmt --all -- --check
cargo test --workspace --all-targets
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace --all-targets --all-features
cargo clippy --workspace --all-targets --all-features -- -D warnings
```

Run `tests/pam-bus.sh` as the normal build user, supplying:

- SEAT_CONTEXTD_TEST_BINARY: an explicit seat-contextd executable (no claimed VTs);
- SEAT_DEVICED_TEST_BINARY: an explicit seat-deviced executable built with
  `--features test-support`; the harness always selects its regular-file fixture;
- LIBSEAT_TEST_PREFIX: a native-only C libseat installation prefix with
  include/libseat.h and lib/libseat.so, built with seat-contextd enabled;
- GREETD_TEST_ROOT_RUNNER: an explicitly authorized executable accepting an
  argument vector and executing it with root credentials and UID 65534 available;
  the harness requests new private mount/network/PID namespaces and a private
  `/proc` through this runner;
- PAM headers, a C compiler, dbus-daemon, busctl, getfacl, Python and build tools.

There is no automatic sudo invocation, privilege escalation or password prompt.
Without the explicit runner the harness skips with status 77.

The harness builds unprivileged, then uses private mount/network/PID namespaces,
private PAM and `/run` mounts, minimal private account files, a private bus, the real all-seat context
and device servers, and disposable regular-file ACL fixtures. The fixture disables
udev discovery completely and rejects linked files and device nodes. It never edits host
PAM/services or uses live devices/cgroups. Namespace baselines are checked before
setup. Cleanup waits are bounded, and PID namespace exit kills remaining descendants.
Missing prerequisites return 77.
`test-support` only disables memory locking for this disposable harness; there
is no production runtime bypass. Never ship a test-support build.

Synthetic tests are not physical DRM/input/VT or authenticated graphical-login
acceptance. Those require explicit target-specific deployment and testing.
