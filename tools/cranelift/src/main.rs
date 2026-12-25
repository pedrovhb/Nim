//! `nimclif` CLI: AOT object compiler and in-memory JIT runner for NCLF v1 modules.

use std::env;
use std::fs;
use std::path::Path;
use std::process;
use std::time::Instant;

use nim_cranelift::aot::{AotOptions, compile_aot};
use nim_cranelift::ir::parse_nclf;
use nim_cranelift::jit::{JitOptions, run_jit};

fn usage() {
    eprintln!(
        "Usage:\n  \
         nimclif aot <in.nclf> -o <out.o> [--opt] [--verify] [--dump-clif <path>] [--timing]\n  \
         nimclif jit <in.nclf> [--load-lib <path>]... [--argv0 <name>] [--opt] [--verify] [--dump-clif <path>] [--timing] [-- <args>...]"
    );
}

fn main() {
    let args: Vec<String> = env::args().skip(1).collect();
    if args.is_empty() || args[0] == "-h" || args[0] == "--help" {
        usage();
        process::exit(if args.is_empty() { 1 } else { 0 });
    }

    let mode = args[0].as_str();
    match mode {
        "aot" => run_aot_cli(&args[1..]),
        "jit" => run_jit_cli(&args[1..]),
        other => {
            eprintln!("nimclif: unknown subcommand '{}'", other);
            usage();
            process::exit(1);
        }
    }
}

fn run_aot_cli(args: &[String]) {
    let mut in_path: Option<String> = None;
    let mut out_path: Option<String> = None;
    let mut opt_speed = false;
    let mut verify_ir = false;
    let mut dump_clif: Option<String> = None;
    let mut timing = false;

    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "-o" | "--output" => {
                i += 1;
                if i >= args.len() {
                    eprintln!("nimclif aot: missing argument after -o");
                    process::exit(1);
                }
                out_path = Some(args[i].clone());
            }
            "--opt" => opt_speed = true,
            "--verify" => verify_ir = true,
            "--timing" => timing = true,
            "--dump-clif" => {
                i += 1;
                if i >= args.len() {
                    eprintln!("nimclif aot: missing argument after --dump-clif");
                    process::exit(1);
                }
                dump_clif = Some(args[i].clone());
            }
            arg if arg.starts_with('-') => {
                eprintln!("nimclif aot: unknown option '{}'", arg);
                process::exit(1);
            }
            arg => {
                if in_path.is_none() {
                    in_path = Some(arg.to_string());
                } else {
                    eprintln!("nimclif aot: unexpected positional argument '{}'", arg);
                    process::exit(1);
                }
            }
        }
        i += 1;
    }

    let in_path = match in_path {
        Some(p) => p,
        None => {
            eprintln!("nimclif aot: missing input <in.nclf>");
            usage();
            process::exit(1);
        }
    };
    let out_path = match out_path {
        Some(p) => p,
        None => {
            eprintln!("nimclif aot: missing -o <out.o>");
            usage();
            process::exit(1);
        }
    };

    let bytes = match fs::read(&in_path) {
        Ok(b) => b,
        Err(e) => {
            eprintln!("nimclif aot: failed to read '{}': {}", in_path, e);
            process::exit(1);
        }
    };

    let t_parse = Instant::now();
    let ir = match parse_nclf(&bytes) {
        Ok(m) => m,
        Err(e) => {
            eprintln!("nimclif aot: parse error in '{}': {}", in_path, e);
            process::exit(1);
        }
    };
    let parse_ms = t_parse.elapsed().as_secs_f64() * 1000.0;

    let module_name = Path::new(&in_path)
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("nim_module")
        .to_string();

    let out = match compile_aot(
        &ir,
        &AotOptions {
            module_name,
            opt_speed,
            verify_ir,
            dump_clif: dump_clif.is_some(),
        },
    ) {
        Ok(o) => o,
        Err(e) => {
            eprintln!("nimclif aot: compile error: {}", e);
            process::exit(1);
        }
    };

    if let Some(clif_path) = dump_clif {
        if let Err(e) = fs::write(&clif_path, &out.clif_dump) {
            eprintln!("nimclif aot: failed to write CLIF dump '{}': {}", clif_path, e);
            process::exit(1);
        }
    }

    let t_write = Instant::now();
    if let Err(e) = fs::write(&out_path, &out.object_bytes) {
        eprintln!("nimclif aot: failed to write '{}': {}", out_path, e);
        process::exit(1);
    }
    let write_ms = t_write.elapsed().as_secs_f64() * 1000.0;
    let total_emit_ms = out.emit_ms + write_ms;

    if timing {
        eprintln!(
            "parse_ms={:.3} compile_ms={:.3} emit_ms={:.3}",
            parse_ms, out.compile_ms, total_emit_ms
        );
    }
}

