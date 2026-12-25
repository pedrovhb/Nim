#!/usr/bin/env python3
"""Amdahl compilation-time & phase-breakdown benchmark: nim c (GCC) vs nim cranelift (AOT & JIT)."""
import json
import os
import re
import shutil
import statistics
import subprocess
import sys
import time
from pathlib import Path

NIM = Path("/tmp/Nim/bin/nim-clif")
NIMCLIF = Path("/tmp/Nim/bin/nimclif")
BENCH_DIR = Path("/tmp/bench_clif_final")
REPS = 5


def run_timed(cmd, cwd=None):
    t0 = time.perf_counter()
    p = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, timeout=120)
    ms = (time.perf_counter() - t0) * 1000.0
    if p.returncode != 0:
        raise RuntimeError(f"Command failed ({p.returncode}): {' '.join(map(str, cmd))}\nSTDERR:\n{p.stderr[-800:]}")
    return ms, p.stdout, p.stderr


def setup_workloads():
    BENCH_DIR.mkdir(parents=True, exist_ok=True)

    # 1. hello.nim (minimal 5-TU workload)
    (BENCH_DIR / "hello.nim").write_text('echo "hello cranelift"\n')

    # 2. med_app.nim (15-TU realistic stdlib workload, matching initial baseline)
    shutil.copy2("/home/sandbox/workspace/Nim/tests/cranelift/med_lib.nim", BENCH_DIR / "med_lib.nim")
    shutil.copy2("/home/sandbox/workspace/Nim/tests/cranelift/t12_med_app_json.nim", BENCH_DIR / "med_app.nim")

    # 3. large_app.nim (multi-module synthetic ~600 LOC workload exercising stdlib + many procs)
    for m in range(1, 5):
        lines = [
            "import std/[tables, strutils, algorithm, math, hashes, sets]",
            f"type Rec{m}* = object",
            "  id*: int",
            "  label*: string",
            "  vals*: seq[float64]",
            "  flags*: set[0..63]",
        ]
        for fn in range(1, 16):
            lines.append(f"""
proc compute_{m}_{fn}*(n: int, seed: float64): float64 =
  var acc = seed
  var tbl = initTable[string, float64]()
  var keys: seq[string] = @[]
  for i in 0 ..< n:
    let k = "k_{m}_{fn}_" & $i
    let v = float64((i * {fn + m}) mod 97) * 0.25 + seed
    tbl[k] = v
    keys.add k
  keys.sort()
  for idx, k in keys:
    if (idx and 1) == 0:
      acc += tbl[k] * 1.125
    else:
      acc -= tbl[k] * 0.5
  result = acc + float64(keys.len)
""")
        lines.append(f"""
proc runModule{m}*(n: int): float64 =
  var s = 0.0
  for k in 0 ..< 1:
    s += compute_{m}_1(n, 1.0)
    s += compute_{m}_2(n, 2.0)
    s += compute_{m}_3(n, 3.0)
    s += compute_{m}_4(n, 4.0)
    s += compute_{m}_5(n, 5.0)
    s += compute_{m}_6(n, 6.0)
    s += compute_{m}_7(n, 7.0)
    s += compute_{m}_8(n, 8.0)
    s += compute_{m}_9(n, 9.0)
    s += compute_{m}_10(n, 10.0)
    s += compute_{m}_11(n, 11.0)
    s += compute_{m}_12(n, 12.0)
    s += compute_{m}_13(n, 13.0)
    s += compute_{m}_14(n, 14.0)
    s += compute_{m}_15(n, 15.0)
  result = s
""")
        (BENCH_DIR / f"lmod{m}.nim").write_text("\n".join(lines))

    (BENCH_DIR / "large_app.nim").write_text("""import std/[strutils, json, tables, math]
import lmod1, lmod2, lmod3, lmod4

proc main() =
  var total = 0.0
  total += runModule1(20)
  total += runModule2(20)
  total += runModule3(20)
  total += runModule4(20)
  var j = newJObject()
  j["total"] = %int(total)
  echo $j

main()
""")


def summarize(samples):
    return {
        "n": len(samples),
        "median_ms": round(statistics.median(samples), 1),
        "mean_ms": round(statistics.mean(samples), 1),
        "sd_ms": round(statistics.stdev(samples), 1) if len(samples) > 1 else 0.0,
        "min_ms": round(min(samples), 1),
        "max_ms": round(max(samples), 1),
    }


