"""Child process boundaries for nimtest (Linux and POSIX)."""
import json
import os
import select
import signal
import subprocess
import tempfile
import time


class RunError(Exception):
    pass


def terminate_group(p):
    try:
        os.killpg(p.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    p.wait()


def command(argv, cwd, timeout, stdin=""):
    with subprocess.Popen(argv, cwd=cwd, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, start_new_session=True) as p:
        try:
            out, err = p.communicate(stdin.encode(), timeout=timeout)
        except subprocess.TimeoutExpired as e:
            terminate_group(p)
            raise RunError(f"{argv[0]} exceeded {timeout:g} seconds") from e
        except BaseException:
            terminate_group(p)
            raise
        return {"code": p.returncode, "stdout": out.decode(errors="surrogateescape"),
                "stderr": err.decode(errors="surrogateescape")}


class Resident:
    def __init__(self, executable, root, paths, timeout):
        self.argv = [executable, *paths]
        self.root = root
        self.timeout = timeout
        self.process = None
        self.serial = 0

    def read_reply(self):
        deadline = time.monotonic() + self.timeout
        while b"\n" not in self.pending:
            remaining = deadline - time.monotonic()
            stream = self.process.stdout
            if remaining <= 0 or not select.select([stream], [], [], remaining)[0]:
                raise RunError("VM request timed out")
            data = os.read(stream.fileno(), 65536)
            if not data:
                self.errors.seek(0)
                message = self.errors.read(4096).decode(errors="replace").strip()
                raise RunError(f"VM exited without a completion record ({self.process.poll()}) {message}")
            self.pending += data
        line, self.pending = self.pending.split(b"\n", 1)
        if not line.startswith(b"nimtest\t"):
            raise RunError("Unexpected VM output. Run stream-producing tests in isolation.")
        try:
            value = json.loads(line[8:])
        except ValueError as e:
            raise RunError("Malformed VM response") from e
        if not isinstance(value, dict):
            raise RunError("Invalid VM response")
        return value

    def start(self):
        if self.process is not None:
            return
        self.pending = b""
        self.errors = tempfile.TemporaryFile()
        try:
            self.process = subprocess.Popen(self.argv, cwd=self.root, stdin=subprocess.PIPE,
                                            stdout=subprocess.PIPE, stderr=self.errors,
                                            start_new_session=True)
            if self.read_reply() != {"ready": True}:
                raise RunError("VM worker did not initialize")
        except BaseException:
            self.stop(abort=True)
            self.errors.close()
            raise

    def evaluate(self, source, filename):
        self.start()
        self.serial += 1
        query = {"source": source, "file": str(filename), "id": self.serial}
        try:
            self.process.stdin.write((json.dumps(query) + "\n").encode())
            self.process.stdin.flush()
            reply = self.read_reply()
            if (reply.get("id") != self.serial or not isinstance(reply.get("stdout"), str)
                    or not isinstance(reply.get("errors"), list) or "status" not in reply):
                raise RunError("Incomplete or mismatched VM response")
            if reply.get("retire") or reply["status"] != "tsOk" or reply["errors"]:
                self.stop()
            return reply
        except BaseException:
            self.stop(abort=True)
            raise

    def stop(self, abort=False):
        p, self.process = self.process, None
        if p is None:
            return
        try:
            if abort:
                terminate_group(p)
            try:
                p.stdin.close()
            except BrokenPipeError:
                if not abort:
                    raise RunError("VM input pipe closed unexpectedly")
            try:
                p.wait(timeout=5)
            except subprocess.TimeoutExpired:
                terminate_group(p)
                if not abort:
                    raise RunError("VM shutdown timed out")
            if not abort and p.returncode:
                raise RunError(f"VM exited with status {p.returncode}")
        finally:
            p.stdout.close()
            self.errors.close()
