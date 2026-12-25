//! AOT compilation of NCLF v1 modules into native ELF64 object files (`cranelift-object`).

use std::time::Instant;

use cranelift_codegen::settings::{self, Configurable};
use cranelift_object::{ObjectBuilder, ObjectModule};

use crate::compile::{CompileOptions, compile_module_with_options};
use crate::ir::{Arch, IrModule};

#[derive(Debug, Clone)]
pub struct AotOptions {
    pub module_name: String,
    pub opt_speed: bool,
    pub verify_ir: bool,
    pub dump_clif: bool,
}

impl Default for AotOptions {
    fn default() -> Self {
        Self {
            module_name: "nim_module".to_string(),
            opt_speed: false,
            verify_ir: false,
            dump_clif: false,
        }
    }
}

#[derive(Debug, Clone)]
pub struct AotOutput {
    pub object_bytes: Vec<u8>,
    pub clif_dump: String,
    pub compile_ms: f64,
    pub emit_ms: f64,
}

pub fn compile_aot(ir: &IrModule, opts: &AotOptions) -> Result<AotOutput, String> {
    let mut flag_builder = settings::builder();
    let opt_level = if opts.opt_speed || ir.header.opt_speed() {
        "speed"
    } else {
        "none"
    };
    flag_builder
        .set("opt_level", opt_level)
        .map_err(|e| format!("failed to set opt_level={}: {}", opt_level, e))?;
    // Always emit PIC object code so ELF relocations link cleanly into PIE executables on Linux.
    flag_builder
        .set("is_pic", "true")
        .map_err(|e| format!("failed to set is_pic=true: {}", e))?;
    // Enable ELF General Dynamic TLS model so `tls_value` lowers cleanly in AOT mode.
    flag_builder
        .set("tls_model", "elf_gd")
        .map_err(|e| format!("failed to set tls_model=elf_gd: {}", e))?;

    let isa_builder = match ir.header.arch {
        Arch::X86_64 => cranelift_native::builder()
            .map_err(|msg| format!("host machine is not supported by Cranelift: {}", msg))?,
        Arch::AArch64 => {
            let triple = "aarch64-unknown-linux-gnu"
                .parse()
                .map_err(|e| format!("invalid target triple: {}", e))?;
            cranelift_codegen::isa::lookup(triple)
                .map_err(|e| format!("failed to lookup aarch64 ISA: {}", e))?
        }
    };

    let isa = isa_builder
        .finish(settings::Flags::new(flag_builder))
        .map_err(|e| format!("failed to build TargetIsa: {}", e))?;

    let obj_builder = ObjectBuilder::new(
        isa,
        opts.module_name.clone(),
        cranelift_module::default_libcall_names(),
    )
    .map_err(|e| format!("failed to create ObjectBuilder: {}", e))?;

    let mut obj_module = ObjectModule::new(obj_builder);

    let t_compile = Instant::now();
    let (_func_ids, clif_dump) = compile_module_with_options(
        ir,
        &mut obj_module,
        CompileOptions {
            dump_clif: opts.dump_clif,
            verify_ir: opts.verify_ir || ir.header.verify_ir(),
            downgrade_tls: false,
        },
    )?;
    let compile_ms = t_compile.elapsed().as_secs_f64() * 1000.0;

    let t_emit = Instant::now();
    let product = obj_module.finish();
    let object_bytes = product
        .emit()
        .map_err(|e| format!("failed to emit ELF object bytes: {}", e))?;
    let emit_ms = t_emit.elapsed().as_secs_f64() * 1000.0;

    Ok(AotOutput {
        object_bytes,
        clif_dump,
        compile_ms,
        emit_ms,
    })
}