def bench_cold(src: Path, mode: str, release: bool):
    """mode in {'c', 'clif_aot', 'clif_aot_verify', 'clif_jit'}"""
    flags = ["--hints:off", "--warnings:off", "--mm:orc"]
    if release:
        flags.append("-d:release")
    samples = []
    out_val = None
    for rep in range(REPS + 1):  # 1 warmup + REPS measured
        cache = BENCH_DIR / f"cache_{src.stem}_{mode}_{'rel' if release else 'dbg'}_{rep}"
        out_bin = BENCH_DIR / f"bin_{src.stem}_{mode}_{'rel' if release else 'dbg'}"
        shutil.rmtree(cache, ignore_errors=True)
        if mode == "c":
            cmd = [str(NIM), "c"] + flags + [f"--nimcache:{cache}", f"-o:{out_bin}", str(src)]
        elif mode == "clif_aot":
            cmd = [str(NIM), "cranelift"] + flags + ["--clifVerify:off", f"--nimcache:{cache}", f"-o:{out_bin}", str(src)]
        elif mode == "clif_aot_verify":
            cmd = [str(NIM), "cranelift"] + flags + ["--clifVerify:on", f"--nimcache:{cache}", f"-o:{out_bin}", str(src)]
        elif mode == "clif_jit":
            cmd = [str(NIM), "cranelift"] + flags + ["--clifMode:jit", "--clifVerify:off", f"--nimcache:{cache}", str(src)]
        else:
            raise ValueError(mode)
        ms, stdout, _ = run_timed(cmd, cwd=BENCH_DIR)
        if rep > 0:
            samples.append(ms)
        if rep == REPS:
            if mode == "clif_jit":
                out_val = stdout.strip()
            else:
                _, ro, _ = run_timed([str(out_bin)], cwd=BENCH_DIR)
                out_val = ro.strip()
        if rep < REPS:
            shutil.rmtree(cache, ignore_errors=True)
    return summarize(samples), out_val, BENCH_DIR / f"cache_{src.stem}_{mode}_{'rel' if release else 'dbg'}_{REPS}"


def bench_warm_edit(src: Path, mode: str, release: bool):
    """Warm nimcache + 1-line edit in main module (realistic agent edit-build-test loop)."""
    flags = ["--hints:off", "--warnings:off", "--mm:orc"]
    if release:
        flags.append("-d:release")
    tmp_src = BENCH_DIR / f"warm_{src.name}"
    orig_text = src.read_text()
    cache = BENCH_DIR / f"warm_cache_{src.stem}_{mode}_{'rel' if release else 'dbg'}"
    out_bin = BENCH_DIR / f"warm_bin_{src.stem}_{mode}_{'rel' if release else 'dbg'}"
    shutil.rmtree(cache, ignore_errors=True)
    tmp_src.write_text(orig_text)

    def build_cmd():
        if mode == "c":
            return [str(NIM), "c"] + flags + [f"--nimcache:{cache}", f"-o:{out_bin}", str(tmp_src)]
        elif mode == "clif_aot":
            return [str(NIM), "cranelift"] + flags + ["--clifVerify:off", f"--nimcache:{cache}", f"-o:{out_bin}", str(tmp_src)]
        elif mode == "clif_jit":
            return [str(NIM), "cranelift"] + flags + ["--clifMode:jit", "--clifVerify:off", f"--nimcache:{cache}", str(tmp_src)]
        raise ValueError(mode)

    # Cold prime
    run_timed(build_cmd(), cwd=BENCH_DIR)
    samples = []
    for rep in range(REPS):
        # Touch main source with a 1-line semantic edit
        tmp_src.write_text(orig_text + f"\nconst warmTouch_{rep} = {rep}\n")
        ms, _, _ = run_timed(build_cmd(), cwd=BENCH_DIR)
        samples.append(ms)
    shutil.rmtree(cache, ignore_errors=True)
    return summarize(samples)


