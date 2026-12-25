//! NCLF v1 binary wire format parser, validator, and AST structures.
//!
//! Strictly implements Section 5 of `pedro_notes/rfc_cranelift_backend.md`.

use std::fmt;

pub const NCLF_MAGIC: [u8; 4] = *b"NCLF";
pub const NCLF_VERSION: u16 = 1;
pub const NO_ENTRY_FUNC: u32 = 0xFFFF_FFFF;

// Header flags
pub const HDR_FLAG_OPT_SPEED: u16 = 1 << 0;
pub const HDR_FLAG_VERIFY_IR: u16 = 1 << 1;
pub const HDR_FLAG_PIC: u16 = 1 << 2;

// Signature flags
pub const SIG_FLAG_HAS_SRET: u8 = 1 << 0;

// Data flags
pub const DATA_FLAG_WRITABLE: u8 = 1 << 0;
pub const DATA_FLAG_TLS: u8 = 1 << 1;
pub const DATA_FLAG_ZERO_INIT: u8 = 1 << 2;

// Load/Store MemFlags bits (0 = default MemFlags::new())
pub const MEM_FLAG_ALIGNED: u8 = 1 << 0;
pub const MEM_FLAG_READONLY: u8 = 1 << 1;
pub const MEM_FLAG_NOTRAP: u8 = 1 << 2;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum Arch {
    X86_64 = 0,
    AArch64 = 1,
}

