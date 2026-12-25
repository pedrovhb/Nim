//! Comprehensive end-to-end integration tests for `nim_cranelift` (NCLF v1 -> Cranelift 0.139.1).

use std::ffi::CString;
use std::fs;
use std::process::Command;

use nim_cranelift::aot::{AotOptions, compile_aot};
use nim_cranelift::ffi::{
    nim_clif_aot_bytes, nim_clif_aot_file, nim_clif_free_bytes, nim_clif_jit_bytes,
    nim_clif_last_error,
};
use nim_cranelift::ir::{
    DATA_FLAG_TLS, DATA_FLAG_WRITABLE, DATA_FLAG_ZERO_INIT, HDR_FLAG_OPT_SPEED, HDR_FLAG_PIC,
    HDR_FLAG_VERIFY_IR, IrType, NCLF_MAGIC, NO_ENTRY_FUNC, SIG_FLAG_HAS_SRET, parse_nclf,
};
use nim_cranelift::jit::{JitOptions, run_jit};

/// Little-endian NCLF v1 binary encoder used by tests so every test exercises
/// the exact binary wire format parser alongside compilation and execution.
struct NclfBuilder {
    flags: u16,
    arch: u8,
    strings: Vec<String>,
    sigs: Vec<(u8, u8, Vec<u8>, Vec<u8>)>,
    funcs: Vec<(u32, u32, u8)>,
    data: Vec<DataDef>,
    bodies: Vec<FuncBodyBuilder>,
    entry_func_id: u32,
}

struct DataDef {
    name_str: u32,
    linkage: u8,
    flags: u8,
    align: u32,
    size: u32,
    init_bytes: Vec<u8>,
    relocs: Vec<(u32, u8, u32, i64)>,
}

struct FuncBodyBuilder {
    func_id: u32,
    val_count: u32,
    stack_slots: Vec<(u32, u8)>,
    vars: Vec<u8>,
    block_params: Vec<Vec<u8>>,
    block_insts: Vec<(u32, Vec<u8>)>,
}

impl NclfBuilder {
    fn new() -> Self {
        Self {
            flags: HDR_FLAG_VERIFY_IR | HDR_FLAG_PIC,
            arch: 0, // x86_64
            strings: Vec::new(),
            sigs: Vec::new(),
            funcs: Vec::new(),
            data: Vec::new(),
            bodies: Vec::new(),
            entry_func_id: NO_ENTRY_FUNC,
        }
    }

    fn intern(&mut self, s: &str) -> u32 {
        if let Some(pos) = self.strings.iter().position(|x| x == s) {
            return pos as u32;
        }
        let id = self.strings.len() as u32;
        self.strings.push(s.to_string());
        id
    }

    fn add_sig(&mut self, call_conv: u8, flags: u8, params: &[IrType], rets: &[IrType]) -> u32 {
        let id = self.sigs.len() as u32;
        self.sigs.push((
            call_conv,
            flags,
            params.iter().map(|t| *t as u8).collect(),
            rets.iter().map(|t| *t as u8).collect(),
        ));
        id
    }

    fn add_func(&mut self, name: &str, sig_id: u32, linkage: u8) -> u32 {
        let name_str = self.intern(name);
        let id = self.funcs.len() as u32;
        self.funcs.push((name_str, sig_id, linkage));
        id
    }

    fn add_data(
        &mut self,
        name: &str,
        linkage: u8,
        flags: u8,
        align: u32,
        size: u32,
        init_bytes: Vec<u8>,
        relocs: Vec<(u32, u8, u32, i64)>,
    ) -> u32 {
        let name_str = self.intern(name);
        let id = self.data.len() as u32;
        self.data.push(DataDef {
            name_str,
            linkage,
            flags,
            align,
            size,
            init_bytes,
            relocs,
        });
        id
    }

    fn add_body(&mut self, body: FuncBodyBuilder) {
        self.bodies.push(body);
    }

    fn encode(&self) -> Vec<u8> {
        let mut out = Vec::new();
        // Header (12 bytes)
        out.extend_from_slice(&NCLF_MAGIC);
        out.extend_from_slice(&1u16.to_le_bytes());
        out.extend_from_slice(&self.flags.to_le_bytes());
        out.push(self.arch);
        out.extend_from_slice(&[0u8, 0, 0]);

        // 1. Strings
        out.extend_from_slice(&(self.strings.len() as u32).to_le_bytes());
        for s in &self.strings {
            out.extend_from_slice(&(s.len() as u32).to_le_bytes());
            out.extend_from_slice(s.as_bytes());
        }

        // 2. Signatures
        out.extend_from_slice(&(self.sigs.len() as u32).to_le_bytes());
        for (cc, fl, params, rets) in &self.sigs {
            out.push(*cc);
            out.push(*fl);
            out.extend_from_slice(&(params.len() as u16).to_le_bytes());
            out.extend_from_slice(params);
            out.extend_from_slice(&(rets.len() as u16).to_le_bytes());
            out.extend_from_slice(rets);
        }

        // 3. Functions
        out.extend_from_slice(&(self.funcs.len() as u32).to_le_bytes());
        for (name_str, sig_id, linkage) in &self.funcs {
            out.extend_from_slice(&name_str.to_le_bytes());
            out.extend_from_slice(&sig_id.to_le_bytes());
            out.push(*linkage);
        }

        // 4. Data Objects
        out.extend_from_slice(&(self.data.len() as u32).to_le_bytes());
        for d in &self.data {
            out.extend_from_slice(&d.name_str.to_le_bytes());
            out.push(d.linkage);
            out.push(d.flags);
            out.extend_from_slice(&d.align.to_le_bytes());
            out.extend_from_slice(&d.size.to_le_bytes());
            let zero_init = (d.flags & DATA_FLAG_ZERO_INIT) != 0;
            if d.linkage != 0 && !zero_init {
                assert_eq!(d.init_bytes.len(), d.size as usize);
                out.extend_from_slice(&d.init_bytes);
            }
            if d.linkage != 0 {
                out.extend_from_slice(&(d.relocs.len() as u32).to_le_bytes());
                for (off, kind, target, addend) in &d.relocs {
                    out.extend_from_slice(&off.to_le_bytes());
                    out.push(*kind);
                    out.extend_from_slice(&target.to_le_bytes());
                    out.extend_from_slice(&addend.to_le_bytes());
                }
            }
        }

        // 5. Bodies
        out.extend_from_slice(&(self.bodies.len() as u32).to_le_bytes());
        for b in &self.bodies {
            out.extend_from_slice(&b.func_id.to_le_bytes());
            out.extend_from_slice(&b.val_count.to_le_bytes());
            out.extend_from_slice(&(b.stack_slots.len() as u32).to_le_bytes());
            for (sz, align_shift) in &b.stack_slots {
                out.extend_from_slice(&sz.to_le_bytes());
                out.push(*align_shift);
            }
            out.extend_from_slice(&(b.vars.len() as u32).to_le_bytes());
            out.extend_from_slice(&b.vars);
            out.extend_from_slice(&(b.block_params.len() as u32).to_le_bytes());
            for bp in &b.block_params {
                out.extend_from_slice(&(bp.len() as u16).to_le_bytes());
                out.extend_from_slice(bp);
            }
            for (icount, ibytes) in &b.block_insts {
                out.extend_from_slice(&icount.to_le_bytes());
                out.extend_from_slice(ibytes);
            }
        }

        // 6. Footer
        out.extend_from_slice(&self.entry_func_id.to_le_bytes());
        out
    }
}

impl FuncBodyBuilder {
    fn new(func_id: u32) -> Self {
        Self {
            func_id,
            val_count: 0,
            stack_slots: Vec::new(),
            vars: Vec::new(),
            block_params: Vec::new(),
            block_insts: Vec::new(),
        }
    }

    fn new_val(&mut self) -> u32 {
        let v = self.val_count;
        self.val_count += 1;
        v
    }

    fn add_slot(&mut self, size: u32, align_shift: u8) -> u32 {
        let id = self.stack_slots.len() as u32;
        self.stack_slots.push((size, align_shift));
        id
    }

    fn add_var(&mut self, ty: IrType) -> u32 {
        let id = self.vars.len() as u32;
        self.vars.push(ty as u8);
        id
    }

    fn add_block(&mut self, params: &[IrType]) -> u32 {
        let id = self.block_params.len() as u32;
        self.block_params.push(params.iter().map(|t| *t as u8).collect());
        self.block_insts.push((0, Vec::new()));
        id
    }

    fn emit(&mut self, blk: u32, op: u8, f: impl FnOnce(&mut Vec<u8>)) {
        let (cnt, buf) = &mut self.block_insts[blk as usize];
        *cnt += 1;
        buf.push(op);
        f(buf);
    }

    fn param(&mut self, blk: u32, idx: u16) -> u32 {
        let d = self.new_val();
        self.emit(blk, 0x01, |b| {
            b.extend_from_slice(&d.to_le_bytes());
            b.extend_from_slice(&idx.to_le_bytes());
        });
        d
    }

    fn iconst(&mut self, blk: u32, ty: IrType, val: i64) -> u32 {
        let d = self.new_val();
        self.emit(blk, 0x02, |b| {
            b.extend_from_slice(&d.to_le_bytes());
            b.push(ty as u8);
            b.extend_from_slice(&val.to_le_bytes());
        });
        d
    }

    fn f32const(&mut self, blk: u32, val: f32) -> u32 {
        let d = self.new_val();
        self.emit(blk, 0x03, |b| {
            b.extend_from_slice(&d.to_le_bytes());
            b.extend_from_slice(&val.to_bits().to_le_bytes());
        });
        d
    }

