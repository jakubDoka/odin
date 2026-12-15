package stitch

import "core:fmt"
import "core:odin/ast"
import "core:odin/parser"
import "core:odin/tokenizer"
import "core:os"
import "core:slice"
import "core:strings"

USAGE ::
	"Usage: stitch <checker-file.odin> <fragment-file>\n" +
	"       odin run odinc2/tools/stitch -- <checker-file.odin> <fragment-file>"

HELP ::
	"The fragment contains one or more named procedures with braced bodies.\n" +
	"A package header is optional; if present it must match the checker file.\n" +
	"Copy frozen signatures and attributes from the destination. Only the text\n" +
	"inside the body braces is copied, including its comments and whitespace.\n" +
	"Integrate new imports and file-scope definitions separately in the checker\n" +
	"file, omit them from the fragment, and then check the whole package."

Procedure :: struct {
	header:   string,
	interior: string,
	start:    int,
	end:      int,
}

Edit :: struct {
	stub: Procedure,
	body: string,
}

main :: proc() {
	context.allocator = context.temp_allocator
	args := os.args[1:]
	if len(args) == 1 && (args[0] == "-h" || args[0] == "--help") {
		fmt.println(USAGE)
		fmt.println(HELP)
		return
	}
	if len(args) != 2 || !strings.has_suffix(args[0], ".odin") {
		fmt.eprintln(USAGE)
		os.exit(2)
	}
	if !stitch(args[0], args[1]) {
		os.exit(1)
	}
}

stitch :: proc(target_path, fragment_path: string) -> bool {
	target, _, ok := read_target(target_path)
	if !ok {return false}
	target_file := ast.File {
		src      = target,
		fullpath = target_path,
	}
	if !parse(&target_file) {return false}

	fragment_info, stat_err := os.stat(fragment_path, context.allocator)
	if stat_err != nil || fragment_info.type != .Regular {
		return fail(
			"%s: expected a regular fragment file (%v)",
			fragment_path,
			stat_err,
		)
	}
	bytes, read_err := os.read_entire_file_from_path(
		fragment_path,
		context.allocator,
	)
	if read_err != nil {
		return fail("%s: cannot read fragment: %v", fragment_path, read_err)
	}

	fragment := string(bytes)
	lexer: tokenizer.Tokenizer
	tokenizer.init(&lexer, fragment, fragment_path, nil)
	first := next_token(&lexer)
	if first.kind == .File_Tag {
		return fail(
			"%s: expected one or more named procedures and no file tags",
			fragment_path,
		)
	}
	has_package := first.kind == .Package
	if !has_package {
		fragment = fmt.aprintf(
			"package %s\n%s",
			target_file.pkg_name,
			strings.trim_prefix(fragment, "\uFEFF"),
		)
	}
	fragment_file := ast.File {
		src      = fragment,
		fullpath = fragment_path,
	}
	if !parse(&fragment_file) {
		if !has_package {
			fmt.eprintln(
				"Fragment parser line numbers include the inserted package line.",
			)
		}
		return false
	}
	if fragment_file.pkg_name != target_file.pkg_name {
		return fail(
			"%s: package %s does not match destination package %s",
			fragment_path,
			fragment_file.pkg_name,
			target_file.pkg_name,
		)
	}
	if len(fragment_file.tags) != 0 || len(fragment_file.decls) == 0 {
		return fail(
			"%s: expected one or more named procedures and no file tags",
			fragment_path,
		)
	}

	bindings: map[string]^ast.Value_Decl
	for stmt in target_file.decls {
		index_bindings(stmt, &bindings)
	}
	seen: map[string]bool
	edits: [dynamic]Edit
	for stmt in fragment_file.decls {
		decl, is_decl := stmt.derived.(^ast.Value_Decl)
		if !is_decl || len(decl.names) != 1 {
			return fail(
				"%s: expected one named procedure per declaration; integrate imports and other file-scope declarations separately",
				fragment_path,
			)
		}
		ident, is_ident := decl.names[0].derived.(^ast.Ident)
		if !is_ident || ident.name == "_" {
			return fail(
				"%s: expected a procedure with a non-blank identifier",
				fragment_path,
			)
		}
		name := ident.name
		if seen[name] {
			return fail("%s: duplicate procedure %s", fragment_path, name)
		}
		seen[name] = true
		procedure, complete := get_procedure(fragment, decl)
		if !complete || is_stub(procedure.interior) {
			return fail(
				"%s: %s must have a complete translated procedure body; integrate other file-scope definitions separately",
				fragment_path,
				name,
			)
		}

		destination, found := bindings[name]
		if !found {
			return fail(
				"%s: no matching stub for %s; integrate new file-scope definitions separately",
				target_path,
				name,
			)
		}
		if destination == nil {
			return fail(
				"%s: duplicate destination declarations for %s",
				target_path,
				name,
			)
		}
		stub, braced := get_procedure(target, destination)
		if !braced || !is_stub(stub.interior) {
			return fail("%s: %s is not an unimplemented() stub", target_path, name)
		}
		if !same_header(stub.header, procedure.header) {
			return fail(
				"%s: %s does not match the frozen signature or attributes in %s",
				fragment_path,
				name,
				target_path,
			)
		}
		append(&edits, Edit{stub, procedure.interior})
	}

	slice.sort_by(
		edits[:],
		proc(a, b: Edit) -> bool {return a.stub.start < b.stub.start},
	)
	merged: [dynamic]byte
	offset := 0
	for edit in edits {
		append_string(&merged, target[offset:edit.stub.start], edit.body)
		offset = edit.stub.end
	}
	append_string(&merged, target[offset:])
	if !replace_target(target_path, target, merged[:]) {
		return false
	}
	fmt.printf("Stitched %d procedure(s) into %s\n", len(edits), target_path)
	return true
}

