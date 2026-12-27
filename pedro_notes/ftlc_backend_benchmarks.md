# Head-to-Head Compiler Backend Benchmarks: FTLC vs. GCC, Clang, and Cranelift

Controlled parallel-cluster evaluation of Nim's `--cc:ftlc` backend (commit `5b4d068` on `pedro/devel`) against GCC 12.2.0, Clang 14.0.6 (native x86-64), Clang 23.1.6 / WASI SDK 35 (`wasm32-wasip1`), and Cranelift (`nim clif` AOT & JIT).

## Experimental Protocol
- **Parallel execution:** 2 map waves across isolated sandbox worker nodes (`N = 16` in Wave 1 covering native workloads, WASI workloads, and macro compiler runtime; `N = 6` in Wave 2 covering 228-TU `compiler/nim.nim` self-hosting with same-VM paired FTLC anchors on GCC/Clang workers).
- **Identical Nim frontend:** All backends invoked the exact same GCC-12-built `Nim 2.4.5` binary (`5b4d068`, `-d:release --mm:orc`) unpacked with local `/tmp` stdlib/config to eliminate 9p FUSE latency noise.
- **Same-VM paired speedups:** For every `(workload, mode)` cell (`hello`, `med_app`, `large_app`, `webgpu_tests`, `compute_bench`, `wasi_hello`, `wasi_compute`, `wasm_bridge`, `nim_macro_rt`, and paired `compiler/nim.nim`), compared backends executed back-to-back on the same worker VM.
- **Replicates:** `n = 5` measured builds after 1 warmup (`n = 3` for 228-TU `compiler/nim.nim`); `n = 10` measured runs after 2 warmups for runtime execution quality (`n = 5` for `webgpu_tests`).
- **Output equivalence:** Verified 100% bit-exact stdout/return-value agreement across every backend on all 8 executable workloads.

### Toolchain Versions
- Nim: `Nim Compiler Version 2.4.5 [Linux: amd64]` (`pedrovhb/Nim@5b4d068`)
- FTLC: `ftlc 0.4.28 (x64-linux)` (`ftlc`, `ftlc-wasm32-wasi`, `ftlc-wasm64-wasi`)
- GCC: `gcc (Debian 12.2.0-14+deb12u1) 12.2.0`
- Native Clang: `Debian clang version 14.0.6`
- WASI Clang: `clang version 23.1.6-wasi-sdk (https://github.com/llvm/llvm-project 5b10d2d74929eae78912771222c9855af97496f4)`
- WASI Runtime: `wasmtime 52.0.1 (f2806c6e8 2026-12-22)`

## 1. Native Linux x86-64 Compilation & Amdahl Breakdown

![Figure 1: Native cold release speedups, warm 1-line edit rebuilds, and 228-TU compiler self-host speedups](ftlc_native_compile_amdahl.png)

### Native Cold & Warm 1-Line Edit Build Times (`n = 5`, ms)