    fn f64const(&mut self, blk: u32, val: f64) -> u32 {
        let d = self.new_val();
        self.emit(blk, 0x04, |b| {
            b.extend_from_slice(&d.to_le_bytes());
            b.extend_from_slice(&val.to_bits().to_le_bytes());
        });
        d
    }

    fn stack_addr(&mut self, blk: u32, slot: u32, offset: i32) -> u32 {
        let d = self.new_val();
        self.emit(blk, 0x05, |b| {
            b.extend_from_slice(&d.to_le_bytes());
            b.extend_from_slice(&slot.to_le_bytes());
            b.extend_from_slice(&offset.to_le_bytes());
        });
        d
    }

    fn data_addr(&mut self, blk: u32, data_id: u32) -> u32 {
        let d = self.new_val();
        self.emit(blk, 0x06, |b| {
            b.extend_from_slice(&d.to_le_bytes());
            b.extend_from_slice(&data_id.to_le_bytes());
        });
        d
    }

    fn func_addr(&mut self, blk: u32, func_id: u32) -> u32 {
        let d = self.new_val();
        self.emit(blk, 0x07, |b| {
            b.extend_from_slice(&d.to_le_bytes());
            b.extend_from_slice(&func_id.to_le_bytes());
        });
        d
    }

    fn var_get(&mut self, blk: u32, var_id: u32) -> u32 {
        let d = self.new_val();
        self.emit(blk, 0x08, |b| {
            b.extend_from_slice(&d.to_le_bytes());
            b.extend_from_slice(&var_id.to_le_bytes());
        });
        d
    }

    fn var_set(&mut self, blk: u32, var_id: u32, val: u32) {
        self.emit(blk, 0x09, |b| {
            b.extend_from_slice(&var_id.to_le_bytes());
            b.extend_from_slice(&val.to_le_bytes());
        });
    }

    fn load(&mut self, blk: u32, ty: IrType, addr: u32, offset: i32, flags: u8) -> u32 {
        let d = self.new_val();
        self.emit(blk, 0x10, |b| {
            b.extend_from_slice(&d.to_le_bytes());
            b.push(ty as u8);
            b.extend_from_slice(&addr.to_le_bytes());
            b.extend_from_slice(&offset.to_le_bytes());
            b.push(flags);
        });
        d
    }

    fn store(&mut self, blk: u32, val: u32, addr: u32, offset: i32, flags: u8) {
        self.emit(blk, 0x11, |b| {
            b.extend_from_slice(&val.to_le_bytes());
            b.extend_from_slice(&addr.to_le_bytes());
            b.extend_from_slice(&offset.to_le_bytes());
            b.push(flags);
        });
    }

    fn memcpy(&mut self, blk: u32, dst: u32, src: u32, size: u32) {
        self.emit(blk, 0x12, |b| {
            b.extend_from_slice(&dst.to_le_bytes());
            b.extend_from_slice(&src.to_le_bytes());
            b.extend_from_slice(&size.to_le_bytes());
        });
    }

    fn memset(&mut self, blk: u32, dst: u32, byte_val: u32, size: u32) {
        self.emit(blk, 0x13, |b| {
            b.extend_from_slice(&dst.to_le_bytes());
            b.extend_from_slice(&byte_val.to_le_bytes());
            b.extend_from_slice(&size.to_le_bytes());
        });
    }

    fn memcpy_dyn(&mut self, blk: u32, dst: u32, src: u32, len: u32) {
        self.emit(blk, 0x14, |b| {
            b.extend_from_slice(&dst.to_le_bytes());
            b.extend_from_slice(&src.to_le_bytes());
            b.extend_from_slice(&len.to_le_bytes());
        });
    }

    fn memset_dyn(&mut self, blk: u32, dst: u32, byte_val: u32, len: u32) {
        self.emit(blk, 0x15, |b| {
            b.extend_from_slice(&dst.to_le_bytes());
            b.extend_from_slice(&byte_val.to_le_bytes());
            b.extend_from_slice(&len.to_le_bytes());
        });
    }

    fn binop(&mut self, blk: u32, op: u8, a: u32, b_val: u32) -> u32 {
        let d = self.new_val();
        self.emit(blk, op, |b| {
            b.extend_from_slice(&d.to_le_bytes());
            b.extend_from_slice(&a.to_le_bytes());
            b.extend_from_slice(&b_val.to_le_bytes());
        });
        d
    }

    fn unop(&mut self, blk: u32, op: u8, a: u32) -> u32 {
        let d = self.new_val();
        self.emit(blk, op, |b| {
            b.extend_from_slice(&d.to_le_bytes());
            b.extend_from_slice(&a.to_le_bytes());
        });
        d
    }

    fn bitop(&mut self, blk: u32, kind: u8, a: u32) -> u32 {
        let d = self.new_val();
        self.emit(blk, 0x2F, |b| {
            b.extend_from_slice(&d.to_le_bytes());
            b.push(kind);
            b.extend_from_slice(&a.to_le_bytes());
        });
        d
    }

    fn ovf(&mut self, blk: u32, op: u8, a: u32, b_val: u32) -> (u32, u32) {
        let dr = self.new_val();
        let do_ = self.new_val();
        self.emit(blk, op, |b| {
            b.extend_from_slice(&dr.to_le_bytes());
            b.extend_from_slice(&do_.to_le_bytes());
            b.extend_from_slice(&a.to_le_bytes());
            b.extend_from_slice(&b_val.to_le_bytes());
        });
        (dr, do_)
    }

    fn icmp(&mut self, blk: u32, cc: u8, a: u32, b_val: u32) -> u32 {
        let d = self.new_val();
        self.emit(blk, 0x50, |b| {
            b.extend_from_slice(&d.to_le_bytes());
            b.push(cc);
            b.extend_from_slice(&a.to_le_bytes());
            b.extend_from_slice(&b_val.to_le_bytes());
        });
        d
    }

    fn fcmp(&mut self, blk: u32, cc: u8, a: u32, b_val: u32) -> u32 {
        let d = self.new_val();
        self.emit(blk, 0x51, |b| {
            b.extend_from_slice(&d.to_le_bytes());
            b.push(cc);
            b.extend_from_slice(&a.to_le_bytes());
            b.extend_from_slice(&b_val.to_le_bytes());
        });
        d
    }

    fn select(&mut self, blk: u32, cond: u32, a: u32, b_val: u32) -> u32 {
        let d = self.new_val();
        self.emit(blk, 0x52, |b| {
            b.extend_from_slice(&d.to_le_bytes());
            b.extend_from_slice(&cond.to_le_bytes());
            b.extend_from_slice(&a.to_le_bytes());
            b.extend_from_slice(&b_val.to_le_bytes());
        });
        d
    }

    fn conv(&mut self, blk: u32, op: u8, to_ty: IrType, a: u32) -> u32 {
        let d = self.new_val();
        self.emit(blk, op, |b| {
            b.extend_from_slice(&d.to_le_bytes());
            b.push(to_ty as u8);
            b.extend_from_slice(&a.to_le_bytes());
        });
        d
    }

    fn call(&mut self, blk: u32, func_id: u32, args: &[u32], retc: usize) -> Vec<u32> {
        let mut dsts = Vec::with_capacity(retc);
        for _ in 0..retc {
            dsts.push(self.new_val());
        }
        let dsts_clone = dsts.clone();
        self.emit(blk, 0x70, |b| {
            b.extend_from_slice(&func_id.to_le_bytes());
            b.extend_from_slice(&(args.len() as u16).to_le_bytes());
            for a in args {
                b.extend_from_slice(&a.to_le_bytes());
            }
            b.extend_from_slice(&(dsts_clone.len() as u16).to_le_bytes());
            for d in &dsts_clone {
                b.extend_from_slice(&d.to_le_bytes());
            }
        });
        dsts
    }

    fn call_indirect(
        &mut self,
        blk: u32,
        sig_id: u32,
        callee: u32,
        args: &[u32],
        retc: usize,
    ) -> Vec<u32> {
        let mut dsts = Vec::with_capacity(retc);
        for _ in 0..retc {
            dsts.push(self.new_val());
        }
        let dsts_clone = dsts.clone();
        self.emit(blk, 0x71, |b| {
            b.extend_from_slice(&sig_id.to_le_bytes());
            b.extend_from_slice(&callee.to_le_bytes());
            b.extend_from_slice(&(args.len() as u16).to_le_bytes());
            for a in args {
                b.extend_from_slice(&a.to_le_bytes());
            }
            b.extend_from_slice(&(dsts_clone.len() as u16).to_le_bytes());
            for d in &dsts_clone {
                b.extend_from_slice(&d.to_le_bytes());
            }
        });
        dsts
    }

    fn atomic_load(&mut self, blk: u32, ty: IrType, addr: u32) -> u32 {
        let d = self.new_val();
        self.emit(blk, 0x78, |b| {
            b.extend_from_slice(&d.to_le_bytes());
            b.push(ty as u8);
            b.extend_from_slice(&addr.to_le_bytes());
        });
        d
    }

    fn atomic_store(&mut self, blk: u32, val: u32, addr: u32) {
        self.emit(blk, 0x79, |b| {
            b.extend_from_slice(&val.to_le_bytes());
            b.extend_from_slice(&addr.to_le_bytes());
        });
    }

    fn atomic_rmw(&mut self, blk: u32, op: u8, ty: IrType, addr: u32, val: u32) -> u32 {
        let d = self.new_val();
        self.emit(blk, 0x7A, |b| {
            b.extend_from_slice(&d.to_le_bytes());
            b.push(op);
            b.push(ty as u8);
            b.extend_from_slice(&addr.to_le_bytes());
            b.extend_from_slice(&val.to_le_bytes());
        });
        d
    }