def measure_phases(src: Path, release: bool):
    """Detailed phase breakdown for C (FE+cgen vs gcc vs ld) and Cranelift (FE+IR vs nimclif vs shim vs ld)."""
    flags = ["--hints:off", "--warnings:off", "--mm:orc"]
    if release:
        flags.append("-d:release")

    # 1. C phases: --compileOnly gives FE+cgen+gcc; --genScript gives FE+cgen only!
    c_cache = BENCH_DIR / f"phase_c_{src.stem}_{'rel' if release else 'dbg'}"
    c_bin = BENCH_DIR / f"phase_c_{src.stem}_{'rel' if release else 'dbg'}_bin"
    shutil.rmtree(c_cache, ignore_errors=True)
    fe_cgen_ms, _, _ = run_timed([str(NIM), "c", "--genScript"] + flags + [f"--nimcache:{c_cache}", f"-o:{c_bin}", str(src)], cwd=BENCH_DIR)
    c_files = list(c_cache.glob("*.c"))
    shutil.rmtree(c_cache, ignore_errors=True)
    co_ms, _, _ = run_timed([str(NIM), "c", "--compileOnly"] + flags + [f"--nimcache:{c_cache}", f"-o:{c_bin}", str(src)], cwd=BENCH_DIR)
    shutil.rmtree(c_cache, ignore_errors=True)
    tot_c_ms, _, _ = run_timed([str(NIM), "c"] + flags + [f"--nimcache:{c_cache}", f"-o:{c_bin}", str(src)], cwd=BENCH_DIR)

    # 2. Cranelift phases: run full AOT build, then inspect emitted .nclf, .o, shim .o, and time nimclif --timing directly
    clif_cache = BENCH_DIR / f"phase_clif_{src.stem}_{'rel' if release else 'dbg'}"
    clif_bin = BENCH_DIR / f"phase_clif_{src.stem}_{'rel' if release else 'dbg'}_bin"
    shutil.rmtree(clif_cache, ignore_errors=True)
    tot_clif_ms, _, _ = run_timed(
        [str(NIM), "cranelift"] + flags + ["--clifVerify:off", f"--nimcache:{clif_cache}", f"-o:{clif_bin}", str(src)],
        cwd=BENCH_DIR,
    )
    nclf_files = list(clif_cache.glob("*.nclf"))
    assert len(nclf_files) == 1, f"Expected 1 .nclf in {clif_cache}, got {nclf_files}"
    nclf = nclf_files[0]
    tmp_obj = clif_cache / "timing_test.o"
    opt_args = ["--opt"] if release else []
    _, _, timing_err = run_timed(
        [str(NIMCLIF), "aot", str(nclf), "-o", str(tmp_obj)] + opt_args + ["--timing"],
        cwd=BENCH_DIR,
    )
    # Parse timing line from nimclif stderr
    m = re.search(
        r"parse_ms=([\d.]+)\s+compile_ms=([\d.]+)\s+emit_ms=([\d.]+).*?funcs=(\d+)\s+blocks=(\d+)\s+insts=(\d+)",
        timing_err,
    )
    nimclif_info = {}
    if m:
        nimclif_info = {
            "parse_ms": float(m.group(1)),
            "compile_ms": float(m.group(2)),
            "emit_ms": float(m.group(3)),
            "nimclif_total_ms": round(float(m.group(1)) + float(m.group(2)) + float(m.group(3)), 2),
            "funcs": int(m.group(4)),
            "blocks": int(m.group(5)),
            "insts": int(m.group(6)),
        }
    else:
        nimclif_info = {"raw_timing": timing_err.strip()}

    # Time JIT directly on same .nclf
    shim_sos = list(clif_cache.glob("*_clif_shim_*.so"))
    shim_cs = list(clif_cache.glob("*_clif_shim_*.c"))
    jit_so_ms = 0.0
    if shim_cs and not shim_sos:
        so_path = shim_cs[0].with_suffix(".so")
        jit_so_ms, _, _ = run_timed(["gcc", "-O1", "-fPIC", "-shared", str(shim_cs[0]), "-o", str(so_path), "-lm", "-lpthread"])
        shim_sos = [so_path]
    jit_cmd = [str(NIMCLIF), "jit", str(nclf)] + opt_args + ["--timing"]
    for so in shim_sos:
        jit_cmd += ["--load-lib", str(so)]
    _, _, jit_timing_err = run_timed(jit_cmd, cwd=BENCH_DIR)
    mj = re.search(
        r"parse_ms=([\d.]+)\s+compile_ms=([\d.]+)\s+run_ms=([\d.]+)",
        jit_timing_err,
    )
    if mj:
        nimclif_info["jit_parse_ms"] = float(mj.group(1))
        nimclif_info["jit_compile_ms"] = float(mj.group(2))
        nimclif_info["jit_run_ms"] = float(mj.group(3))
        nimclif_info["jit_total_ms"] = round(float(mj.group(1)) + float(mj.group(2)) + float(mj.group(3)), 2)

    # Time standalone gcc link of clif .o (+ shim .o)
    obj_files = [str(p) for p in clif_cache.glob("*.o") if p.name != "timing_test.o"]
    link_ms, _, _ = run_timed(["gcc"] + obj_files + ["-o", str(clif_bin) + "_relink", "-lm", "-lpthread", "-ldl"])

    # Time FE+IR emit using --compileOnly (stops after nimclif in clif mode? Let's measure FE+IR as total - nimclif - link - shim)
    shim_o_ms = 0.0
    if shim_cs:
        shim_o_ms, _, _ = run_timed(["gcc", "-O1", "-fPIC", "-c", str(shim_cs[0]), "-o", str(clif_cache / "shim_t.o")])

    return {
        "c_tu_count": len(c_files),
        "c_fe_cgen_ms": round(fe_cgen_ms, 1),
        "c_gcc_ms": round(max(0.0, co_ms - fe_cgen_ms), 1),
        "c_link_ms": round(max(0.0, tot_c_ms - co_ms), 1),
        "c_total_ms": round(tot_c_ms, 1),
        "clif_nclf_bytes": nclf.stat().st_size,
        "clif_obj_bytes": tmp_obj.stat().st_size,
        "clif_shim_c_ms": round(shim_o_ms, 1),
        "clif_link_ms": round(link_ms, 1),
        "clif_aot_total_ms": round(tot_clif_ms, 1),
        "clif_fe_ir_est_ms": round(max(0.0, tot_clif_ms - nimclif_info.get("nimclif_total_ms", 0.0) - link_ms - shim_o_ms), 1),
        "nimclif": nimclif_info,
    }