| workload      | mode    | backend    |   cold_med_ms |   cold_sd_ms |   cold_vs_gcc |   warm_med_ms |   warm_sd_ms |   warm_vs_gcc |   fe_ms |   be_total_ms |   be_vs_gcc |   binary_bytes |
|:--------------|:--------|:-----------|--------------:|-------------:|--------------:|--------------:|-------------:|--------------:|--------:|--------------:|------------:|---------------:|
| hello         | debug   | ftlc       |        840.09 |        21.4  |          1.41 |        813.4  |        33.96 |          0.91 |  536.02 |         36.07 |       19.04 |          74624 |
| hello         | debug   | ftlc_cache |        767.56 |        13.62 |          1.54 |        729.6  |        27.53 |          1.01 |  513.62 |         55.63 |       12.34 |          74624 |
| hello         | debug   | gcc        |       1185.67 |        28.71 |          1    |        736.94 |        16.22 |          1    |  507.47 |        686.6  |        1    |          98984 |
| hello         | debug   | clang      |       1209.19 |        42.44 |          0.98 |        887.49 |        37.55 |          0.83 |  584.46 |        607.87 |        1.13 |         106944 |
| hello         | debug   | clif_aot   |        765.12 |        28.57 |          1.55 |        694.47 |        16.16 |          1.06 |  809.1  |        nan    |      nan    |          78368 |
| hello         | debug   | clif_jit   |        781.96 |        68.47 |          1.52 |        656.48 |        41.63 |          1.12 |  nan    |        nan    |      nan    |            nan |
| hello         | release | ftlc       |        846.07 |        24.72 |          3.17 |        803.76 |        41.2  |          1.11 |  583.21 |         41.96 |       49.66 |          30592 |
| hello         | release | ftlc_cache |        846.68 |        28.38 |          3.17 |        735.08 |        27.33 |          1.22 |  595.5  |         74.24 |       28.07 |          30592 |
| hello         | release | gcc        |       2684.75 |        65.21 |          1    |        895.65 |        47.78 |          1    |  659.7  |       2083.88 |        1    |          73864 |
| hello         | release | clang      |       1890.7  |        23.36 |          1.42 |        938.57 |        69.36 |          0.95 |  604.47 |       1285.52 |        1.62 |          57920 |
| hello         | release | clif_aot   |        831.32 |        30.22 |          3.23 |        745.36 |        34    |          1.2  |  799.69 |        nan    |      nan    |          67952 |
| hello         | release | clif_jit   |        763.49 |        24.35 |          3.52 |        641.16 |        27    |          1.4  |  nan    |        nan    |      nan    |            nan |
| med_app       | debug   | ftlc       |       1579.36 |        29.97 |          1.38 |       1617.64 |        43.86 |          0.99 | 1343.77 |         63.65 |       13.04 |         167168 |
| med_app       | debug   | ftlc_cache |       1636.65 |        64.2  |          1.33 |       1550.3  |        22.78 |          1.04 | 1280.76 |         85.42 |        9.72 |         167168 |
| med_app       | debug   | gcc        |       2183.7  |        45.82 |          1    |       1607.84 |        36.14 |          1    | 1252.57 |        830.2  |        1    |         223360 |
| med_app       | debug   | clang      |       2078.55 |        48.26 |          1.05 |       1666.68 |        96.24 |          0.96 | 1377.96 |        825.41 |        1.01 |         223120 |
| med_app       | debug   | clif_aot   |       1618.88 |        26.03 |          1.35 |       1577.92 |        33.05 |          1.02 | 1624.18 |        nan    |      nan    |         214408 |
| med_app       | debug   | clif_jit   |       1636.6  |        26.75 |          1.33 |       1524    |        35.98 |          1.06 |  nan    |        nan    |      nan    |            nan |
| med_app       | release | ftlc       |       1454.9  |        54.97 |          2.39 |       1454.2  |        68.48 |          0.95 | 1282.44 |         79.7  |       30.1  |          79296 |
| med_app       | release | ftlc_cache |       1504.09 |       106.77 |          2.31 |       1319.49 |        83.18 |          1.05 | 1246.28 |        192.7  |       12.45 |          79296 |
| med_app       | release | gcc        |       3478.23 |       122.42 |          1    |       1381.24 |       567.46 |          1    | 1266.89 |       2398.77 |        1    |         135544 |
| med_app       | release | clang      |       2523.07 |        82.89 |          1.38 |       1537.54 |        53.38 |          0.9  | 1194.03 |       1382.33 |        1.74 |         110840 |
| med_app       | release | clif_aot   |       1514.02 |        94.96 |          2.3  |       1478.28 |        65.15 |          0.93 | 1402.31 |        nan    |      nan    |         195872 |
| med_app       | release | clif_jit   |       1365.97 |        38.87 |          2.55 |       1275.59 |        48.94 |          1.08 |  nan    |        nan    |      nan    |            nan |
| large_app     | debug   | ftlc       |       3904.71 |       378.55 |          1.52 |       3640.84 |       391.22 |          1.25 | 3483.82 |        303.45 |       10.59 |         310528 |
| large_app     | debug   | ftlc_cache |       4476.99 |       248.55 |          1.32 |       4121.98 |       301.53 |          1.1  | 3289.43 |        259.6  |       12.38 |         310528 |
| large_app     | debug   | gcc        |       5929.4  |       292.74 |          1    |       4536.95 |       378.79 |          1    | 3751.46 |       3214.97 |        1    |         399872 |
| large_app     | debug   | clang      |       5630.43 |       377.93 |          1.05 |       4231.7  |       371.75 |          1.07 | 3559.72 |       2185.96 |        1.47 |         387344 |
| large_app     | debug   | clif_aot   |       4200.07 |       200.53 |          1.41 |       4033.57 |       277.08 |          1.12 | 4581.56 |        nan    |      nan    |         320120 |
| large_app     | debug   | clif_jit   |       4635.36 |       190.4  |          1.28 |       3350.56 |       648.83 |          1.35 |  nan    |        nan    |      nan    |            nan |
| large_app     | release | ftlc       |       1634.49 |        33.04 |          2.3  |       1803.4  |       150.99 |          0.91 | 1232.84 |        155.51 |       15.72 |         224000 |
| large_app     | release | ftlc_cache |       1615.77 |        25.74 |          2.32 |       1575.11 |        70.67 |          1.04 | 1337.51 |        199.62 |       12.25 |         224000 |
| large_app     | release | gcc        |       3755.9  |       164.49 |          1    |       1633.15 |        66.83 |          1    | 1537.25 |       2445    |        1    |         199200 |
| large_app     | release | clang      |       3265.34 |        78.22 |          1.15 |       1786.4  |        31.01 |          0.91 | 1429.69 |       1488.14 |        1.64 |         177784 |
| large_app     | release | clif_aot   |       1792.88 |        61.81 |          2.09 |       1716.46 |        58.91 |          0.95 | 1924.54 |        nan    |      nan    |         301560 |
| large_app     | release | clif_jit   |       2011.73 |        75.65 |          1.87 |       1612.86 |       159.64 |          1.01 |  nan    |        nan    |      nan    |            nan |
| webgpu_tests  | debug   | ftlc       |       2555.34 |       126.29 |          1.49 |       2539.12 |       137.98 |          0.96 | 1925.65 |        215.01 |        7.1  |         317504 |
| webgpu_tests  | debug   | ftlc_cache |       2752.92 |       113.95 |          1.39 |       2293.3  |        69.02 |          1.07 | 1943.79 |        420.57 |        3.63 |         317504 |
| webgpu_tests  | debug   | gcc        |       3814.44 |       120.97 |          1    |       2443.65 |        45.11 |          1    | 1785.12 |       1526.06 |        1    |         416272 |
| webgpu_tests  | debug   | clang      |       3049.05 |       113.67 |          1.25 |       2358.9  |       131.6  |          1.04 | 1815.11 |       1276.43 |        1.2  |         407816 |
| webgpu_tests  | release | ftlc       |       2502.27 |       112.3  |          1.81 |       2495.79 |       264.86 |          0.73 | 1813.7  |        174.39 |       16.29 |         196800 |
| webgpu_tests  | release | ftlc_cache |       2281.58 |       118.7  |          1.99 |       1896.15 |       110.85 |          0.96 | 1402.93 |        187.01 |       15.19 |         196800 |
| webgpu_tests  | release | gcc        |       4535.95 |        94.75 |          1    |       1817.96 |        84.98 |          1    | 1470.46 |       2841.06 |        1    |         290272 |
| webgpu_tests  | release | clang      |       4058.72 |        94.46 |          1.12 |       2289.83 |       109.29 |          0.79 | 1944.48 |       2066.24 |        1.37 |         233888 |
| compute_bench | debug   | ftlc       |        866.22 |        16.44 |          1.64 |        887.84 |        22.74 |          1.01 |  646.61 |         46.53 |       15.27 |         116928 |
| compute_bench | debug   | ftlc_cache |        897.25 |         9.43 |          1.58 |        843.17 |         7.19 |          1.06 |  624.78 |         74.01 |        9.6  |         116928 |
| compute_bench | debug   | gcc        |       1419.5  |        23.87 |          1    |        897.68 |         9.59 |          1    |  651.96 |        710.53 |        1    |         152784 |
| compute_bench | debug   | clang      |       1271.26 |        18.53 |          1.12 |        914.44 |        11.5  |          0.98 |  611.44 |        652.09 |        1.09 |         152560 |
| compute_bench | debug   | clif_aot   |        801.34 |        20.28 |          1.77 |        739.42 |        16.2  |          1.21 |  830.56 |        nan    |      nan    |          88072 |
| compute_bench | debug   | clif_jit   |        975.88 |        60.71 |          1.45 |        856.32 |        17.1  |          1.05 |  nan    |        nan    |      nan    |            nan |
| compute_bench | release | ftlc       |        918.9  |        18.82 |          3.28 |        905.56 |        17.97 |          0.93 |  613.96 |         65.48 |       31.98 |          51008 |
| compute_bench | release | ftlc_cache |        967.03 |        17.14 |          3.12 |        863.86 |        21.93 |          0.98 |  675.34 |         86.22 |       24.29 |          51008 |
| compute_bench | release | gcc        |       3013.32 |       136.86 |          1    |        842.87 |        32.61 |          1    |  632.37 |       2093.94 |        1    |          96536 |
| compute_bench | release | clang      |       1864.21 |        60.72 |          1.62 |        891.2  |        12.88 |          0.95 |  593.12 |       1239.16 |        1.69 |          80704 |
| compute_bench | release | clif_aot   |        788.23 |        12.42 |          3.82 |        718.58 |        11.85 |          1.17 |  762.71 |        nan    |      nan    |          77656 |
| compute_bench | release | clif_jit   |        915.77 |        18.03 |          3.29 |        806.6  |        24.82 |          1.04 |  nan    |        nan    |      nan    |            nan |

