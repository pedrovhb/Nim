//! Generic Cranelift 0.139.1 IR lowering engine for NCLF v1 modules.

use std::collections::HashMap;
use std::fmt::Write as _;

use cranelift_codegen::ir::condcodes::{FloatCC, IntCC};
use cranelift_codegen::ir::{
    AbiParam, ArgumentPurpose, AtomicRmwOp, Block, BlockArg, FuncRef, GlobalValue, InstBuilder,
    MemFlagsData, SigRef, Signature, StackSlot, StackSlotData, StackSlotKind, TrapCode, Type,
    UserFuncName, Value, types,
};
use cranelift_codegen::isa::CallConv;
use cranelift_frontend::{FunctionBuilder, FunctionBuilderContext, Switch, Variable};
use cranelift_module::{DataDescription, DataId, FuncId, Linkage, Module};

use crate::ir::{
    BitOpKind, IrAtomicRmwOp, IrCallConv, IrFloatCC, IrFuncBody, IrInst, IrIntCC, IrLinkage,
    IrModule, IrSignature, IrType, MEM_FLAG_ALIGNED, MEM_FLAG_NOTRAP, MEM_FLAG_READONLY, RelocKind,
};

#[derive(Debug, Clone, Copy, Default)]
pub struct CompileOptions {
    pub dump_clif: bool,
    pub verify_ir: bool,
    /// When true (JIT mode), ELF TLS data objects are downgraded to writable
    /// process-local globals so `JITModule` can compile and run them without
    /// native ELF TLS relocation support.
    pub downgrade_tls: bool,
}

pub fn ir_type_to_clif(ty: IrType) -> Result<Type, String> {
    match ty {
        IrType::Void => Err("Void cannot be converted to a Cranelift value type".into()),
        IrType::I8 => Ok(types::I8),
        IrType::I16 => Ok(types::I16),
        IrType::I32 => Ok(types::I32),
        IrType::I64 => Ok(types::I64),
        IrType::F32 => Ok(types::F32),
        IrType::F64 => Ok(types::F64),
    }
}

pub fn build_signature(ir_sig: &IrSignature) -> Result<Signature, String> {
    let call_conv = match ir_sig.call_conv {
        IrCallConv::SystemV => CallConv::SystemV,
        IrCallConv::Fast => CallConv::Fast,
        // Cranelift 0.139.1 replaced `CallConv::Cold` with `CallConv::PreserveAll`,
        // which does not support return values; fall back to SystemV if returns are present.
        IrCallConv::Cold => {
            if ir_sig.rets.is_empty() && !ir_sig.has_sret() {
                CallConv::PreserveAll
            } else {
                CallConv::SystemV
            }
        }
    };
    let mut sig = Signature::new(call_conv);
    for (idx, &pty) in ir_sig.params.iter().enumerate() {
        let cty = ir_type_to_clif(pty)?;
        if idx == 0 && ir_sig.has_sret() {
            sig.params
                .push(AbiParam::special(types::I64, ArgumentPurpose::StructReturn));
        } else {
            sig.params.push(AbiParam::new(cty));
        }
    }
    for &rty in &ir_sig.rets {
        sig.returns.push(AbiParam::new(ir_type_to_clif(rty)?));
    }
    Ok(sig)
}

fn map_linkage(l: IrLinkage) -> Linkage {
    match l {
        IrLinkage::Import => Linkage::Import,
        IrLinkage::Local => Linkage::Local,
        IrLinkage::Export => Linkage::Export,
    }
}

fn map_int_cc(cc: IrIntCC) -> IntCC {
    match cc {
        IrIntCC::Eq => IntCC::Equal,
        IrIntCC::Ne => IntCC::NotEqual,
        IrIntCC::Slt => IntCC::SignedLessThan,
        IrIntCC::Sle => IntCC::SignedLessThanOrEqual,
        IrIntCC::Sgt => IntCC::SignedGreaterThan,
        IrIntCC::Sge => IntCC::SignedGreaterThanOrEqual,
        IrIntCC::Ult => IntCC::UnsignedLessThan,
        IrIntCC::Ule => IntCC::UnsignedLessThanOrEqual,
        IrIntCC::Ugt => IntCC::UnsignedGreaterThan,
        IrIntCC::Uge => IntCC::UnsignedGreaterThanOrEqual,
    }
}

fn map_float_cc(cc: IrFloatCC) -> FloatCC {
    match cc {
        IrFloatCC::Eq => FloatCC::Equal,
        IrFloatCC::Ne => FloatCC::NotEqual,
        IrFloatCC::Lt => FloatCC::LessThan,
        IrFloatCC::Le => FloatCC::LessThanOrEqual,
        IrFloatCC::Gt => FloatCC::GreaterThan,
        IrFloatCC::Ge => FloatCC::GreaterThanOrEqual,
        IrFloatCC::Ord => FloatCC::Ordered,
        IrFloatCC::Uno => FloatCC::Unordered,
    }
}

