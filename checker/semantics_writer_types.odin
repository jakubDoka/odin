package checker

SEMANTICS_VERSION :: 1

CborMajor :: enum u8 {
	CborMajor_Unsigned = 0,
	CborMajor_Negative = 1,
	CborMajor_Bytes    = 2,
	CborMajor_Text     = 3,
	CborMajor_Array    = 4,
	CborMajor_Map      = 5,
	CborMajor_Tag      = 6,
	CborMajor_Simple   = 7,
}

CborMajor_Unsigned :: CborMajor.CborMajor_Unsigned
CborMajor_Negative :: CborMajor.CborMajor_Negative
CborMajor_Bytes :: CborMajor.CborMajor_Bytes
CborMajor_Text :: CborMajor.CborMajor_Text
CborMajor_Array :: CborMajor.CborMajor_Array
CborMajor_Map :: CborMajor.CborMajor_Map
CborMajor_Tag :: CborMajor.CborMajor_Tag
CborMajor_Simple :: CborMajor.CborMajor_Simple

SemanticsWriter :: struct {
	format:    SemanticsFormat,
	buf:       [dynamic]u8,
	items:     [dynamic]i32,
	after_key: bool,
}

SemanticsIdent :: struct {
	file:       i32,
	offset:     i32,
	entity:     i32, // index into the entities before they are sorted
	definition: bool,
}

SEMANTICS_KEY_DEFINITION :: 1 << 31
SEMANTICS_KEY_ENTITY :: SEMANTICS_KEY_DEFINITION - 1

SemanticsRange :: struct {
	file: i32,
	from: i32,
	to:   i32,
}

SemanticsEntity :: struct {
	e:          ^Entity,
	kind:       EntityKind,
	file_id:    i32,
	file_rank:  i32, // the file's position when sorted by path, -1 when there is none
	offset:     i32,
	index:      i32, // its position before sorting
	type_index: i32,
	varies:     bool, // copies disagree on its value or layout
	type:       string,
	attributes: ^[dynamic]^Ast,
}

SemanticsDetails :: struct {
	value:      string,
	has_layout: bool,
	size:       i64,
	align:      i64,
	fields:     ^Type,
}

SemanticsAttribute :: struct {
	name:  string,
	value: ^Ast,
}
