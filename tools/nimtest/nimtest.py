#!/usr/bin/env python3
"""Run trusted Nim tests in a persistent VM, a native batch or isolation."""
import argparse
import collections
import concurrent.futures
import fcntl
import fnmatch
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import sys

from execution import Resident, RunError, command
from selection import Graph, config_files, git_changes

HERE = Path(__file__).resolve().parent
DEFAULT = Path(os.environ.get("XDG_CACHE_HOME", Path.home() / ".cache")) / "nimtest"
ROUTES = ("vm", "script", "native", "isolated", "reject")
FIELDS = {"path", "route", "flags", "args", "stdin", "stdout", "stderr", "exit",
          "message", "line", "column", "file"}
ERROR = re.compile(r"(?m)^(.+?)\((\d+),\s*(\d+)\) Error: (.+)$")
LOCATION = re.compile(r"(?m)^\s*(?:Error:\s*)?(?:unhandled exception:\s*)?"
                      r"([^\n()]+\.nim)\((\d+),\s*(\d+)\)")


def key(*values):
    return hashlib.sha256(json.dumps(values, default=str).encode()).hexdigest()[:24]


def display(path, root):
    path = Path(path)
    return str(path.relative_to(root) if path.is_relative_to(root) else path)


def parse_file(path):
    for line in path.read_text().splitlines()[:10]:
        if line.startswith("# nimtest:"):
            value = line.split(":", 1)[1].strip()
            return json.loads(value) if value.startswith("{") else {"route": value}
    return {}


def validate(spec):
    extra = spec.keys() - FIELDS
    if extra:
        raise ValueError(f"unknown test fields {sorted(extra)}")
    route = spec["route"]
    if route not in ("vm", "native", "isolated", "reject"):
        raise ValueError(f"unknown test route {route}")
    if route == "reject" and not spec.get("message"):
        raise ValueError("reject tests require a diagnostic message")
    for name in ("flags", "args"):
        vals = spec.get(name, [])
        if not isinstance(vals, list) or not all(isinstance(v, str) for v in vals):
            raise ValueError(f"{name} must be an array of strings")
    for name in ("stdin", "stdout", "stderr", "message", "file"):
        if name in spec and not isinstance(spec[name], str):
            raise ValueError(f"{name} must be a string")
    for name in ("line", "column", "exit"):
        if name in spec and type(spec[name]) is not int:
            raise ValueError(f"{name} must be an integer")
    if route != "isolated" and any(f in spec for f in ("stdin", "stdout", "stderr", "exit", "args")):
        raise ValueError("process expectations require the isolated route")
    if route != "reject" and any(f in spec for f in ("message", "line", "column", "file")):
        raise ValueError("diagnostic expectations require the reject route")


def discover(root, paths, manifest, cache):
    if manifest is not None:
        entries = json.loads(Path(manifest).read_text())
    else:
        entries = []
        for path in paths or (["tests"] if (root / "tests").is_dir() else ["."]):
            p = (root / path).resolve()
            if p.is_dir():
                entries.extend({"path": str(x)} for x in sorted(p.rglob("t*.nim"))
                               if not x.resolve().is_relative_to(cache))
            else:
                entries.append({"path": str(p)})
    if not entries or not isinstance(entries, list):
        raise ValueError("No tests discovered")
    cases = {}
    for entry in entries:
        if not isinstance(entry, dict) or not isinstance(entry.get("path"), str):
            raise ValueError("Each manifest entry needs a path")
        p = (root / entry["path"]).resolve()
        if not p.is_file() or p.suffix != ".nim" or not p.is_relative_to(root):
            raise ValueError(f"Expected a Nim test under the project root, got {p}")
        if p in cases:
            raise ValueError(f"Duplicate test {p}")
        spec = {"route": "native", **parse_file(p), **entry}
        validate(spec)
        spec["path"] = p
        cases[p] = spec
    return cases


def outcome(path, route, status="passed", message="", line=1, **more):
    return dict(file=str(path), name=Path(path).stem, line=line, route=route,
                status=status, message=message) | more


def error_case(path, route, message, output="", root=None):
    match = ERROR.search(output)
    if match and "[AssertionDefect]" in match[4]:
        output = message = match[4]
    elif match:
        name = display(match[1], root) if root else match[1]
        return outcome(name, route, "failed", match[4], int(match[2]), column=int(match[3]))
    locs = LOCATION.findall(output)
    if locs:
        name, line, col = locs[-1]
        return outcome(display(name.strip(), root) if root else name, route, "failed",
                       message, int(line), column=int(col))
    return outcome(path, route, "failed", message)


