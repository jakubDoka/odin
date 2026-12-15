package checker

ErrorValueKind :: enum u32 {
	ErrorValue_Error,
	ErrorValue_Warning,
}

ErrorValue_Error :: ErrorValueKind.ErrorValue_Error
ErrorValue_Warning :: ErrorValueKind.ErrorValue_Warning

ErrorValue :: struct {
	kind:         ErrorValueKind,
	pos:          TokenPos,
	end:          TokenPos,
	msg:          [dynamic]u8,
	seen_newline: bool,
}

ErrorCollector :: struct {
	// TokenPos prev; // no point collecting because of the mulithreaded nature
	count:                i64,
	warning_count:        i64,
	in_block:             bool,
	mutex:                RecursiveMutex,
	path_mutex:           BlockingMutex,
	error_values:         [dynamic]ErrorValue,
	curr_error_value:     ErrorValue,
	curr_error_value_set: bool,

	// see `release_held_errors`
	held_count:           i64,
	held_warning_count:   i64,
	held_error_values:    [dynamic]ErrorValue,
}

// Optional annotations for the next errored source line, `show_error_on_line` snapshots and clears them.
//
//   primary label, inline:                    primary label, vertical:      secondary span (always vertical):
//     append(&x, true)                          append(x, {1,2,3})             append(&x, true)
//                ^~~^ expected '…', found '…'          ^                              ^^  ^~~^ expected '…', found '…'
//                                                      |                              |
//                                                      expected '^…', pass '&x'       '[dynamic][3]int', elements are '[3]int'
ErrorCaret :: struct {
	label:          [512]u8, // primary label text
	label_vertical: bool, // render primary label as | + text below, not inline
	sec_present:    bool, // a secondary span (to the left) is set
	sec_pos:        TokenPos,
	sec_end:        TokenPos,
	sec_label:      [512]u8,
}

ErrorRecordInstantiation :: struct {
	prev:          ^ErrorRecordInstantiation,
	site:          ^Ast,
	named_type:    ^Type,
	errors_before: i64, // see `error_thread_count`
}

// The polymorphic instantiations the code being checked is within, see `error_out_instantiations`
ErrorInstantiations :: struct {
	proc_:   ^ProcInfo, // whose body is being checked
	records: ^ErrorRecordInstantiation, // being instantiated within it
}

// Per-thread, so nothing leaks between concurrently-checked files
ErrorContext :: struct {
	hold:           bool, // see `release_held_errors`
	mute_depth:     i32,
	mute_count:     i64,
	error_count:    i64,
	instantiations: ErrorInstantiations,
	caret:          ErrorCaret,
}

TerminalStyle :: enum i32 {
	TerminalStyle_Normal,
	TerminalStyle_Bold,
	TerminalStyle_Underline,
}

TerminalStyle_Normal :: TerminalStyle.TerminalStyle_Normal
TerminalStyle_Bold :: TerminalStyle.TerminalStyle_Bold
TerminalStyle_Underline :: TerminalStyle.TerminalStyle_Underline

TerminalColour :: enum i32 {
	TerminalColour_White,
	TerminalColour_Red,
	TerminalColour_Yellow,
	TerminalColour_Green,
	TerminalColour_Cyan,
	TerminalColour_Blue,
	TerminalColour_Purple,
	TerminalColour_Black,
	TerminalColour_Grey,
}

TerminalColour_White :: TerminalColour.TerminalColour_White
TerminalColour_Red :: TerminalColour.TerminalColour_Red
TerminalColour_Yellow :: TerminalColour.TerminalColour_Yellow
TerminalColour_Green :: TerminalColour.TerminalColour_Green
TerminalColour_Cyan :: TerminalColour.TerminalColour_Cyan
TerminalColour_Blue :: TerminalColour.TerminalColour_Blue
TerminalColour_Purple :: TerminalColour.TerminalColour_Purple
TerminalColour_Black :: TerminalColour.TerminalColour_Black
TerminalColour_Grey :: TerminalColour.TerminalColour_Grey
