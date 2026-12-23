"""Multithreaded target with distinct waits for integration tests."""

import json
import os
import socket
import sys
import threading


def main():
    with socket.socket(fileno=int(sys.argv[1])) as sock:
        pipe_worker = threading.Thread(target=lambda: os.read(0, 1))
        socket_worker = threading.Thread(target=lambda: sock.recv(1))

        pipe_worker.start()
        socket_worker.start()
        print(json.dumps({
            "leader": os.getpid(),
            "pipe": pipe_worker.native_id,
            "socket": socket_worker.native_id,
        }), flush=True)

        pipe_worker.join()
        socket_worker.join()


if __name__ == "__main__":
    main()
