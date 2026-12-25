#!/usr/bin/env python3
"""Differential test suite: `nim c` (oracle) vs `nim cranelift` AOT vs `nim cranelift --clifMode:jit`."""
import argparse
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

TESTS = [
    "t01_hello.nim",
    "t02_arith_overflow.nim",
    "t03_control_flow.nim",
    "t04_structs_tuples_arrays.nim",
    "t05_strings_seqs_orc.nim",
    "t06_closures_hof.nim",
    "t07_sets_enums.nim",
    "t08_refs_inheritance_methods.nim",
    "t09_exceptions_goto.nim",
    "t10_c_interop_shims.nim",
    "t11_stdlib_core.nim",
    "t12_med_app_json.nim",
]


def run_cmd(cmd, cwd=None, timeout=90):
    t0 = time.perf_counter()
    p = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, timeout=timeout)
    ms = int((time.perf_counter() - t0) * 1000)
    return p.returncode, p.stdout, p.stderr, ms


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--nim", required=True, help="Path to Cranelift-enabled nim compiler binary")
    ap.add_argument("--oracle-nim", default=None, help="Path to oracle nim compiler (defaults to --nim)")
    ap.add_argument("--suite-dir", default=str(Path(__file__).resolve().parent), help="Directory containing t01..t12")
    ap.add_argument("--work-dir", default="/tmp/clif_diff_run", help="Scratch directory for caches and binaries")
    ap.add_argument("--verify", action="store_true", default=True, help="Pass --clifVerify:on")
    ap.add_argument("--no-verify", dest="verify", action="store_false")
    ap.add_argument("--extra-flag", action="append", default=[], help="Extra flag passed to nim (e.g. -d:release)")
    ap.add_argument("--only", default=None, help="Comma-separated test prefix filter")
    args = ap.parse_args()

    oracle_nim = args.oracle_nim or args.nim
    suite_dir = Path(args.suite_dir).resolve()
    work_dir = Path(args.work_dir).resolve()
    work_dir.mkdir(parents=True, exist_ok=True)

    selected = TESTS
    if args.only:
        prefixes = [s.strip() for s in args.only.split(",") if s.strip()]
        selected = [t for t in TESTS if any(t.startswith(p) for p in prefixes)]

    verify_flag = "--clifVerify:on" if args.verify else "--clifVerify:off"
    rows = []
    failures = []
    aot_pass = 0
    jit_pass = 0
    c_pass = 0

    for test in selected:
        stem = Path(test).stem
        src = suite_dir / test

        # 1. C oracle
        c_cache = work_dir / f"cache_c_{stem}"
        c_bin = work_dir / f"{stem}_c"
        shutil.rmtree(c_cache, ignore_errors=True)
        c_cmd = [oracle_nim, "c", "--hints:off", "--mm:orc", f"--nimcache:{c_cache}", f"-o:{c_bin}"] + args.extra_flag + [str(src)]
        c_brc, _, c_berr, c_bms = run_cmd(c_cmd)
        if c_brc != 0:
            c_rc, c_out, c_err = -999, "", c_berr
            c_status = f"BUILD_FAIL({c_brc})"
        else:
            c_rc, c_out, c_err, _ = run_cmd([str(c_bin)])
            c_status = "OK" if c_rc == 0 else f"RC({c_rc})"
            if c_rc == 0:
                c_pass += 1

        # 2. Cranelift AOT
        aot_cache = work_dir / f"cache_aot_{stem}"
        aot_bin = work_dir / f"{stem}_aot"
        shutil.rmtree(aot_cache, ignore_errors=True)
        aot_cmd = [
            args.nim, "cranelift", "--hints:off", "--mm:orc",
            verify_flag, f"--nimcache:{aot_cache}", f"-o:{aot_bin}",
        ] + args.extra_flag + [str(src)]
        aot_brc, _, aot_berr, aot_bms = run_cmd(aot_cmd)
        aot_out, aot_rerr = "", ""
        if aot_brc != 0:
            aot_status = f"BUILD_FAIL({aot_brc})"
        else:
            aot_rrc, aot_out, aot_rerr, _ = run_cmd([str(aot_bin)])
            if aot_rrc != c_rc:
                aot_status = f"RUN_FAIL(rc={aot_rrc})"
            elif aot_out != c_out:
                aot_status = "DIFF"
            else:
                aot_status = "PASS"
                aot_pass += 1

        # 3. Cranelift JIT
        jit_cache = work_dir / f"cache_jit_{stem}"
        shutil.rmtree(jit_cache, ignore_errors=True)
        jit_cmd = [
            args.nim, "cranelift", "--hints:off", "--mm:orc",
            "--clifMode:jit", verify_flag, f"--nimcache:{jit_cache}",
        ] + args.extra_flag + [str(src)]
        jit_rc, jit_out, jit_err, jit_ms = run_cmd(jit_cmd)
        if jit_rc != c_rc:
            jit_status = f"FAIL(rc={jit_rc})"
        elif jit_out != c_out:
            jit_status = "DIFF"
        else:
            jit_status = "PASS"
            jit_pass += 1

        rows.append((test, c_status, aot_status, jit_status, c_bms, aot_bms, jit_ms))
        if aot_status != "PASS" or jit_status != "PASS" or c_status != "OK":
            failures.append((test, c_status, aot_status, jit_status, c_out, aot_out, aot_berr, aot_rerr, jit_out, jit_err))

    print(f"{'Test':32s} {'C':8s} {'AOT':16s} {'JIT':16s} {'C_ms':>6s} {'AOT_ms':>7s} {'JIT_ms':>7s}")
    for test, cs, aots, jits, cms, ams, jms in rows:
        print(f"{test:32s} {cs:8s} {aots:16s} {jits:16s} {cms:6d} {ams:7d} {jms:7d}")
    n = len(selected)
    print(f"SUMMARY: C {c_pass}/{n} OK, AOT {aot_pass}/{n} PASS, JIT {jit_pass}/{n} PASS")

    for test, cs, aots, jits, c_out, aot_out, aot_berr, aot_rerr, jit_out, jit_err in failures:
        print(f"\n--- {test} (C={cs}, AOT={aots}, JIT={jits}) ---")
        print(f"  C stdout:   {c_out!r}")
        if aots != "PASS":
            if aot_berr:
                print(f"  AOT berr:   {aot_berr[-400:]}")
            print(f"  AOT stdout: {aot_out!r}")
            if aot_rerr:
                print(f"  AOT rerr:   {aot_rerr[-400:]}")
        if jits != "PASS":
            print(f"  JIT stdout: {jit_out!r}")
            if jit_err:
                print(f"  JIT err:    {jit_err[-400:]}")

    sys.exit(0 if (c_pass == n and aot_pass == n and jit_pass == n) else 1)


if __name__ == "__main__":
    main()