    fn atomic_cas(&mut self, blk: u32, ty: IrType, addr: u32, exp: u32, rep: u32) -> u32 {
        let d = self.new_val();
        self.emit(blk, 0x7B, |b| {
            b.extend_from_slice(&d.to_le_bytes());
            b.push(ty as u8);
            b.extend_from_slice(&addr.to_le_bytes());
            b.extend_from_slice(&exp.to_le_bytes());
            b.extend_from_slice(&rep.to_le_bytes());
        });
        d
    }

    fn fence(&mut self, blk: u32) {
        self.emit(blk, 0x7C, |_| {});
    }

    fn jump(&mut self, blk: u32, target: u32, args: &[u32]) {
        self.emit(blk, 0x80, |b| {
            b.extend_from_slice(&target.to_le_bytes());
            b.extend_from_slice(&(args.len() as u16).to_le_bytes());
            for a in args {
                b.extend_from_slice(&a.to_le_bytes());
            }
        });
    }

    fn brif(
        &mut self,
        blk: u32,
        cond: u32,
        then_blk: u32,
        then_args: &[u32],
        else_blk: u32,
        else_args: &[u32],
    ) {
        self.emit(blk, 0x81, |b| {
            b.extend_from_slice(&cond.to_le_bytes());
            b.extend_from_slice(&then_blk.to_le_bytes());
            b.extend_from_slice(&(then_args.len() as u16).to_le_bytes());
            for a in then_args {
                b.extend_from_slice(&a.to_le_bytes());
            }
            b.extend_from_slice(&else_blk.to_le_bytes());
            b.extend_from_slice(&(else_args.len() as u16).to_le_bytes());
            for a in else_args {
                b.extend_from_slice(&a.to_le_bytes());
            }
        });
    }

    fn switch(&mut self, blk: u32, val: u32, default_blk: u32, cases: &[(u64, u32)]) {
        self.emit(blk, 0x82, |b| {
            b.extend_from_slice(&val.to_le_bytes());
            b.extend_from_slice(&default_blk.to_le_bytes());
            b.extend_from_slice(&(cases.len() as u32).to_le_bytes());
            for (k, target) in cases {
                b.extend_from_slice(&k.to_le_bytes());
                b.extend_from_slice(&target.to_le_bytes());
            }
        });
    }

    fn ret(&mut self, blk: u32, vals: &[u32]) {
        self.emit(blk, 0x83, |b| {
            b.extend_from_slice(&(vals.len() as u16).to_le_bytes());
            for v in vals {
                b.extend_from_slice(&v.to_le_bytes());
            }
        });
    }

    fn trap(&mut self, blk: u32, code: u8) {
        self.emit(blk, 0x84, |b| b.push(code));
    }
}

fn jit_run_bytes(bytes: &[u8]) -> i32 {
    let ir = parse_nclf(bytes).expect("parse_nclf failed");
    let out = run_jit(
        &ir,
        &JitOptions {
            load_libs: vec![],
            opt_speed: false,
            verify_ir: true,
            dump_clif: true,
            program_args: vec![],
        },
    )
    .expect("run_jit failed");
    assert!(!out.clif_dump.is_empty());
    out.exit_code
}

#[test]
fn test_malformed_nclf_errors() {
    assert!(parse_nclf(b"BAD!").unwrap_err().contains("offset 0x0"));
    let mut bad_ver = vec![b'N', b'C', b'L', b'F', 2, 0, 0, 0, 0, 0, 0, 0];
    assert!(parse_nclf(&bad_ver).unwrap_err().contains("version 2"));
    bad_ver[4] = 1;
    bad_ver[9] = 7;
    assert!(parse_nclf(&bad_ver).unwrap_err().contains("reserved"));

    let m = NclfBuilder::new();
    let mut bytes = m.encode();
    assert!(parse_nclf(&bytes).is_ok());
    bytes.push(0xAA);
    assert!(parse_nclf(&bytes).unwrap_err().contains("trailing"));
}

#[test]
fn test_arith_bitwise_floats_convs_cmp_select() {
    let mut m = NclfBuilder::new();
    let sig_main = m.add_sig(0, 0, &[], &[IrType::I32]);
    let f_main = m.add_func("main", sig_main, 2);
    m.entry_func_id = f_main;

    let mut b = FuncBodyBuilder::new(f_main);
    let blk0 = b.add_block(&[]);

    // Integer arithmetic: ((10 + 32) - 2) * 3 = 120; 120 / 5 = 24; 24 % 7 = 3; -(-3) = 3
    let c10 = b.iconst(blk0, IrType::I64, 10);
    let c32 = b.iconst(blk0, IrType::I64, 32);
    let c2 = b.iconst(blk0, IrType::I64, 2);
    let c3 = b.iconst(blk0, IrType::I64, 3);
    let c5 = b.iconst(blk0, IrType::I64, 5);
    let c7 = b.iconst(blk0, IrType::I64, 7);
    let t1 = b.binop(blk0, 0x20, c10, c32); // 42
    let t2 = b.binop(blk0, 0x21, t1, c2); // 40
    let t3 = b.binop(blk0, 0x22, t2, c3); // 120
    let t4 = b.binop(blk0, 0x23, t3, c5); // 24 (sdiv)
    let t5 = b.binop(blk0, 0x25, t4, c7); // 3 (srem)
    let neg_t5 = b.unop(blk0, 0x27, t5); // -3
    let pos_t5 = b.unop(blk0, 0x27, neg_t5); // 3
    // Unsigned div/rem: 25 / 4 = 6, 25 % 4 = 1 -> sum = 10
    let c25 = b.iconst(blk0, IrType::I64, 25);
    let c4 = b.iconst(blk0, IrType::I64, 4);
    let ud = b.binop(blk0, 0x24, c25, c4); // 6
    let ur = b.binop(blk0, 0x26, c25, c4); // 1
    let mut acc = b.binop(blk0, 0x20, pos_t5, ud); // 9
    acc = b.binop(blk0, 0x20, acc, ur); // 10

    // Bitwise: (0xF0 & 0x3C) = 0x30; (0x30 | 0x05) = 0x35; (0x35 ^ 0x0F) = 0x3A (58)
    let cf0 = b.iconst(blk0, IrType::I32, 0xF0);
    let c3c = b.iconst(blk0, IrType::I32, 0x3C);
    let c05 = b.iconst(blk0, IrType::I32, 0x05);
    let c0f = b.iconst(blk0, IrType::I32, 0x0F);
    let ba = b.binop(blk0, 0x28, cf0, c3c);
    let bo = b.binop(blk0, 0x29, ba, c05);
    let bx = b.binop(blk0, 0x2A, bo, c0f); // 0x3A = 58
    let bn = b.unop(blk0, 0x2B, bx);
    let bn2 = b.unop(blk0, 0x2B, bn); // 58
    let sh1 = b.iconst(blk0, IrType::I32, 1);
    let shl = b.binop(blk0, 0x2C, bn2, sh1); // 116
    let ushr = b.binop(blk0, 0x2E, shl, sh1); // 58
    let neg8 = b.iconst(blk0, IrType::I32, -8);
    let sshr = b.binop(blk0, 0x2D, neg8, sh1); // -4
    // BitOp on 0x0000_0008 (i32): clz=28, ctz=3, popcnt=1 -> 32
    let c8_32 = b.iconst(blk0, IrType::I32, 8);
    let clz = b.bitop(blk0, 0, c8_32); // 28
    let ctz = b.bitop(blk0, 1, c8_32); // 3
    let pop = b.bitop(blk0, 2, c8_32); // 1
    let bsw = b.bitop(blk0, 3, c8_32); // 0x0800_0000
    let bsw2 = b.bitop(blk0, 3, bsw); // 8
    let brev = b.bitop(blk0, 4, c8_32);
    let brev2 = b.bitop(blk0, 4, brev); // 8

    // Check bsw2 == 8 and brev2 == 8 using ICmp + Select
    let eq_bsw = b.icmp(blk0, 0, bsw2, c8_32);
    let eq_rev = b.icmp(blk0, 0, brev2, c8_32);
    let both_ok = b.binop(blk0, 0x28, eq_bsw, eq_rev);
    let c1_32 = b.iconst(blk0, IrType::I32, 1);
    let c0_32 = b.iconst(blk0, IrType::I32, 0);
    let bit_bonus = b.select(blk0, both_ok, c1_32, c0_32); // 1

    // Float math: sqrt(16.0) = 4.0; fmin(4.0, 9.0) = 4.0; fmax(-2.5, 1.5) = 1.5; fabs(-1.5) = 1.5
    // (4.0 + 1.5) * 2.0 - 1.0 = 10.0; 10.0 / 2.0 = 5.0
    let f16 = b.f64const(blk0, 16.0);
    let f9 = b.f64const(blk0, 9.0);
    let fm25 = b.f64const(blk0, -2.5);
    let f15 = b.f64const(blk0, 1.5);
    let f2 = b.f64const(blk0, 2.0);
    let f1 = b.f64const(blk0, 1.0);
    let sq = b.unop(blk0, 0x46, f16); // 4.0
    let mn = b.binop(blk0, 0x47, sq, f9); // 4.0
    let mx = b.binop(blk0, 0x48, fm25, f15); // 1.5
    let fn_ = b.unop(blk0, 0x44, mx); // -1.5
    let fa = b.unop(blk0, 0x45, fn_); // 1.5
    let fsum = b.binop(blk0, 0x40, mn, fa); // 5.5
    let fprod = b.binop(blk0, 0x42, fsum, f2); // 11.0
    let fsub = b.binop(blk0, 0x41, fprod, f1); // 10.0
    let fdiv = b.binop(blk0, 0x43, fsub, f2); // 5.0

    // Promote/Demote + F32Const + Bitcast + FCmp (including NaN Unordered) + Int<->Float convs
    let f32_v = b.unop(blk0, 0x64, fdiv); // 5.0f32
    let f32_c = b.f32const(blk0, 5.0f32);
    let f32_eq = b.fcmp(blk0, 0, f32_v, f32_c); // 1
    let f32_bits = b.conv(blk0, 0x69, IrType::I32, f32_v);
    let f32_back = b.conv(blk0, 0x69, IrType::F32, f32_bits);
    let f64_back = b.unop(blk0, 0x63, f32_back); // 5.0f64
    let f_eq = b.fcmp(blk0, 0, f64_back, fdiv); // 1 (eq)
    let fnan = b.f64const(blk0, f64::NAN);
    let f_uno = b.fcmp(blk0, 7, fnan, fdiv); // 1 (uno)
    let f_ord = b.fcmp(blk0, 6, f64_back, fdiv); // 1 (ord)
    let f_i8 = b.conv(blk0, 0x65, IrType::I8, f64_back); // 5i8
    let f_u16 = b.conv(blk0, 0x66, IrType::I16, f64_back); // 5u16
    let i8_to_f32 = b.conv(blk0, 0x67, IrType::F32, f_i8); // 5.0f32
    let u16_to_f64 = b.conv(blk0, 0x68, IrType::F64, f_u16); // 5.0f64
    let i32_from_f32 = b.conv(blk0, 0x65, IrType::I32, i8_to_f32); // 5
    let i64_from_f64 = b.conv(blk0, 0x65, IrType::I64, u16_to_f64); // 5

    // Extend / Reduce check: (-1i8) sextend->i32 = -1; uextend->i32 = 255 -> sum = 254 -> ireduce->i8 = -2
    let m1_i8 = b.iconst(blk0, IrType::I8, -1);
    let sx = b.conv(blk0, 0x60, IrType::I32, m1_i8); // -1
    let ux = b.conv(blk0, 0x61, IrType::I32, m1_i8); // 255
    let ext_sum = b.binop(blk0, 0x20, sx, ux); // 254

    // Combine everything into a deterministic i32 checksum:
    // acc(10) + ushr(58) + sshr(-4) + clz(28) + ctz(3) + pop(1) + bit_bonus(1)
    // + f32_eq(1) + f_eq(1) + f_uno(1) + f_ord(1) + i32_from_f32(5) + i64_from_f64(5) + ext_sum(254)
    // = 365
    let acc32 = b.conv(blk0, 0x62, IrType::I32, acc);
    let i64_32 = b.conv(blk0, 0x62, IrType::I32, i64_from_f64);
    let f32eq32 = b.conv(blk0, 0x61, IrType::I32, f32_eq);
    let feq32 = b.conv(blk0, 0x61, IrType::I32, f_eq);
    let funo32 = b.conv(blk0, 0x61, IrType::I32, f_uno);
    let ford32 = b.conv(blk0, 0x61, IrType::I32, f_ord);

    let mut s = b.binop(blk0, 0x20, acc32, ushr);
    s = b.binop(blk0, 0x20, s, sshr);
    s = b.binop(blk0, 0x20, s, clz);
    s = b.binop(blk0, 0x20, s, ctz);
    s = b.binop(blk0, 0x20, s, pop);
    s = b.binop(blk0, 0x20, s, bit_bonus);
    s = b.binop(blk0, 0x20, s, f32eq32);
    s = b.binop(blk0, 0x20, s, feq32);
    s = b.binop(blk0, 0x20, s, funo32);
    s = b.binop(blk0, 0x20, s, ford32);
    s = b.binop(blk0, 0x20, s, i32_from_f32);
    s = b.binop(blk0, 0x20, s, i64_32);
    s = b.binop(blk0, 0x20, s, ext_sum);
    b.ret(blk0, &[s]);

    m.add_body(b);
    let res = jit_run_bytes(&m.encode());
    assert_eq!(res, 365);
}

