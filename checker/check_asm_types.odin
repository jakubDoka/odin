package checker

AsmRegClass :: enum u8 {
	AsmRegClass_Unknown,
	AsmRegClass_Integer,
	AsmRegClass_Float,
	AsmRegClass_Vector,
	AsmRegClass_Mask,
	AsmRegClass_COUNT,
}

AsmRegClass_Unknown :: AsmRegClass.AsmRegClass_Unknown
AsmRegClass_Integer :: AsmRegClass.AsmRegClass_Integer
AsmRegClass_Float :: AsmRegClass.AsmRegClass_Float
AsmRegClass_Vector :: AsmRegClass.AsmRegClass_Vector
AsmRegClass_Mask :: AsmRegClass.AsmRegClass_Mask
AsmRegClass_COUNT :: AsmRegClass.AsmRegClass_COUNT

AsmOperandKind :: enum u8 {
	AsmOperand_Invalid,
	AsmOperand_Register,
	AsmOperand_Memory,
	AsmOperand_Register_Or_Memory,
	AsmOperand_Immediate,
	AsmOperand_Label,
	AsmOperand_RegisterGroup,
	AsmOperand_Lane,
	AsmOperand_RegisterShift,
	AsmOperand_COUNT,
}

AsmOperand_Invalid :: AsmOperandKind.AsmOperand_Invalid
AsmOperand_Register :: AsmOperandKind.AsmOperand_Register
AsmOperand_Memory :: AsmOperandKind.AsmOperand_Memory
AsmOperand_Register_Or_Memory :: AsmOperandKind.AsmOperand_Register_Or_Memory
AsmOperand_Immediate :: AsmOperandKind.AsmOperand_Immediate
AsmOperand_Label :: AsmOperandKind.AsmOperand_Label
AsmOperand_RegisterGroup :: AsmOperandKind.AsmOperand_RegisterGroup
AsmOperand_Lane :: AsmOperandKind.AsmOperand_Lane
AsmOperand_RegisterShift :: AsmOperandKind.AsmOperand_RegisterShift
AsmOperand_COUNT :: AsmOperandKind.AsmOperand_COUNT

ASM_WIDTH_REG_COUNT :: 16

// Sub-register width tracking
// 0 means "this instruction does not read/write that named register"
AsmRegW :: struct {
	e: [ASM_WIDTH_REG_COUNT]u8,
}

AsmInstructionFacts :: struct {
	node:                 ^AstAsmInstruction,
	name:                 string,
	gen_flags:            u16, // flag bits this instruction defines
	read_flags:           u16,
	gen_regs:             u16,
	read_regs:            u16,

	// Sub-register widths, indexed by reg bit-index.
	read_reg_w:           AsmRegW,
	gen_reg_w:            AsmRegW,
	gen_params:           [dynamic]^Entity,
	read_params:          [dynamic]^Entity,
	is_control:           bool,
	is_terminal:          bool,
	is_call:              bool,
	calls_out:            bool, // a call to code outside of the template, rather than to one of its labels

	// NOTE(bill): a call, return, or jump out of the template hands every register to code which may read it
	reads_every_register: bool,
	branch_target:        ^Entity,
}
