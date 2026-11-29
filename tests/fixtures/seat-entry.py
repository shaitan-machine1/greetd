#!/usr/bin/env python3
"""Generic trusted command: report delegation, then wait for a disposable gate."""
import json
import os
from pathlib import Path
import sys
import time

report = Path(sys.argv[1])
authority = int(os.environ['SEAT_CONTEXTD_AUTHORITY_FD'])
os.set_inheritable(authority, False)
fds = {}
for name in os.listdir('/proc/self/fd'):
    try:
        fds[name] = os.readlink('/proc/self/fd/' + name)
    except FileNotFoundError:
        pass
report.write_text(json.dumps({
    'pid': os.getpid(), 'uid': os.getuid(), 'fds': fds,
    'authority_cloexec': not os.get_inheritable(authority),
    'fixture_readable': Path(sys.argv[2]).read_bytes() == b'',
    'env': dict(os.environ),
}))
for _ in range(6000):
    if Path(str(report) + '.exit').exists():
        break
    time.sleep(0.01)
else:
    raise SystemExit('entry gate timed out')