fn map_atomic_rmw_op(op: IrAtomicRmwOp) -> AtomicRmwOp {
    match op {
        IrAtomicRmwOp::Add => AtomicRmwOp::Add,
        IrAtomicRmwOp::Sub => AtomicRmwOp::Sub,
        IrAtomicRmwOp::Xchg => AtomicRmwOp::Xchg,
        IrAtomicRmwOp::And => AtomicRmwOp::And,
        IrAtomicRmwOp::Or => AtomicRmwOp::Or,
        IrAtomicRmwOp::Xor => AtomicRmwOp::Xor,
    }
}

fn map_mem_flags(flags: u8) -> MemFlagsData {
    let mut mf = MemFlagsData::new();
    if (flags & MEM_FLAG_ALIGNED) != 0 {
        mf.set_aligned(true);
    }
    if (flags & MEM_FLAG_READONLY) != 0 {
        mf.set_readonly(true);
    }
    if (flags & MEM_FLAG_NOTRAP) != 0 {
        mf.set_notrap();
    }
    mf
}

fn map_trap_code(code: u8) -> TrapCode {
    match code {
        0 => TrapCode::unwrap_user(1), // unreachable (user(0) is invalid in Cranelift)
        1 => TrapCode::INTEGER_DIVISION_BY_ZERO,
        2 => TrapCode::INTEGER_OVERFLOW,
        3 => TrapCode::HEAP_OUT_OF_BOUNDS,
        4 => TrapCode::unwrap_user(4), // assertion failure
        other => TrapCode::user(other).unwrap_or(TrapCode::unwrap_user(200)),
    }
}

/// Compile an `IrModule` into any Cranelift `Module` backend (`ObjectModule` or `JITModule`).
///
/// Uses `ir.header.verify_ir()` for IR verification and keeps TLS enabled.
/// See [`compile_module_with_options`] for overriding verification or JIT TLS downgrading.
pub fn compile_module<M: Module>(
    ir: &IrModule,
    module: &mut M,
    dump_clif: bool,
) -> Result<(Vec<Option<FuncId>>, String), String> {
    compile_module_with_options(
        ir,
        module,
        CompileOptions {
            dump_clif,
            verify_ir: ir.header.verify_ir(),
            downgrade_tls: false,
        },
    )
}

pub fn compile_module_with_options<M: Module>(
    ir: &IrModule,
    module: &mut M,
    opts: CompileOptions,
) -> Result<(Vec<Option<FuncId>>, String), String> {
    let mut clif_dump = String::new();

    // 1. Pre-build all Cranelift signatures
    let mut clif_sigs: Vec<Signature> = Vec::with_capacity(ir.sigs.len());
    for s in &ir.sigs {
        clif_sigs.push(build_signature(s)?);
    }

    // 2. Declare all functions up front (supports forward calls & data relocations)
    let mut func_ids: Vec<Option<FuncId>> = Vec::with_capacity(ir.funcs.len());
    for (idx, f) in ir.funcs.iter().enumerate() {
        let name = ir.get_str(f.name_str);
        let sig = &clif_sigs[f.sig_id as usize];
        let linkage = map_linkage(f.linkage);
        let fid = module.declare_function(name, linkage, sig).map_err(|e| {
            format!(
                "failed to declare function #{} '{}': {}",
                idx, name, e
            )
        })?;
        func_ids.push(Some(fid));
    }

    // 3. Declare all data objects up front
    let mut data_ids: Vec<DataId> = Vec::with_capacity(ir.data.len());
    for (idx, d) in ir.data.iter().enumerate() {
        let name = ir.get_str(d.name_str);
        let linkage = map_linkage(d.linkage);
        // In JIT mode, Cranelift JITModule does not support ELF TLS natively;
        // downgrade TLS data objects to normal writable process-local globals.
        let effective_tls = if opts.downgrade_tls { false } else { d.tls() };
        let effective_writable = d.writable() || (opts.downgrade_tls && d.tls());
        let did = module
            .declare_data(name, linkage, effective_writable, effective_tls)
            .map_err(|e| format!("failed to declare data #{} '{}': {}", idx, name, e))?;
        data_ids.push(did);
    }

    // 4. Define all non-import data objects and wire relocations
    for (idx, d) in ir.data.iter().enumerate() {
        if d.linkage == IrLinkage::Import {
            continue;
        }
        let name = ir.get_str(d.name_str);
        let mut desc = DataDescription::new();
        if d.zero_init() {
            desc.define_zeroinit(d.size as usize);
        } else {
            desc.define(d.init_bytes.clone().into_boxed_slice());
        }
        desc.set_align(d.align as u64);

        for (ri, rel) in d.relocs.iter().enumerate() {
            match rel.kind {
                RelocKind::DataAddr => {
                    let target_did = data_ids[rel.target_id as usize];
                    let gv = module.declare_data_in_data(target_did, &mut desc);
                    desc.write_data_addr(rel.offset, gv, rel.addend);
                }
                RelocKind::FuncAddr => {
                    if rel.addend != 0 {
                        return Err(format!(
                            "data #{} '{}' reloc #{}: FuncAddr addend {} is not supported by Cranelift DataDescription",
                            idx, name, ri, rel.addend
                        ));
                    }
                    let target_fid = func_ids[rel.target_id as usize]
                        .ok_or_else(|| format!("missing FuncId for target {}", rel.target_id))?;
                    let fref = module.declare_func_in_data(target_fid, &mut desc);
                    desc.write_function_addr(rel.offset, fref);
                }
            }
        }

        module
            .define_data(data_ids[idx], &desc)
            .map_err(|e| format!("failed to define data #{} '{}': {}", idx, name, e))?;
    }

    // 5. Compile every function body
    let mut ctx = module.make_context();
    let mut fb_ctx = FunctionBuilderContext::new();

    for body in &ir.bodies {
        let fdecl = &ir.funcs[body.func_id as usize];
        let fname = ir.get_str(fdecl.name_str);
        let clif_fid = func_ids[body.func_id as usize]
            .ok_or_else(|| format!("internal error: missing FuncId for body {}", body.func_id))?;

        ctx.func.signature = clif_sigs[fdecl.sig_id as usize].clone();
        ctx.func.name = UserFuncName::user(0, clif_fid.as_u32());

        compile_function_body(
            ir,
            body,
            fname,
            module,
            &clif_sigs,
            &func_ids,
            &data_ids,
            &mut ctx.func,
            &mut fb_ctx,
            opts,
        )?;

        if opts.dump_clif {
            let _ = writeln!(clif_dump, "; function {} (id={})", fname, body.func_id);
            let _ = writeln!(clif_dump, "{}", ctx.func.display());
        }

        if opts.verify_ir {
            if let Err(errors) = cranelift_codegen::verify_function(&ctx.func, module.isa()) {
                return Err(format!(
                    "Cranelift IR verification failed for function '{}':\n{}\n\nCLIF IR:\n{}",
                    fname,
                    errors,
                    ctx.func.display()
                ));
            }
        }

        if let Err(e) = module.define_function(clif_fid, &mut ctx) {
            return Err(format!(
                "failed to compile function '{}': {}\n\nCLIF IR:\n{}",
                fname,
                e,
                ctx.func.display()
            ));
        }

        module.clear_context(&mut ctx);
    }

    Ok((func_ids, clif_dump))
}

