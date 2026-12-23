"""Controlled descriptor pressure fixture for Linux integration tests."""

import errno
import os
import resource
import sys


LIMIT = 64


def main():
    _, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
    resource.setrlimit(resource.RLIMIT_NOFILE, (LIMIT, hard))
    opened = []

    try:
        print("ready", flush=True)

        for line in sys.stdin:
            command = line.strip()

            if command == "near":
                # Popen closes unrelated descriptors; 0, 1 and 2 are inherited.
                for _ in range(56):
                    opened.append(os.open("/dev/null", os.O_RDONLY))
                print("near", flush=True)
            elif command == "exhaust":
                for _ in range(LIMIT + 1):
                    try:
                        opened.append(os.open("/dev/null", os.O_RDONLY))
                    except OSError as exc:
                        if exc.errno != errno.EMFILE:
                            raise
                        print("EMFILE", flush=True)
                        break
                else:
                    raise RuntimeError("Expected EMFILE")
            elif command == "release":
                while opened:
                    os.close(opened.pop())
                print("released", flush=True)
            elif command == "sparse":
                with open("/dev/null", "rb") as target:
                    opened.append(os.dup2(target.fileno(), 63, inheritable=False))
                resource.setrlimit(resource.RLIMIT_NOFILE, (4, hard))
                print("sparse", flush=True)
            else:
                raise RuntimeError(f"Unknown command: {command}")
    finally:
        for fd in opened:
            os.close(fd)


if __name__ == "__main__":
    main()