impl Arch {
    pub fn from_u8(v: u8, off: usize) -> Result<Self, String> {
        match v {
            0 => Ok(Arch::X86_64),
            1 => Ok(Arch::AArch64),
            _ => Err(format!("offset 0x{:x}: unknown arch value {}", off, v)),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum IrType {
    Void = 0,
    I8 = 1,
    I16 = 2,
    I32 = 3,
    I64 = 4,
    F32 = 5,
    F64 = 6,
}

impl IrType {
    pub fn from_u8(v: u8, off: usize) -> Result<Self, String> {
        match v {
            0 => Ok(IrType::Void),
            1 => Ok(IrType::I8),
            2 => Ok(IrType::I16),
            3 => Ok(IrType::I32),
            4 => Ok(IrType::I64),
            5 => Ok(IrType::F32),
            6 => Ok(IrType::F64),
            _ => Err(format!("offset 0x{:x}: invalid IrType {}", off, v)),
        }
    }

    pub fn is_int(self) -> bool {
        matches!(self, IrType::I8 | IrType::I16 | IrType::I32 | IrType::I64)
    }

    pub fn is_float(self) -> bool {
        matches!(self, IrType::F32 | IrType::F64)
    }

    pub fn is_value(self) -> bool {
        self != IrType::Void
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum IrCallConv {
    SystemV = 0,
    Fast = 1,
    Cold = 2,
}

impl IrCallConv {
    pub fn from_u8(v: u8, off: usize) -> Result<Self, String> {
        match v {
            0 => Ok(IrCallConv::SystemV),
            1 => Ok(IrCallConv::Fast),
            2 => Ok(IrCallConv::Cold),
            _ => Err(format!("offset 0x{:x}: invalid call_conv {}", off, v)),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum IrLinkage {
    Import = 0,
    Local = 1,
    Export = 2,
}

impl IrLinkage {
    pub fn from_u8(v: u8, off: usize) -> Result<Self, String> {
        match v {
            0 => Ok(IrLinkage::Import),
            1 => Ok(IrLinkage::Local),
            2 => Ok(IrLinkage::Export),
            _ => Err(format!("offset 0x{:x}: invalid linkage {}", off, v)),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum RelocKind {
    DataAddr = 0,
    FuncAddr = 1,
}

impl RelocKind {
    pub fn from_u8(v: u8, off: usize) -> Result<Self, String> {
        match v {
            0 => Ok(RelocKind::DataAddr),
            1 => Ok(RelocKind::FuncAddr),
            _ => Err(format!("offset 0x{:x}: invalid relocation kind {}", off, v)),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum BitOpKind {
    Clz = 0,
    Ctz = 1,
    Popcnt = 2,
    Bswap = 3,
    Bitrev = 4,
}

impl BitOpKind {
    pub fn from_u8(v: u8, off: usize) -> Result<Self, String> {
        match v {
            0 => Ok(BitOpKind::Clz),
            1 => Ok(BitOpKind::Ctz),
            2 => Ok(BitOpKind::Popcnt),
            3 => Ok(BitOpKind::Bswap),
            4 => Ok(BitOpKind::Bitrev),
            _ => Err(format!("offset 0x{:x}: invalid BitOp kind {}", off, v)),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum IrIntCC {
    Eq = 0,
    Ne = 1,
    Slt = 2,
    Sle = 3,
    Sgt = 4,
    Sge = 5,
    Ult = 6,
    Ule = 7,
    Ugt = 8,
    Uge = 9,
}

impl IrIntCC {
    pub fn from_u8(v: u8, off: usize) -> Result<Self, String> {
        match v {
            0 => Ok(IrIntCC::Eq),
            1 => Ok(IrIntCC::Ne),
            2 => Ok(IrIntCC::Slt),
            3 => Ok(IrIntCC::Sle),
            4 => Ok(IrIntCC::Sgt),
            5 => Ok(IrIntCC::Sge),
            6 => Ok(IrIntCC::Ult),
            7 => Ok(IrIntCC::Ule),
            8 => Ok(IrIntCC::Ugt),
            9 => Ok(IrIntCC::Uge),
            _ => Err(format!("offset 0x{:x}: invalid IntCC {}", off, v)),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum IrFloatCC {
    Eq = 0,
    Ne = 1,
    Lt = 2,
    Le = 3,
    Gt = 4,
    Ge = 5,
    Ord = 6,
    Uno = 7,
}

impl IrFloatCC {
    pub fn from_u8(v: u8, off: usize) -> Result<Self, String> {
        match v {
            0 => Ok(IrFloatCC::Eq),
            1 => Ok(IrFloatCC::Ne),
            2 => Ok(IrFloatCC::Lt),
            3 => Ok(IrFloatCC::Le),
            4 => Ok(IrFloatCC::Gt),
            5 => Ok(IrFloatCC::Ge),
            6 => Ok(IrFloatCC::Ord),
            7 => Ok(IrFloatCC::Uno),
            _ => Err(format!("offset 0x{:x}: invalid FloatCC {}", off, v)),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum IrAtomicRmwOp {
    Add = 0,
    Sub = 1,
    Xchg = 2,
    And = 3,
    Or = 4,
    Xor = 5,
}

impl IrAtomicRmwOp {
    pub fn from_u8(v: u8, off: usize) -> Result<Self, String> {
        match v {
            0 => Ok(IrAtomicRmwOp::Add),
            1 => Ok(IrAtomicRmwOp::Sub),
            2 => Ok(IrAtomicRmwOp::Xchg),
            3 => Ok(IrAtomicRmwOp::And),
            4 => Ok(IrAtomicRmwOp::Or),
            5 => Ok(IrAtomicRmwOp::Xor),
            _ => Err(format!("offset 0x{:x}: invalid AtomicRmwOp {}", off, v)),
        }
    }
}

#[derive(Debug, Clone)]
pub struct IrHeader {
    pub version: u16,
    pub flags: u16,
    pub arch: Arch,
}

impl IrHeader {
    pub fn opt_speed(&self) -> bool {
        (self.flags & HDR_FLAG_OPT_SPEED) != 0
    }
    pub fn verify_ir(&self) -> bool {
        (self.flags & HDR_FLAG_VERIFY_IR) != 0
    }
    pub fn pic(&self) -> bool {
        (self.flags & HDR_FLAG_PIC) != 0
    }
}

#[derive(Debug, Clone)]
pub struct IrSignature {
    pub call_conv: IrCallConv,
    pub flags: u8,
    pub params: Vec<IrType>,
    pub rets: Vec<IrType>,
}

impl IrSignature {
    pub fn has_sret(&self) -> bool {
        (self.flags & SIG_FLAG_HAS_SRET) != 0
    }
}

#[derive(Debug, Clone)]
pub struct IrFuncDecl {
    pub name_str: u32,
    pub sig_id: u32,
    pub linkage: IrLinkage,
}

#[derive(Debug, Clone)]
pub struct IrDataReloc {
    pub offset: u32,
    pub kind: RelocKind,
    pub target_id: u32,
    pub addend: i64,
}

#[derive(Debug, Clone)]
pub struct IrDataDecl {
    pub name_str: u32,
    pub linkage: IrLinkage,
    pub flags: u8,
    pub align: u32,
    pub size: u32,
    pub init_bytes: Vec<u8>,
    pub relocs: Vec<IrDataReloc>,
}

impl IrDataDecl {
    pub fn writable(&self) -> bool {
        (self.flags & DATA_FLAG_WRITABLE) != 0
    }
    pub fn tls(&self) -> bool {
        (self.flags & DATA_FLAG_TLS) != 0
    }
    pub fn zero_init(&self) -> bool {
        (self.flags & DATA_FLAG_ZERO_INIT) != 0
    }
}

#[derive(Debug, Clone, Copy)]
pub struct IrStackSlot {
    pub size: u32,
    pub align_shift: u8,
}

#[derive(Debug, Clone)]
pub struct IrBlock {
    pub param_types: Vec<IrType>,
    pub insts: Vec<IrInst>,
}

#[derive(Debug, Clone)]
pub struct IrFuncBody {
    pub func_id: u32,
    pub val_count: u32,
    pub stack_slots: Vec<IrStackSlot>,
    pub vars: Vec<IrType>,
    pub blocks: Vec<IrBlock>,
}

#[derive(Debug, Clone)]
pub enum IrInst {
    Param { dst: u32, idx: u16 },
    IConst { dst: u32, ty: IrType, val: i64 },
    F32Const { dst: u32, bits: u32 },
    F64Const { dst: u32, bits: u64 },
    StackAddr { dst: u32, slot: u32, offset: i32 },
    DataAddr { dst: u32, data_id: u32 },
    FuncAddr { dst: u32, func_id: u32 },
    VarGet { dst: u32, var_id: u32 },
    VarSet { var_id: u32, val: u32 },

    Load { dst: u32, ty: IrType, addr: u32, offset: i32, flags: u8 },
    Store { val: u32, addr: u32, offset: i32, flags: u8 },
    MemCpy { dst_addr: u32, src_addr: u32, size: u32 },
    MemSet { dst_addr: u32, byte_val: u32, size: u32 },
    MemCpyDyn { dst_addr: u32, src_addr: u32, len: u32 },
    MemSetDyn { dst_addr: u32, byte_val: u32, len: u32 },

    IAdd { dst: u32, a: u32, b: u32 },
    ISub { dst: u32, a: u32, b: u32 },
    IMul { dst: u32, a: u32, b: u32 },
    SDiv { dst: u32, a: u32, b: u32 },
    UDiv { dst: u32, a: u32, b: u32 },
    SRem { dst: u32, a: u32, b: u32 },
    URem { dst: u32, a: u32, b: u32 },
    INeg { dst: u32, a: u32 },
    BAnd { dst: u32, a: u32, b: u32 },
    BOr { dst: u32, a: u32, b: u32 },
    BXor { dst: u32, a: u32, b: u32 },
    BNot { dst: u32, a: u32 },
    IShl { dst: u32, a: u32, b: u32 },
    SShr { dst: u32, a: u32, b: u32 },
    UShr { dst: u32, a: u32, b: u32 },
    BitOp { dst: u32, op: BitOpKind, a: u32 },

    SAddOvf { dst_res: u32, dst_ovf: u32, a: u32, b: u32 },
    SSubOvf { dst_res: u32, dst_ovf: u32, a: u32, b: u32 },
    SMulOvf { dst_res: u32, dst_ovf: u32, a: u32, b: u32 },
    UAddOvf { dst_res: u32, dst_ovf: u32, a: u32, b: u32 },
    USubOvf { dst_res: u32, dst_ovf: u32, a: u32, b: u32 },
    UMulOvf { dst_res: u32, dst_ovf: u32, a: u32, b: u32 },

    FAdd { dst: u32, a: u32, b: u32 },
    FSub { dst: u32, a: u32, b: u32 },
    FMul { dst: u32, a: u32, b: u32 },
    FDiv { dst: u32, a: u32, b: u32 },
    FNeg { dst: u32, a: u32 },
    FAbs { dst: u32, a: u32 },
    FSqrt { dst: u32, a: u32 },
    FMin { dst: u32, a: u32, b: u32 },
    FMax { dst: u32, a: u32, b: u32 },

    ICmp { dst: u32, cc: IrIntCC, a: u32, b: u32 },
    FCmp { dst: u32, cc: IrFloatCC, a: u32, b: u32 },
    Select { dst: u32, cond: u32, a: u32, b: u32 },

    SExtend { dst: u32, to_ty: IrType, a: u32 },
    UExtend { dst: u32, to_ty: IrType, a: u32 },
    IReduce { dst: u32, to_ty: IrType, a: u32 },
    FPromote { dst: u32, a: u32 },
    FDemote { dst: u32, a: u32 },
    FToSInt { dst: u32, to_ty: IrType, a: u32 },
    FToUInt { dst: u32, to_ty: IrType, a: u32 },
    SIntToF { dst: u32, to_ty: IrType, a: u32 },
    UIntToF { dst: u32, to_ty: IrType, a: u32 },
    Bitcast { dst: u32, to_ty: IrType, a: u32 },

    Call { func_id: u32, args: Vec<u32>, dsts: Vec<u32> },
    CallIndirect { sig_id: u32, callee: u32, args: Vec<u32>, dsts: Vec<u32> },

    AtomicLoad { dst: u32, ty: IrType, addr: u32 },
    AtomicStore { val: u32, addr: u32 },
    AtomicRmw { dst: u32, op: IrAtomicRmwOp, ty: IrType, addr: u32, val: u32 },
    AtomicCas { dst: u32, ty: IrType, addr: u32, exp: u32, rep: u32 },
    Fence,

    Jump { target: u32, args: Vec<u32> },
    BrIf { cond: u32, then_blk: u32, then_args: Vec<u32>, else_blk: u32, else_args: Vec<u32> },
    Switch { val: u32, default_blk: u32, cases: Vec<(u64, u32)> },
    Return { vals: Vec<u32> },
    Trap { code: u8 },
}

#[derive(Debug, Clone)]
pub struct IrModule {
    pub header: IrHeader,
    pub strings: Vec<String>,
    pub sigs: Vec<IrSignature>,
    pub funcs: Vec<IrFuncDecl>,
    pub data: Vec<IrDataDecl>,
    pub bodies: Vec<IrFuncBody>,
    pub entry_func_id: Option<u32>,
}

impl IrModule {
    pub fn get_str(&self, id: u32) -> &str {
        &self.strings[id as usize]
    }
}

struct Cursor<'a> {
    data: &'a [u8],
    pos: usize,
}

impl<'a> Cursor<'a> {
    fn new(data: &'a [u8]) -> Self {
        Self { data, pos: 0 }
    }

    fn remaining(&self) -> usize {
        self.data.len().saturating_sub(self.pos)
    }

    fn read_bytes(&mut self, n: usize, ctx: &str) -> Result<&'a [u8], String> {
        let start = self.pos;
        let end = start.checked_add(n).ok_or_else(|| {
            format!("offset 0x{:x}: length overflow reading {} ({} bytes)", start, ctx, n)
        })?;
        if end > self.data.len() {
            return Err(format!(
                "offset 0x{:x}: unexpected EOF reading {} (need {} bytes, {} remaining)",
                start,
                ctx,
                n,
                self.remaining()
            ));
        }
        self.pos = end;
        Ok(&self.data[start..end])
    }

    fn read_u8(&mut self, ctx: &str) -> Result<u8, String> {
        let b = self.read_bytes(1, ctx)?;
        Ok(b[0])
    }

    fn read_u16(&mut self, ctx: &str) -> Result<u16, String> {
        let b = self.read_bytes(2, ctx)?;
        Ok(u16::from_le_bytes([b[0], b[1]]))
    }

    fn read_u32(&mut self, ctx: &str) -> Result<u32, String> {
        let b = self.read_bytes(4, ctx)?;
        Ok(u32::from_le_bytes([b[0], b[1], b[2], b[3]]))
    }

    fn read_i32(&mut self, ctx: &str) -> Result<i32, String> {
        let b = self.read_bytes(4, ctx)?;
        Ok(i32::from_le_bytes([b[0], b[1], b[2], b[3]]))
    }

    fn read_u64(&mut self, ctx: &str) -> Result<u64, String> {
        let b = self.read_bytes(8, ctx)?;
        Ok(u64::from_le_bytes([
            b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
        ]))
    }

    fn read_i64(&mut self, ctx: &str) -> Result<i64, String> {
        let b = self.read_bytes(8, ctx)?;
        Ok(i64::from_le_bytes([
            b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
        ]))
    }

    fn read_ir_type(&mut self, ctx: &str) -> Result<IrType, String> {
        let off = self.pos;
        let v = self.read_u8(ctx)?;
        IrType::from_u8(v, off)
    }

    fn read_val_list(&mut self, count: usize, ctx: &str) -> Result<Vec<u32>, String> {
        let mut out = Vec::with_capacity(count.min(4096));
        for _ in 0..count {
            out.push(self.read_u32(ctx)?);
        }
        Ok(out)
    }
}

pub fn parse_nclf(bytes: &[u8]) -> Result<IrModule, String> {
    let mut c = Cursor::new(bytes);

    // 5.1 File Header (12 bytes)
    let magic = c.read_bytes(4, "header.magic")?;
    if magic != NCLF_MAGIC {
        return Err(format!(
            "offset 0x0: invalid NCLF magic {:?}, expected {:?}",
            magic, NCLF_MAGIC
        ));
    }
    let ver_off = c.pos;
    let version = c.read_u16("header.version")?;
    if version != NCLF_VERSION {
        return Err(format!(
            "offset 0x{:x}: unsupported NCLF version {}, expected {}",
            ver_off, version, NCLF_VERSION
        ));
    }
    let flags = c.read_u16("header.flags")?;
    let arch_off = c.pos;
    let arch = Arch::from_u8(c.read_u8("header.arch")?, arch_off)?;
    let res_off = c.pos;
    let reserved = c.read_bytes(3, "header.reserved")?;
    if reserved != [0, 0, 0] {
        return Err(format!(
            "offset 0x{:x}: non-zero header reserved bytes {:?}",
            res_off, reserved
        ));
    }
    let header = IrHeader {
        version,
        flags,
        arch,
    };

    // 1. String Table
    let str_count = c.read_u32("strings.count")? as usize;
    let mut strings = Vec::with_capacity(str_count.min(65536));
    for i in 0..str_count {
        let len = c.read_u32("strings.entry.len")? as usize;
        let off = c.pos;
        let raw = c.read_bytes(len, "strings.entry.utf8")?;
        let s = std::str::from_utf8(raw).map_err(|e| {
            format!("offset 0x{:x}: string[{}] is not valid UTF-8: {}", off, i, e)
        })?;
        strings.push(s.to_owned());
    }

    // 2. Signatures
    let sig_count = c.read_u32("sigs.count")? as usize;
    let mut sigs = Vec::with_capacity(sig_count.min(65536));
    for i in 0..sig_count {
        let cc_off = c.pos;
        let call_conv = IrCallConv::from_u8(c.read_u8("sig.call_conv")?, cc_off)?;
        let flags_off = c.pos;
        let sig_flags = c.read_u8("sig.flags")?;
        let param_count = c.read_u16("sig.param_count")? as usize;
        let mut params = Vec::with_capacity(param_count);
        for p in 0..param_count {
            let ty_off = c.pos;
            let ty = c.read_ir_type("sig.param")?;
            if !ty.is_value() {
                return Err(format!(
                    "offset 0x{:x}: sig[{}] param[{}] cannot be Void",
                    ty_off, i, p
                ));
            }
            params.push(ty);
        }
        if (sig_flags & SIG_FLAG_HAS_SRET) != 0 {
            if params.is_empty() {
                return Err(format!(
                    "offset 0x{:x}: sig[{}] has_sret flag set but param_count is 0",
                    flags_off, i
                ));
            }
            if params[0] != IrType::I64 {
                return Err(format!(
                    "offset 0x{:x}: sig[{}] has_sret flag set but param[0] is {:?}, expected I64",
                    flags_off, i, params[0]
                ));
            }
        }
        let ret_count = c.read_u16("sig.ret_count")? as usize;
        let mut rets = Vec::with_capacity(ret_count);
        for r in 0..ret_count {
            let ty_off = c.pos;
            let ty = c.read_ir_type("sig.ret")?;
            if !ty.is_value() {
                return Err(format!(
                    "offset 0x{:x}: sig[{}] ret[{}] cannot be Void",
                    ty_off, i, r
                ));
            }
            rets.push(ty);
        }
        sigs.push(IrSignature {
            call_conv,
            flags: sig_flags,
            params,
            rets,
        });
    }

    // 3. Functions
    let func_count = c.read_u32("funcs.count")? as usize;
    let mut funcs = Vec::with_capacity(func_count.min(65536));
    for i in 0..func_count {
        let name_off = c.pos;
        let name_str = c.read_u32("func.name_str")?;
        if (name_str as usize) >= strings.len() {
            return Err(format!(
                "offset 0x{:x}: func[{}] name_str {} out of bounds (strings.len={})",
                name_off,
                i,
                name_str,
                strings.len()
            ));
        }
        let sig_off = c.pos;
        let sig_id = c.read_u32("func.sig_id")?;
        if (sig_id as usize) >= sigs.len() {
            return Err(format!(
                "offset 0x{:x}: func[{}] sig_id {} out of bounds (sigs.len={})",
                sig_off,
                i,
                sig_id,
                sigs.len()
            ));
        }
        let link_off = c.pos;
        let linkage = IrLinkage::from_u8(c.read_u8("func.linkage")?, link_off)?;
        funcs.push(IrFuncDecl {
            name_str,
            sig_id,
            linkage,
        });
    }

    // 4. Data Objects
    let data_count = c.read_u32("data.count")? as usize;
    let mut data = Vec::with_capacity(data_count.min(65536));
    let mut reloc_offsets_for_validation: Vec<(usize, usize, usize)> = Vec::new();
    for i in 0..data_count {
        let name_off = c.pos;
        let name_str = c.read_u32("data.name_str")?;
        if (name_str as usize) >= strings.len() {
            return Err(format!(
                "offset 0x{:x}: data[{}] name_str {} out of bounds (strings.len={})",
                name_off,
                i,
                name_str,
                strings.len()
            ));
        }
        let link_off = c.pos;
        let linkage = IrLinkage::from_u8(c.read_u8("data.linkage")?, link_off)?;
        let dflags = c.read_u8("data.flags")?;
        let align_off = c.pos;
        let align = c.read_u32("data.align")?;
        if align == 0 || !align.is_power_of_two() {
            return Err(format!(
                "offset 0x{:x}: data[{}] align {} must be a power of 2 >= 1",
                align_off, i, align
            ));
        }
        let size = c.read_u32("data.size")?;
        let zero_init = (dflags & DATA_FLAG_ZERO_INIT) != 0;

        let init_bytes = if linkage != IrLinkage::Import && !zero_init {
            c.read_bytes(size as usize, "data.init_bytes")?.to_vec()
        } else {
            Vec::new()
        };

        let mut relocs = Vec::new();
        if linkage != IrLinkage::Import {
            let reloc_count = c.read_u32("data.reloc_count")? as usize;
            relocs.reserve(reloc_count.min(4096));
            for r in 0..reloc_count {
                let roff_pos = c.pos;
                let offset = c.read_u32("data.reloc.offset")?;
                let kind_off = c.pos;
                let kind = RelocKind::from_u8(c.read_u8("data.reloc.kind")?, kind_off)?;
                let target_off = c.pos;
                let target_id = c.read_u32("data.reloc.target_id")?;
                let addend = c.read_i64("data.reloc.addend")?;
                if (offset as u64).saturating_add(8) > (size as u64) {
                    return Err(format!(
                        "offset 0x{:x}: data[{}] reloc[{}] offset {} + 8 exceeds data size {}",
                        roff_pos, i, r, offset, size
                    ));
                }
                reloc_offsets_for_validation.push((i, r, target_off));
                relocs.push(IrDataReloc {
                    offset,
                    kind,
                    target_id,
                    addend,
                });
            }
        }

        data.push(IrDataDecl {
            name_str,
            linkage,
            flags: dflags,
            align,
            size,
            init_bytes,
            relocs,
        });
    }

    // Validate data relocation targets now that all data objects are known
    for (di, ri, target_off) in reloc_offsets_for_validation {
        let rel = &data[di].relocs[ri];
        match rel.kind {
            RelocKind::DataAddr => {
                if (rel.target_id as usize) >= data.len() {
                    return Err(format!(
                        "offset 0x{:x}: data[{}] reloc[{}] DataAddr target {} out of bounds (data.len={})",
                        target_off, di, ri, rel.target_id, data.len()
                    ));
                }
            }
            RelocKind::FuncAddr => {
                if (rel.target_id as usize) >= funcs.len() {
                    return Err(format!(
                        "offset 0x{:x}: data[{}] reloc[{}] FuncAddr target {} out of bounds (funcs.len={})",
                        target_off, di, ri, rel.target_id, funcs.len()
                    ));
                }
            }
        }
    }

    // 5. Function Bodies
    let body_count = c.read_u32("bodies.count")? as usize;
    let mut bodies = Vec::with_capacity(body_count.min(65536));
    let mut seen_body = vec![false; funcs.len()];

    for bi in 0..body_count {
        let fid_off = c.pos;
        let func_id = c.read_u32("body.func_id")?;
        if (func_id as usize) >= funcs.len() {
            return Err(format!(
                "offset 0x{:x}: body[{}] func_id {} out of bounds (funcs.len={})",
                fid_off,
                bi,
                func_id,
                funcs.len()
            ));
        }
        if funcs[func_id as usize].linkage == IrLinkage::Import {
            return Err(format!(
                "offset 0x{:x}: body[{}] references Import function {} ('{}')",
                fid_off, bi, func_id, strings[funcs[func_id as usize].name_str as usize]
            ));
        }
        if seen_body[func_id as usize] {
            return Err(format!(
                "offset 0x{:x}: duplicate body for func_id {} ('{}')",
                fid_off, func_id, strings[funcs[func_id as usize].name_str as usize]
            ));
        }
        seen_body[func_id as usize] = true;

        let val_count = c.read_u32("body.val_count")?;

        let slot_count = c.read_u32("body.stack_slot_count")? as usize;
        let mut stack_slots = Vec::with_capacity(slot_count.min(4096));
        for _ in 0..slot_count {
            let size = c.read_u32("stack_slot.size")?;
            let align_shift = c.read_u8("stack_slot.align_shift")?;
            stack_slots.push(IrStackSlot { size, align_shift });
        }

        let var_count = c.read_u32("body.var_count")? as usize;
        let mut vars = Vec::with_capacity(var_count.min(4096));
        for vi in 0..var_count {
            let voff = c.pos;
            let ty = c.read_ir_type("var.ty")?;
            if !ty.is_value() {
                return Err(format!(
                    "offset 0x{:x}: body[{}] var[{}] cannot be Void",
                    voff, bi, vi
                ));
            }
            vars.push(ty);
        }

        let blk_count_off = c.pos;
        let block_count = c.read_u32("body.block_count")? as usize;
        if block_count == 0 {
            return Err(format!(
                "offset 0x{:x}: body[{}] must have at least 1 block",
                blk_count_off, bi
            ));
        }
        let mut block_param_types: Vec<Vec<IrType>> = Vec::with_capacity(block_count.min(65536));
        for blk_idx in 0..block_count {
            let pcount_off = c.pos;
            let param_count = c.read_u16("block.param_count")? as usize;
            if blk_idx == 0 && param_count != 0 {
                return Err(format!(
                    "offset 0x{:x}: body[{}] block 0 must have param_count == 0 (got {})",
                    pcount_off, bi, param_count
                ));
            }
            let mut ptys = Vec::with_capacity(param_count);
            for pi in 0..param_count {
                let pty_off = c.pos;
                let ty = c.read_ir_type("block.param_type")?;
                if !ty.is_value() {
                    return Err(format!(
                        "offset 0x{:x}: body[{}] block[{}] param[{}] cannot be Void",
                        pty_off, bi, blk_idx, pi
                    ));
                }
                ptys.push(ty);
            }
            block_param_types.push(ptys);
        }

        let sig = &sigs[funcs[func_id as usize].sig_id as usize];
        let mut blocks = Vec::with_capacity(block_count);

        for blk_idx in 0..block_count {
            let inst_count = c.read_u32("block.inst_count")? as usize;
            let mut insts = Vec::with_capacity(inst_count.min(65536));
            let expected_block_params = if blk_idx == 0 {
                sig.params.len()
            } else {
                block_param_types[blk_idx].len()
            };

            for _ in 0..inst_count {
                let op_off = c.pos;
                let op = c.read_u8("inst.opcode")?;
                let inst = parse_inst(
                    &mut c,
                    op,
                    op_off,
                    val_count,
                    slot_count,
                    var_count,
                    block_count,
                    expected_block_params,
                    &block_param_types,
                    &sigs,
                    &funcs,
                    &data,
                )?;
                insts.push(inst);
            }

            blocks.push(IrBlock {
                param_types: block_param_types[blk_idx].clone(),
                insts,
            });
        }

        bodies.push(IrFuncBody {
            func_id,
            val_count,
            stack_slots,
            vars,
            blocks,
        });
    }

    // 6. Footer
    let entry_off = c.pos;
    let raw_entry = c.read_u32("footer.entry_func_id")?;
    let entry_func_id = if raw_entry == NO_ENTRY_FUNC {
        None
    } else {
        if (raw_entry as usize) >= funcs.len() {
            return Err(format!(
                "offset 0x{:x}: entry_func_id {} out of bounds (funcs.len={})",
                entry_off,
                raw_entry,
                funcs.len()
            ));
        }
        Some(raw_entry)
    };

    if c.remaining() != 0 {
        return Err(format!(
            "offset 0x{:x}: unexpected trailing {} bytes after NCLF footer",
            c.pos,
            c.remaining()
        ));
    }

    Ok(IrModule {
        header,
        strings,
        sigs,
        funcs,
        data,
        bodies,
        entry_func_id,
    })
}

#[allow(clippy::too_many_arguments)]
fn check_val(v: u32, val_count: u32, off: usize, what: &str) -> Result<u32, String> {
    if v >= val_count {
        return Err(format!(
            "offset 0x{:x}: {} ValId {} out of bounds (val_count={})",
            off, what, v, val_count
        ));
    }
    Ok(v)
}

#[allow(clippy::too_many_arguments)]
fn parse_inst(
    c: &mut Cursor<'_>,
    op: u8,
    op_off: usize,
    val_count: u32,
    slot_count: usize,
    var_count: usize,
    block_count: usize,
    cur_block_params: usize,
    block_param_types: &[Vec<IrType>],
    sigs: &[IrSignature],
    funcs: &[IrFuncDecl],
    data: &[IrDataDecl],
) -> Result<IrInst, String> {
    let check_blk = |blk: u32, argc: usize, off: usize, label: &str| -> Result<(), String> {
        if (blk as usize) >= block_count {
            return Err(format!(
                "offset 0x{:x}: {} block {} out of bounds (block_count={})",
                off, label, blk, block_count
            ));
        }
        let expected = if blk == 0 {
            // Note: jumping to block 0 with args requires matching sig params, but block_param_types[0] is empty.
            // Normally blocks don't jump to block 0, or if they do, block_param_types[0] is empty so allow either 0 or check later in compiler.
            argc
        } else {
            block_param_types[blk as usize].len()
        };
        if blk != 0 && argc != expected {
            return Err(format!(
                "offset 0x{:x}: {} block {} expects {} args, got {}",
                off, label, blk, expected, argc
            ));
        }
        Ok(())
    };

    let inst = match op {
        0x01 => {
            let dst = check_val(c.read_u32("Param.dst")?, val_count, op_off, "Param.dst")?;
            let idx = c.read_u16("Param.idx")?;
            if (idx as usize) >= cur_block_params {
                return Err(format!(
                    "offset 0x{:x}: Param idx {} out of bounds (current block has {} params)",
                    op_off, idx, cur_block_params
                ));
            }
            IrInst::Param { dst, idx }
        }
        0x02 => {
            let dst = check_val(c.read_u32("IConst.dst")?, val_count, op_off, "IConst.dst")?;
            let ty = c.read_ir_type("IConst.ty")?;
            if !ty.is_int() {
                return Err(format!(
                    "offset 0x{:x}: IConst type {:?} is not an integer type",
                    op_off, ty
                ));
            }
            let val = c.read_i64("IConst.val")?;
            IrInst::IConst { dst, ty, val }
        }
        0x03 => {
            let dst = check_val(c.read_u32("F32Const.dst")?, val_count, op_off, "F32Const.dst")?;
            let bits = c.read_u32("F32Const.bits")?;
            IrInst::F32Const { dst, bits }
        }
        0x04 => {
            let dst = check_val(c.read_u32("F64Const.dst")?, val_count, op_off, "F64Const.dst")?;
            let bits = c.read_u64("F64Const.bits")?;
            IrInst::F64Const { dst, bits }
        }
        0x05 => {
            let dst = check_val(c.read_u32("StackAddr.dst")?, val_count, op_off, "StackAddr.dst")?;
            let slot = c.read_u32("StackAddr.slot")?;
            if (slot as usize) >= slot_count {
                return Err(format!(
                    "offset 0x{:x}: StackAddr slot {} out of bounds (stack_slot_count={})",
                    op_off, slot, slot_count
                ));
            }
            let offset = c.read_i32("StackAddr.offset")?;
            IrInst::StackAddr { dst, slot, offset }
        }
        0x06 => {
            let dst = check_val(c.read_u32("DataAddr.dst")?, val_count, op_off, "DataAddr.dst")?;
            let data_id = c.read_u32("DataAddr.data_id")?;
            if (data_id as usize) >= data.len() {
                return Err(format!(
                    "offset 0x{:x}: DataAddr data_id {} out of bounds (data.len={})",
                    op_off, data_id, data.len()
                ));
            }
            IrInst::DataAddr { dst, data_id }
        }
        0x07 => {
            let dst = check_val(c.read_u32("FuncAddr.dst")?, val_count, op_off, "FuncAddr.dst")?;
            let func_id = c.read_u32("FuncAddr.func_id")?;
            if (func_id as usize) >= funcs.len() {
                return Err(format!(
                    "offset 0x{:x}: FuncAddr func_id {} out of bounds (funcs.len={})",
                    op_off, func_id, funcs.len()
                ));
            }
            IrInst::FuncAddr { dst, func_id }
        }
        0x08 => {
            let dst = check_val(c.read_u32("VarGet.dst")?, val_count, op_off, "VarGet.dst")?;
            let var_id = c.read_u32("VarGet.var_id")?;
            if (var_id as usize) >= var_count {
                return Err(format!(
                    "offset 0x{:x}: VarGet var_id {} out of bounds (var_count={})",
                    op_off, var_id, var_count
                ));
            }
            IrInst::VarGet { dst, var_id }
        }
        0x09 => {
            let var_id = c.read_u32("VarSet.var_id")?;
            if (var_id as usize) >= var_count {
                return Err(format!(
                    "offset 0x{:x}: VarSet var_id {} out of bounds (var_count={})",
                    op_off, var_id, var_count
                ));
            }
            let val = check_val(c.read_u32("VarSet.val")?, val_count, op_off, "VarSet.val")?;
            IrInst::VarSet { var_id, val }
        }
        0x10 => {
            let dst = check_val(c.read_u32("Load.dst")?, val_count, op_off, "Load.dst")?;
            let ty = c.read_ir_type("Load.ty")?;
            if !ty.is_value() {
                return Err(format!("offset 0x{:x}: Load type cannot be Void", op_off));
            }
            let addr = check_val(c.read_u32("Load.addr")?, val_count, op_off, "Load.addr")?;
            let offset = c.read_i32("Load.offset")?;
            let flags = c.read_u8("Load.flags")?;
            IrInst::Load { dst, ty, addr, offset, flags }
        }
        0x11 => {
            let val = check_val(c.read_u32("Store.val")?, val_count, op_off, "Store.val")?;
            let addr = check_val(c.read_u32("Store.addr")?, val_count, op_off, "Store.addr")?;
            let offset = c.read_i32("Store.offset")?;
            let flags = c.read_u8("Store.flags")?;
            IrInst::Store { val, addr, offset, flags }
        }
        0x12 => {
            let dst_addr = check_val(c.read_u32("MemCpy.dst_addr")?, val_count, op_off, "MemCpy.dst_addr")?;
            let src_addr = check_val(c.read_u32("MemCpy.src_addr")?, val_count, op_off, "MemCpy.src_addr")?;
            let size = c.read_u32("MemCpy.size")?;
            IrInst::MemCpy { dst_addr, src_addr, size }
        }
        0x13 => {
            let dst_addr = check_val(c.read_u32("MemSet.dst_addr")?, val_count, op_off, "MemSet.dst_addr")?;
            let byte_val = check_val(c.read_u32("MemSet.byte_val")?, val_count, op_off, "MemSet.byte_val")?;
            let size = c.read_u32("MemSet.size")?;
            IrInst::MemSet { dst_addr, byte_val, size }
        }
        0x14 => {
            let dst_addr = check_val(c.read_u32("MemCpyDyn.dst_addr")?, val_count, op_off, "MemCpyDyn.dst_addr")?;
            let src_addr = check_val(c.read_u32("MemCpyDyn.src_addr")?, val_count, op_off, "MemCpyDyn.src_addr")?;
            let len = check_val(c.read_u32("MemCpyDyn.len")?, val_count, op_off, "MemCpyDyn.len")?;
            IrInst::MemCpyDyn { dst_addr, src_addr, len }
        }
        0x15 => {
            let dst_addr = check_val(c.read_u32("MemSetDyn.dst_addr")?, val_count, op_off, "MemSetDyn.dst_addr")?;
            let byte_val = check_val(c.read_u32("MemSetDyn.byte_val")?, val_count, op_off, "MemSetDyn.byte_val")?;
            let len = check_val(c.read_u32("MemSetDyn.len")?, val_count, op_off, "MemSetDyn.len")?;
            IrInst::MemSetDyn { dst_addr, byte_val, len }
        }
        0x20..=0x26 | 0x28..=0x2A | 0x2C..=0x2E | 0x40..=0x43 | 0x47..=0x48 => {
            let dst = check_val(c.read_u32("binop.dst")?, val_count, op_off, "binop.dst")?;
            let a = check_val(c.read_u32("binop.a")?, val_count, op_off, "binop.a")?;
            let b = check_val(c.read_u32("binop.b")?, val_count, op_off, "binop.b")?;
            match op {
                0x20 => IrInst::IAdd { dst, a, b },
                0x21 => IrInst::ISub { dst, a, b },
                0x22 => IrInst::IMul { dst, a, b },
                0x23 => IrInst::SDiv { dst, a, b },
                0x24 => IrInst::UDiv { dst, a, b },
                0x25 => IrInst::SRem { dst, a, b },
                0x26 => IrInst::URem { dst, a, b },
                0x28 => IrInst::BAnd { dst, a, b },
                0x29 => IrInst::BOr { dst, a, b },
                0x2A => IrInst::BXor { dst, a, b },
                0x2C => IrInst::IShl { dst, a, b },
                0x2D => IrInst::SShr { dst, a, b },
                0x2E => IrInst::UShr { dst, a, b },
                0x40 => IrInst::FAdd { dst, a, b },
                0x41 => IrInst::FSub { dst, a, b },
                0x42 => IrInst::FMul { dst, a, b },
                0x43 => IrInst::FDiv { dst, a, b },
                0x47 => IrInst::FMin { dst, a, b },
                0x48 => IrInst::FMax { dst, a, b },
                _ => unreachable!(),
            }
        }
        0x27 | 0x2B | 0x44..=0x46 | 0x63 | 0x64 => {
            let dst = check_val(c.read_u32("unop.dst")?, val_count, op_off, "unop.dst")?;
            let a = check_val(c.read_u32("unop.a")?, val_count, op_off, "unop.a")?;
            match op {
                0x27 => IrInst::INeg { dst, a },
                0x2B => IrInst::BNot { dst, a },
                0x44 => IrInst::FNeg { dst, a },
                0x45 => IrInst::FAbs { dst, a },
                0x46 => IrInst::FSqrt { dst, a },
                0x63 => IrInst::FPromote { dst, a },
                0x64 => IrInst::FDemote { dst, a },
                _ => unreachable!(),
            }
        }
        0x2F => {
            let dst = check_val(c.read_u32("BitOp.dst")?, val_count, op_off, "BitOp.dst")?;
            let kind_off = c.pos;
            let bit_op = BitOpKind::from_u8(c.read_u8("BitOp.op")?, kind_off)?;
            let a = check_val(c.read_u32("BitOp.a")?, val_count, op_off, "BitOp.a")?;
            IrInst::BitOp { dst, op: bit_op, a }
        }
        0x30..=0x35 => {
            let dst_res = check_val(c.read_u32("Ovf.dst_res")?, val_count, op_off, "Ovf.dst_res")?;
            let dst_ovf = check_val(c.read_u32("Ovf.dst_ovf")?, val_count, op_off, "Ovf.dst_ovf")?;
            let a = check_val(c.read_u32("Ovf.a")?, val_count, op_off, "Ovf.a")?;
            let b = check_val(c.read_u32("Ovf.b")?, val_count, op_off, "Ovf.b")?;
            match op {
                0x30 => IrInst::SAddOvf { dst_res, dst_ovf, a, b },
                0x31 => IrInst::SSubOvf { dst_res, dst_ovf, a, b },
                0x32 => IrInst::SMulOvf { dst_res, dst_ovf, a, b },
                0x33 => IrInst::UAddOvf { dst_res, dst_ovf, a, b },
                0x34 => IrInst::USubOvf { dst_res, dst_ovf, a, b },
                0x35 => IrInst::UMulOvf { dst_res, dst_ovf, a, b },
                _ => unreachable!(),
            }
        }
        0x50 => {
            let dst = check_val(c.read_u32("ICmp.dst")?, val_count, op_off, "ICmp.dst")?;
            let cc_off = c.pos;
            let cc = IrIntCC::from_u8(c.read_u8("ICmp.cc")?, cc_off)?;
            let a = check_val(c.read_u32("ICmp.a")?, val_count, op_off, "ICmp.a")?;
            let b = check_val(c.read_u32("ICmp.b")?, val_count, op_off, "ICmp.b")?;
            IrInst::ICmp { dst, cc, a, b }
        }
        0x51 => {
            let dst = check_val(c.read_u32("FCmp.dst")?, val_count, op_off, "FCmp.dst")?;
            let cc_off = c.pos;
            let cc = IrFloatCC::from_u8(c.read_u8("FCmp.cc")?, cc_off)?;
            let a = check_val(c.read_u32("FCmp.a")?, val_count, op_off, "FCmp.a")?;
            let b = check_val(c.read_u32("FCmp.b")?, val_count, op_off, "FCmp.b")?;
            IrInst::FCmp { dst, cc, a, b }
        }
        0x52 => {
            let dst = check_val(c.read_u32("Select.dst")?, val_count, op_off, "Select.dst")?;
            let cond = check_val(c.read_u32("Select.cond")?, val_count, op_off, "Select.cond")?;
            let a = check_val(c.read_u32("Select.a")?, val_count, op_off, "Select.a")?;
            let b = check_val(c.read_u32("Select.b")?, val_count, op_off, "Select.b")?;
            IrInst::Select { dst, cond, a, b }
        }
        0x60..=0x62 | 0x65..=0x69 => {
            let dst = check_val(c.read_u32("conv.dst")?, val_count, op_off, "conv.dst")?;
            let to_ty = c.read_ir_type("conv.to_ty")?;
            if !to_ty.is_value() {
                return Err(format!("offset 0x{:x}: conversion target type cannot be Void", op_off));
            }
            let a = check_val(c.read_u32("conv.a")?, val_count, op_off, "conv.a")?;
            match op {
                0x60 => IrInst::SExtend { dst, to_ty, a },
                0x61 => IrInst::UExtend { dst, to_ty, a },
                0x62 => IrInst::IReduce { dst, to_ty, a },
                0x65 => IrInst::FToSInt { dst, to_ty, a },
                0x66 => IrInst::FToUInt { dst, to_ty, a },
                0x67 => IrInst::SIntToF { dst, to_ty, a },
                0x68 => IrInst::UIntToF { dst, to_ty, a },
                0x69 => IrInst::Bitcast { dst, to_ty, a },
                _ => unreachable!(),
            }
        }
        0x70 => {
            let func_id = c.read_u32("Call.func_id")?;
            if (func_id as usize) >= funcs.len() {
                return Err(format!(
                    "offset 0x{:x}: Call func_id {} out of bounds (funcs.len={})",
                    op_off, func_id, funcs.len()
                ));
            }
            let argc = c.read_u16("Call.argc")? as usize;
            let args = c.read_val_list(argc, "Call.arg")?;
            for &a in &args {
                check_val(a, val_count, op_off, "Call.arg")?;
            }
            let retc = c.read_u16("Call.retc")? as usize;
            let dsts = c.read_val_list(retc, "Call.dst")?;
            for &d in &dsts {
                check_val(d, val_count, op_off, "Call.dst")?;
            }
            let sig = &sigs[funcs[func_id as usize].sig_id as usize];
            if args.len() != sig.params.len() {
                return Err(format!(
                    "offset 0x{:x}: Call func_id {} expects {} args, got {}",
                    op_off, func_id, sig.params.len(), args.len()
                ));
            }
            if dsts.len() != sig.rets.len() {
                return Err(format!(
                    "offset 0x{:x}: Call func_id {} expects {} return dsts, got {}",
                    op_off, func_id, sig.rets.len(), dsts.len()
                ));
            }
            IrInst::Call { func_id, args, dsts }
        }
        0x71 => {
            let sig_id = c.read_u32("CallIndirect.sig_id")?;
            if (sig_id as usize) >= sigs.len() {
                return Err(format!(
                    "offset 0x{:x}: CallIndirect sig_id {} out of bounds (sigs.len={})",
                    op_off, sig_id, sigs.len()
                ));
            }
            let callee = check_val(c.read_u32("CallIndirect.callee")?, val_count, op_off, "CallIndirect.callee")?;
            let argc = c.read_u16("CallIndirect.argc")? as usize;
            let args = c.read_val_list(argc, "CallIndirect.arg")?;
            for &a in &args {
                check_val(a, val_count, op_off, "CallIndirect.arg")?;
            }
            let retc = c.read_u16("CallIndirect.retc")? as usize;
            let dsts = c.read_val_list(retc, "CallIndirect.dst")?;
            for &d in &dsts {
                check_val(d, val_count, op_off, "CallIndirect.dst")?;
            }
            let sig = &sigs[sig_id as usize];
            if args.len() != sig.params.len() {
                return Err(format!(
                    "offset 0x{:x}: CallIndirect sig_id {} expects {} args, got {}",
                    op_off, sig_id, sig.params.len(), args.len()
                ));
            }
            if dsts.len() != sig.rets.len() {
                return Err(format!(
                    "offset 0x{:x}: CallIndirect sig_id {} expects {} return dsts, got {}",
                    op_off, sig_id, sig.rets.len(), dsts.len()
                ));
            }
            IrInst::CallIndirect { sig_id, callee, args, dsts }
        }
        0x78 => {
            let dst = check_val(c.read_u32("AtomicLoad.dst")?, val_count, op_off, "AtomicLoad.dst")?;
            let ty = c.read_ir_type("AtomicLoad.ty")?;
            if !ty.is_int() {
                return Err(format!("offset 0x{:x}: AtomicLoad type {:?} must be integer", op_off, ty));
            }
            let addr = check_val(c.read_u32("AtomicLoad.addr")?, val_count, op_off, "AtomicLoad.addr")?;
            IrInst::AtomicLoad { dst, ty, addr }
        }
        0x79 => {
            let val = check_val(c.read_u32("AtomicStore.val")?, val_count, op_off, "AtomicStore.val")?;
            let addr = check_val(c.read_u32("AtomicStore.addr")?, val_count, op_off, "AtomicStore.addr")?;
            IrInst::AtomicStore { val, addr }
        }
        0x7A => {
            let dst = check_val(c.read_u32("AtomicRmw.dst")?, val_count, op_off, "AtomicRmw.dst")?;
            let rop_off = c.pos;
            let rmw_op = IrAtomicRmwOp::from_u8(c.read_u8("AtomicRmw.op")?, rop_off)?;
            let ty = c.read_ir_type("AtomicRmw.ty")?;
            if !ty.is_int() {
                return Err(format!("offset 0x{:x}: AtomicRmw type {:?} must be integer", op_off, ty));
            }
            let addr = check_val(c.read_u32("AtomicRmw.addr")?, val_count, op_off, "AtomicRmw.addr")?;
            let val = check_val(c.read_u32("AtomicRmw.val")?, val_count, op_off, "AtomicRmw.val")?;
            IrInst::AtomicRmw { dst, op: rmw_op, ty, addr, val }
        }
        0x7B => {
            let dst = check_val(c.read_u32("AtomicCas.dst")?, val_count, op_off, "AtomicCas.dst")?;
            let ty = c.read_ir_type("AtomicCas.ty")?;
            if !ty.is_int() {
                return Err(format!("offset 0x{:x}: AtomicCas type {:?} must be integer", op_off, ty));
            }
            let addr = check_val(c.read_u32("AtomicCas.addr")?, val_count, op_off, "AtomicCas.addr")?;
            let exp = check_val(c.read_u32("AtomicCas.exp")?, val_count, op_off, "AtomicCas.exp")?;
            let rep = check_val(c.read_u32("AtomicCas.rep")?, val_count, op_off, "AtomicCas.rep")?;
            IrInst::AtomicCas { dst, ty, addr, exp, rep }
        }
        0x7C => IrInst::Fence,
        0x80 => {
            let target = c.read_u32("Jump.target")?;
            let argc = c.read_u16("Jump.argc")? as usize;
            let args = c.read_val_list(argc, "Jump.arg")?;
            for &a in &args {
                check_val(a, val_count, op_off, "Jump.arg")?;
            }
            check_blk(target, argc, op_off, "Jump.target")?;
            IrInst::Jump { target, args }
        }
        0x81 => {
            let cond = check_val(c.read_u32("BrIf.cond")?, val_count, op_off, "BrIf.cond")?;
            let then_blk = c.read_u32("BrIf.then_blk")?;
            let then_argc = c.read_u16("BrIf.then_argc")? as usize;
            let then_args = c.read_val_list(then_argc, "BrIf.then_arg")?;
            for &a in &then_args {
                check_val(a, val_count, op_off, "BrIf.then_arg")?;
            }
            check_blk(then_blk, then_argc, op_off, "BrIf.then_blk")?;
            let else_blk = c.read_u32("BrIf.else_blk")?;
            let else_argc = c.read_u16("BrIf.else_argc")? as usize;
            let else_args = c.read_val_list(else_argc, "BrIf.else_arg")?;
            for &a in &else_args {
                check_val(a, val_count, op_off, "BrIf.else_arg")?;
            }
            check_blk(else_blk, else_argc, op_off, "BrIf.else_blk")?;
            IrInst::BrIf { cond, then_blk, then_args, else_blk, else_args }
        }
        0x82 => {
            let val = check_val(c.read_u32("Switch.val")?, val_count, op_off, "Switch.val")?;
            let default_blk = c.read_u32("Switch.default_blk")?;
            check_blk(default_blk, 0, op_off, "Switch.default_blk")?;
            let case_count = c.read_u32("Switch.case_count")? as usize;
            let mut cases = Vec::with_capacity(case_count.min(4096));
            for _ in 0..case_count {
                let k = c.read_u64("Switch.case.val")?;
                let blk = c.read_u32("Switch.case.blk")?;
                check_blk(blk, 0, op_off, "Switch.case.blk")?;
                cases.push((k, blk));
            }
            IrInst::Switch { val, default_blk, cases }
        }
        0x83 => {
            let retc = c.read_u16("Return.retc")? as usize;
            let vals = c.read_val_list(retc, "Return.val")?;
            for &v in &vals {
                check_val(v, val_count, op_off, "Return.val")?;
            }
            IrInst::Return { vals }
        }
        0x84 => {
            let code = c.read_u8("Trap.code")?;
            IrInst::Trap { code }
        }
        _ => {
            return Err(format!("offset 0x{:x}: unknown instruction opcode 0x{:02x}", op_off, op));
        }
    };
    Ok(inst)
}

impl fmt::Display for IrType {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            IrType::Void => write!(f, "void"),
            IrType::I8 => write!(f, "i8"),
            IrType::I16 => write!(f, "i16"),
            IrType::I32 => write!(f, "i32"),
            IrType::I64 => write!(f, "i64"),
            IrType::F32 => write!(f, "f32"),
            IrType::F64 => write!(f, "f64"),
        }
    }
}
