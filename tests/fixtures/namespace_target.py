"""Keep a process alive for read-only namespace inspection."""

import json
import os
import sys


def main():
    print(json.dumps({
        "pid": os.getpid(),
        "namespace": os.readlink("/proc/self/ns/pid"),
    }), flush=True)
    sys.stdin.buffer.read(1)


if __name__ == "__main__":
    main()