def main():
    setup_workloads()
    workloads = [
        ("hello", BENCH_DIR / "hello.nim"),
        ("med_app", BENCH_DIR / "med_app.nim"),
        ("large_app", BENCH_DIR / "large_app.nim"),
    ]

    report = {"reps": REPS, "compiler": str(NIM), "workloads": {}}

    print("=== AMDAHL COMPILATION-TIME BENCHMARK (n=5 measured reps after warmup) ===")
    for name, src in workloads:
        wres = {}
        for release in [False, True]:
            tag = "release" if release else "debug"
            c_cold, c_out, _ = bench_cold(src, "c", release)
            aot_cold, aot_out, _ = bench_cold(src, "clif_aot", release)
            aotv_cold, aotv_out, _ = bench_cold(src, "clif_aot_verify", release)
            jit_cold, jit_out, _ = bench_cold(src, "clif_jit", release)
            assert aot_out == c_out and aotv_out == c_out and jit_out == c_out, (
                f"Output mismatch on {name} {tag}: C={c_out!r} AOT={aot_out!r} JIT={jit_out!r}"
            )
            c_warm = bench_warm_edit(src, "c", release)
            aot_warm = bench_warm_edit(src, "clif_aot", release)
            jit_warm = bench_warm_edit(src, "clif_jit", release)
            phases = measure_phases(src, release)
            wres[tag] = {
                "cold": {
                    "c": c_cold,
                    "clif_aot": aot_cold,
                    "clif_aot_verify": aotv_cold,
                    "clif_jit": jit_cold,
                },
                "warm_1line_edit": {
                    "c": c_warm,
                    "clif_aot": aot_warm,
                    "clif_jit": jit_warm,
                },
                "phases": phases,
                "verified_stdout": c_out,
            }
        report["workloads"][name] = wres

    # Print clean tables
    print("\n--- COLD BUILD WALL TIME (median ms, mean ± SD, n=5) ---")
    print(f"{'Workload':18s} {'nim c (GCC)':>18s} {'clif AOT':>18s} {'clif AOT+ver':>18s} {'clif JIT(run)':>18s} {'AOT Spd':>8s} {'JIT Spd':>8s}")
    for name, _ in workloads:
        for tag in ["debug", "release"]:
            c = report["workloads"][name][tag]["cold"]
            lbl = f"{name} ({tag[:3]})"
            def fmt(d): return f"{d['median_ms']:.0f} ({d['mean_ms']:.0f}±{d['sd_ms']:.0f})"
            aot_spd = c["c"]["median_ms"] / c["clif_aot"]["median_ms"]
            jit_spd = c["c"]["median_ms"] / c["clif_jit"]["median_ms"]
            print(f"{lbl:18s} {fmt(c['c']):>18s} {fmt(c['clif_aot']):>18s} {fmt(c['clif_aot_verify']):>18s} {fmt(c['clif_jit']):>18s} {aot_spd:7.2f}x {jit_spd:7.2f}x")

    print("\n--- WARM 1-LINE EDIT REBUILD WALL TIME (median ms, mean ± SD, n=5) ---")
    print(f"{'Workload':18s} {'nim c (GCC)':>18s} {'clif AOT':>18s} {'clif JIT(run)':>18s} {'AOT Spd':>8s} {'JIT Spd':>8s}")
    for name, _ in workloads:
        for tag in ["debug", "release"]:
            w = report["workloads"][name][tag]["warm_1line_edit"]
            lbl = f"{name} ({tag[:3]})"
            def fmt(d): return f"{d['median_ms']:.0f} ({d['mean_ms']:.0f}±{d['sd_ms']:.0f})"
            aot_spd = w["c"]["median_ms"] / w["clif_aot"]["median_ms"]
            jit_spd = w["c"]["median_ms"] / w["clif_jit"]["median_ms"]
            print(f"{lbl:18s} {fmt(w['c']):>18s} {fmt(w['clif_aot']):>18s} {fmt(w['clif_jit']):>18s} {aot_spd:7.2f}x {jit_spd:7.2f}x")

    print("\n--- PHASE BREAKDOWN (ms) & IR METRICS ---")
    print(f"{'Workload':18s} {'TUs':>4s} {'C_FE':>6s} {'C_GCC':>7s} {'C_LD':>5s} | {'CL_FE':>6s} {'CL_IR':>7s} {'CL_SH':>6s} {'CL_LD':>6s} | {'Funcs':>5s} {'Insts':>7s} {'BackendSpd':>10s}")
    for name, _ in workloads:
        for tag in ["debug", "release"]:
            ph = report["workloads"][name][tag]["phases"]
            nc = ph["nimclif"]
            cl_ir = nc.get("nimclif_total_ms", 0.0)
            c_be = ph["c_gcc_ms"] + ph["c_link_ms"]
            cl_be_aot = cl_ir + ph["clif_shim_c_ms"] + ph["clif_link_ms"]
            be_spd = ph["c_gcc_ms"] / cl_ir if cl_ir > 0 else 0.0
            lbl = f"{name} ({tag[:3]})"
            print(f"{lbl:18s} {ph['c_tu_count']:4d} {ph['c_fe_cgen_ms']:6.0f} {ph['c_gcc_ms']:7.0f} {ph['c_link_ms']:5.0f} | "
                  f"{ph['clif_fe_ir_est_ms']:6.0f} {cl_ir:7.1f} {ph['clif_shim_c_ms']:6.1f} {ph['clif_link_ms']:6.1f} | "
                  f"{nc.get('funcs', 0):5d} {nc.get('insts', 0):7d} {be_spd:9.1f}x")

    # Runtime execution comparison on large_app (10 runs)
    print("\n--- RUNTIME EXECUTION CHECK (large_app, median of 10 runs, ms) ---")
    rt = {}
    for mode in ["c", "clif_aot"]:
        for release in [False, True]:
            tag = "release" if release else "debug"
            bin_path = BENCH_DIR / f"bin_large_app_{mode}_{'rel' if release else 'dbg'}"
            samps = []
            for _ in range(10):
                ms, _, _ = run_timed([str(bin_path)], cwd=BENCH_DIR)
                samps.append(ms)
            rt[f"{mode}_{tag}"] = summarize(samps)
            print(f"  {mode:10s} {tag:8s}: median={rt[f'{mode}_{tag}']['median_ms']:.1f} ms (mean={rt[f'{mode}_{tag}']['mean_ms']:.1f} ± {rt[f'{mode}_{tag}']['sd_ms']:.1f})")
    report["runtime_large_app"] = rt

    out_path = Path("/home/sandbox/workspace/Nim/tests/cranelift/bench_results.json")
    out_path.write_text(json.dumps(report, indent=2))
    print(f"\nSaved benchmark JSON to {out_path}")


if __name__ == "__main__":
    main()