#[test]
fn test_checked_overflow_all_ops_and_widths() {
    let mut m = NclfBuilder::new();
    let sig_main = m.add_sig(0, 0, &[], &[IrType::I32]);
    let f_main = m.add_func("main", sig_main, 2);
    m.entry_func_id = f_main;

    let mut b = FuncBodyBuilder::new(f_main);
    let blk0 = b.add_block(&[]);

    let mut mask = b.iconst(blk0, IrType::I32, 0);
    let add_bit = |b: &mut FuncBodyBuilder, mask: &mut u32, flag_i8: u32, bit: i64| {
        let ext = b.conv(blk0, 0x61, IrType::I32, flag_i8);
        let sh = b.iconst(blk0, IrType::I32, bit);
        let shifted = b.binop(blk0, 0x2C, ext, sh);
        *mask = b.binop(blk0, 0x29, *mask, shifted);
    };

    // 1. I64 SAddOvf: no ovf (10+20) -> bit 0 = 0; ovf (i64::MAX + 1) -> bit 1 = 1
    let a = b.iconst(blk0, IrType::I64, 10);
    let c = b.iconst(blk0, IrType::I64, 20);
    let (_, o0) = b.ovf(blk0, 0x30, a, c);
    add_bit(&mut b, &mut mask, o0, 0);
    let imax = b.iconst(blk0, IrType::I64, i64::MAX);
    let one64 = b.iconst(blk0, IrType::I64, 1);
    let (_, o1) = b.ovf(blk0, 0x30, imax, one64);
    add_bit(&mut b, &mut mask, o1, 1);

    // 2. I64 SSubOvf: no ovf (20-10) -> bit 2 = 0; ovf (i64::MIN - 1) -> bit 3 = 1
    let (_, o2) = b.ovf(blk0, 0x31, c, a);
    add_bit(&mut b, &mut mask, o2, 2);
    let imin = b.iconst(blk0, IrType::I64, i64::MIN);
    let (_, o3) = b.ovf(blk0, 0x31, imin, one64);
    add_bit(&mut b, &mut mask, o3, 3);

    // 3. I64 SMulOvf: no ovf (1000 * -2000) -> bit 4 = 0; ovf (i64::MAX * 2) -> bit 5 = 1
    let c1000 = b.iconst(blk0, IrType::I64, 1000);
    let cm2000 = b.iconst(blk0, IrType::I64, -2000);
    let (_, o4) = b.ovf(blk0, 0x32, c1000, cm2000);
    add_bit(&mut b, &mut mask, o4, 4);
    let two64 = b.iconst(blk0, IrType::I64, 2);
    let (_, o5) = b.ovf(blk0, 0x32, imax, two64);
    add_bit(&mut b, &mut mask, o5, 5);

    // 4. I64 UAddOvf: no ovf -> bit 6 = 0; ovf (u64::MAX + 1) -> bit 7 = 1
    let (_, o6) = b.ovf(blk0, 0x33, a, c);
    add_bit(&mut b, &mut mask, o6, 6);
    let umax = b.iconst(blk0, IrType::I64, -1i64);
    let (_, o7) = b.ovf(blk0, 0x33, umax, one64);
    add_bit(&mut b, &mut mask, o7, 7);

    // 5. I64 USubOvf: no ovf (20-10) -> bit 8 = 0; ovf (10-20) -> bit 9 = 1
    let (_, o8) = b.ovf(blk0, 0x34, c, a);
    add_bit(&mut b, &mut mask, o8, 8);
    let (_, o9) = b.ovf(blk0, 0x34, a, c);
    add_bit(&mut b, &mut mask, o9, 9);

    // 6. I64 UMulOvf: no ovf (10*20) -> bit 10 = 0; ovf (u64::MAX * 2) -> bit 11 = 1
    let (_, o10) = b.ovf(blk0, 0x35, a, c);
    add_bit(&mut b, &mut mask, o10, 10);
    let (_, o11) = b.ovf(blk0, 0x35, umax, two64);
    add_bit(&mut b, &mut mask, o11, 11);

    // 7. Narrow widths (I8 SMulOvf: 10*10=100 ok, 20*10=200 ovf; I16 UMulOvf: 200*200 ok, 300*300 ovf; I32 SAddOvf)
    let i8_10 = b.iconst(blk0, IrType::I8, 10);
    let i8_20 = b.iconst(blk0, IrType::I8, 20);
    let (_, o12) = b.ovf(blk0, 0x32, i8_10, i8_10); // 100 -> 0
    add_bit(&mut b, &mut mask, o12, 12);
    let (_, o13) = b.ovf(blk0, 0x32, i8_20, i8_10); // 200 > 127 -> 1
    add_bit(&mut b, &mut mask, o13, 13);

    let i16_200 = b.iconst(blk0, IrType::I16, 200);
    let i16_300 = b.iconst(blk0, IrType::I16, 300);
    let (_, o14) = b.ovf(blk0, 0x35, i16_200, i16_200); // 40000 <= 65535 -> 0
    add_bit(&mut b, &mut mask, o14, 14);
    let (_, o15) = b.ovf(blk0, 0x35, i16_300, i16_300); // 90000 > 65535 -> 1
    add_bit(&mut b, &mut mask, o15, 15);

    let i32_max = b.iconst(blk0, IrType::I32, i32::MAX as i64);
    let i32_1 = b.iconst(blk0, IrType::I32, 1);
    let (_, o16) = b.ovf(blk0, 0x30, i32_1, i32_1); // 0
    add_bit(&mut b, &mut mask, o16, 16);
    let (_, o17) = b.ovf(blk0, 0x30, i32_max, i32_1); // 1
    add_bit(&mut b, &mut mask, o17, 17);

    b.ret(blk0, &[mask]);
    m.add_body(b);

    let expected: i32 = (1 << 1)
        | (1 << 3)
        | (1 << 5)
        | (1 << 7)
        | (1 << 9)
        | (1 << 11)
        | (1 << 13)
        | (1 << 15)
        | (1 << 17);
    assert_eq!(jit_run_bytes(&m.encode()), expected);
}

