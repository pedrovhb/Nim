"""Run with NIM=/path/to/nim NIMTEST_HOST=/path/to/worker python3 test_runner.py."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


class RunnerTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name) / "project"
        self.root.mkdir()
        self.cmd = [sys.executable, str(Path(__file__).with_name("nimtest.py").resolve()),
                    "--root", str(self.root), "--cache", str(self.root.parent / "cache")]

    def write(self, name, text):
        file = self.root / name
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(text)
        return file

    def run_cli(self, *args, code=0):
        run = subprocess.run([*self.cmd, *args], text=True, capture_output=True, timeout=180)
        self.assertEqual(run.returncode, code, (run.stdout, run.stderr))
        return run

    def serve(self, *args):
        server = subprocess.Popen([*self.cmd, "--serve", "--quiet", *args],
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  stderr=subprocess.PIPE, text=True)

        def finish():
            server.stdin.close()
            code = server.wait(timeout=8)
            out, err = server.stdout.read(), server.stderr.read()
            server.stdout.close()
            server.stderr.close()
            self.assertEqual((code, out, err), (0, "", ""))

        self.addCleanup(finish)
        self.assertTrue(json.loads(server.stdout.readline())["ready"])
        seq = 0

        def ask(code, **extra):
            nonlocal seq
            seq += 1
            server.stdin.write(json.dumps(dict(id=seq, **extra))+"\n")
            server.stdin.flush()
            reply = json.loads(server.stdout.readline())
            self.assertEqual((reply["id"], reply["code"]), (seq, code), reply)
            if not code:
                self.assertEqual((reply["stdout"], reply["stderr"]), ("", ""))
            return reply["report"]

        return ask

    def test_shim_vm_native_and_script(self):
        source = self.write("tcase.nim", '''# nimtest: vm
import nimtest/unittest
suite "math":
  setup:
    var n = 41
  teardown:
    n = 0
  test "ok":
    proc bump(): int =
      inc n
      n
    check bump() == 42
    check:
      n == 42
      n > 0
    expect ValueError: raise newException(ValueError, "expected")
  test "bad": check n == 42
  test "skipped": skip()
  test "stops": require false
''')
        line = source.read_text().splitlines().index('  test "bad": check n == 42') + 1
        for mode in ("hybrid", "native", "script"):
            r = json.loads(self.run_cli("--mode", mode, "--json", "tcase.nim", code=1).stdout)
            self.assertEqual([c["status"] for c in r["cases"]],
                             ["passed", "failed", "skipped", "failed"])
            bad = r["cases"][1]
            self.assertEqual((bad["name"],bad["line"],bad["expected"],bad["actual"]),
                             ("math/bad",line,"42","41"))
        r = self.run_cli("--filter", "math/o?", "--quiet", "tcase.nim")
        self.assertEqual((r.stdout,r.stderr),("",""))
        r = self.run_cli("--filter", "missing", "tcase.nim", code=1)
        self.assertIn("No tests selected", r.stderr)

    def test_repeated_edits_and_missing_reply(self):
        self.write("leaf.nim", "proc value*(): int = 42\n")
        self.write("mid.nim", "import leaf\nproc read*(): int = value()\n")
        self.write("t.nim", "# nimtest: vm\nimport mid\ndoAssert read() == 42\n")
        ask = self.serve("t.nim")
        self.assertEqual(ask(0)["counts"]["vm"], 1)
        for value in ("41", '"bad"'):
            self.write("leaf.nim", f"proc value*(): int = {value}\n")
            for _ in range(2):
                r = ask(1)
                self.assertEqual(r["counts"]["failed"], 1)
                self.assertEqual(r["cases"][0]["file"],"t.nim" if value=="41" else "leaf.nim")
                self.assertEqual(r["fallbacks"], [])
            self.write("leaf.nim", "proc value*(): int = 42\n")
            self.assertEqual(ask(0)["counts"]["passed"], 1)
        self.write("t.nim", "# nimtest: vm\nquit(0)\n")
        self.assertIn("completion record", ask(2)["error"])
        self.write("t.nim", "# nimtest: vm\ndoAssert 1 == 1\n")
        self.assertEqual(ask(0)["counts"]["vm"], 1)
        self.write("t.nim", "# nimtest: vm\nimport nimtest\ntest \"fails\": check 1 == 2\n")
        for _ in range(2):
            self.assertEqual(ask(1)["cases"][0]["line"], 3)
        self.write("t.nim", "# nimtest: vm\nimport nimtest\ntest \"fixed\": check 1 == 1\n")
        self.assertEqual(ask(0)["counts"]["passed"], 1)

    def test_native_fallback_shards_and_completion(self):
        self.write("ffi.nim", 'proc cabs*(n: cint): cint {.importc: "abs", header: "<stdlib.h>".}\n')
        self.write("tffi.nim", "# nimtest: vm\nimport ffi\ndoAssert cabs(-5) == 5\n")
        self.write("tio.nim", "# nimtest: vm\nimport std/os\ndoAssert fileExists(currentSourcePath())\n")
        r = json.loads(self.run_cli("--json","--shards","2","tffi.nim","tio.nim").stdout)
        self.assertEqual((r["counts"]["native"],len(r["fallbacks"])),(2,2))
        self.write("tffi.nim", "quit(0)\n")
        failure = self.run_cli("tffi.nim", code=1)
        self.assertIn("completion record", failure.stderr)
        self.write("tffi.nim", "import nimtest\ncheck false\ntest \"ignored\": check true\n")
        self.run_cli("tffi.nim", code=1)

    def test_worker_retirement_and_clean_restart(self):
        self.write("t.nim", "# nimtest: vm\nvar initialized = 41\ninc initialized\ndoAssert initialized == 42\n")
        ask = self.serve("--trace", "t.nim")
        retired = []
        for turn in range(1,258):
            report = ask(0)
            self.assertEqual(report["counts"]["vm"],1)
            if report["runs"][0]["retire"]:
                retired.append(turn)
        self.assertEqual(retired,[256])

    def test_project_config_and_original_unittest(self):
        self.write("config.nims",'switch("define", "fromProject")\n')
        self.write("tcfg.nim", "# nimtest: vm\ndoAssert defined(fromProject)\n")
        r = json.loads(self.run_cli("--json","tcfg.nim").stdout)
        self.assertEqual((r["counts"]["native"],len(r["fallbacks"])),(1,1))
        self.write("told.nim", 'import std/unittest\ntest "preserve": check 1 == 2\n')
        r = self.run_cli("told.nim",code=1)
        self.assertIn("told.nim:2",r.stderr)
        self.assertIn("Check failed",r.stderr)

    def test_exact_reject_and_isolated_exit(self):
        self.write("tbad.nim", 'let broken: int = "oops"\n')
        self.write("texit.nim", 'echo "done"\nstderr.write "diagnostic\\n"\nquit(3)\n')
        self.write("tsignal.nim", 'import std/posix\ndiscard kill(getpid(), SIGTERM)\n')
        entries = [dict(path="tbad.nim",route="reject",line=1,message="type mismatch"),
                   dict(path="texit.nim",route="isolated",exit=3,stdout="done\n",stderr="diagnostic\n"),
                   dict(path="tsignal.nim",route="isolated",exit=-15)]
        manifest = self.write("plan.json",json.dumps(entries))
        r = json.loads(self.run_cli("--manifest",manifest,"--json").stdout)
        self.assertEqual((r["counts"]["reject"], r["counts"]["isolated"]),(1,2))
        entries[0]["message"] = "unrelated diagnostic"
        entries[1]["stdout"] = "done"
        manifest.write_text(json.dumps(entries[:2]))
        r = json.loads(self.run_cli("--manifest",manifest,"--json",code=1).stdout)
        self.assertEqual(r["counts"]["failed"],2)

    def test_git_selection(self):
        def git(*args):
            return subprocess.check_output(["git","-C",self.root,*args],text=True).strip()

        self.write("leaf.nim","proc f*() = discard\n")
        self.write("mid.nim","import leaf as dep\nproc g*() = dep.f()\n")
        self.write("tests/tone.nim","from ../mid import g\ng()\n")
        self.write("tests/ttwo.nim","doAssert true\n")
        # A temporary fixture index gives git diff a real tree without any commit.
        git("init","-q")
        git("add",".")
        base = git("write-tree")
        self.write("leaf.nim","proc f*() = doAssert false\n")
        selected = self.run_cli("--list","--changed",base)
        self.assertEqual(selected.stdout,"tests/tone.nim\n")
        self.run_cli("--changed",base,code=1)
        self.write("config.nims","discard\n")
        selected = self.run_cli("--list","--changed",base)
        self.assertEqual(selected.stdout,"tests/tone.nim\ntests/ttwo.nim\n")


if __name__=="__main__":
    unittest.main()