def driver(paths, pattern, dsl):
    lines = ["import nimtest/core as ntcore"] if dsl else []
    lines.extend(f"import {json.dumps(str(p), ensure_ascii=False)} as ntcase{i}"
                 for i, p in enumerate(paths))
    lines.append("echo ntcore.runAll(" + json.dumps(pattern, ensure_ascii=False) + ")"
                 if dsl else 'echo "nt/end\\t0"')
    return "\n".join(lines) + "\n"


def decode_batch(text, paths, dsl, root, pattern, route):
    """Silent top-level test modules count once. DSL cases count individually."""
    lines = text.splitlines()
    if not lines or lines[-1] != f"nt/end\t{len(lines)-1}":
        raise RunError("Missing test completion record or unexpected output. Use isolation for stream tests.")
    records, seen = [], set()
    for line in lines[:-1]:
        fields = line.split("\t")
        if (len(fields) != 9 or fields[0] != "nt/1" or
                fields[1] not in ("passed", "failed", "skipped")):
            raise RunError("Malformed case record")
        owner, file, name, msg, expected, actual = [
            bytes.fromhex(s).decode(errors="surrogateescape") for s in fields[3:]]
        owner = Path(owner).resolve()
        if owner not in paths:
            raise RunError(f"Unexpected test registration from {owner}")
        seen.add(owner)
        case = outcome(display(file, root), route, fields[1], msg, int(fields[2]))
        case["name"] = name
        if expected or actual:
            case.update(expected=expected, actual=actual)
        records.append(case)
    for path in paths:
        if path in seen:
            continue
        if path not in dsl:
            records.append(outcome(display(path, root), route))
        elif not pattern:
            records.append(outcome(display(path, root), route, "failed", "No cases registered"))
    return records


