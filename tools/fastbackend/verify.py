#!/usr/bin/env python3
"""End-to-end tests for the ordinary C path and its cache boundaries."""
from pathlib import Path
import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile


def source(value):
    return f"""#ifndef BIAS
#define BIAS 0
#endif
#ifndef TOOL
#define TOOL 0
#endif
static inline int readValue(void) {{ return {value} + BIAS + TOOL; }}
"""


def run(cmd, root, env):
    p = subprocess.run(cmd, capture_output=True, cwd=root, env=env, timeout=150)
    return dict(code=p.returncode, stdout=p.stdout.decode(), stderr=p.stderr.decode())


def expected(text=""):
    return dict(code=0, stdout=text, stderr="")


def exercise(driver, nim, profile, directory):
    project = directory/"with spaces"
    cache = directory/"object cache"
    early = project/"early path"
    late = project/"late path"
    for p in (early, late):
        p.mkdir(parents=True)
    main = project/"example.nim"
    main.write_text('proc readValue(): cint {.importc, header: "value.h".}\necho readValue()\n')
    log = directory/"events.jsonl"
    exe = directory/"test program"
    env = dict(os.environ, NIMFAST_NIM=nim, NIMFAST_CC=profile, NIMFAST_LOG=str(log))
    env.pop("NIMFAST_CACHE", None)
    opts = ["--skipUserCfg", "--skipParentCfg", "--noNimblePath", "--hints:off",
            "--warnings:off", "--colors:off", "--parallelBuild:8", "--mm:orc",
            "--cincludes:"+str(early), "--cincludes:"+str(late),
            "--nimcache:"+str(cache), "--out:"+str(exe)]
    records = []

    def check(name, value, *flags, mode="native", jobs=None, stderr=""):
        cmd = [*driver, "c", *opts, *flags, str(main)]
        compiled = run(cmd, project, env)
        event = json.loads(log.read_text().splitlines()[-1])
        row = dict(name=name, compile=compiled, event=event, expected=value, command=cmd)
        records.append(row)
        assert event["mode"] == mode, row
        if value is None:
            assert compiled["code"] != 0 and compiled["stderr"], row
        else:
            assert compiled == dict(expected(), stderr=stderr), row
            row["execute"] = run([exe], project, env)
            assert row["execute"] == expected(f"{value}\n"), row
        if jobs is not None:
            assert event["compiles"] == jobs, row
        return event

    header = late/"value.h"
    header.write_text(source(7))
    initial = check("initial", 7)
    check("warm", 7, jobs=0)
    # Ignore timestamp-only changes and regenerate damaged generated text.
    generated = cache/"@mexample.nim.c"
    generated.touch()
    check("touch C", 7, jobs=0)
    generated.write_text("not C\n")
    check("damaged C", 7, jobs=0)
    old = header.stat()
    header.write_text(source(8))
    os.utime(header, ns=(old.st_atime_ns, old.st_mtime_ns))
    check("header content, same mtime", 8, jobs=1)
    header.write_text(source(7))
    check("recover old header version", 7, jobs=0)
    front = early/"value.h"
    front.write_text(source(9))
    check("add earlier header", 9)
    front.unlink()
    check("remove earlier header", 7, jobs=0)
    check("changed command", 12, "--passC:-DBIAS=5")
    check("recover old flags", 7, jobs=0)
    check("force bypass", 7, "--forceBuild:on", jobs=initial["total"])
    header.write_text("#error required_failure\n")
    for i in (1, 2):
        event = check(f"broken header {i}", None)
        assert event["compiles"] >= 1
        assert "required_failure" in records[-1]["compile"]["stderr"]
    header.write_text(source(7))
    check("recover from failed C build", 7, jobs=0)

    store = cache/".nimfast/store"
    hits = [p for p in (store/"records").glob("*/*.json")
            if str(header) in dict(json.loads(p.read_text())["headers"])]
    assert hits
    # Damage every candidate for this C source, leaving unrelated TUs intact.
    for candidate in hits:
        obj = store/"objects"/(json.loads(candidate.read_text())["object"]+".o")
        obj.write_bytes(b"broken cache entry")
    check("damaged cached object", 7, jobs=1)
    for candidate in hits:
        candidate.write_text('{"broken":true}')
    check("damaged cache index", 7, jobs=1)
    exe.write_bytes(b"wrong executable")
    check("damaged executable", 7, jobs=0)
    main.write_text(main.read_text().replace("echo readValue()", "echo readValue()+1"))
    check("change source", 8, jobs=1)
    main.write_text(main.read_text().replace("echo readValue()+1", "echo readValue()"))
    check("restore prior C version", 7, jobs=0)

    # The store may reside under a search root. It must not mask newly
    # appearing includes, and a symlinked tree must take the preprocessor path.
    env["NIMFAST_CACHE"] = str(project/"shared store")
    check("shared store", 7)
    check("shared store warm", 7, jobs=0)
    front.write_text(source(10))
    check("shared store shadow", 10)
    front.unlink()
    mirror = project/"alias"
    mirror.symlink_to(late, target_is_directory=True)
    event = check("symlinked tree", 7)
    assert event["preprocessed"] == event["total"]
    check("preprocessed hit", 7, jobs=0)
    header.write_text(source(12))
    check("preprocessed edit", 12, jobs=1)
    header.write_text(source(7))
    mirror.unlink()
    del env["NIMFAST_CACHE"]

    tools = directory/"tools"
    tools.mkdir()
    real = shutil.which(profile)
    env["PATH"] = str(tools)+os.pathsep+env["PATH"]
    env["TEST_REAL_CC"] = real
    tool = tools/profile
    tool.symlink_to(real)
    check("tool symlink", 7)
    tool.unlink()
    wrapper = tools/"tool.c"
    wrapper.write_text("""#include <stdlib.h>
#include <stdio.h>
#include <unistd.h>
#include <string.h>
int main(int argc, char **argv) {
  char **args = calloc(argc + 2, sizeof(char *));
  if (!args) return 70;
  args[0] = getenv("TEST_REAL_CC");
  int extra = !strcmp(argv[1], "-c") || !strcmp(argv[1], "-E");
  if (getenv("TEST_WARNING") && !strcmp(argv[1], "-c") &&
      strstr(argv[argc-1], "@mexample.nim.c"))
    fprintf(stderr, "test warning\\n");
  if (extra) args[1] = ADD;
  for (int i = 1; i < argc; ++i) args[i+extra] = argv[i];
  execv(args[0], args);
  return 71;
}
""")
    for delta in (4, 6):
        subprocess.run(["gcc", f'-DADD="-DTOOL={delta}"', wrapper, "-o", tool], check=True)
        event = check(f"changed same-path tool {delta}", 7 + delta)
        assert event["compiles"] == event["total"]
        check(f"same tool {delta}", 7 + delta, jobs=0)
    env["TEST_WARNING"] = "1"
    check("compiler warning", 13, stderr="test warning\n")
    check("repeated compiler warning", 13, jobs=1, stderr="test warning\n")
    del env["TEST_WARNING"]
    env["PATH"] = os.environ["PATH"]
    del env["TEST_REAL_CC"]

    if profile == "clang":
        check("preprocessor forwarding", 7, "--passC:-Wp,-DBIAS=0", mode="jsonscript")
    # Foreign .compile inputs keep Nim's full JSON command semantics.
    (project/"extra.c").write_text("int external(void) { return 17; }\n")
    main.write_text('{.compile: "extra.c".}\nproc external(): cint {.importc.}\necho external()\n')
    check("foreign C source", 17, mode="jsonscript")
    (project/"extra.c").write_text("int external(void) { return 18; }\n")
    check("foreign C edit", 18, mode="jsonscript")
    main.write_text('let bad: int = "broken"\n')
    args = ["check", "--skipParentCfg", "--skipUserCfg", "--hints:off", "--colors:off",
            "--errorMax:1", "--nimcache:"+str(cache), str(main)]
    control = run([nim,*args], project, env)
    wrapper_result = run([*driver,*args], project, env)
    assert control["code"] == 1 and control == wrapper_result, (control,wrapper_result)
    records.append(dict(name="delegated check",control=control,observed=wrapper_result))
    return records


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--nim", default=os.getenv("NIMFAST_NIM","nim"))
    ap.add_argument("--driver",type=Path)
    ap.add_argument("--scratch",type=Path)
    ap.add_argument("--json",type=Path)
    ap.add_argument("--profiles",nargs="+",default=["clang","tcc"])
    args = ap.parse_args()
    driver = ([str(args.driver.resolve())] if args.driver else
              [sys.executable, str(Path(__file__).resolve().with_name("nimfast.py"))])
    data = {}
    compiler = shutil.which(args.nim)
    if not compiler:
        ap.error(f"cannot find {args.nim}")
    for profile in args.profiles:
        with tempfile.TemporaryDirectory(dir=args.scratch) as tmp:
            data[profile] = exercise(driver, str(Path(compiler).resolve()), profile, Path(tmp).resolve())
        if args.json:
            args.json.write_text(json.dumps(data,indent=2)+"\n")
        print(profile,len(data[profile]),"cache and delegation checks passed")


if __name__=="__main__":
    main()
