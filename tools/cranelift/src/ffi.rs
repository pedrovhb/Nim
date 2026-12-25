//! C-ABI FFI exports for direct in-process `dlopen` integration from Nim.

use std::cell::RefCell;
use std::ffi::{CStr, CString};
use std::fs;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::Path;
use std::slice;

use libc::c_char;

use crate::aot::{AotOptions, compile_aot};
use crate::ir::parse_nclf;
use crate::jit::{JitOptions, run_jit};

thread_local! {
    static LAST_ERROR: RefCell<CString> = RefCell::new(CString::new("").unwrap());
}

fn set_last_error(msg: impl Into<String>) {
    let s = msg.into().replace('\0', " ");
    let cs = CString::new(s).unwrap_or_else(|_| CString::new("unknown error").unwrap());
    LAST_ERROR.with(|cell| {
        *cell.borrow_mut() = cs;
    });
}

fn clear_last_error() {
    set_last_error("");
}

/// Returns a pointer to a NUL-terminated error message for the last failed FFI call
/// on the calling thread. Valid until the next `nim_clif_*` call on that thread.
#[no_mangle]
pub extern "C" fn nim_clif_last_error() -> *const c_char {
    LAST_ERROR.with(|cell| cell.borrow().as_ptr())
}

/// Frees a byte buffer previously allocated and returned by `nim_clif_aot_bytes`.
#[no_mangle]
pub unsafe extern "C" fn nim_clif_free_bytes(ptr: *mut u8, len: usize) {
    if !ptr.is_null() && len > 0 {
        let _ = Box::from_raw(slice::from_raw_parts_mut(ptr, len));
    }
}

/// Compiles NCLF v1 bytes into ELF64 `.o` bytes in memory.
///
/// Returns `0` on success (writing a heap-allocated buffer to `*out_ptr` and `*out_len`,
/// which must be freed with `nim_clif_free_bytes`), or `-1` on error (inspect `nim_clif_last_error`).
#[no_mangle]
pub unsafe extern "C" fn nim_clif_aot_bytes(
    nclf_ptr: *const u8,
    nclf_len: usize,
    opt_speed: bool,
    verify_ir: bool,
    out_ptr: *mut *mut u8,
    out_len: *mut usize,
) -> i32 {
    clear_last_error();
    let res = catch_unwind(AssertUnwindSafe(|| -> Result<(), String> {
        if nclf_ptr.is_null() {
            return Err("nclf_ptr is null".into());
        }
        if out_ptr.is_null() || out_len.is_null() {
            return Err("out_ptr or out_len is null".into());
        }
        let bytes = slice::from_raw_parts(nclf_ptr, nclf_len);
        let ir = parse_nclf(bytes)?;
        let out = compile_aot(
            &ir,
            &AotOptions {
                module_name: "nim_module".to_string(),
                opt_speed,
                verify_ir,
                dump_clif: false,
            },
        )?;
        let boxed = out.object_bytes.into_boxed_slice();
        let len = boxed.len();
        let raw = Box::into_raw(boxed) as *mut u8;
        *out_ptr = raw;
        *out_len = len;
        Ok(())
    }));

    match res {
        Ok(Ok(())) => 0,
        Ok(Err(e)) => {
            set_last_error(e);
            -1
        }
        Err(_) => {
            set_last_error("internal panic in nim_clif_aot_bytes");
            -1
        }
    }
}

/// Compiles an `.nclf` file on disk directly to an `.o` object file on disk.
///
/// Returns `0` on success, or `-1` on error.
#[no_mangle]
pub unsafe extern "C" fn nim_clif_aot_file(
    nclf_path: *const c_char,
    out_obj_path: *const c_char,
    opt_speed: bool,
    verify_ir: bool,
) -> i32 {
    clear_last_error();
    let res = catch_unwind(AssertUnwindSafe(|| -> Result<(), String> {
        if nclf_path.is_null() || out_obj_path.is_null() {
            return Err("nclf_path or out_obj_path is null".into());
        }
        let in_path = CStr::from_ptr(nclf_path)
            .to_str()
            .map_err(|e| format!("invalid UTF-8 in nclf_path: {}", e))?;
        let out_path = CStr::from_ptr(out_obj_path)
            .to_str()
            .map_err(|e| format!("invalid UTF-8 in out_obj_path: {}", e))?;

        let bytes = fs::read(in_path)
            .map_err(|e| format!("failed to read '{}': {}", in_path, e))?;
        let ir = parse_nclf(&bytes)?;
        let module_name = Path::new(in_path)
            .file_stem()
            .and_then(|s| s.to_str())
            .unwrap_or("nim_module")
            .to_string();
        let out = compile_aot(
            &ir,
            &AotOptions {
                module_name,
                opt_speed,
                verify_ir,
                dump_clif: false,
            },
        )?;
        fs::write(out_path, &out.object_bytes)
            .map_err(|e| format!("failed to write '{}': {}", out_path, e))?;
        Ok(())
    }));

    match res {
        Ok(Ok(())) => 0,
        Ok(Err(e)) => {
            set_last_error(e);
            -1
        }
        Err(_) => {
            set_last_error("internal panic in nim_clif_aot_file");
            -1
        }
    }
}

/// Compiles and executes NCLF v1 bytes in memory via Cranelift JIT.
///
/// Optionally loads `lib_count` shared libraries from `libs` (`RTLD_NOW | RTLD_GLOBAL`).
/// Returns `0` on success (writing the entry exit code to `*out_exit_code` if non-null),
/// or `-1` on error.
#[no_mangle]
pub unsafe extern "C" fn nim_clif_jit_bytes(
    nclf_ptr: *const u8,
    nclf_len: usize,
    opt_speed: bool,
    verify_ir: bool,
    libs: *const *const c_char,
    lib_count: usize,
    out_exit_code: *mut i32,
) -> i32 {
    clear_last_error();
    let res = catch_unwind(AssertUnwindSafe(|| -> Result<(), String> {
        if nclf_ptr.is_null() {
            return Err("nclf_ptr is null".into());
        }
        let bytes = slice::from_raw_parts(nclf_ptr, nclf_len);
        let mut load_libs = Vec::with_capacity(lib_count);
        if lib_count > 0 {
            if libs.is_null() {
                return Err("libs is null while lib_count > 0".into());
            }
            let ptrs = slice::from_raw_parts(libs, lib_count);
            for (i, &p) in ptrs.iter().enumerate() {
                if p.is_null() {
                    return Err(format!("libs[{}] is null", i));
                }
                let s = CStr::from_ptr(p)
                    .to_str()
                    .map_err(|e| format!("invalid UTF-8 in libs[{}]: {}", i, e))?;
                load_libs.push(s.to_owned());
            }
        }
        let ir = parse_nclf(bytes)?;
        let out = run_jit(
            &ir,
            &JitOptions {
                load_libs,
                opt_speed,
                verify_ir,
                dump_clif: false,
                program_args: Vec::new(),
            },
        )?;
        if !out_exit_code.is_null() {
            *out_exit_code = out.exit_code;
        }
        Ok(())
    }));

    match res {
        Ok(Ok(())) => 0,
        Ok(Err(e)) => {
            set_last_error(e);
            -1
        }
        Err(_) => {
            set_last_error("internal panic in nim_clif_jit_bytes");
            -1
        }
    }
}
