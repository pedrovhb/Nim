//! In-memory JIT compilation and execution of NCLF v1 modules (`cranelift-jit`).

use std::ffi::{CStr, CString};
use std::time::Instant;

use cranelift_codegen::settings::{self, Configurable};
use cranelift_jit::{JITBuilder, JITModule};

use crate::compile::{CompileOptions, compile_module_with_options};
use crate::ir::{IrModule, IrType};

#[derive(Debug, Clone, Default)]
pub struct JitOptions {
    pub load_libs: Vec<String>,
    pub opt_speed: bool,
    pub verify_ir: bool,
    pub dump_clif: bool,
    pub program_args: Vec<String>,
}

#[derive(Debug, Clone)]
pub struct JitOutput {
    pub exit_code: i32,
    pub clif_dump: String,
    pub compile_ms: f64,
    pub emit_ms: f64,
    pub run_ms: f64,
}

struct LoadedLib {
    handle: *mut libc::c_void,
}

impl Drop for LoadedLib {
    fn drop(&mut self) {
        // Keep shared libraries loaded (some C runtimes register atexit/TLS hooks);
        // intentionally avoid dlclose to prevent dangling callbacks, or only close if safe.
        let _ = self.handle;
    }
}

fn dlopen_library(path: &str) -> Result<LoadedLib, String> {
    let cpath = CString::new(path)
        .map_err(|e| format!("invalid library path '{}': {}", path, e))?;
    let handle = unsafe { libc::dlopen(cpath.as_ptr(), libc::RTLD_NOW | libc::RTLD_GLOBAL) };
    if handle.is_null() {
        let err_msg = unsafe {
            let err = libc::dlerror();
            if err.is_null() {
                "unknown dlopen error".to_string()
            } else {
                CStr::from_ptr(err).to_string_lossy().into_owned()
            }
        };
        return Err(format!("dlopen('{}') failed: {}", path, err_msg));
    }
    Ok(LoadedLib { handle })
}

fn lookup_libc_fallback(name: &str) -> Option<*const u8> {
    let ptr: *const u8 = match name {
        "memcpy" => libc::memcpy as *const u8,
        "memmove" => libc::memmove as *const u8,
        "memset" => libc::memset as *const u8,
        "memcmp" => libc::memcmp as *const u8,
        "strlen" => libc::strlen as *const u8,
        "puts" => libc::puts as *const u8,
        "printf" => libc::printf as *const u8,
        "fwrite" => libc::fwrite as *const u8,
        "fflush" => libc::fflush as *const u8,
        "malloc" => libc::malloc as *const u8,
        "calloc" => libc::calloc as *const u8,
        "realloc" => libc::realloc as *const u8,
        "free" => libc::free as *const u8,
        "exit" => libc::exit as *const u8,
        "abort" => libc::abort as *const u8,
        "atoi" => libc::atoi as *const u8,
        "strtol" => libc::strtol as *const u8,
        "strtod" => libc::strtod as *const u8,
        _ => return None,
    };
    Some(ptr)
}

fn lookup_symbol(name: &str) -> Option<*const u8> {
    if let Ok(cname) = CString::new(name) {
        let ptr = unsafe { libc::dlsym(libc::RTLD_DEFAULT, cname.as_ptr()) };
        if !ptr.is_null() {
            return Some(ptr as *const u8);
        }
    }
    lookup_libc_fallback(name)
}

