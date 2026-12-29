#+build freestanding
package fmt

foreign _ {
	trueos_cabi_write :: proc "c" (stream: u32, data: rawptr, len: uintptr) ---
}

Trueos_Sink :: #type proc (stream: u32, text: []u8)
trueos_sink: Trueos_Sink

@(private = "file")
write_text :: proc (stream: u32, text: string) -> (bytes_written: int) {
	if trueos_sink != nil {
		trueos_sink(stream, transmute([]u8)text)
	} else if len(text) > 0 {
		trueos_cabi_write(stream, raw_data(text), uintptr(len(text)))
	}
	return len(text)
}

print :: proc(args: ..any, sep := " ", flush := true) -> (bytes_written: int) {
	text := aprint(..args, sep = sep, allocator = context.allocator)
	defer delete(text, context.allocator)
	return write_text(1, text)
}

println :: proc(args: ..any, sep := " ", flush := true) -> (bytes_written: int) {
	text := aprintln(..args, sep = sep, allocator = context.allocator)
	defer delete(text, context.allocator)
	return write_text(1, text)
}

printf :: proc(format: string, args: ..any, flush := true) -> (bytes_written: int) {
	text := aprintf(format, ..args, allocator = context.allocator)
	defer delete(text, context.allocator)
	return write_text(1, text)
}

printfln :: proc(format: string, args: ..any, flush := true) -> (bytes_written: int) {
	text := aprintf(format, ..args, allocator = context.allocator, newline = true)
	defer delete(text, context.allocator)
	return write_text(1, text)
}

eprint :: proc(args: ..any, sep := " ", flush := true) -> (bytes_written: int) {
	text := aprint(..args, sep = sep, allocator = context.allocator)
	defer delete(text, context.allocator)
	return write_text(2, text)
}

eprintln :: proc(args: ..any, sep := " ", flush := true) -> (bytes_written: int) {
	text := aprintln(..args, sep = sep, allocator = context.allocator)
	defer delete(text, context.allocator)
	return write_text(2, text)
}

eprintf :: proc(format: string, args: ..any, flush := true) -> (bytes_written: int) {
	text := aprintf(format, ..args, allocator = context.allocator)
	defer delete(text, context.allocator)
	return write_text(2, text)
}

eprintfln :: proc(format: string, args: ..any, flush := true) -> (bytes_written: int) {
	text := aprintf(format, ..args, allocator = context.allocator, newline = true)
	defer delete(text, context.allocator)
	return write_text(2, text)
}
