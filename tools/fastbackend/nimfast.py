#!/usr/bin/env python3
"""Native debug build experiment for Pedro's Nim fork. See README.md."""
from __future__ import annotations

import concurrent.futures
import fcntl
import functools
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time


PROFILES = {
    "clang": ["--cc:clang", "--passL:-fuse-ld=lld"],
    "tcc": [
        "--cc:tcc", "--tlsEmulation:on",
        "--passC:-D__atomic_load_n=atomic_load_explicit",
        "--passC:'-D__atomic_compare_exchange_n(p,e,v,w,s,f)="
        "((w)?atomic_compare_exchange_weak_explicit(p,e,v,s,f):"
        "atomic_compare_exchange_strong_explicit(p,e,v,s,f))'",
    ],
}
SCHEMA = "nimfast-v1"
JSON_VERSION = "D20260925T120000"
DELEGATE = {
    "r", "run", "compileonly", "nolinking", "genscript", "ic", "incremental",
    "app", "os", "cpu", "cc", "backend", "hotcodereloading", "hcr", "outdir",
    "genmapping", "codegenchild", "genstaticlib", "help", "version", "h", "v",
    "debugger", "gencdeps", "genfile", "dynliboverrideall", "usenimcache",
}
VOLATILE = (b"__TIME__", b"__DATE__", b"__TIMESTAMP__", b"__has_include", b".incbin")


def volatile(contents):
    return (any(token in contents for token in VOLATILE) or
            (b"#" in contents and
             re.search(rb"#\s*(?:embed|include\s*[\"<](?:/|[^\">\n]*\.\./))", contents)))


def encode(value):
    return json.dumps(value, sort_keys=True, separators=(",", ":")).encode()


def sha(data):
    return hashlib.sha256(data).hexdigest()