#[test]
fn test_control_flow_brif_jump_args_switch_fib_vars_dead_insts() {
    let mut m = NclfBuilder::new();
    let sig_fib = m.add_sig(0, 0, &[IrType::I64], &[IrType::I64]);
    let sig_sw = m.add_sig(0, 0, &[IrType::I64], &[IrType::I64]);
    let sig_main = m.add_sig(0, 0, &[], &[IrType::I32]);

    let f_fib = m.add_func("fib", sig_fib, 1);
    let f_sw = m.add_func("sw_test", sig_sw, 1);
    let f_main = m.add_func("main", sig_main, 2);
    m.entry_func_id = f_main;

    // Recursive fib(n): if n <= 1 return n else fib(n-1) + fib(n-2)
    {
        let mut b = FuncBodyBuilder::new(f_fib);
        let b0 = b.add_block(&[]);
        let b_base = b.add_block(&[]);
        let b_rec = b.add_block(&[]);

        let n = b.param(b0, 0);
        let c1 = b.iconst(b0, IrType::I64, 1);
        let cond = b.icmp(b0, 3, n, c1); // sle
        b.brif(b0, cond, b_base, &[], b_rec, &[]);
        // Dead instruction after terminator (must be safely ignored!)
        let _dead = b.iconst(b0, IrType::I64, 999);
        b.trap(b0, 0);

        b.ret(b_base, &[n]);

        let c1r = b.iconst(b_rec, IrType::I64, 1);
        let c2r = b.iconst(b_rec, IrType::I64, 2);
        let nm1 = b.binop(b_rec, 0x21, n, c1r);
        let nm2 = b.binop(b_rec, 0x21, n, c2r);
        let r1 = b.call(b_rec, f_fib, &[nm1], 1)[0];
        let r2 = b.call(b_rec, f_fib, &[nm2], 1)[0];
        let sum = b.binop(b_rec, 0x20, r1, r2);
        b.ret(b_rec, &[sum]);

        m.add_body(b);
    }

    // Switch function: 10 => 100, 20 => 200, 50 => 500, default => 7
    {
        let mut b = FuncBodyBuilder::new(f_sw);
        let b0 = b.add_block(&[]);
        let b10 = b.add_block(&[]);
        let b20 = b.add_block(&[]);
        let b50 = b.add_block(&[]);
        let bdef = b.add_block(&[]);

        let x = b.param(b0, 0);
        b.switch(b0, x, bdef, &[(10, b10), (20, b20), (50, b50)]);

        let v100 = b.iconst(b10, IrType::I64, 100);
        b.ret(b10, &[v100]);
        let v200 = b.iconst(b20, IrType::I64, 200);
        b.ret(b20, &[v200]);
        let v500 = b.iconst(b50, IrType::I64, 500);
        b.ret(b50, &[v500]);
        let v7 = b.iconst(bdef, IrType::I64, 7);
        b.ret(bdef, &[v7]);

        m.add_body(b);
    }

    // main:
    //  - loop using block args summing 1..=5 (= 15)
    //  - loop using VarGet/VarSet summing 1..=4 (= 10)
    //  - fib(10) (= 55)
    //  - sw_test(20) + sw_test(99) (= 200 + 7 = 207)
    //  Total = 15 + 10 + 55 + 207 = 287
    {
        let mut b = FuncBodyBuilder::new(f_main);
        let v_sum = b.add_var(IrType::I64);
        let b0 = b.add_block(&[]);
        let b_loop = b.add_block(&[IrType::I64, IrType::I64]); // (i, acc)
        let b_body = b.add_block(&[]);
        let b_after = b.add_block(&[IrType::I64]);

        let zero = b.iconst(b0, IrType::I64, 0);
        let one = b.iconst(b0, IrType::I64, 1);
        b.var_set(b0, v_sum, zero);
        b.jump(b0, b_loop, &[one, zero]);

        let i_p = b.param(b_loop, 0);
        let acc_p = b.param(b_loop, 1);
        let c5 = b.iconst(b_loop, IrType::I64, 5);
        let cond = b.icmp(b_loop, 3, i_p, c5); // i <= 5
        b.brif(b_loop, cond, b_body, &[], b_after, &[acc_p]);

        // Inside loop body: also accumulate into v_sum when i <= 4
        let c4 = b.iconst(b_body, IrType::I64, 4);
        let le4 = b.icmp(b_body, 3, i_p, c4);
        let cur_v = b.var_get(b_body, v_sum);
        let add_v = b.binop(b_body, 0x20, cur_v, i_p);
        let next_v = b.select(b_body, le4, add_v, cur_v);
        b.var_set(b_body, v_sum, next_v);

        let next_acc = b.binop(b_body, 0x20, acc_p, i_p);
        let c1b = b.iconst(b_body, IrType::I64, 1);
        let next_i = b.binop(b_body, 0x20, i_p, c1b);
        b.jump(b_body, b_loop, &[next_i, next_acc]);

        let loop_res = b.param(b_after, 0); // 15
        let var_res = b.var_get(b_after, v_sum); // 10
        let c10 = b.iconst(b_after, IrType::I64, 10);
        let fib_res = b.call(b_after, f_fib, &[c10], 1)[0]; // 55
        let c20 = b.iconst(b_after, IrType::I64, 20);
        let c99 = b.iconst(b_after, IrType::I64, 99);
        let sw1 = b.call(b_after, f_sw, &[c20], 1)[0]; // 200
        let sw2 = b.call(b_after, f_sw, &[c99], 1)[0]; // 7

        let t1 = b.binop(b_after, 0x20, loop_res, var_res);
        let t2 = b.binop(b_after, 0x20, t1, fib_res);
        let t3 = b.binop(b_after, 0x20, t2, sw1);
        let t4 = b.binop(b_after, 0x20, t3, sw2);
        let res32 = b.conv(b_after, 0x62, IrType::I32, t4);
        b.ret(b_after, &[res32]);

        m.add_body(b);
    }

    assert_eq!(jit_run_bytes(&m.encode()), 287);
}

#[test]
fn test_stack_slots_load_store_memcpy_memset_small_large_dyn() {
    let mut m = NclfBuilder::new();
    let sig_main = m.add_sig(0, 0, &[], &[IrType::I32]);
    let f_main = m.add_func("main", sig_main, 2);
    m.entry_func_id = f_main;

    let mut b = FuncBodyBuilder::new(f_main);
    let s_small_a = b.add_slot(32, 3);
    let s_small_b = b.add_slot(32, 3);
    let s_large_a = b.add_slot(128, 3);
    let s_large_b = b.add_slot(128, 3);
    let blk0 = b.add_block(&[]);

    // 1. Small MemSet (32 bytes of 0x05) + Small MemCpy (32 bytes)
    let pa = b.stack_addr(blk0, s_small_a, 0);
    let pb = b.stack_addr(blk0, s_small_b, 0);
    let b5 = b.iconst(blk0, IrType::I8, 5);
    b.memset(blk0, pa, b5, 32);
    let v99 = b.iconst(blk0, IrType::I32, 99);
    b.store(blk0, v99, pa, 16, 1); // aligned store at offset 16
    b.memcpy(blk0, pb, pa, 32);
    let r_b0 = b.load(blk0, IrType::I8, pb, 0, 0); // 5
    let r_b16 = b.load(blk0, IrType::I32, pb, 16, 1); // 99

    // 2. Large MemSet (128 bytes of 0x07) + Large MemCpy (128 bytes)
    let pla = b.stack_addr(blk0, s_large_a, 0);
    let plb = b.stack_addr(blk0, s_large_b, 0);
    let b7 = b.iconst(blk0, IrType::I8, 7);
    b.memset(blk0, pla, b7, 128);
    b.memcpy(blk0, plb, pla, 128);
    let r_l120 = b.load(blk0, IrType::I8, plb, 120, 0); // 7

    // 3. MemSetDyn (64 bytes of 0x0B at offset 0 of pla) + MemCpyDyn (64 bytes to plb+64)
    let b11 = b.iconst(blk0, IrType::I8, 11);
    let len64 = b.iconst(blk0, IrType::I64, 64);
    b.memset_dyn(blk0, pla, b11, len64);
    let plb_hi = b.stack_addr(blk0, s_large_b, 64);
    b.memcpy_dyn(blk0, plb_hi, pla, len64);
    let r_dyn = b.load(blk0, IrType::I8, plb, 127, 0); // 11

    // Sum: 5 + 99 + 7 + 11 = 122
    let e0 = b.conv(blk0, 0x61, IrType::I32, r_b0);
    let e2 = b.conv(blk0, 0x61, IrType::I32, r_l120);
    let e3 = b.conv(blk0, 0x61, IrType::I32, r_dyn);
    let s1 = b.binop(blk0, 0x20, e0, r_b16);
    let s2 = b.binop(blk0, 0x20, s1, e2);
    let s3 = b.binop(blk0, 0x20, s2, e3);
    b.ret(blk0, &[s3]);

    m.add_body(b);
    assert_eq!(jit_run_bytes(&m.encode()), 122);
}

