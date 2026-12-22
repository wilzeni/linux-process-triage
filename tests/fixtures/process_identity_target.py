"""Controlled Linux process used by integration tests."""

import ctypes
import pathlib
import sys
import threading
import time


PR_SET_NAME = 15
libc = ctypes.CDLL(None, use_errno=True)

if libc.prctl(
    PR_SET_NAME,
    ctypes.c_char_p(b"triage ) test"),
    ctypes.c_ulong(0),
    ctypes.c_ulong(0),
    ctypes.c_ulong(0),
) != 0:
    raise OSError(ctypes.get_errno(), "prctl failed")

worker_ready = threading.Event()
worker_ids = []


def worker():
    worker_ids.append(threading.get_native_id())
    worker_ready.set()
    time.sleep(120)


threading.Thread(target=worker, daemon=True).start()

if not worker_ready.wait(timeout=5):
    raise RuntimeError("Worker thread did not start")

ready_file = pathlib.Path(sys.argv[1])
temporary_file = ready_file.with_suffix(".tmp")
temporary_file.write_text(f"{worker_ids[0]}\n", encoding="ascii")
temporary_file.replace(ready_file)

time.sleep(120)