def file_sha(path):
    with open(path, "rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def ms(start):
    return (time.perf_counter_ns() - start) / 1e6


def log(event):
    if path := os.getenv("NIMFAST_LOG"):
        with open(path, "ab") as f:
            f.write(encode(event) + b"\n")


def delegate(nim, args, reason):
    log(dict(mode="delegated", reason=reason))
    os.execvp(nim, [nim, *args])


def parse(nim, args):
    if len(args) < 2 or args[0].lower() not in ("c", "compile"):
        delegate(nim, args, "not a native compile")
    if not sys.platform.startswith("linux") or os.uname().machine != "x86_64":
        delegate(nim, args, "host")
    opts = {}
    for arg in args[1:-1]:
        if not arg.startswith("-"):
            delegate(nim, args, "run arguments or file in option position")
        parts = re.split("[:=]", arg.lstrip("-"), maxsplit=1)
        key = parts[0].replace("_", "").lower()
        val = parts[1] if len(parts) == 2 else "on"
        if key in DELEGATE:
            delegate(nim, args, key)
        opts[key] = val
    if args[-1].startswith("-") or not args[-1].endswith(".nim"):
        delegate(nim, args, "implicit project or stdin")
    return opts


def names_digest(roots, reserved):
    """Include resolution depends on names that were absent on the last run.

    Record the mutable include trees in addition to hashing all dependencies.
    Directory symlinks or unexpectedly large trees opt the job out of reuse.
    """
    paths = []
    pending = list(roots)
    try:
        while pending:
            root = pending.pop()
            if root in reserved:
                continue
            if root.is_symlink():
                return None
            if not root.is_dir():
                paths.append(("absent", str(root)))
                continue
            with os.scandir(root) as entries:
                for entry in entries:
                    path = Path(entry.path)
                    if path in reserved:
                        continue
                    if len(paths) >= 30000 or entry.is_symlink():
                        return None
                    directory = entry.is_dir(follow_symlinks=False)
                    paths.append((directory, str(path)))
                    if directory:
                        pending.append(path)
    except OSError:
        return None
    return sha(encode(sorted(paths, key=lambda pair: pair[1])))


def split_command(text):
    # Do not change the meaning of complex shell commands. Let Nim replay those.
    if any(token in text for token in ("`", "$", "\n", "&&", "||", ">", "<", ";", "|")):
        return None
    return shlex.split(text)


def job_spec(source, command, profile):
    """Recognize the plain C path. Other inputs retain Nim's own build driver."""
    argv = split_command(command)
    if not (argv and argv[0] == profile and argv.count("-o") == 1 and
            "-c" in argv and argv[-1] == source and source.endswith(".nim.c")):
        return None
    i = argv.index("-o")
    if i != len(argv) - 3:
        return None
    roots = {Path(source).parent}
    for word in argv[1:i]:
        if word.startswith("-I") and len(word) > 2:
            roots.add(Path(word[2:]).absolute())
        elif word in ("-c", "-w", "-pthread", "-pipe", "-fno-strict-aliasing",
                      "-fno-ident", "-fwrapv", "-fPIC", "-fPIE", "-fno-omit-frame-pointer"):
            continue
        elif word.startswith(("-D", "-U", "-O", "-std=", "-ferror-limit=")):
            continue
        elif re.fullmatch(r"-W[A-Za-z0-9_=-]+", word) and word not in {"-Wp", "-Wa", "-Wl"}:
            # Forwarding options such as -Wp,-Iextra can add hidden search roots.
            continue
        else:
            return None
    return argv, roots


def plan(manifest, profile):
    link = split_command(manifest["linkcmd"])
    if not (link and link[0] == profile and link.count("-o") == 1 and
            link[link.index("-o") + 1] == manifest["outputFile"] and
            not manifest["extraCmds"]):
        return None
    jobs = []
    for source, command in manifest["compile"]:
        spec = job_spec(source, command, profile)
        if spec is None:
            return None
        jobs.append(spec)
    objects = [cmd[-2] for cmd, _ in jobs]
    # A complete --forceBuild manifest is required, including link order.
    if not objects or len(objects) != len(set(objects)) or manifest["link"] != objects:
        return None
    members = set(objects)
    if [a for a in link if a in members] != objects:
        return None
    return jobs, link


def dependency_names(dep, source):
    # Only ordinary single-target GNU Make depfiles are eligible. A parse
    # failure still permits use of the just-built object for this link.
    text = dep.read_text().replace("\\\n", " ").strip()
    if "\n" in text:
        raise ValueError("unexpected dependency rule")
    _, sep, inputs = text.partition(":")
    inputs = inputs.replace("$$", "$")
    paths = shlex.split(inputs) if "\\" in inputs else inputs.split()
    if not sep or not paths or paths[0] != source:
        raise ValueError("unexpected dependency source")
    return sorted({p if p.startswith("/") else os.path.abspath(p) for p in paths[1:]})


def atomic_write(path, data):
    path.parent.mkdir(exist_ok=True, parents=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        tmp = Path(f.name)
        f.write(data)
    try:
        os.replace(tmp, path)
    finally:
        tmp.unlink(missing_ok=True)


class Store:
    """Immutable object contents, with one small record per observed input set."""
    def __init__(self, root, profile, force, reserved):
        self.root = root
        self.root.mkdir(parents=True, exist_ok=True)
        self.force = force
        self.reserved = reserved
        tool = shutil.which(profile)
        if not tool:
            raise RuntimeError(f"missing C compiler {profile}")
        binary = Path(tool).resolve(strict=True)
        # Linux Nix tool closures have immutable built-in include directories.
        # Do not assume the same of an opaque wrapper or mutable system SDK.
        self.direct = str(binary).startswith("/nix/store/") and not any(
            os.getenv(k) for k in ("CPATH", "C_INCLUDE_PATH", "NIX_CFLAGS_COMPILE",
                                  "COMPILER_PATH", "GCC_EXEC_PREFIX", "LD_PRELOAD"))
        # mise's Python launcher adds a per-invocation recursion marker.
        environment = {k:v for k,v in os.environ.items()
                       if k not in ("_", "SHLVL", "NIMFAST_LOG", "NIMFAST_CACHE",
                                    "__MISE_SHIM_FALLBACK_CHAIN")}
        self.tool = sha(encode([SCHEMA, str(binary), file_sha(binary), os.getcwd(), environment]))

    @functools.lru_cache(maxsize=None)
    def namespace(self, roots):
        return names_digest(roots, self.reserved) if self.direct else None

    @functools.lru_cache(maxsize=None)
    def header(self, filename):
        contents = Path(filename).read_bytes()
        if not filename.startswith("/nix/store/") and volatile(contents):
            raise ValueError("volatile header")
        return sha(contents)

    def describe(self, job, names):
        argv, _ = job
        if names is None:
            # Outside an immutable compiler/SDK closure, re-evaluate include
            # resolution on each request. This still skips codegen and assembly
            # on a hit. An unsupported preprocessor gets an ordinary compile.
            cmd = [argv[0], *(a for a in argv[1:-3] if a != "-c"), "-E", argv[-1]]
            cpp = subprocess.run(cmd, capture_output=True)
            if cpp.returncode or cpp.stderr:
                return None
            names = "cpp-" + sha(cpp.stdout)
        value = sha(encode([self.tool, argv, names, file_sha(argv[-1])]))
        return ("p-" if names.startswith("cpp-") else "d-") + value

    def hit(self, key):
        if key is None or self.force:
            return None
        for path in (self.root/"records"/key).glob("*.json"):
            try:
                raw = path.read_bytes()
                if sha(raw) != path.stem:
                    continue
                rec = json.loads(raw)
                if rec["key"] != key:
                    continue
                if any(self.header(p) != expected for p, expected in rec["headers"]):
                    continue
                digest = rec["object"]
                if not re.fullmatch("[0-9a-f]{64}", digest):
                    continue
                obj = self.root/"objects"/(digest+".o")
                if file_sha(obj) == digest:
                    return obj
            except (OSError, ValueError, TypeError, KeyError):
                # Missing headers, modified/corrupt records, and missing objects
                # are misses. Only a successful fresh compile can replace them.
                continue
        return None

    def publish(self, key, job, obj, dep):
        if key is None:
            return obj
        argv, roots = job
        if volatile(Path(argv[-1]).read_bytes()):
            return obj
        try:
            headers = dependency_names(dep, argv[-1])
            if key.startswith("d-") and any(
                    not p.startswith("/nix/store/") and
                    not any(Path(p).resolve().is_relative_to(r) for r in roots) for p in headers):
                return obj
            saved = [(p,self.header(p)) for p in headers]
        except (OSError, ValueError):
            return obj
        data = obj.read_bytes()
        digest = sha(data)
        dest = self.root/"objects"/(digest+".o")
        atomic_write(dest, data)
        record = encode(dict(key=key, headers=saved, object=digest))
        atomic_write(self.root/"records"/key/(sha(record)+".json"), record)
        return dest


def execute(jobs, link, store, work, workers, event):
    start = time.perf_counter_ns()
    outputs = {}
    misses = []
    namespaces = [store.namespace(frozenset(roots)) for _,roots in jobs]
    event["preprocessed"] = namespaces.count(None)
    if event["preprocessed"]:
        with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as threads:
            keys = list(threads.map(store.describe, jobs, namespaces))
    else:
        keys = [store.describe(job, names) for job,names in zip(jobs, namespaces)]
    for index, (job, key) in enumerate(zip(jobs, keys)):
        argv, _ = job
        hit = store.hit(key)
        if hit:
            outputs[argv[-2]] = str(hit)
        else:
            misses.append((index, job, key))
    if workers != 1:
        misses.sort(key=lambda item: -Path(item[1][0][-1]).stat().st_size)
    event.update(total=len(jobs), hits=len(outputs), compiles=len(misses),
                 lookup_ms=ms(start), workers=workers)

    def build(item):
        index, job, key = item
        argv, _ = job
        obj = work/f"{index}.o"
        dep = work/f"{index}.d"
        cmd = [*argv[:-3], "-MD", "-MF", str(dep), "-o", str(obj), argv[-1]]
        proc = subprocess.run(cmd, capture_output=True)
        if proc.returncode == 0:
            if not obj.is_file():
                raise RuntimeError(f"C compiler produced no object for {argv[-1]}")
            # Cache only silent compilations. A diagnostic is part of the
            # build's observable output and must remain visible on a repeat.
            if not proc.stdout and not proc.stderr:
                obj = store.publish(key, job, obj, dep)
        return proc, argv[-2], str(obj)

    start = time.perf_counter_ns()
    failed = False
    if misses:
        with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as threads:
            for proc, target, built in threads.map(build, misses):
                sys.stdout.buffer.write(proc.stdout)
                sys.stderr.buffer.write(proc.stderr)
                if proc.returncode != 0:
                    failed = True
                else:
                    outputs[target] = built
    event["cc_ms"] = ms(start)
    if failed:
        return 1
    start = time.perf_counter_ns()
    # Keep the full link order. An output built from previous objects never
    # wins simply by having a newer timestamp than the edited sources.
    linked = subprocess.run([outputs.get(arg, arg) for arg in link])
    event["link_ms"] = ms(start)
    return 0 if linked.returncode == 0 else 1


def stamp(path):
    try:
        s = path.stat()
        return s.st_ino, s.st_mtime_ns, s.st_ctime_ns, s.st_size
    except FileNotFoundError:
        return None


def main(args):
    nim = os.getenv("NIMFAST_NIM", "nim")
    if resolved := shutil.which(nim):
        if os.path.samefile(resolved, __file__):
            raise ValueError("NIMFAST_NIM must name the underlying Nim compiler")
    opts = parse(nim, args)
    profile = os.getenv("NIMFAST_CC", "clang")
    if profile not in PROFILES:
        raise ValueError("NIMFAST_CC must be clang or tcc")
    workers = int(opts.get("parallelbuild", "0")) or len(os.sched_getaffinity(0))
    if workers < 1:
        raise ValueError("--parallelBuild must be nonnegative")
    src = Path(args[-1]).absolute()
    target = Path(opts.get("out", opts.get("o", src.stem)))
    if "nimcache" in opts:
        cache = Path(opts["nimcache"]).resolve()
    else:
        home = Path(os.getenv("XDG_CACHE_HOME", str(Path.home()/".cache")))
        cache = home/"nimfast"/sha(encode([str(src),profile]))
    cache.mkdir(parents=True, exist_ok=True)
    space = cache/".nimfast"
    space.mkdir(exist_ok=True)
    root = Path(os.getenv("NIMFAST_CACHE", str(space/"store"))).resolve()
    manifest = cache/target.with_suffix(".json").name
    event = dict(mode="native", profile=profile)
    fd = os.open(cache, os.O_RDONLY | os.O_DIRECTORY)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        previous = stamp(manifest)
        start = time.perf_counter_ns()
        codegen = [nim, args[0], *args[1:-1], *PROFILES[profile], "--compileOnly",
                   "--forceBuild:on", "--nimcache:"+str(cache), args[-1]]
        result = subprocess.run(codegen)
        event["frontend_ms"] = ms(start)
        if result.returncode:
            event["mode"] = "frontend-error"
            return 1
        if stamp(manifest) == previous:
            raise ValueError(f"no fresh compile manifest at {manifest}")
        m = json.loads(manifest.read_text())
        if m["cacheVersion"] != JSON_VERSION or Path(m["currentDir"]).resolve() != Path.cwd():
            raise ValueError("unrecognized build manifest version or directory")
        output = Path(m["outputFile"])
        if ("o" in opts or "out" in opts) and output.resolve() != target.resolve():
            raise ValueError("unexpected output in build manifest")
        output.parent.mkdir(parents=True, exist_ok=True)
        commands = plan(m, profile)
        if commands is None:
            event["mode"] = "jsonscript"
            return subprocess.run([nim, "jsonscript", *args[1:-1], *PROFILES[profile],
                                   "--nimcache:"+str(cache), args[-1]]).returncode
        # A user-supplied store may be the project root. Only the store's
        # private directories are reserved, never the entire search tree.
        reserved = {space, root/"objects", root/"records", output, output.resolve()}
        if filename := os.getenv("NIMFAST_LOG"):
            reserved.update((Path(filename).absolute(), Path(filename).resolve()))
        force = any(opts.get(k, "off").lower() not in ("off", "false", "0")
                    for k in ("f", "forcebuild"))
        store = Store(root, profile, force, reserved)
        with tempfile.TemporaryDirectory(dir=space) as tmp:
            return execute(*commands, store, Path(tmp), workers, event)
    finally:
        os.close(fd)
        log(event)


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except (OSError, RuntimeError, ValueError, TypeError, KeyError) as exc:
        sys.exit(f"nimfast: {exc}")