#[test]
fn test_multi_value_return_and_sret() {
    let mut m = NclfBuilder::new();
    // Multi-value return (i64, i64) simulating NimStringV2
    let sig_mv = m.add_sig(0, 0, &[IrType::I64, IrType::I64], &[IrType::I64, IrType::I64]);
    // sret (>16B struct = 32 bytes: 4 x i64) using SIG_FLAG_HAS_SRET
    let sig_sret = m.add_sig(0, SIG_FLAG_HAS_SRET, &[IrType::I64, IrType::I64], &[]);
    let sig_main = m.add_sig(0, 0, &[], &[IrType::I32]);

    let f_mv = m.add_func("make_pair", sig_mv, 1);
    let f_sret = m.add_func("make_big_struct", sig_sret, 1);
    let f_main = m.add_func("main", sig_main, 2);
    m.entry_func_id = f_main;

    // make_pair(a, b) -> (a + b, a * b)
    {
        let mut b = FuncBodyBuilder::new(f_mv);
        let b0 = b.add_block(&[]);
        let a = b.param(b0, 0);
        let bv = b.param(b0, 1);
        let sum = b.binop(b0, 0x20, a, bv);
        let prod = b.binop(b0, 0x22, a, bv);
        b.ret(b0, &[sum, prod]);
        m.add_body(b);
    }

    // make_big_struct(sret_ptr, base) -> stores [base, base+1, base+2, base+3]
    {
        let mut b = FuncBodyBuilder::new(f_sret);
        let b0 = b.add_block(&[]);
        let sret_ptr = b.param(b0, 0);
        let base = b.param(b0, 1);
        for i in 0..4i64 {
            let ci = b.iconst(b0, IrType::I64, i);
            let vi = b.binop(b0, 0x20, base, ci);
            b.store(b0, vi, sret_ptr, (i * 8) as i32, 0);
        }
        b.ret(b0, &[]);
        m.add_body(b);
    }

    // main:
    //   (11, 30) = make_pair(5, 6)
    //   make_big_struct(&slot, 10) -> [10, 11, 12, 13] sum = 46
    //   Total = 11 + 30 + 46 = 87
    {
        let mut b = FuncBodyBuilder::new(f_main);
        let slot = b.add_slot(32, 3);
        let b0 = b.add_block(&[]);

        let c5 = b.iconst(b0, IrType::I64, 5);
        let c6 = b.iconst(b0, IrType::I64, 6);
        let pair = b.call(b0, f_mv, &[c5, c6], 2);

        let sp = b.stack_addr(b0, slot, 0);
        let c10 = b.iconst(b0, IrType::I64, 10);
        b.call(b0, f_sret, &[sp, c10], 0);

        let f0 = b.load(b0, IrType::I64, sp, 0, 0);
        let f1 = b.load(b0, IrType::I64, sp, 8, 0);
        let f2 = b.load(b0, IrType::I64, sp, 16, 0);
        let f3 = b.load(b0, IrType::I64, sp, 24, 0);

        let mut acc = b.binop(b0, 0x20, pair[0], pair[1]);
        acc = b.binop(b0, 0x20, acc, f0);
        acc = b.binop(b0, 0x20, acc, f1);
        acc = b.binop(b0, 0x20, acc, f2);
        acc = b.binop(b0, 0x20, acc, f3);
        let res32 = b.conv(blk0_zero(), 0x62, IrType::I32, acc);
        b.ret(b0, &[res32]);
        m.add_body(b);
    }

    assert_eq!(jit_run_bytes(&m.encode()), 87);
}

fn blk0_zero() -> u32 {
    0
}

#[test]
fn test_globals_rodata_relocs_tls_and_call_indirect() {
    let mut m = NclfBuilder::new();
    let sig_fn = m.add_sig(0, 0, &[IrType::I64], &[IrType::I64]);
    let sig_main = m.add_sig(0, 0, &[], &[IrType::I32]);

    let f_triple = m.add_func("triple", sig_fn, 1);
    let f_main = m.add_func("main", sig_main, 2);
    m.entry_func_id = f_main;

    // NimStrPayload { cap: i64 = (1<<62)|5, data: "HELLO\0" } -> 8 + 6 = 14 bytes (pad to 16)
    let mut payload_bytes = Vec::new();
    let cap: i64 = (1i64 << 62) | 5;
    payload_bytes.extend_from_slice(&cap.to_le_bytes());
    payload_bytes.extend_from_slice(b"HELLO\0\0\0");
    let d_payload = m.add_data("str_payload", 1, 0, 8, 16, payload_bytes, vec![]);

    // NimStringV2 { len: 5, p: &str_payload } with data-to-data relocation at offset 8
    let mut strv2_bytes = Vec::new();
    strv2_bytes.extend_from_slice(&5i64.to_le_bytes());
    strv2_bytes.extend_from_slice(&0i64.to_le_bytes());
    let d_strv2 = m.add_data(
        "nim_str_v2",
        1,
        0,
        8,
        16,
        strv2_bytes,
        vec![(8, 0, d_payload, 0)], // DataAddr reloc -> d_payload + 0
    );

    // Vtable containing data-to-func relocation pointing to `triple`
    let d_vtable = m.add_data(
        "fn_vtable",
        1,
        0,
        8,
        8,
        vec![0u8; 8],
        vec![(0, 1, f_triple, 0)], // FuncAddr reloc -> f_triple
    );

    // Writable zero-init global and TLS global (tests JIT downgrade + AOT TLS)
    let d_global = m.add_data(
        "mut_counter",
        1,
        DATA_FLAG_WRITABLE | DATA_FLAG_ZERO_INIT,
        8,
        8,
        vec![],
        vec![],
    );
    let d_tls = m.add_data(
        "nim_err_flag",
        1,
        DATA_FLAG_WRITABLE | DATA_FLAG_TLS | DATA_FLAG_ZERO_INIT,
        1,
        1,
        vec![],
        vec![],
    );

    // triple(x) = x * 3
    {
        let mut b = FuncBodyBuilder::new(f_triple);
        let b0 = b.add_block(&[]);
        let x = b.param(b0, 0);
        let c3 = b.iconst(b0, IrType::I64, 3);
        let r = b.binop(b0, 0x22, x, c3);
        b.ret(b0, &[r]);
        m.add_body(b);
    }

    // main:
    //   1. Read NimStringV2.len (=5) and NimStringV2.p->data[0] ('H' = 72)
    //   2. Load fn ptr from fn_vtable and call_indirect(10) = 30
    //   3. Take FuncAddr(triple) and call_indirect(4) = 12
    //   4. Store 7 to mut_counter, store 1 to nim_err_flag (TLS), load both back
    //   Total = 5 + 72 + 30 + 12 + 7 + 1 = 127
    {
        let mut b = FuncBodyBuilder::new(f_main);
        let b0 = b.add_block(&[]);

        let p_sv2 = b.data_addr(b0, d_strv2);
        let slen = b.load(b0, IrType::I64, p_sv2, 0, 0); // 5
        let p_pay = b.load(b0, IrType::I64, p_sv2, 8, 0);
        let ch0 = b.load(b0, IrType::I8, p_pay, 8, 0); // 'H' = 72
        let ch0_64 = b.conv(b0, 0x61, IrType::I64, ch0);

        let p_vt = b.data_addr(b0, d_vtable);
        let fp1 = b.load(b0, IrType::I64, p_vt, 0, 0);
        let c10 = b.iconst(b0, IrType::I64, 10);
        let r1 = b.call_indirect(b0, sig_fn, fp1, &[c10], 1)[0]; // 30

        let fp2 = b.func_addr(b0, f_triple);
        let c4 = b.iconst(b0, IrType::I64, 4);
        let r2 = b.call_indirect(b0, sig_fn, fp2, &[c4], 1)[0]; // 12

        let p_g = b.data_addr(b0, d_global);
        let c7 = b.iconst(b0, IrType::I64, 7);
        b.store(b0, c7, p_g, 0, 0);
        let g_val = b.load(b0, IrType::I64, p_g, 0, 0); // 7

        let p_tls = b.data_addr(b0, d_tls);
        let c1_8 = b.iconst(b0, IrType::I8, 1);
        b.store(b0, c1_8, p_tls, 0, 0);
        let tls_val = b.load(b0, IrType::I8, p_tls, 0, 0);
        let tls_64 = b.conv(b0, 0x61, IrType::I64, tls_val); // 1

        let mut acc = b.binop(b0, 0x20, slen, ch0_64);
        acc = b.binop(b0, 0x20, acc, r1);
        acc = b.binop(b0, 0x20, acc, r2);
        acc = b.binop(b0, 0x20, acc, g_val);
        acc = b.binop(b0, 0x20, acc, tls_64);
        let res32 = b.conv(b0, 0x62, IrType::I32, acc);
        b.ret(b0, &[res32]);
        m.add_body(b);
    }

    let bytes = m.encode();
    // Verify JIT execution (with TLS downgrade)
    assert_eq!(jit_run_bytes(&bytes), 127);
    // Also verify AOT emission with real ELF TLS works cleanly
    let ir = parse_nclf(&bytes).unwrap();
    let aot = compile_aot(
        &ir,
        &AotOptions {
            module_name: "reloc_tls_test".into(),
            opt_speed: true,
            verify_ir: true,
            dump_clif: false,
        },
    )
    .expect("AOT compile with TLS + relocs failed");
    assert!(aot.object_bytes.starts_with(b"\x7fELF"));

    // Link and run the AOT binary with real ELF General Dynamic TLS + relocs + CallIndirect!
    let tmp_dir = std::env::temp_dir().join(format!("nimclif_tls_aot_{}", std::process::id()));
    fs::create_dir_all(&tmp_dir).unwrap();
    let obj_path = tmp_dir.join("reloc_tls.o");
    let bin_path = tmp_dir.join("reloc_tls_bin");
    fs::write(&obj_path, &aot.object_bytes).unwrap();
    let st = Command::new("gcc")
        .arg(&obj_path)
        .arg("-o")
        .arg(&bin_path)
        .status()
        .expect("gcc link failed for reloc_tls");
    assert!(st.success(), "gcc link failed for reloc_tls.o");
    let run = Command::new(&bin_path).output().expect("exec reloc_tls_bin failed");
    assert_eq!(run.status.code(), Some(127));
    let _ = fs::remove_dir_all(&tmp_dir);
}