parse :: proc(file: ^ast.File) -> bool {
	p := parser.default_parser()
	if !parser.parse_file(&p, file) ||
	   file.syntax_error_count != 0 ||
	   p.tok.error_count != 0 {
		return false
	}
	if file.pkg_decl == nil {
		return fail("%s: missing package declaration", file.fullpath)
	}
	return true
}

index_bindings :: proc(
	stmt: ^ast.Stmt,
	bindings: ^map[string]^ast.Value_Decl,
) {
	if stmt == nil {return}
	#partial switch decl in stmt.derived {
	case ^ast.Value_Decl:
		for expr in decl.names {
			name := expr.derived.(^ast.Ident) or_continue
			_, exists := bindings^[name.name]
			bindings^[name.name] = nil if exists else decl
		}
	case ^ast.When_Stmt:
		index_bindings(decl.body, bindings)
		index_bindings(decl.else_stmt, bindings)
	case ^ast.Foreign_Block_Decl:
		index_bindings(decl.body, bindings)
	case ^ast.Block_Stmt:
		for child in decl.stmts {
			index_bindings(child, bindings)
		}
	}
}

get_procedure :: proc(
	src: string,
	decl: ^ast.Value_Decl,
) -> (
	procedure: Procedure,
	ok: bool,
) {
	if decl.is_mutable ||
	   decl.is_using ||
	   decl.type != nil ||
	   len(decl.names) != 1 ||
	   len(decl.values) != 1 {
		return {}, false
	}
	literal := decl.values[0].derived.(^ast.Proc_Lit) or_return
	if literal.body == nil {
		return {}, false
	}
	block := literal.body.derived.(^ast.Block_Stmt) or_return
	if block.uses_do {
		return {}, false
	}

	header_start := decl.pos.offset
	for attr in decl.attributes {
		header_start = min(header_start, attr.pos.offset)
	}
	body_start, body_end := block.open.offset, block.close.offset
	assert(
		header_start <= body_start && body_start < body_end && body_end < len(src),
	)
	assert(src[body_start] == '{' && src[body_end] == '}')
	return Procedure {
			header = src[header_start:body_start],
			interior = src[body_start + 1:body_end],
			start = body_start + 1,
			end = body_end,
		},
		true
}

