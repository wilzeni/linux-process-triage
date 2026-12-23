"""Controlled process-directed and thread-directed pending signals."""

import json
import os
import signal
import sys
import threading


def main():
    signal.signal(signal.SIGWINCH, signal.SIG_IGN)
    signal.signal(signal.SIGHUP, lambda *_: None)
    signal.pthread_sigmask(signal.SIG_BLOCK, {signal.SIGUSR1, signal.SIGUSR2})
    ready = threading.Event()
    release = threading.Event()
    thread_received = []

    def worker():
        ready.set()
        release.wait()
        thread_received.append(signal.sigwait({signal.SIGUSR1}).name)

    thread = threading.Thread(target=worker)
    thread.start()
    if not ready.wait(timeout=5):
        raise RuntimeError("Thread did not become ready")

    signal.pthread_kill(thread.ident, signal.SIGUSR1)
    print(json.dumps({"leader": os.getpid(), "worker": thread.native_id}), flush=True)

    sys.stdin.buffer.read(1)
    release.set()
    leader_received = signal.sigwait({signal.SIGUSR2}).name
    thread.join(timeout=5)
    if thread.is_alive():
        raise RuntimeError("Worker did not consume the signal")

    print(json.dumps({
        "leader_received": leader_received,
        "worker_received": thread_received,
    }), flush=True)
    sys.stdin.buffer.read(1)


if __name__ == "__main__":
    main()