#[test]
fn test_atomics_load_store_rmw_cas_fence() {
    let mut m = NclfBuilder::new();
    let sig_main = m.add_sig(0, 0, &[], &[IrType::I32]);
    let f_main = m.add_func("main", sig_main, 2);
    m.entry_func_id = f_main;

    let mut b = FuncBodyBuilder::new(f_main);
    let slot = b.add_slot(8, 3);
    let b0 = b.add_block(&[]);

    let addr = b.stack_addr(b0, slot, 0);
    let c10 = b.iconst(b0, IrType::I64, 10);
    b.atomic_store(b0, c10, addr); // *addr = 10
    b.fence(b0);

    let c5 = b.iconst(b0, IrType::I64, 5);
    let old_add = b.atomic_rmw(b0, 0, IrType::I64, addr, c5); // old=10, *addr=15
    let c3 = b.iconst(b0, IrType::I64, 3);
    let old_sub = b.atomic_rmw(b0, 1, IrType::I64, addr, c3); // old=15, *addr=12
    let c0x0f = b.iconst(b0, IrType::I64, 0x0f);
    let _old_and = b.atomic_rmw(b0, 3, IrType::I64, addr, c0x0f); // *addr = 12 & 15 = 12
    let c0x20 = b.iconst(b0, IrType::I64, 0x20);
    let _old_or = b.atomic_rmw(b0, 4, IrType::I64, addr, c0x20); // *addr = 44
    let c0x04 = b.iconst(b0, IrType::I64, 0x04);
    let _old_xor = b.atomic_rmw(b0, 5, IrType::I64, addr, c0x04); // *addr = 40
    let c50 = b.iconst(b0, IrType::I64, 50);
    let old_xchg = b.atomic_rmw(b0, 2, IrType::I64, addr, c50); // old=40, *addr=50

    // CAS mismatch: expect 99, replace 100 -> returns 50, leaves 50
    let c99 = b.iconst(b0, IrType::I64, 99);
    let c100 = b.iconst(b0, IrType::I64, 100);
    let cas_fail = b.atomic_cas(b0, IrType::I64, addr, c99, c100); // 50
    // CAS success: expect 50, replace 77 -> returns 50, sets 77
    let c77 = b.iconst(b0, IrType::I64, 77);
    let cas_ok = b.atomic_cas(b0, IrType::I64, addr, c50, c77); // 50
    let final_val = b.atomic_load(b0, IrType::I64, addr); // 77

    // Sum: old_add(10) + old_sub(15) + old_xchg(40) + cas_fail(50) + cas_ok(50) + final_val(77) = 242
    let mut acc = b.binop(b0, 0x20, old_add, old_sub);
    acc = b.binop(b0, 0x20, acc, old_xchg);
    acc = b.binop(b0, 0x20, acc, cas_fail);
    acc = b.binop(b0, 0x20, acc, cas_ok);
    acc = b.binop(b0, 0x20, acc, final_val);
    let res32 = b.conv(b0, 0x62, IrType::I32, acc);
    b.ret(b0, &[res32]);
    m.add_body(b);

    assert_eq!(jit_run_bytes(&m.encode()), 242);
}

#[test]
fn test_aot_gcc_link_and_exec() {
    let mut m = NclfBuilder::new();
    m.flags = HDR_FLAG_OPT_SPEED | HDR_FLAG_VERIFY_IR | HDR_FLAG_PIC;
    let sig_puts = m.add_sig(0, 0, &[IrType::I64], &[IrType::I32]);
    let sig_main = m.add_sig(0, 0, &[], &[IrType::I32]);

    let f_puts = m.add_func("puts", sig_puts, 0); // Import
    let f_main = m.add_func("main", sig_main, 2); // Export
    m.entry_func_id = f_main;

    let msg = b"Hello from Cranelift AOT!\0".to_vec();
    let d_msg = m.add_data("aot_greeting", 1, 0, 1, msg.len() as u32, msg, vec![]);

    let mut b = FuncBodyBuilder::new(f_main);
    let b0 = b.add_block(&[]);
    let p_msg = b.data_addr(b0, d_msg);
    let _ = b.call(b0, f_puts, &[p_msg], 1);
    let code = b.iconst(b0, IrType::I32, 42);
    b.ret(b0, &[code]);
    m.add_body(b);

    let nclf_bytes = m.encode();
    let ir = parse_nclf(&nclf_bytes).expect("parse_nclf failed");
    let aot = compile_aot(
        &ir,
        &AotOptions {
            module_name: "aot_hello".into(),
            opt_speed: true,
            verify_ir: true,
            dump_clif: true,
        },
    )
    .expect("compile_aot failed");
    assert!(aot.clif_dump.contains("function main"));

    let tmp_dir = std::env::temp_dir().join(format!("nimclif_aot_test_{}", std::process::id()));
    fs::create_dir_all(&tmp_dir).unwrap();
    let obj_path = tmp_dir.join("hello.o");
    let bin_path = tmp_dir.join("hello_bin");
    fs::write(&obj_path, &aot.object_bytes).unwrap();

    let status = Command::new("gcc")
        .arg(&obj_path)
        .arg("-o")
        .arg(&bin_path)
        .status()
        .expect("failed to invoke gcc");
    assert!(status.success(), "gcc link failed");

    let run_out = Command::new(&bin_path)
        .output()
        .expect("failed to execute AOT binary");
    assert_eq!(run_out.status.code(), Some(42));
    assert_eq!(
        String::from_utf8_lossy(&run_out.stdout),
        "Hello from Cranelift AOT!\n"
    );

    let _ = fs::remove_dir_all(&tmp_dir);
}

#[test]
fn test_jit_libc_calls_and_ffi() {
    let mut m = NclfBuilder::new();
    let sig_puts = m.add_sig(0, 0, &[IrType::I64], &[IrType::I32]);
    let sig_malloc = m.add_sig(0, 0, &[IrType::I64], &[IrType::I64]);
    let sig_free = m.add_sig(0, 0, &[IrType::I64], &[]);
    let sig_strlen = m.add_sig(0, 0, &[IrType::I64], &[IrType::I64]);
    let sig_main = m.add_sig(0, 0, &[], &[IrType::I32]);

    let f_puts = m.add_func("puts", sig_puts, 0);
    let f_malloc = m.add_func("malloc", sig_malloc, 0);
    let f_free = m.add_func("free", sig_free, 0);
    let f_strlen = m.add_func("strlen", sig_strlen, 0);
    let f_main = m.add_func("main", sig_main, 2);
    m.entry_func_id = f_main;

    let msg = b"Cranelift JIT libc ok!\0".to_vec(); // strlen == 22
    let msg_len = msg.len() as u32;
    let d_msg = m.add_data("jit_msg", 1, 0, 1, msg_len, msg, vec![]);

    let mut b = FuncBodyBuilder::new(f_main);
    let b0 = b.add_block(&[]);
    let sz = b.iconst(b0, IrType::I64, 64);
    let heap_buf = b.call(b0, f_malloc, &[sz], 1)[0];
    let p_msg = b.data_addr(b0, d_msg);
    b.memcpy(b0, heap_buf, p_msg, msg_len);
    let _ = b.call(b0, f_puts, &[heap_buf], 1);
    let slen = b.call(b0, f_strlen, &[heap_buf], 1)[0]; // 22
    b.call(b0, f_free, &[heap_buf], 0);
    let c50 = b.iconst(b0, IrType::I64, 50);
    let sum = b.binop(b0, 0x20, slen, c50); // 72
    let res32 = b.conv(b0, 0x62, IrType::I32, sum);
    b.ret(b0, &[res32]);
    m.add_body(b);

    let bytes = m.encode();
    assert_eq!(jit_run_bytes(&bytes), 72);

    // Also test C-ABI FFI functions (`nim_clif_aot_bytes`, `nim_clif_jit_bytes`, `nim_clif_last_error`)
    unsafe {
        let mut out_ptr: *mut u8 = std::ptr::null_mut();
        let mut out_len: usize = 0;
        let rc = nim_clif_aot_bytes(
            bytes.as_ptr(),
            bytes.len(),
            true,
            true,
            &mut out_ptr,
            &mut out_len,
        );
        assert_eq!(rc, 0);
        assert!(!out_ptr.is_null());
        assert!(out_len > 64);
        let obj_slice = std::slice::from_raw_parts(out_ptr, out_len);
        assert!(obj_slice.starts_with(b"\x7fELF"));
        nim_clif_free_bytes(out_ptr, out_len);

        let mut exit_code: i32 = -1;
        let rc2 = nim_clif_jit_bytes(
            bytes.as_ptr(),
            bytes.len(),
            false,
            true,
            std::ptr::null(),
            0,
            &mut exit_code,
        );
        assert_eq!(rc2, 0);
        assert_eq!(exit_code, 72);

        // Verify error reporting via nim_clif_last_error
        let bad = b"NOPE";
        let rc3 = nim_clif_jit_bytes(
            bad.as_ptr(),
            bad.len(),
            false,
            false,
            std::ptr::null(),
            0,
            &mut exit_code,
        );
        assert_eq!(rc3, -1);
        let err_c = std::ffi::CStr::from_ptr(nim_clif_last_error())
            .to_string_lossy()
            .into_owned();
        assert!(err_c.contains("invalid NCLF magic"));
    }
}