fn run_jit_cli(args: &[String]) {
    let mut in_path: Option<String> = None;
    let mut load_libs: Vec<String> = Vec::new();
    let mut argv0: Option<String> = None;
    let mut extra_args: Vec<String> = Vec::new();
    let mut opt_speed = false;
    let mut verify_ir = false;
    let mut dump_clif: Option<String> = None;
    let mut timing = false;

    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--" => {
                extra_args.extend_from_slice(&args[i + 1..]);
                break;
            }
            "--load-lib" => {
                i += 1;
                if i >= args.len() {
                    eprintln!("nimclif jit: missing argument after --load-lib");
                    process::exit(1);
                }
                load_libs.push(args[i].clone());
            }
            "--argv0" => {
                i += 1;
                if i >= args.len() {
                    eprintln!("nimclif jit: missing argument after --argv0");
                    process::exit(1);
                }
                argv0 = Some(args[i].clone());
            }
            "--opt" => opt_speed = true,
            "--verify" => verify_ir = true,
            "--timing" => timing = true,
            "--dump-clif" => {
                i += 1;
                if i >= args.len() {
                    eprintln!("nimclif jit: missing argument after --dump-clif");
                    process::exit(1);
                }
                dump_clif = Some(args[i].clone());
            }
            arg if arg.starts_with('-') => {
                eprintln!("nimclif jit: unknown option '{}'", arg);
                process::exit(1);
            }
            arg => {
                if in_path.is_none() {
                    in_path = Some(arg.to_string());
                } else {
                    eprintln!("nimclif jit: unexpected positional argument '{}'", arg);
                    process::exit(1);
                }
            }
        }
        i += 1;
    }

    let in_path = match in_path {
        Some(p) => p,
        None => {
            eprintln!("nimclif jit: missing input <in.nclf>");
            usage();
            process::exit(1);
        }
    };

    let bytes = match fs::read(&in_path) {
        Ok(b) => b,
        Err(e) => {
            eprintln!("nimclif jit: failed to read '{}': {}", in_path, e);
            process::exit(1);
        }
    };

    let t_parse = Instant::now();
    let ir = match parse_nclf(&bytes) {
        Ok(m) => m,
        Err(e) => {
            eprintln!("nimclif jit: parse error in '{}': {}", in_path, e);
            process::exit(1);
        }
    };
    let parse_ms = t_parse.elapsed().as_secs_f64() * 1000.0;

    let mut program_args = Vec::with_capacity(1 + extra_args.len());
    program_args.push(argv0.unwrap_or_else(|| {
        Path::new(&in_path)
            .file_stem()
            .and_then(|s| s.to_str())
            .unwrap_or("nimclif-jit")
            .to_string()
    }));
    program_args.extend(extra_args);

    let out = match run_jit(
        &ir,
        &JitOptions {
            load_libs,
            opt_speed,
            verify_ir,
            dump_clif: dump_clif.is_some(),
            program_args,
        },
    ) {
        Ok(o) => o,
        Err(e) => {
            eprintln!("nimclif jit: execution error: {}", e);
            process::exit(1);
        }
    };

    if let Some(clif_path) = dump_clif {
        if let Err(e) = fs::write(&clif_path, &out.clif_dump) {
            eprintln!("nimclif jit: failed to write CLIF dump '{}': {}", clif_path, e);
            process::exit(1);
        }
    }

    if timing {
        eprintln!(
            "parse_ms={:.3} compile_ms={:.3} emit_ms={:.3} run_ms={:.3}",
            parse_ms, out.compile_ms, out.emit_ms, out.run_ms
        );
    }

    process::exit(out.exit_code);
}