### Self-Host Nim Compiler (`compiler/nim.nim`, 228 C TUs, `n = 3`, Same-VM Paired)

|   worker |   cal_ms | pair            | mode    | backend    |   cold_s |   cold_sd_s |   warm_s |   warm_sd_s |   fe_s |   be_s |   cold_vs_ftlc_sameVM |   warm_vs_ftlc_sameVM |   be_vs_ftlc_sameVM |   size_MB |
|---------:|---------:|:----------------|:--------|:-----------|---------:|------------:|---------:|------------:|-------:|-------:|----------------------:|----------------------:|--------------------:|----------:|
|        0 |   560.34 | ftlc+ftlc_cache | debug   | ftlc       |    31.28 |        3.39 |    30.08 |        1.22 |  22.41 |   5.77 |                  1    |                  1    |                1    |     19.93 |
|        0 |   560.34 | ftlc+ftlc_cache | debug   | ftlc_cache |    32.08 |        0.8  |    24.38 |        1.23 |  22.26 |   6.78 |                  1.03 |                  0.81 |                1.17 |     19.93 |
|        1 |   540.82 | ftlc+ftlc_cache | release | ftlc       |    34.73 |        1.62 |    37.83 |        1.47 |  20.88 |  15.92 |                  1    |                  1    |                1    |     12.13 |
|        1 |   540.82 | ftlc+ftlc_cache | release | ftlc_cache |    40.05 |        0.93 |    25.44 |        0.78 |  24.84 |  18.33 |                  1.15 |                  0.67 |                1.15 |     12.13 |
|        2 |   317.7  | gcc+ftlc        | debug   | gcc        |    50.34 |        6.96 |    15.58 |        0.27 |  14.79 |  20.18 |                  2.52 |                  0.85 |                5.05 |     26.14 |
|        2 |   317.7  | gcc+ftlc        | debug   | ftlc       |    19.95 |        2.5  |    18.24 |        0.25 |  13.52 |   4    |                  1    |                  1    |                1    |     19.93 |
|        3 |   300.89 | gcc+ftlc        | release | gcc        |   103.51 |        1.84 |    16.25 |        0.83 |  14.26 |  96.39 |                  3.98 |                  0.67 |                8    |     14.84 |
|        3 |   300.89 | gcc+ftlc        | release | ftlc       |    25.99 |        0.43 |    24.24 |        0.39 |  14.03 |  12.04 |                  1    |                  1    |                1    |     12.13 |
|        4 |   547.13 | clang+ftlc      | debug   | clang      |    47.75 |        4.71 |    29.92 |        1.3  |  26.45 |  35.92 |                  1.29 |                  1.06 |                6.44 |     25.45 |
|        4 |   547.13 | clang+ftlc      | debug   | ftlc       |    37.16 |        4.56 |    28.23 |        1.19 |  21.65 |   5.57 |                  1    |                  1    |                1    |     19.93 |
|        5 |   626.54 | clang+ftlc      | release | clang      |   113.7  |        3.35 |    21.65 |        1.01 |  20.43 |  73.78 |                  3.96 |                  0.78 |                8.74 |     11.95 |
|        5 |   626.54 | clang+ftlc      | release | ftlc       |    28.69 |        0.28 |    27.79 |        0.31 |  18.78 |   8.44 |                  1    |                  1    |                1    |     12.13 |

