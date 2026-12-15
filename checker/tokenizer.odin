package checker

TokenPos :: struct {
	file_id: i32,
	offset:  i32, // starting at 0
	line:    i32, // starting at 1
	column:  i32, // starting at 1
}

TokenFlag :: enum u8 {
	TokenFlag_Remove      = 1 << 1,
	TokenFlag_Replace     = 1 << 2,
	TokenFlag_Synthesized = 1 << 3, // NOTE(bill): `string` is not the source text at `pos`
}

TokenFlag_Remove :: TokenFlag.TokenFlag_Remove
TokenFlag_Replace :: TokenFlag.TokenFlag_Replace
TokenFlag_Synthesized :: TokenFlag.TokenFlag_Synthesized

Token :: struct {
	kind:   TokenKind,
	flags:  u8,
	string: string,
	pos:    TokenPos,
}

TokenizerInitError :: enum i32 {
	TokenizerInit_None,
	TokenizerInit_Invalid,
	TokenizerInit_NotExists,
	TokenizerInit_Permission,
	TokenizerInit_Empty,
	TokenizerInit_FileTooLarge,
	TokenizerInit_Outside,
	TokenizerInit_Count,
}

TokenizerInit_None :: TokenizerInitError.TokenizerInit_None
TokenizerInit_Invalid :: TokenizerInitError.TokenizerInit_Invalid
TokenizerInit_NotExists :: TokenizerInitError.TokenizerInit_NotExists
TokenizerInit_Permission :: TokenizerInitError.TokenizerInit_Permission
TokenizerInit_Empty :: TokenizerInitError.TokenizerInit_Empty
TokenizerInit_FileTooLarge :: TokenizerInitError.TokenizerInit_FileTooLarge
TokenizerInit_Outside :: TokenizerInitError.TokenizerInit_Outside
TokenizerInit_Count :: TokenizerInitError.TokenizerInit_Count

Tokenizer :: struct {
	curr_file_id:     i32,
	fullpath:         string,
	start:            ^u8,
	end:              ^u8,
	curr_rune:        rune, // current character
	curr:             ^u8, // character pos
	read_curr:        ^u8, // pos from start
	column_minus_one: i32,
	line_count:       i32,
	error_count:      i32,
	insert_semicolon: bool,
	loaded_file:      LoadedFile,
}