#[test]
fn test_jit_load_shared_lib() {
    let tmp_dir = std::env::temp_dir().join(format!("nimclif_so_test_{}", std::process::id()));
    fs::create_dir_all(&tmp_dir).unwrap();
    let c_path = tmp_dir.join("shim.c");
    let so_path = tmp_dir.join("libnim_test_shim.so");
    fs::write(
        &c_path,
        "long long nim_test_shim_add(long long a, long long b) { return a + b + 100; }\n",
    )
    .unwrap();
    let status = Command::new("gcc")
        .args(["-shared", "-fPIC"])
        .arg(&c_path)
        .arg("-o")
        .arg(&so_path)
        .status()
        .expect("gcc failed building test shim .so");
    assert!(status.success());

    let mut m = NclfBuilder::new();
    let sig_shim = m.add_sig(0, 0, &[IrType::I64, IrType::I64], &[IrType::I64]);
    let sig_main = m.add_sig(0, 0, &[], &[IrType::I32]);
    let f_shim = m.add_func("nim_test_shim_add", sig_shim, 0);
    let f_main = m.add_func("main", sig_main, 2);
    m.entry_func_id = f_main;

    let mut b = FuncBodyBuilder::new(f_main);
    let b0 = b.add_block(&[]);
    let c15 = b.iconst(b0, IrType::I64, 15);
    let c27 = b.iconst(b0, IrType::I64, 27);
    let r = b.call(b0, f_shim, &[c15, c27], 1)[0]; // 15 + 27 + 100 = 142
    let r32 = b.conv(b0, 0x62, IrType::I32, r);
    b.ret(b0, &[r32]);
    m.add_body(b);

    let bytes = m.encode();
    let ir = parse_nclf(&bytes).unwrap();
    let out = run_jit(
        &ir,
        &JitOptions {
            load_libs: vec![so_path.to_string_lossy().into_owned()],
            opt_speed: false,
            verify_ir: true,
            dump_clif: false,
            program_args: vec![],
        },
    )
    .expect("run_jit with --load-lib failed");
    assert_eq!(out.exit_code, 142);

    // Also test via FFI with libs array
    let c_so = CString::new(so_path.to_str().unwrap()).unwrap();
    let libs_arr = [c_so.as_ptr()];
    let mut exit_code = 0;
    let rc = unsafe {
        nim_clif_jit_bytes(
            bytes.as_ptr(),
            bytes.len(),
            false,
            true,
            libs_arr.as_ptr(),
            libs_arr.len(),
            &mut exit_code,
        )
    };
    assert_eq!(rc, 0);
    assert_eq!(exit_code, 142);

    let _ = fs::remove_dir_all(&tmp_dir);
}

#[test]
fn test_cli_aot_jit_callconv_and_addend() {
    let mut m = NclfBuilder::new();
    let sig_puts = m.add_sig(0, 0, &[IrType::I64], &[IrType::I32]);
    let sig_fast = m.add_sig(1, 0, &[IrType::I64], &[IrType::I64]); // Fast
    let sig_cold_void = m.add_sig(2, 0, &[IrType::I64], &[]); // Cold (void -> PreserveAll)
    let sig_cold_ret = m.add_sig(2, 0, &[IrType::I64], &[IrType::I64]); // Cold (ret -> SystemV)
    let sig_main = m.add_sig(0, 0, &[], &[IrType::I32]);

    let f_puts = m.add_func("puts", sig_puts, 0);
    let f_fast = m.add_func("fast_inc", sig_fast, 1);
    let f_cold_v = m.add_func("cold_write", sig_cold_void, 1);
    let f_cold_r = m.add_func("cold_double", sig_cold_ret, 1);
    let f_main = m.add_func("main", sig_main, 2);
    m.entry_func_id = f_main;

    // Payload with 8-byte header followed by "CLI_OK!\0" — test non-zero addend = 8
    let mut pay = vec![0xAAu8; 8];
    pay.extend_from_slice(b"CLI_OK!\0");
    let d_pay = m.add_data("cli_payload", 1, 0, 8, pay.len() as u32, pay, vec![]);
    let d_ptr = m.add_data(
        "cli_msg_ptr",
        1,
        0,
        8,
        8,
        vec![0u8; 8],
        vec![(0, 0, d_pay, 8)], // DataAddr with addend = +8
    );

    // fast_inc(x) = x + 1
    {
        let mut b = FuncBodyBuilder::new(f_fast);
        let b0 = b.add_block(&[]);
        let x = b.param(b0, 0);
        let c1 = b.iconst(b0, IrType::I64, 1);
        let r = b.binop(b0, 0x20, x, c1);
        b.ret(b0, &[r]);
        m.add_body(b);
    }
    // cold_write(ptr) -> *ptr = 20
    {
        let mut b = FuncBodyBuilder::new(f_cold_v);
        let b0 = b.add_block(&[]);
        let ptr = b.param(b0, 0);
        let c20 = b.iconst(b0, IrType::I64, 20);
        b.store(b0, c20, ptr, 0, 0);
        b.ret(b0, &[]);
        m.add_body(b);
    }
    // cold_double(x) = x * 2
    {
        let mut b = FuncBodyBuilder::new(f_cold_r);
        let b0 = b.add_block(&[]);
        let x = b.param(b0, 0);
        let c2 = b.iconst(b0, IrType::I64, 2);
        let r = b.binop(b0, 0x22, x, c2);
        b.ret(b0, &[r]);
        m.add_body(b);
    }
    // main: puts(*cli_msg_ptr); cold_write(&slot); return fast_inc(cold_double(slot)) = 20*2 + 1 = 41
    {
        let mut b = FuncBodyBuilder::new(f_main);
        let slot = b.add_slot(8, 3);
        let b0 = b.add_block(&[]);
        let pp = b.data_addr(b0, d_ptr);
        let msg_ptr = b.load(b0, IrType::I64, pp, 0, 0);
        let _ = b.call(b0, f_puts, &[msg_ptr], 1);
        let sp = b.stack_addr(b0, slot, 0);
        b.call(b0, f_cold_v, &[sp], 0);
        let v = b.load(b0, IrType::I64, sp, 0, 0);
        let dbl = b.call(b0, f_cold_r, &[v], 1)[0];
        let inc = b.call(b0, f_fast, &[dbl], 1)[0];
        let res32 = b.conv(b0, 0x62, IrType::I32, inc);
        b.ret(b0, &[res32]);
        m.add_body(b);
    }

    let tmp_dir = std::env::temp_dir().join(format!("nimclif_cli_test_{}", std::process::id()));
    fs::create_dir_all(&tmp_dir).unwrap();
    let nclf_path = tmp_dir.join("prog.nclf");
    let obj_path = tmp_dir.join("prog.o");
    let ffi_obj_path = tmp_dir.join("prog_ffi.o");
    let clif_path = tmp_dir.join("prog.clif");
    let bin_path = tmp_dir.join("prog_bin");
    fs::write(&nclf_path, m.encode()).unwrap();

    let nimclif = env!("CARGO_BIN_EXE_nimclif");

    // 1. CLI JIT mode with --opt --verify --dump-clif --timing
    let jit_out = Command::new(nimclif)
        .arg("jit")
        .arg(&nclf_path)
        .arg("--opt")
        .arg("--verify")
        .arg("--dump-clif")
        .arg(&clif_path)
        .arg("--timing")
        .output()
        .expect("failed to run nimclif jit");
    assert_eq!(jit_out.status.code(), Some(41));
    assert_eq!(String::from_utf8_lossy(&jit_out.stdout), "CLI_OK!\n");
    let jit_err = String::from_utf8_lossy(&jit_out.stderr);
    assert!(jit_err.contains("parse_ms="), "missing timing: {}", jit_err);
    assert!(jit_err.contains("compile_ms="));
    assert!(jit_err.contains("emit_ms="));
    assert!(fs::read_to_string(&clif_path).unwrap().contains("fast_inc"));

    // 2. CLI AOT mode with --opt --verify --timing + gcc link + exec
    let aot_out = Command::new(nimclif)
        .arg("aot")
        .arg(&nclf_path)
        .arg("-o")
        .arg(&obj_path)
        .arg("--opt")
        .arg("--verify")
        .arg("--timing")
        .output()
        .expect("failed to run nimclif aot");
    assert!(aot_out.status.success(), "nimclif aot failed: {:?}", aot_out);
    let aot_err = String::from_utf8_lossy(&aot_out.stderr);
    assert!(aot_err.contains("parse_ms="));
    assert!(aot_err.contains("compile_ms="));
    assert!(aot_err.contains("emit_ms="));

    let link = Command::new("gcc")
        .arg(&obj_path)
        .arg("-o")
        .arg(&bin_path)
        .status()
        .expect("gcc link failed");
    assert!(link.success());
    let run = Command::new(&bin_path).output().expect("exec failed");
    assert_eq!(run.status.code(), Some(41));
    assert_eq!(String::from_utf8_lossy(&run.stdout), "CLI_OK!\n");

    // 3. FFI nim_clif_aot_file
    let c_in = CString::new(nclf_path.to_str().unwrap()).unwrap();
    let c_out = CString::new(ffi_obj_path.to_str().unwrap()).unwrap();
    let rc = unsafe { nim_clif_aot_file(c_in.as_ptr(), c_out.as_ptr(), true, true) };
    assert_eq!(rc, 0);
    assert!(fs::read(&ffi_obj_path).unwrap().starts_with(b"\x7fELF"));

    let _ = fs::remove_dir_all(&tmp_dir);
}