next_token :: proc(lexer: ^tokenizer.Tokenizer) -> tokenizer.Token {
	for {
		token := tokenizer.scan(lexer)
		if token.kind != .Comment && !tokenizer.is_newline(token) {
			return token
		}
	}
}

is_stub :: proc(interior: string) -> bool {
	lexer: tokenizer.Tokenizer
	tokenizer.init(&lexer, interior, "<body>", nil)
	call := next_token(&lexer)
	if call.kind != .Ident ||
	   call.text != "unimplemented" ||
	   next_token(&lexer).kind != .Open_Paren ||
	   next_token(&lexer).kind != .Close_Paren {
		return false
	}
	last := next_token(&lexer)
	if last.kind == .Semicolon {
		last = next_token(&lexer)
	}
	return last.kind == .EOF
}

same_header :: proc(target, fragment: string) -> bool {
	a, b: tokenizer.Tokenizer
	tokenizer.init(&a, target, "<destination signature>", nil)
	tokenizer.init(&b, fragment, "<fragment signature>", nil)
	for {
		x, y := header_token(&a), header_token(&b)
		if x.kind != y.kind || x.text != y.text {return false}
		if x.kind == .EOF {return true}
	}

	header_token :: proc(lexer: ^tokenizer.Tokenizer) -> tokenizer.Token {
		token := next_token(lexer)
		if token.kind == .Comma {
			// odinfmt adds/removes trailing commas when it wraps a signature.
			lookahead := lexer^
			next := next_token(&lookahead)
			if next.kind == .Close_Paren {
				lexer^ = lookahead
				return next
			}
		}
		return token
	}
}

read_target :: proc(path: string) -> (string, os.Permissions, bool) {
	info, err := os.lstat(path, context.allocator)
	if err != nil || info.type != .Regular {
		return "", {}, fail("%s: expected a regular destination file (%v)", path, err)
	}
	bytes, read_err := os.read_entire_file_from_path(path, context.allocator)
	if read_err != nil {
		return "", {}, fail("%s: cannot read destination: %v", path, read_err)
	}
	return string(bytes), info.mode, true
}

replace_target :: proc(path, original: string, merged: []byte) -> bool {
	lock := fmt.aprintf("%s.stitch-lock", path)
	if err := os.make_directory(lock, {.Read_User, .Write_User, .Execute_User});
	   err != nil {
		return fail("%s: cannot acquire stitch lock %s: %v", path, lock, err)
	}
	defer os.remove(lock)

	// Another stitch may have validated the same snapshot before taking the lock.
	current, mode, ok := read_target(path)
	if !ok {return false}
	if current != original {
		return fail(
			"%s: destination changed during validation; rerun stitch",
			path,
		)
	}
	temp := fmt.aprintf("%s%sreplacement", lock, os.Path_Separator_String)
	file, open_err := os.open(
		temp,
		{.Write, .Create, .Excl},
		{.Read_User, .Write_User},
	)
	if open_err != nil {
		return fail("%s: cannot open temporary output: %v", temp, open_err)
	}
	defer os.remove(temp)

	n, write_err := os.write(file, merged)
	mode_err := os.fchmod(file, mode)
	close_err := os.close(file)
	if write_err != nil || n != len(merged) {
		return fail(
			"%s: wrote %d of %d bytes: %v",
			temp,
			n,
			len(merged),
			write_err,
		)
	}
	if mode_err != nil || close_err != nil {
		return fail(
			"%s: cannot finalize temporary output (mode: %v, close: %v)",
			temp,
			mode_err,
			close_err,
		)
	}
	if err := os.rename(temp, path); err != nil {
		return fail("%s: cannot replace destination: %v", path, err)
	}
	return true
}

fail :: proc(format: string, args: ..any) -> bool {
	fmt.eprintf(format, ..args)
	fmt.eprintln()
	return false
}
