"""Conservative selection for ordinary local Nim imports.

This is a source index, not a second Nim compiler. Unknown edges keep the
corresponding tests in the run. Additions/deletions can change resolution.
"""
from collections import defaultdict
from pathlib import Path
import re
import subprocess


def git_changes(root, base, cache):
    def fields(*argv):
        p = subprocess.run(["git", "-C", root, *argv], capture_output=True)
        if p.returncode:
            raise ValueError(p.stderr.decode(errors="replace").strip())
        return p.stdout.decode(errors="surrogateescape").split("\0")[:-1]

    # The index and the working tree are compared together against the base.
    names = fields("diff", "--relative", "--name-status", "-z", "--no-renames",
                   "--end-of-options", base, "--", ".")
    changed = {root / f: status for status, f in zip(names[::2], names[1::2])}
    for f in fields("ls-files", "--others", "--exclude-standard", "-z", "--", "."):
        changed[root / f] = "A"
    return {p.resolve(): status for p, status in changed.items()
            if not p.resolve().is_relative_to(cache)}


def split_specs(text):
    # Brackets group module names in imports like std/[tables, options].
    depth, start = 0, 0
    for i, c in enumerate(text):
        if c == "[":
            depth += 1
        elif c == "]":
            depth -= 1
        elif c == "," and depth == 0:
            yield text[start:i].strip()
            start = i + 1
    yield text[start:].strip()


def modules(spec):
    for item in split_specs(spec):
        group = re.fullmatch(r'([\w./]+)\s*/\s*\[([^\]]+)\]', item)
        if group:
            for mod in modules(group[2]):
                yield group[1] + "/" + mod if mod else None
            continue
        item = re.split(r"\s+(?:as|except)\s+", item)[0].strip()
        if item.startswith('"') and item.endswith('"'):
            item = item[1:-1]
        if re.fullmatch(r"[\w./]+", item):
            yield item
        else:
            yield None


def config_files(root, path):
    files = [path.with_suffix(s) for s in (".nims", ".nim.cfg", ".nimcfg")]
    p = path.parent
    while p.is_relative_to(root):
        files.extend([p / "nim.cfg", p / "config.nims"])
        if p == root:
            break
        p = p.parent
    return [f for f in files if f.is_file()]


class Graph:
    # Listed modules can use the script surface in the pure VM worker.
    # Project code still explicitly opts in. An unknown system module
    # chooses native, even when its import is behind a `when` guard.
    pure_std = {"macros", "strutils", "sequtils", "tables", "sets", "algorithm",
                "options", "math", "bitops", "hashes", "assertions", "sugar",
                "strformat", "typetraits", "json", "unicode", "parseutils"}
    native = re.compile(
        r"\b(importc|importcpp|exportc|dynlib|cdecl|asm|method|ptr|pointer|alloc\w*|"
        r"dealloc|readfile|writefile|open|staticexec|execshellcmd|gorge\w*|"
        r"createthread|thread\w*|async\w*|nimvm|nimscript|emit|passc|passl)\b", re.I)
    dynamic = re.compile(
        r"\b(parsestmt|nnkimportstmt|nnkincludestmt|staticread|slurp|readfile|"
        r"staticexec|gorge\w*|compile|link|walkdir\w*|fileexists)\b", re.I)

    def __init__(self, root, paths):
        self.root, self.paths = root, paths
        self.reverse = defaultdict(set)
        self.seen = set()
        self.uncertain = set()
        self.requires_native = set()
        self.external_c = set()
        self.dsl = set()
        self.main_only = set()

    def scan(self, path):
        if path in self.seen:
            return
        self.seen.add(path)
        source = path.read_text()
        if self.dynamic.search(source) or "#[" in source or '"""' in source:
            self.uncertain.add(path)
        # A single newLit macro emits only a literal. For arbitrary macro
        # expansion there may be dependencies invisible to a source scan.
        for macro in re.findall(r"(?m)^\s*macro\s+.*$", source):
            if not re.search(r"=\s*newLit\([^()]*\)\s*$", macro):
                self.uncertain.add(path)
        if self.native.search(source):
            self.requires_native.add(path)
        if re.search(r"\b(?:compile|passC|passL|link)\s*:|\bheader\s*:\s*(?!\s*\"<)", source):
            self.external_c.add(path)
            self.uncertain.add(path)
        if re.search(r"\bisMainModule\b", source):
            self.main_only.add(path)
        for raw in source.splitlines():
            line = raw.split("#", 1)[0].strip()
            if not re.search(r"\b(?:from|include|import)\b", line):
                continue
            m = re.fullmatch(r"(import|include)\s+(.+)", line)
            from_spec = re.fullmatch(r"from\s+(.+?)\s+import\s+.+", line)
            if not (m or from_spec):
                self.uncertain.add(path)
                self.requires_native.add(path)
                continue
            spec = m[2] if m else from_spec[1]
            for name in modules(spec):
                if not name:
                    self.uncertain.add(path)
                    self.requires_native.add(path)
                    continue
                if name in {"nimtest", "nimtest/unittest", "nimtest/core"}:
                    self.dsl.add(path)
                    continue
                if name.startswith("std/"):
                    if name[4:] not in self.pure_std:
                        self.requires_native.add(path)
                    continue
                filename = name if name.endswith(".nim") else name + ".nim"
                candidates = {(p / filename).resolve() for p in [path.parent, *self.paths]
                              if (p / filename).is_file()}
                if len(candidates) != 1:
                    self.uncertain.add(path)
                    self.requires_native.add(path)
                for dep in candidates:
                    if not dep.is_relative_to(self.root):
                        self.uncertain.add(path)
                        self.requires_native.add(path)
                        continue
                    self.reverse[dep].add(path)
                    self.scan(dep)

    def dependents(self, seeds):
        found, todo = set(seeds), list(seeds)
        while todo:
            for path in self.reverse[todo.pop()] - found:
                found.add(path)
                todo.append(path)
        return found

    def affected(self, changes):
        if not changes:
            return set()
        if any(status != "M" or path.suffix != ".nim" or not path.exists()
               for path, status in changes.items()):
            return self.seen
        return self.dependents(self.uncertain | set(changes))