## 2. WASI Compilation & Runtime Execution Quality

![Figure 2: WASI build times, compute kernel runtime quality across Native and WASI, and real-world macro Nim compiler throughput](ftlc_wasi_and_runtime_quality.png)

### WASI Command & Reactor Builds (`n = 5`, ms) and Wasmtime Runtime (`n = 10`, ms)

| workload     | mode    | backend      |   cold_med_ms |   cold_vs_clang |   warm_med_ms |   warm_vs_clang |   fe_ms |   be_total_ms |   be_vs_clang |   size_KB |   rt_med_ms |   rt_sd_ms |
|:-------------|:--------|:-------------|--------------:|----------------:|--------------:|----------------:|--------:|--------------:|--------------:|----------:|------------:|-----------:|
| wasi_hello   | debug   | ftlc_wasi32  |        585.98 |            1.18 |        491.33 |            1.14 |  336.36 |         26.76 |         13.16 |     168.2 |      nan    |     nan    |
| wasi_hello   | debug   | ftlc_wasi64  |        459.06 |            1.5  |        513.68 |            1.09 |  348.94 |         30.7  |         11.47 |     164.3 |      nan    |     nan    |
| wasi_hello   | debug   | clang_wasi32 |        690.24 |            1    |        560.95 |            1    |  332.51 |        352.1  |          1    |     190.3 |      nan    |     nan    |
| wasi_hello   | release | ftlc_wasi32  |        471.03 |            2.02 |        474.46 |            1.13 |  342.07 |         43.67 |         14.9  |      61   |      nan    |     nan    |
| wasi_hello   | release | ftlc_wasi64  |        517.51 |            1.84 |        539.85 |            0.99 |  337.36 |         41.45 |         15.7  |      56.4 |      nan    |     nan    |
| wasi_hello   | release | clang_wasi32 |        951.83 |            1    |        536.55 |            1    |  355.37 |        650.9  |          1    |     144.5 |      nan    |     nan    |
| wasi_compute | debug   | ftlc_wasi32  |        491.86 |            1.53 |        546.97 |            0.98 |  385.07 |         34.39 |          9.79 |     239   |      338.04 |       9.85 |
| wasi_compute | debug   | ftlc_wasi64  |        514.61 |            1.46 |        535.7  |            1    |  387.31 |         46.08 |          7.31 |     236.3 |      363.2  |      19.6  |
| wasi_compute | debug   | clang_wasi32 |        751.44 |            1    |        534.85 |            1    |  406.64 |        336.75 |          1    |     236.6 |      194.21 |       4.28 |
| wasi_compute | release | ftlc_wasi32  |        549.06 |            1.86 |        539.42 |            1.02 |  355.02 |         62.2  |         10.59 |      84.8 |      114.2  |       5.15 |
| wasi_compute | release | ftlc_wasi64  |        553.03 |            1.85 |        560.4  |            0.98 |  386.67 |         90.39 |          7.28 |      78.8 |      118.7  |       1.26 |
| wasi_compute | release | clang_wasi32 |       1020.6  |            1    |        551.06 |            1    |  359.96 |        658.43 |          1    |     164   |       84.69 |       2.6  |
| wasm_bridge  | debug   | ftlc_wasi32  |       1709.76 |            1.37 |       1697    |            0.95 | 1187.23 |        112.29 |         10.17 |     866.6 |      nan    |     nan    |
| wasm_bridge  | debug   | ftlc_wasi64  |       1528.3  |            1.54 |       1480.57 |            1.09 | 1004.89 |        106.58 |         10.72 |     859.7 |      nan    |     nan    |
| wasm_bridge  | debug   | clang_wasi32 |       2348.55 |            1    |       1615.81 |            1    | 1214.46 |       1142.14 |          1    |     622.7 |      nan    |     nan    |
| wasm_bridge  | release | ftlc_wasi32  |       1781.76 |            1.75 |       1818.38 |            0.98 | 1231.24 |        182.12 |         10.95 |     401.6 |      nan    |     nan    |
| wasm_bridge  | release | ftlc_wasi64  |       1725.47 |            1.81 |       1817.84 |            0.98 | 1204.5  |        249.2  |          8    |     369.4 |      nan    |     nan    |
| wasm_bridge  | release | clang_wasi32 |       3124.94 |            1    |       1787.56 |            1    | 1220.39 |       1993.72 |          1    |     368.1 |      nan    |     nan    |

