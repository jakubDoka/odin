package checker

TypeInfoPair :: struct {
	type: ^Type,
	hash: u64, // see: type_hash_canonical_type
}

TypeSet :: struct {
	keys:     [^]TypeInfoPair,
	count:    uint,
	capacity: uint,
}

TypeSetIterator :: struct {
	set:   ^TypeSet,
	index: uint,
}

TYPE_SET_TOMBSTONE :: ~u64(0)

TypeWriterProc :: proc(w: ^TypeWriter, ptr: rawptr, len: int) -> bool

SIP_BLOCK_SIZE :: 8

SipHashContext :: struct {
	v0:             u64,
	v1:             u64,
	v2:             u64,
	v3:             u64, // State values
	k0:             u64,
	k1:             u64, // Split key
	c_rounds:       int, // Number of message rounds
	d_rounds:       int, // Number of finalization rounds
	buf:            [SIP_BLOCK_SIZE]u8, // Provided data
	last_block:     int, // offset from last block
	total_length:   int,
	is_initialized: bool,
}

TypeidHashContext :: struct {
	sip: SipHashContext,
}

TypeWriter :: struct {
	proc_:     TypeWriterProc,
	user_data: rawptr,
	hash_ctx:  TypeidHashContext,
}