class Runner:
    def __init__(self, args):
        self.args = args
        self.root = Path(args.root).resolve()
        if not self.root.is_dir():
            raise ValueError(f"Missing project root {self.root}")
        self.cache = (Path(args.cache) if args.cache else DEFAULT / key(self.root)).resolve()
        if self.root.is_relative_to(self.cache):
            raise ValueError("Choose a dedicated cache directory outside or beneath the project")
        self.cache.mkdir(parents=True, exist_ok=True)
        exe = shutil.which(args.nim)
        if not exe:
            raise ValueError(f"Cannot find compiler {args.nim}")
        self.nim = os.path.abspath(exe)
        self.paths = [self.root, self.root / "src", *[(self.root / p).resolve() for p in args.path]]
        self.paths = list(dict.fromkeys(p for p in self.paths if p.is_dir()))
        worker = Path(args.vm_host or DEFAULT / "worker").resolve()
        self.vm = None
        if args.mode == "hybrid" and (args.vm_host or worker.is_file()):
            self.vm = Resident(worker, self.root, [HERE, *self.paths], args.timeout)

    def directory(self, *parts):
        compiler = Path(self.nim).stat()
        directory = self.cache / key(self.root, self.nim, compiler.st_mtime_ns,
                                     os.getenv("NIMFAST_NIM"), os.getenv("NIMFAST_CC"),
                                     self.paths, parts)
        directory.mkdir(exist_ok=True)
        return directory

    def flags(self, cache, extra, jobs, generated=False):
        for option in extra:
            label = re.split("[:=]", option)[0].lower().lstrip("-").replace("_", "")
            if not option.startswith("-") or label in {
                    "", "r", "run", "out", "o", "outdir", "nimcache", "compileonly", "genscript"}:
                raise ValueError(f"Runner controls the build and execution paths, invalid flag {option}")
        flags = ["--hints:off", "--warnings:off", "--colors:off", "--mm:orc",
                 f"--nimcache:{cache}", f"--parallelBuild:{jobs}", f"--path:{HERE}"]
        flags.extend(f"--path:{p}" for p in self.paths)
        if generated:
            flags += ["--skipUserCfg", "--skipParentCfg", "--noNimblePath",
                      "-d:nimUnittestOutputLevel:PRINT_FAILURES"]
        return flags + list(extra)

    def single(self, spec):
        path, route = spec["path"], spec["route"]
        name = display(path, self.root)
        extra = self.args.flag + spec.get("flags", [])
        cache = self.directory(route, path, extra)
        flags = self.flags(cache, extra, self.args.jobs)
        if route == "reject":
            r = command([self.nim, "check", *flags, "--errorMax:1", path],
                        self.root, self.args.timeout)
            diag = r["stderr"] + r["stdout"]
            match = ERROR.search(diag)
            if (r["code"] == 1 and match and spec["message"] in match[4]
                    and Path(match[1]).name == Path(spec.get("file", name)).name
                    and ("line" not in spec or spec["line"] == int(match[2]))
                    and ("column" not in spec or spec["column"] == int(match[3]))):
                return [outcome(name, route, line=int(match[2]))], [r]
            actual = match[0] if match else diag.strip() or f"compiler exit {r['code']}"
            return [outcome(name, route, "failed", "Wrong rejection", spec.get("line", 1),
                            expected=spec["message"], actual=actual)], [r]
        exe = cache / "run"
        exe.unlink(missing_ok=True)
        if path in self.external_c:
            flags.append("--forceBuild:on")
        c = command([self.nim, "c", *flags, f"--out:{exe}", path],
                    self.root, self.args.timeout)
        if c["code"] or not exe.is_file():
            diag = c["stderr"] + c["stdout"]
            return [error_case(name, route, diag.strip() or "Compilation failed", diag, self.root)], [c]
        r = command([exe, *spec.get("args", [])], self.root, self.args.timeout, spec.get("stdin", ""))
        for field, default in (("exit", 0), ("stdout", ""), ("stderr", "")):
            actual = r["code" if field == "exit" else field]
            expected = spec.get(field, default)
            if actual != expected:
                diag = r["stderr"] if field == "exit" else ""
                result = error_case(name, route, diag.strip() or f"Unexpected {field}", diag, self.root)
                result.update(expected=expected, actual=actual)
                return [result], [c, r]
        return [outcome(name, route)], [c, r]

    def batch(self, route, paths, extra, pattern, jobs, config_dir):
        name = display(paths[0], self.root)
        dsl = self.dsl.intersection(paths)
        source = driver(paths, pattern, dsl)
        cache = self.directory(route, paths, extra, config_dir)
        main = cache / "driver.nim"
        if not main.is_file() or main.read_text() != source:
            main.write_text(source)
        runs = []
        if route == "vm":
            reply = self.vm.evaluate(source, main)
            runs.append(reply)
            if reply["status"] != "tsOk" or reply["errors"]:
                error = next(iter(reply["errors"]), {})
                message = error.get("message", reply["status"])
                result = error_case(display(error.get("file") or name, self.root),
                                    route, message, message, self.root)
                if error.get("line") and "AssertionDefect" not in message:
                    result.update(line=error["line"], column=error.get("column",0))
                return [result], runs
            text = reply["stdout"]
        else:
            flags = self.flags(cache, extra, jobs, generated=not config_dir)
            if route == "script":
                cmd = [self.nim, "e", *flags, main]
                r = command(cmd, self.root, self.args.timeout)
            else:
                exe = cache / "run"
                exe.unlink(missing_ok=True)
                if self.external_c.intersection(paths):
                    flags.append("--forceBuild:on")
                # stdin in the original directory retains its local configuration.
                cmd = [self.nim, "c", *flags, f"--out:{exe}", "-" if config_dir else main]
                c = command(cmd, config_dir or self.root, self.args.timeout, source if config_dir else "")
                runs.append(c)
                if c["code"] or not exe.is_file():
                    diag = c["stderr"] + c["stdout"]
                    return [error_case(name, route, diag.strip() or "Compilation failed",
                                       diag, self.root)], runs
                r = command([exe], self.root, self.args.timeout)
            runs.append(r)
            if r["code"] or r["stderr"]:
                diag = r["stderr"] or r["stdout"]
                return [error_case(name, route, diag.strip() or f"exit {r['code']}", diag, self.root)], runs
            text = r["stdout"]
        try:
            results = decode_batch(text, paths, dsl, self.root, pattern, route)
        except (RunError, ValueError) as error:
            results = [outcome(name, route, "failed", str(error))]
        if route == "vm" and any(r["status"] == "failed" for r in results):
            self.vm.stop()
        return results, runs

    def run(self, request):
        args = self.args
        pattern = request.get("filter", args.filter)
        paths = request.get("paths", args.paths)
        manifest = request.get("manifest", None if "paths" in request else args.manifest)
        if (not isinstance(paths, list) or not all(isinstance(p, str) for p in paths)
                or not isinstance(pattern, str) or (manifest is not None and not isinstance(manifest, str))):
            raise ValueError("Expected a list of paths and string filter and manifest")
        if "paths" in request and "manifest" in request:
            raise ValueError("Pass paths or a manifest in a request")
        specs = discover(self.root, paths, manifest, self.cache)
        graph = Graph(self.root, self.paths)
        for path in specs:
            graph.scan(path)
        self.dsl = graph.dependents(graph.dsl)
        self.external_c = graph.dependents(graph.external_c)
        unsafe = graph.dependents(graph.requires_native)
        changed = request.get("changed", args.changed)
        if changed is not None:
            if not isinstance(changed, str) or not changed:
                raise ValueError("changed must name a Git revision")
            affected = graph.affected(git_changes(self.root, changed, self.cache))
            specs = {p: s for p, s in specs.items() if p in affected}
        groups = collections.defaultdict(list)
        singles, selected, fallbacks = [], [], []
        for path, spec in specs.items():
            name = display(path, self.root)
            if pattern and path not in self.dsl and not (
                    fnmatch.fnmatchcase(path.stem, pattern) or fnmatch.fnmatchcase(name, pattern)):
                continue
            selected.append(name)
            route = spec["route"]
            extra = args.flag + spec.get("flags", [])
            configs = config_files(self.root, path)
            if route == "vm":
                reason = ("native mode" if args.mode == "native" else
                          "native configuration" if extra or configs else
                          "native capability or unresolved import" if path in unsafe else "")
                if reason:
                    route = "native"
                    fallbacks.append(dict(file=name, reason=reason))
                elif self.vm is None:
                    route = "script"
            if route in ("native", "vm", "script") and (
                    path in graph.main_only or any(p.stem.startswith(path.stem + ".")
                                                    or p.stem == path.stem for p in configs)):
                if path in self.dsl:
                    raise RunError(f"{name} requires a standalone entry or per-file config")
                route = "isolated"
                fallbacks.append(dict(file=name, reason="standalone module"))
            if route in ("isolated", "reject"):
                if route == "isolated" and path in self.dsl:
                    raise RunError(f"{name} registers cases and needs a batch driver")
                singles.append(spec | {"route":route})
            else:
                groups[route, tuple(extra), path.parent if configs else None].append(path)

        reports = []
        if not args.list:
            for (route, extra, config), files in groups.items():
                n = min(len(files), args.shards) if route == "native" else 1
                def invoke(part):
                    return self.batch(route, part, extra, pattern, max(1,args.jobs//n), config)
                if n == 1:
                    reports.append(invoke(files))
                else:
                    with concurrent.futures.ThreadPoolExecutor(n) as pool:
                        reports.extend(pool.map(invoke, [files[i::n] for i in range(n)]))
            for spec in singles:
                reports.append(self.single(spec))
        results = [r for cases, _ in reports for r in cases]
        results.sort(key=lambda x: (x["file"], x["line"], x["name"]))
        by_status = collections.Counter(x["status"] for x in results)
        by_route = collections.Counter(x["route"] for x in results)
        counts = {s:by_status[s] for s in ("passed","failed","skipped")}
        counts.update({s:by_route[s] for s in ROUTES})
        counts["total"] = len(results)
        ok = not counts["failed"] and (args.list or bool(results))
        report = dict(ok=ok, counts=counts, selected=selected, fallbacks=fallbacks, cases=results)
        if not args.list and not results:
            report["error"] = "No tests selected"
        if args.trace:
            report["runs"] = [r for _, runs in reports for r in runs]
        return report


def render(report, args):
    if args.json:
        return json.dumps(report, sort_keys=True) + "\n", ""
    if "error" in report:
        return "", report["error"] + "\n"
    if args.list:
        return "".join(name+"\n" for name in report["selected"]), ""
    lines = []
    for case in report["cases"]:
        if case["status"] != "failed":
            continue
        title = f"{case['file']}:{case['line']} {case['name']} [{case['route']}]"
        message = [s.strip() for s in case["message"].splitlines()
                   if s.strip() and not s.startswith(("nt/1\t", "nt/end\t"))]
        text = next((s for s in message if "Check failed:" in s),
                    message[-1] if message else "failed")
        lines.append(f"{title} {text}")
        if "expected" in case:
            lines.append(f"  expected {case['expected']!r}, got {case['actual']!r}")
    counts = report["counts"]
    if not args.quiet or lines:
        lines.append("{passed} passed, {failed} failed, {skipped} skipped".format(**counts))
    text = "".join(s+"\n" for s in lines)
    return (text, "") if report["ok"] else ("", text)


def arguments():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("paths", nargs="*", help="files or directories below --root")
    ap.add_argument("--root", default=".", help="project root (default current directory)")
    ap.add_argument("--manifest", help="JSON test plan with paths relative to --root")
    ap.add_argument("--mode", choices=("hybrid","native","script"), default="hybrid",
                    help="hybrid uses a VM worker when installed, script runs nim e, native batches all")
    ap.add_argument("--vm-host", default=os.environ.get("NIMTEST_HOST"), help="worker built by build.sh")
    ap.add_argument("--nim", default=os.environ.get("NIM", "nim"), help="Nim compiler or compatible wrapper")
    ap.add_argument("--cache", help="dedicated output and compiler cache directory")
    ap.add_argument("--jobs", type=int, default=8, help="parallel C compilation budget")
    ap.add_argument("--shards", type=int, default=1, help="maximum parallel native test drivers")
    ap.add_argument("--timeout", type=float, default=120, help="deadline per process or VM request, seconds")
    ap.add_argument("--path", action="append", default=[], help="additional project import path")
    ap.add_argument("--flag", action="append", default=[], help="Nim flag, e.g. --flag=-d:release (forces native)")
    ap.add_argument("--changed", metavar="BASE", help="select affected tests from git diff against BASE")
    ap.add_argument("--filter", default="", help="match case name, suite/name, or plain module with * and ?")
    ap.add_argument("--list", action="store_true", help="print selected modules without compiling")
    ap.add_argument("--serve", action="store_true", help="read JSON lines on stdin and reuse the worker")
    ap.add_argument("--trace", action="store_true", help="include raw child responses in the JSON report")
    fmt = ap.add_mutually_exclusive_group()
    fmt.add_argument("--json", action="store_true", help="write a deterministic JSON report")
    fmt.add_argument("--quiet", action="store_true", help="stay silent on success")
    args = ap.parse_args()
    if args.manifest and args.paths:
        ap.error("pass either a manifest or positional test paths")
    if min(args.jobs,args.shards,args.timeout) <= 0 or args.shards > args.jobs:
        ap.error("positive jobs, shards and timeout required, with shards <= jobs")
    return args


def main():
    args = arguments()
    try:
        runner = Runner(args)
        if args.serve and runner.vm:
            runner.vm.start()
    except (ValueError, OSError, RunError) as e:
        out,err = render(dict(ok=False,error=f"nimtest: {e}"),args)
        sys.stdout.write(out)
        sys.stderr.write(err)
        return 2
    try:
        if args.serve:
            print('{"ready":true}',flush=True)
        for line in sys.stdin if args.serve else ["{}"]:
            request = {}
            try:
                parsed = json.loads(line)
                if not isinstance(parsed,dict) or parsed.keys() - {"id","paths","manifest","filter","changed"}:
                    raise ValueError("Expected an object with id, paths, manifest, filter or changed")
                request = parsed
                with (runner.cache / "lock").open("a") as lock:
                    fcntl.flock(lock, fcntl.LOCK_EX)
                    report = runner.run(request)
                code = 0 if report["ok"] else 1
            except (ValueError, TypeError, OSError, RunError) as e:
                if runner.vm:
                    runner.vm.stop(abort=True)
                code,report = 2,dict(ok=False,error=str(e))
            out,err = render(report,args)
            if not args.serve:
                sys.stdout.write(out)
                sys.stderr.write(err)
                return code
            print(json.dumps(dict(id=request.get("id"), code=code, stdout=out, stderr=err,
                                  report=report), sort_keys=True), flush=True)
    finally:
        if runner.vm:
            runner.vm.stop()
    return 0


if __name__ == "__main__":
    sys.exit(main())