#[allow(clippy::too_many_arguments)]
fn compile_function_body<M: Module>(
    ir: &IrModule,
    body: &IrFuncBody,
    fname: &str,
    module: &mut M,
    clif_sigs: &[Signature],
    func_ids: &[Option<FuncId>],
    data_ids: &[DataId],
    func: &mut cranelift_codegen::ir::Function,
    fb_ctx: &mut FunctionBuilderContext,
    opts: CompileOptions,
) -> Result<(), String> {
    let target_cfg = module.target_config();
    let ptr_ty = target_cfg.pointer_type();

    let mut builder = FunctionBuilder::new(func, fb_ctx);

    // Allocate stack slots
    let mut clif_slots: Vec<StackSlot> = Vec::with_capacity(body.stack_slots.len());
    for slot in &body.stack_slots {
        let ss = builder.create_sized_stack_slot(StackSlotData::new(
            StackSlotKind::ExplicitSlot,
            slot.size,
            slot.align_shift,
        ));
        clif_slots.push(ss);
    }

    // Declare variables
    let mut clif_vars: Vec<Variable> = Vec::with_capacity(body.vars.len());
    for &vty in &body.vars {
        let cty = ir_type_to_clif(vty)?;
        clif_vars.push(builder.declare_var(cty));
    }

    // Create all blocks up front
    let mut clif_blocks: Vec<Block> = Vec::with_capacity(body.blocks.len());
    for _ in 0..body.blocks.len() {
        clif_blocks.push(builder.create_block());
    }
    // Block 0 receives function signature parameters
    builder.append_block_params_for_function_params(clif_blocks[0]);
    for (bi, blk) in body.blocks.iter().enumerate().skip(1) {
        for &pty in &blk.param_types {
            let cty = ir_type_to_clif(pty)?;
            builder.append_block_param(clif_blocks[bi], cty);
        }
    }

    let mut vals: Vec<Option<Value>> = vec![None; body.val_count as usize];
    let mut const_u8: Vec<Option<u8>> = vec![None; body.val_count as usize];
    let mut imported_funcs: HashMap<u32, FuncRef> = HashMap::new();
    let mut imported_data: HashMap<u32, GlobalValue> = HashMap::new();
    let mut imported_sigs: HashMap<u32, SigRef> = HashMap::new();

    for (bi, blk) in body.blocks.iter().enumerate() {
        let cur_block = clif_blocks[bi];
        builder.switch_to_block(cur_block);
        let mut terminated = false;

        for (ii, inst) in blk.insts.iter().enumerate() {
            if terminated {
                // Gracefully ignore unreachable/dead instructions after a terminator
                continue;
            }

            let get_val = |id: u32, vals: &[Option<Value>]| -> Result<Value, String> {
                vals.get(id as usize)
                    .and_then(|v| *v)
                    .ok_or_else(|| {
                        format!(
                            "function '{}' block {} inst {}: use of undefined ValId {}",
                            fname, bi, ii, id
                        )
                    })
            };

            match inst {
                IrInst::Param { dst, idx } => {
                    let params = builder.block_params(cur_block);
                    let v = *params.get(*idx as usize).ok_or_else(|| {
                        format!(
                            "function '{}' block {}: Param idx {} out of range ({})",
                            fname,
                            bi,
                            idx,
                            params.len()
                        )
                    })?;
                    vals[*dst as usize] = Some(v);
                }
                IrInst::IConst { dst, ty, val } => {
                    let cty = ir_type_to_clif(*ty)?;
                    let v = builder.ins().iconst(cty, *val);
                    vals[*dst as usize] = Some(v);
                    if *ty == IrType::I8 {
                        const_u8[*dst as usize] = Some(*val as u8);
                    }
                }
                IrInst::F32Const { dst, bits } => {
                    let v = builder.ins().f32const(f32::from_bits(*bits));
                    vals[*dst as usize] = Some(v);
                }
                IrInst::F64Const { dst, bits } => {
                    let v = builder.ins().f64const(f64::from_bits(*bits));
                    vals[*dst as usize] = Some(v);
                }
                IrInst::StackAddr { dst, slot, offset } => {
                    let v = builder.ins().stack_addr(ptr_ty, clif_slots[*slot as usize], *offset);
                    vals[*dst as usize] = Some(v);
                }
                IrInst::DataAddr { dst, data_id } => {
                    let gv = *imported_data.entry(*data_id).or_insert_with(|| {
                        module.declare_data_in_func(data_ids[*data_id as usize], builder.func)
                    });
                    let effective_tls = !opts.downgrade_tls && ir.data[*data_id as usize].tls();
                    let v = if effective_tls {
                        builder.ins().tls_value(ptr_ty, gv)
                    } else {
                        builder.ins().symbol_value(ptr_ty, gv)
                    };
                    vals[*dst as usize] = Some(v);
                }
                IrInst::FuncAddr { dst, func_id } => {
                    let fref = *imported_funcs.entry(*func_id).or_insert_with(|| {
                        let fid = func_ids[*func_id as usize].unwrap();
                        module.declare_func_in_func(fid, builder.func)
                    });
                    let v = builder.ins().func_addr(ptr_ty, fref);
                    vals[*dst as usize] = Some(v);
                }
                IrInst::VarGet { dst, var_id } => {
                    let v = builder.use_var(clif_vars[*var_id as usize]);
                    vals[*dst as usize] = Some(v);
                }
                IrInst::VarSet { var_id, val } => {
                    let v = get_val(*val, &vals)?;
                    builder.def_var(clif_vars[*var_id as usize], v);
                }
                IrInst::Load {
                    dst,
                    ty,
                    addr,
                    offset,
                    flags,
                } => {
                    let cty = ir_type_to_clif(*ty)?;
                    let a = get_val(*addr, &vals)?;
                    let v = builder.ins().load(cty, map_mem_flags(*flags), a, *offset);
                    vals[*dst as usize] = Some(v);
                }
                IrInst::Store {
                    val,
                    addr,
                    offset,
                    flags,
                } => {
                    let v = get_val(*val, &vals)?;
                    let a = get_val(*addr, &vals)?;
                    builder.ins().store(map_mem_flags(*flags), v, a, *offset);
                }
                IrInst::MemCpy {
                    dst_addr,
                    src_addr,
                    size,
                } => {
                    if *size > 0 {
                        let d = get_val(*dst_addr, &vals)?;
                        let s = get_val(*src_addr, &vals)?;
                        if *size <= 64 {
                            builder.emit_small_memory_copy(
                                target_cfg,
                                d,
                                s,
                                *size as u64,
                                1,
                                1,
                                true,
                                MemFlagsData::new(),
                            );
                        } else {
                            let sz = builder.ins().iconst(ptr_ty, *size as i64);
                            builder.call_memcpy(target_cfg, d, s, sz);
                        }
                    }
                }
                IrInst::MemSet {
                    dst_addr,
                    byte_val,
                    size,
                } => {
                    if *size > 0 {
                        let d = get_val(*dst_addr, &vals)?;
                        if *size <= 64 {
                            if let Some(ch) = const_u8[*byte_val as usize] {
                                builder.emit_small_memset(
                                    target_cfg,
                                    d,
                                    ch,
                                    *size as u64,
                                    1,
                                    MemFlagsData::new(),
                                );
                            } else {
                                let b = get_val(*byte_val, &vals)?;
                                let sz = builder.ins().iconst(ptr_ty, *size as i64);
                                builder.call_memset(target_cfg, d, b, sz);
                            }
                        } else {
                            let b = get_val(*byte_val, &vals)?;
                            let sz = builder.ins().iconst(ptr_ty, *size as i64);
                            builder.call_memset(target_cfg, d, b, sz);
                        }
                    }
                }
                IrInst::MemCpyDyn {
                    dst_addr,
                    src_addr,
                    len,
                } => {
                    let d = get_val(*dst_addr, &vals)?;
                    let s = get_val(*src_addr, &vals)?;
                    let l = get_val(*len, &vals)?;
                    builder.call_memcpy(target_cfg, d, s, l);
                }
                IrInst::MemSetDyn {
                    dst_addr,
                    byte_val,
                    len,
                } => {
                    let d = get_val(*dst_addr, &vals)?;
                    let b = get_val(*byte_val, &vals)?;
                    let l = get_val(*len, &vals)?;
                    builder.call_memset(target_cfg, d, b, l);
                }
                IrInst::IAdd { dst, a, b } => {
                    let (va, vb) = (get_val(*a, &vals)?, get_val(*b, &vals)?);
                    vals[*dst as usize] = Some(builder.ins().iadd(va, vb));
                }
                IrInst::ISub { dst, a, b } => {
                    let (va, vb) = (get_val(*a, &vals)?, get_val(*b, &vals)?);
                    vals[*dst as usize] = Some(builder.ins().isub(va, vb));
                }
                IrInst::IMul { dst, a, b } => {
                    let (va, vb) = (get_val(*a, &vals)?, get_val(*b, &vals)?);
                    vals[*dst as usize] = Some(builder.ins().imul(va, vb));
                }
                IrInst::SDiv { dst, a, b } => {
                    let (va, vb) = (get_val(*a, &vals)?, get_val(*b, &vals)?);
                    vals[*dst as usize] = Some(builder.ins().sdiv(va, vb));
                }
                IrInst::UDiv { dst, a, b } => {
                    let (va, vb) = (get_val(*a, &vals)?, get_val(*b, &vals)?);
                    vals[*dst as usize] = Some(builder.ins().udiv(va, vb));
                }
                IrInst::SRem { dst, a, b } => {
                    let (va, vb) = (get_val(*a, &vals)?, get_val(*b, &vals)?);
                    vals[*dst as usize] = Some(builder.ins().srem(va, vb));
                }
                IrInst::URem { dst, a, b } => {
                    let (va, vb) = (get_val(*a, &vals)?, get_val(*b, &vals)?);
                    vals[*dst as usize] = Some(builder.ins().urem(va, vb));
                }
                IrInst::INeg { dst, a } => {
                    let va = get_val(*a, &vals)?;
                    vals[*dst as usize] = Some(builder.ins().ineg(va));
                }
                IrInst::BAnd { dst, a, b } => {
                    let (va, vb) = (get_val(*a, &vals)?, get_val(*b, &vals)?);
                    vals[*dst as usize] = Some(builder.ins().band(va, vb));
                }
                IrInst::BOr { dst, a, b } => {
                    let (va, vb) = (get_val(*a, &vals)?, get_val(*b, &vals)?);
                    vals[*dst as usize] = Some(builder.ins().bor(va, vb));
                }
                IrInst::BXor { dst, a, b } => {
                    let (va, vb) = (get_val(*a, &vals)?, get_val(*b, &vals)?);
                    vals[*dst as usize] = Some(builder.ins().bxor(va, vb));
                }
                IrInst::BNot { dst, a } => {
                    let va = get_val(*a, &vals)?;
                    vals[*dst as usize] = Some(builder.ins().bnot(va));
                }
                IrInst::IShl { dst, a, b } => {
                    let (va, vb) = (get_val(*a, &vals)?, get_val(*b, &vals)?);
                    vals[*dst as usize] = Some(builder.ins().ishl(va, vb));
                }
                IrInst::SShr { dst, a, b } => {
                    let (va, vb) = (get_val(*a, &vals)?, get_val(*b, &vals)?);
                    vals[*dst as usize] = Some(builder.ins().sshr(va, vb));
                }
                IrInst::UShr { dst, a, b } => {
                    let (va, vb) = (get_val(*a, &vals)?, get_val(*b, &vals)?);
                    vals[*dst as usize] = Some(builder.ins().ushr(va, vb));
                }
                IrInst::BitOp { dst, op, a } => {
                    let va = get_val(*a, &vals)?;
                    let vty = builder.func.dfg.value_type(va);
                    let res = match op {
                        BitOpKind::Clz => builder.ins().clz(va),
                        BitOpKind::Ctz => builder.ins().ctz(va),
                        BitOpKind::Popcnt => builder.ins().popcnt(va),
                        BitOpKind::Bswap => {
                            if vty == types::I8 {
                                va
                            } else {
                                builder.ins().bswap(va)
                            }
                        }
                        BitOpKind::Bitrev => builder.ins().bitrev(va),
                    };
                    vals[*dst as usize] = Some(res);
                }
                IrInst::SAddOvf {
                    dst_res,
                    dst_ovf,
                    a,
                    b,
                } => {
                    let (va, vb) = (get_val(*a, &vals)?, get_val(*b, &vals)?);
                    let (res, ovf) = builder.ins().sadd_overflow(va, vb);
                    vals[*dst_res as usize] = Some(res);
                    vals[*dst_ovf as usize] = Some(ovf);
                }
                IrInst::SSubOvf {
                    dst_res,
                    dst_ovf,
                    a,
                    b,
                } => {
                    let (va, vb) = (get_val(*a, &vals)?, get_val(*b, &vals)?);
                    let (res, ovf) = builder.ins().ssub_overflow(va, vb);
                    vals[*dst_res as usize] = Some(res);
                    vals[*dst_ovf as usize] = Some(ovf);
                }
                IrInst::SMulOvf {
                    dst_res,
                    dst_ovf,
                    a,
                    b,
                } => {
                    let (va, vb) = (get_val(*a, &vals)?, get_val(*b, &vals)?);
                    let (res, ovf) = builder.ins().smul_overflow(va, vb);
                    vals[*dst_res as usize] = Some(res);
                    vals[*dst_ovf as usize] = Some(ovf);
                }
                IrInst::UAddOvf {
                    dst_res,
                    dst_ovf,
                    a,
                    b,
                } => {
                    let (va, vb) = (get_val(*a, &vals)?, get_val(*b, &vals)?);
                    let (res, ovf) = builder.ins().uadd_overflow(va, vb);
                    vals[*dst_res as usize] = Some(res);
                    vals[*dst_ovf as usize] = Some(ovf);
                }
                IrInst::USubOvf {
                    dst_res,
                    dst_ovf,
                    a,
                    b,
                } => {
                    let (va, vb) = (get_val(*a, &vals)?, get_val(*b, &vals)?);
                    let (res, ovf) = builder.ins().usub_overflow(va, vb);
                    vals[*dst_res as usize] = Some(res);
                    vals[*dst_ovf as usize] = Some(ovf);
                }
                IrInst::UMulOvf {
                    dst_res,
                    dst_ovf,
                    a,
                    b,
                } => {
                    let (va, vb) = (get_val(*a, &vals)?, get_val(*b, &vals)?);
                    let (res, ovf) = builder.ins().umul_overflow(va, vb);
                    vals[*dst_res as usize] = Some(res);
                    vals[*dst_ovf as usize] = Some(ovf);
                }
                IrInst::FAdd { dst, a, b } => {
                    let (va, vb) = (get_val(*a, &vals)?, get_val(*b, &vals)?);
                    vals[*dst as usize] = Some(builder.ins().fadd(va, vb));
                }
                IrInst::FSub { dst, a, b } => {
                    let (va, vb) = (get_val(*a, &vals)?, get_val(*b, &vals)?);
                    vals[*dst as usize] = Some(builder.ins().fsub(va, vb));
                }
                IrInst::FMul { dst, a, b } => {
                    let (va, vb) = (get_val(*a, &vals)?, get_val(*b, &vals)?);
                    vals[*dst as usize] = Some(builder.ins().fmul(va, vb));
                }
                IrInst::FDiv { dst, a, b } => {
                    let (va, vb) = (get_val(*a, &vals)?, get_val(*b, &vals)?);
                    vals[*dst as usize] = Some(builder.ins().fdiv(va, vb));
                }
                IrInst::FNeg { dst, a } => {
                    let va = get_val(*a, &vals)?;
                    vals[*dst as usize] = Some(builder.ins().fneg(va));
                }
                IrInst::FAbs { dst, a } => {
                    let va = get_val(*a, &vals)?;
                    vals[*dst as usize] = Some(builder.ins().fabs(va));
                }
                IrInst::FSqrt { dst, a } => {
                    let va = get_val(*a, &vals)?;
                    vals[*dst as usize] = Some(builder.ins().sqrt(va));
                }
                IrInst::FMin { dst, a, b } => {
                    let (va, vb) = (get_val(*a, &vals)?, get_val(*b, &vals)?);
                    vals[*dst as usize] = Some(builder.ins().fmin(va, vb));
                }
                IrInst::FMax { dst, a, b } => {
                    let (va, vb) = (get_val(*a, &vals)?, get_val(*b, &vals)?);
                    vals[*dst as usize] = Some(builder.ins().fmax(va, vb));
                }
                IrInst::ICmp { dst, cc, a, b } => {
                    let (va, vb) = (get_val(*a, &vals)?, get_val(*b, &vals)?);
                    vals[*dst as usize] = Some(builder.ins().icmp(map_int_cc(*cc), va, vb));
                }
                IrInst::FCmp { dst, cc, a, b } => {
                    let (va, vb) = (get_val(*a, &vals)?, get_val(*b, &vals)?);
                    vals[*dst as usize] = Some(builder.ins().fcmp(map_float_cc(*cc), va, vb));
                }
                IrInst::Select { dst, cond, a, b } => {
                    let c = get_val(*cond, &vals)?;
                    let va = get_val(*a, &vals)?;
                    let vb = get_val(*b, &vals)?;
                    vals[*dst as usize] = Some(builder.ins().select(c, va, vb));
                }
                IrInst::SExtend { dst, to_ty, a } => {
                    let va = get_val(*a, &vals)?;
                    let target = ir_type_to_clif(*to_ty)?;
                    let src_ty = builder.func.dfg.value_type(va);
                    let res = if src_ty == target {
                        va
                    } else {
                        builder.ins().sextend(target, va)
                    };
                    vals[*dst as usize] = Some(res);
                }
                IrInst::UExtend { dst, to_ty, a } => {
                    let va = get_val(*a, &vals)?;
                    let target = ir_type_to_clif(*to_ty)?;
                    let src_ty = builder.func.dfg.value_type(va);
                    let res = if src_ty == target {
                        va
                    } else {
                        builder.ins().uextend(target, va)
                    };
                    vals[*dst as usize] = Some(res);
                }
                IrInst::IReduce { dst, to_ty, a } => {
                    let va = get_val(*a, &vals)?;
                    let target = ir_type_to_clif(*to_ty)?;
                    let src_ty = builder.func.dfg.value_type(va);
                    let res = if src_ty == target {
                        va
                    } else {
                        builder.ins().ireduce(target, va)
                    };
                    vals[*dst as usize] = Some(res);
                }
                IrInst::FPromote { dst, a } => {
                    let va = get_val(*a, &vals)?;
                    let src_ty = builder.func.dfg.value_type(va);
                    let res = if src_ty == types::F64 {
                        va
                    } else {
                        builder.ins().fpromote(types::F64, va)
                    };
                    vals[*dst as usize] = Some(res);
                }
                IrInst::FDemote { dst, a } => {
                    let va = get_val(*a, &vals)?;
                    let src_ty = builder.func.dfg.value_type(va);
                    let res = if src_ty == types::F32 {
                        va
                    } else {
                        builder.ins().fdemote(types::F32, va)
                    };
                    vals[*dst as usize] = Some(res);
                }
                IrInst::FToSInt { dst, to_ty, a } => {
                    let va = get_val(*a, &vals)?;
                    let target = ir_type_to_clif(*to_ty)?;
                    let res = match target {
                        types::I32 | types::I64 => builder.ins().fcvt_to_sint_sat(target, va),
                        types::I8 | types::I16 => {
                            let i32_val = builder.ins().fcvt_to_sint_sat(types::I32, va);
                            let (lo, hi) = if target == types::I8 {
                                (i8::MIN as i64, i8::MAX as i64)
                            } else {
                                (i16::MIN as i64, i16::MAX as i64)
                            };
                            let min_v = builder.ins().iconst(types::I32, lo);
                            let max_v = builder.ins().iconst(types::I32, hi);
                            let clamped_lo = builder.ins().smax(i32_val, min_v);
                            let clamped = builder.ins().smin(clamped_lo, max_v);
                            builder.ins().ireduce(target, clamped)
                        }
                        _ => {
                            return Err(format!(
                                "function '{}': FToSInt target type {:?} is not an integer",
                                fname, to_ty
                            ));
                        }
                    };
                    vals[*dst as usize] = Some(res);
                }
                IrInst::FToUInt { dst, to_ty, a } => {
                    let va = get_val(*a, &vals)?;
                    let target = ir_type_to_clif(*to_ty)?;
                    let res = match target {
                        types::I32 | types::I64 => builder.ins().fcvt_to_uint_sat(target, va),
                        types::I8 | types::I16 => {
                            let i32_val = builder.ins().fcvt_to_uint_sat(types::I32, va);
                            let hi = if target == types::I8 {
                                u8::MAX as i64
                            } else {
                                u16::MAX as i64
                            };
                            let max_v = builder.ins().iconst(types::I32, hi);
                            let clamped = builder.ins().umin(i32_val, max_v);
                            builder.ins().ireduce(target, clamped)
                        }
                        _ => {
                            return Err(format!(
                                "function '{}': FToUInt target type {:?} is not an integer",
                                fname, to_ty
                            ));
                        }
                    };
                    vals[*dst as usize] = Some(res);
                }
                IrInst::SIntToF { dst, to_ty, a } => {
                    let va = get_val(*a, &vals)?;
                    let target = ir_type_to_clif(*to_ty)?;
                    let src_ty = builder.func.dfg.value_type(va);
                    let widened = match src_ty {
                        types::I8 | types::I16 => builder.ins().sextend(types::I32, va),
                        _ => va,
                    };
                    vals[*dst as usize] = Some(builder.ins().fcvt_from_sint(target, widened));
                }
                IrInst::UIntToF { dst, to_ty, a } => {
                    let va = get_val(*a, &vals)?;
                    let target = ir_type_to_clif(*to_ty)?;
                    let src_ty = builder.func.dfg.value_type(va);
                    let widened = match src_ty {
                        types::I8 | types::I16 => builder.ins().uextend(types::I32, va),
                        _ => va,
                    };
                    vals[*dst as usize] = Some(builder.ins().fcvt_from_uint(target, widened));
                }
                IrInst::Bitcast { dst, to_ty, a } => {
                    let va = get_val(*a, &vals)?;
                    let target = ir_type_to_clif(*to_ty)?;
                    let src_ty = builder.func.dfg.value_type(va);
                    let res = if src_ty == target {
                        va
                    } else {
                        builder.ins().bitcast(target, MemFlagsData::new(), va)
                    };
                    vals[*dst as usize] = Some(res);
                }
                IrInst::Call {
                    func_id,
                    args,
                    dsts,
                } => {
                    let fref = *imported_funcs.entry(*func_id).or_insert_with(|| {
                        let fid = func_ids[*func_id as usize].unwrap();
                        module.declare_func_in_func(fid, builder.func)
                    });
                    let mut arg_vals = Vec::with_capacity(args.len());
                    for &a in args {
                        arg_vals.push(get_val(a, &vals)?);
                    }
                    let call_inst = builder.ins().call(fref, &arg_vals);
                    let results: Vec<Value> = builder.inst_results(call_inst).to_vec();
                    if results.len() != dsts.len() {
                        return Err(format!(
                            "function '{}': Call returned {} values, expected {}",
                            fname,
                            results.len(),
                            dsts.len()
                        ));
                    }
                    for (&d, r) in dsts.iter().zip(results.into_iter()) {
                        vals[d as usize] = Some(r);
                    }
                }
                IrInst::CallIndirect {
                    sig_id,
                    callee,
                    args,
                    dsts,
                } => {
                    let sig_ref = *imported_sigs.entry(*sig_id).or_insert_with(|| {
                        builder.import_signature(clif_sigs[*sig_id as usize].clone())
                    });
                    let callee_val = get_val(*callee, &vals)?;
                    let mut arg_vals = Vec::with_capacity(args.len());
                    for &a in args {
                        arg_vals.push(get_val(a, &vals)?);
                    }
                    let call_inst = builder.ins().call_indirect(sig_ref, callee_val, &arg_vals);
                    let results: Vec<Value> = builder.inst_results(call_inst).to_vec();
                    if results.len() != dsts.len() {
                        return Err(format!(
                            "function '{}': CallIndirect returned {} values, expected {}",
                            fname,
                            results.len(),
                            dsts.len()
                        ));
                    }
                    for (&d, r) in dsts.iter().zip(results.into_iter()) {
                        vals[d as usize] = Some(r);
                    }
                }
                IrInst::AtomicLoad { dst, ty, addr } => {
                    let cty = ir_type_to_clif(*ty)?;
                    let a = get_val(*addr, &vals)?;
                    vals[*dst as usize] =
                        Some(builder.ins().atomic_load(cty, MemFlagsData::new(), a));
                }
                IrInst::AtomicStore { val, addr } => {
                    let v = get_val(*val, &vals)?;
                    let a = get_val(*addr, &vals)?;
                    builder.ins().atomic_store(MemFlagsData::new(), v, a);
                }
                IrInst::AtomicRmw {
                    dst,
                    op,
                    ty,
                    addr,
                    val,
                } => {
                    let cty = ir_type_to_clif(*ty)?;
                    let a = get_val(*addr, &vals)?;
                    let v = get_val(*val, &vals)?;
                    vals[*dst as usize] = Some(builder.ins().atomic_rmw(
                        cty,
                        MemFlagsData::new(),
                        map_atomic_rmw_op(*op),
                        a,
                        v,
                    ));
                }
                IrInst::AtomicCas {
                    dst,
                    ty: _,
                    addr,
                    exp,
                    rep,
                } => {
                    let a = get_val(*addr, &vals)?;
                    let e = get_val(*exp, &vals)?;
                    let r = get_val(*rep, &vals)?;
                    vals[*dst as usize] =
                        Some(builder.ins().atomic_cas(MemFlagsData::new(), a, e, r));
                }
                IrInst::Fence => {
                    builder.ins().fence();
                }
                IrInst::Jump { target, args } => {
                    let mut bargs = Vec::with_capacity(args.len());
                    for &a in args {
                        bargs.push(BlockArg::Value(get_val(a, &vals)?));
                    }
                    builder.ins().jump(clif_blocks[*target as usize], &bargs);
                    terminated = true;
                }
                IrInst::BrIf {
                    cond,
                    then_blk,
                    then_args,
                    else_blk,
                    else_args,
                } => {
                    let c = get_val(*cond, &vals)?;
                    let mut targs = Vec::with_capacity(then_args.len());
                    for &a in then_args {
                        targs.push(BlockArg::Value(get_val(a, &vals)?));
                    }
                    let mut eargs = Vec::with_capacity(else_args.len());
                    for &a in else_args {
                        eargs.push(BlockArg::Value(get_val(a, &vals)?));
                    }
                    builder.ins().brif(
                        c,
                        clif_blocks[*then_blk as usize],
                        &targs,
                        clif_blocks[*else_blk as usize],
                        &eargs,
                    );
                    terminated = true;
                }
                IrInst::Switch {
                    val,
                    default_blk,
                    cases,
                } => {
                    let v = get_val(*val, &vals)?;
                    let mut sw = Switch::new();
                    for &(k, target_blk) in cases {
                        sw.set_entry(k as u128, clif_blocks[target_blk as usize]);
                    }
                    sw.emit(&mut builder, v, clif_blocks[*default_blk as usize]);
                    terminated = true;
                }
                IrInst::Return { vals: rvals } => {
                    let mut rv = Vec::with_capacity(rvals.len());
                    for &v in rvals {
                        rv.push(get_val(v, &vals)?);
                    }
                    builder.ins().return_(&rv);
                    terminated = true;
                }
                IrInst::Trap { code } => {
                    builder.ins().trap(map_trap_code(*code));
                    terminated = true;
                }
            }
        }

        if !terminated {
            builder.ins().trap(TrapCode::unwrap_user(1));
        }
    }

    builder.seal_all_blocks();
    builder.finalize(target_cfg);

    Ok(())
}