pub fn run_jit(ir: &IrModule, opts: &JitOptions) -> Result<JitOutput, String> {
    let entry_ir_id = ir
        .entry_func_id
        .ok_or_else(|| "cannot run JIT: module has no entry_func_id (0xFFFF_FFFF)".to_string())?;

    // Load any requested C-shim shared libraries into the global symbol namespace.
    let mut _loaded_libs = Vec::with_capacity(opts.load_libs.len() + 1);
    #[cfg(target_os = "linux")]
    {
        if let Ok(libm) = dlopen_library("libm.so.6") {
            _loaded_libs.push(libm);
        }
    }
    for lib_path in &opts.load_libs {
        _loaded_libs.push(dlopen_library(lib_path)?);
    }

    let mut flag_builder = settings::builder();
    let opt_level = if opts.opt_speed || ir.header.opt_speed() {
        "speed"
    } else {
        "none"
    };
    flag_builder
        .set("opt_level", opt_level)
        .map_err(|e| format!("failed to set opt_level={}: {}", opt_level, e))?;
    flag_builder
        .set("use_colocated_libcalls", "false")
        .map_err(|e| format!("failed to set use_colocated_libcalls=false: {}", e))?;
    flag_builder
        .set("is_pic", "false")
        .map_err(|e| format!("failed to set is_pic=false: {}", e))?;

    let isa_builder = cranelift_native::builder()
        .map_err(|msg| format!("host machine is not supported by Cranelift JIT: {}", msg))?;
    let isa = isa_builder
        .finish(settings::Flags::new(flag_builder))
        .map_err(|e| format!("failed to build host TargetIsa: {}", e))?;

    let mut jit_builder = JITBuilder::with_isa(isa, cranelift_module::default_libcall_names());
    jit_builder.symbol_lookup_fn(Box::new(lookup_symbol));

    let mut jit_module = JITModule::new(jit_builder);

    let t_compile = Instant::now();
    let (func_ids, clif_dump) = compile_module_with_options(
        ir,
        &mut jit_module,
        CompileOptions {
            dump_clif: opts.dump_clif,
            verify_ir: opts.verify_ir || ir.header.verify_ir(),
            downgrade_tls: true,
        },
    )?;
    let compile_ms = t_compile.elapsed().as_secs_f64() * 1000.0;

    let t_emit = Instant::now();
    jit_module
        .finalize_definitions()
        .map_err(|e| format!("JIT finalize_definitions failed: {}", e))?;
    let emit_ms = t_emit.elapsed().as_secs_f64() * 1000.0;

    let entry_clif_id = func_ids
        .get(entry_ir_id as usize)
        .and_then(|o| *o)
        .ok_or_else(|| format!("entry_func_id {} was not declared", entry_ir_id))?;

    let entry_ptr = jit_module.get_finalized_function(entry_clif_id);
    let entry_decl = &ir.funcs[entry_ir_id as usize];
    let entry_sig = &ir.sigs[entry_decl.sig_id as usize];

    let t_run = Instant::now();
    let exit_code: i32 = match (entry_sig.params.as_slice(), entry_sig.rets.as_slice()) {
        ([], []) => {
            let f: extern "C" fn() = unsafe { std::mem::transmute(entry_ptr) };
            f();
            0
        }
        ([], [IrType::I32]) => {
            let f: extern "C" fn() -> i32 = unsafe { std::mem::transmute(entry_ptr) };
            f()
        }
        ([], [IrType::I64]) => {
            let f: extern "C" fn() -> i64 = unsafe { std::mem::transmute(entry_ptr) };
            f() as i32
        }
        ([IrType::I32, IrType::I64], [IrType::I32]) | ([IrType::I32, IrType::I64], []) => {
            let mut c_args: Vec<CString> = Vec::with_capacity(opts.program_args.len().max(1));
            if opts.program_args.is_empty() {
                c_args.push(CString::new("nimclif-jit").unwrap());
            } else {
                for a in &opts.program_args {
                    let cs = CString::new(a.as_str())
                        .map_err(|e| format!("invalid program argument '{}': {}", a, e))?;
                    c_args.push(cs);
                }
            }
            let mut argv_ptrs: Vec<*const libc::c_char> =
                c_args.iter().map(|s| s.as_ptr()).collect();
            let argc = argv_ptrs.len() as i32;
            argv_ptrs.push(std::ptr::null());
            if entry_sig.rets.is_empty() {
                let f: extern "C" fn(i32, *const *const libc::c_char) =
                    unsafe { std::mem::transmute(entry_ptr) };
                f(argc, argv_ptrs.as_ptr());
                0
            } else {
                let f: extern "C" fn(i32, *const *const libc::c_char) -> i32 =
                    unsafe { std::mem::transmute(entry_ptr) };
                f(argc, argv_ptrs.as_ptr())
            }
        }
        _ => {
            unsafe { jit_module.free_memory() };
            return Err(format!(
                "unsupported JIT entry signature for '{}': params={:?}, rets={:?}",
                ir.get_str(entry_decl.name_str),
                entry_sig.params,
                entry_sig.rets
            ));
        }
    };
    let run_ms = t_run.elapsed().as_secs_f64() * 1000.0;

    unsafe {
        jit_module.free_memory();
    }

    Ok(JitOutput {
        exit_code,
        clif_dump,
        compile_ms,
        emit_ms,
        run_ms,
    })
}