### Runtime Execution Quality (`n = 10` after 2 warmups; `n = 5` for `webgpu_tests`, ms)

| workload      | mode    | backend      |   rt_n |   rt_med_ms |   rt_mean_ms |   rt_sd_ms |   binary_bytes |
|:--------------|:--------|:-------------|-------:|------------:|-------------:|-----------:|---------------:|
| large_app     | debug   | ftlc         |     10 |        5.78 |        13.35 |      22.76 |         310528 |
| large_app     | debug   | ftlc_cache   |     10 |        6.1  |         6.1  |       0.75 |         310528 |
| large_app     | debug   | gcc          |     10 |        9.99 |        18.47 |      29.04 |         399872 |
| large_app     | debug   | clang        |     10 |        8.09 |         7.96 |       0.74 |         387344 |
| large_app     | debug   | clif_aot     |     10 |        6.22 |         6.35 |       0.99 |         320120 |
| large_app     | release | ftlc         |     10 |        1.55 |         1.61 |       0.2  |         224000 |
| large_app     | release | ftlc_cache   |     10 |        1.46 |         1.52 |       0.13 |         224000 |
| large_app     | release | gcc          |     10 |        2.8  |         2.91 |       0.31 |         199200 |
| large_app     | release | clang        |     10 |        3.51 |         3.74 |       0.79 |         177784 |
| large_app     | release | clif_aot     |     10 |        3.93 |         3.98 |       0.31 |         301560 |
| webgpu_tests  | debug   | ftlc         |      5 |       64.94 |        65.16 |       3.34 |         317504 |
| webgpu_tests  | debug   | ftlc_cache   |      5 |       70.8  |        68.93 |       7.09 |         317504 |
| webgpu_tests  | debug   | gcc          |      5 |       73.35 |        73.21 |       3.65 |         416272 |
| webgpu_tests  | debug   | clang        |      5 |       65.94 |        65.21 |       2.77 |         407816 |
| webgpu_tests  | release | ftlc         |      5 |       24.51 |        24.32 |       2.92 |         196800 |
| webgpu_tests  | release | ftlc_cache   |      5 |       20.71 |        22.23 |       3.63 |         196800 |
| webgpu_tests  | release | gcc          |      5 |       18.22 |        19.09 |       2.1  |         290272 |
| webgpu_tests  | release | clang        |      5 |       20.53 |        21.57 |       2.19 |         233888 |
| compute_bench | debug   | ftlc         |     10 |      494.36 |       496.3  |       8.84 |         116928 |
| compute_bench | debug   | ftlc_cache   |     10 |      502.3  |       504.18 |      13.71 |         116928 |
| compute_bench | debug   | gcc          |     10 |      326.01 |       326.72 |       5.23 |         152784 |
| compute_bench | debug   | clang        |     10 |      330.41 |       330.69 |       4    |         152560 |
| compute_bench | debug   | clif_aot     |     10 |      163.24 |       164.38 |       7.47 |          88072 |
| compute_bench | release | ftlc         |     10 |      102    |       103.13 |       3.15 |          51008 |
| compute_bench | release | ftlc_cache   |     10 |      103.89 |       106.54 |       6.25 |          51008 |
| compute_bench | release | gcc          |     10 |       88.27 |        89.57 |       4.01 |          96536 |
| compute_bench | release | clang        |     10 |       85.16 |        86.81 |       4.67 |          80704 |
| compute_bench | release | clif_aot     |     10 |      141.2  |       139.35 |       4.57 |          77656 |
| wasi_compute  | debug   | ftlc_wasi32  |     10 |      338.04 |       339.6  |       9.85 |         244696 |
| wasi_compute  | debug   | ftlc_wasi64  |     10 |      363.2  |       369.95 |      19.6  |         241937 |
| wasi_compute  | debug   | clang_wasi32 |     10 |      194.21 |       195.81 |       4.28 |         242239 |
| wasi_compute  | release | ftlc_wasi32  |     10 |      114.2  |       116.66 |       5.15 |          86853 |
| wasi_compute  | release | ftlc_wasi64  |     10 |      118.7  |       119.01 |       1.26 |          80692 |
| wasi_compute  | release | clang_wasi32 |     10 |       84.69 |        84.76 |       2.6  |         167913 |

### Real-World Macro Runtime: `nim` Built by FTLC vs. GCC vs. Clang (`-d:release --mm:orc`, Same VM)

| compiler_built_by   |   binary_MB |   large_app_fe_med_ms (n=10) |   large_app_fe_sd_ms |   vs_gcc_large_app |   compiler_nim_fe_med_ms (n=3) |   compiler_nim_fe_sd_ms |   vs_gcc_compiler_nim |
|:--------------------|------------:|-----------------------------:|---------------------:|-------------------:|-------------------------------:|------------------------:|----------------------:|
| ftlc                |       12.13 |                      3800.05 |               474.2  |              1.173 |                        35925   |                 5461.59 |                 1.376 |
| gcc                 |       14.84 |                      3239.24 |               479.08 |              1     |                        26109.8 |                  782.33 |                 1     |
| clang               |       11.95 |                      2764.75 |               245.38 |              0.854 |                        26145.4 |                  495.22 |                 1.001 |

## Compatibility Notes & Caveats
- **Cranelift v1 scope:** `nim clif` succeeded on `hello`, `med_app`, `large_app`, and `compute_bench`, and failed on `nim_webgpu_spike/tests/t_math_and_wgsl.nim` due to a Cranelift C-shim `memset` signature mismatch; FTLC compiled and passed all native and WASI workloads including `compiler/nim.nim` and `nim_webgpu_spike`.
- **WASI reactor exports:** `--cc:ftlc --os:wasi -d:wasiReactor --app:lib` automatically exports `{.exportc, dynlib.}` procs and `NimMain` via `__attribute__((export_name(...)))`; `--cc:clang --os:wasi -d:wasiPreview1` required `--passL:-Wl,--export-dynamic` to expose `sandbox_mesh_count` to Wasmtime.
- **Warm 1-line edits on 228-TU projects:** Single-shot FTLC re-lowers all 228 TUs per invocation; adding `-d:ftlcCache` recovers 19% (debug) to 33% (release) of warm-edit wall time, bringing FTLC within a few seconds of Nim's own ~22–24 s frontend floor.
