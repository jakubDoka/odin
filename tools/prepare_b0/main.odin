package prepare_b0

import "core:fmt"
import "core:odin/ast"
import "core:odin/parser"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"

main :: proc() {
	if len(os.args) != 3 {
		fmt.eprintln("usage: prepare_b0 <jit-root> <new-output-directory>")
		os.exit(2)
	}

	root, root_err := filepath.abs(os.args[1])
	check(root_err, os.args[1])
	check(os.make_directory(os.args[2]), os.args[2])
	output, output_err := filepath.abs(os.args[2])
	check(output_err, os.args[2])
	programs := join(output, "programs")
	check(os.make_directory(programs), programs)

	manifest: strings.Builder
	append(&manifest.buf, "kind\tid\tinput\tflags\n")
	smoke_cases := []string {
		"empty",
		"runtime_print_string",
		"hello",
		"byte_lanes_and_powers_of_two",
		"zero_stores",
		"rebuild_from_own_fields",
		"bit_counts",
		"shift_widths",
		"overflow_extrema",
		"switch_trees",
		"zero_globals",
		"sret_locals",
		"location_dedup",
		"small_array_simd",
		"bit_field_access",
	}
	for name in smoke_cases {
		input := join(root, "odinc2", "corpus", name)
		if !os.is_file(join(input, "main.odin")) do invalid(input, "missing main.odin")
		record(&manifest, "package", name, input)
	}
	prepare_programs(root, programs, &manifest)
	prepare_markdown(root, output, &manifest)
	prepare_upstream(root, output, &manifest)
	write(join(output, "cases.tsv"), strings.to_string(manifest))
}

prepare_programs :: proc(root, output: string, manifest: ^strings.Builder) {
	input := join(root, "test-programs")
	entries, err := os.read_all_directory_by_path(input, context.allocator)
	check(err, input)
	slice.sort_by(
		entries,
		proc(a, b: os.File_Info) -> bool {return a.name < b.name},
	)
	for entry in entries {
		if entry.type != .Directory do continue

		id := fmt.aprintf("program/%s", entry.name)
		if entry.name == "wasm-control-flow" {
			record(manifest, "generated-suite", id, entry.fullpath)
			continue
		}

		dst := join(output, entry.name)
		check(os.copy_directory_all(dst, entry.fullpath), entry.fullpath)
		main_path := join(dst, "main.odin")
		write(main_path, wrap_main(read(main_path), main_path))
		flags: []string
		if entry.name == "module-imports" {
			flags = {
				"-define:MODULE_IMPORTS_BASE=0x20",
				"-define:MODULE_IMPORTS_ENABLED=true",
				"-define:MODULE_IMPORTS_LABEL=constants",
			}
		}
		record(manifest, "package", id, dst, ..flags)
	}
}

prepare_markdown :: proc(root, output: string, manifest: ^strings.Builder) {
	path := join(root, "tests", "TESTS.md")
	dst := join(output, "markdown")
	check(os.make_directory(dst), dst)
	source := read(path)
	seen: map[string]bool
	count := 0
	for line in strings.split_lines_iterator(&source) {
		if !strings.has_prefix(line, "#### ") {
			if strings.has_prefix(line, "```") do invalid(path, "unexpected fence")
			continue
		}

		title := line[len("#### "):]
		if title == "" do invalid(path, "empty heading")
		for c in title {
			if !(c >= 'a' && c <= 'z' ||
				   c >= 'A' && c <= 'Z' ||
				   c >= '0' && c <= '9' ||
				   c == ' ' ||
				   c == '-' ||
				   c == '_') {
				invalid(path, title)
			}
		}
		fence, ok := strings.split_lines_iterator(&source)
		if !ok || (fence != "```odin" && fence != "```!odin") do invalid(path, title)
		body := source
		for {
			remaining := len(source)
			closing, present := strings.split_lines_iterator(&source)
			if !present do invalid(path, title)
			if closing == "```" {
				body = body[:len(body) - remaining]
				break
			}
			if strings.has_prefix(closing, "```") do invalid(path, title)
		}
		code := body
		name, _ := strings.replace_all(title, " ", "_")
		if seen[name] do invalid(path, title)
		seen[name] = true
		count += 1

		kind := "file"
		if fence == "```!odin" {
			kind = "disabled"
		} else if strings.has_prefix(title, "fail ") {
			kind = "legacy-negative"
		}
		input := join(dst, fmt.aprintf("%s.odin", name))
		if kind == "file" {
			code = normalize_file_statics(code, title)
			// The existing generated test package provides this file-scope import.
			if strings.contains(code, "intrinsics.") &&
			   !strings.contains(code, "\"base:intrinsics\"") {
				code, _ = strings.replace(
					code,
					"package main\n",
					"package main\nimport \"base:intrinsics\"\n",
					1,
				)
			}
			code = wrap_main(code, title)
		}
		write(input, code)
		record(manifest, kind, fmt.aprintf("markdown/%s", name), input)
	}
	if count == 0 do invalid(path, "no test cases found")
}

normalize_file_statics :: proc(code, name: string) -> string {
	if !strings.contains(code, "@(static)") && !strings.contains(code, "@static") do return code

	file := ast.File {
		src      = code,
		fullpath = name,
	}
	p := parser.Parser{}
	if !parser.parse_file(&p, &file) do invalid(name, "cannot locate file-scope declarations")
	result := make([]byte, len(code))
	copy(result, transmute([]byte)code)
	for stmt in file.decls do strip(stmt, result, code)
	return string(result)

	strip :: proc(stmt: ^ast.Stmt, result: []byte, code: string) {
		if stmt == nil do return
		#partial switch decl in stmt.derived_stmt {
		case ^ast.When_Stmt:
			strip(decl.body, result, code)
			strip(decl.else_stmt, result, code)
		case ^ast.Block_Stmt:
			for child in decl.stmts do strip(child, result, code)
		case ^ast.Value_Decl:
			for attr in decl.attributes {
				begin, end := attr.pos.offset, attr.end.offset
				text := code[begin:end]
				// Odin globals already have static storage. Do not remove
				// the attribute from a local declaration.
				if text == "@(static)" || text == "@static" {
					for &b in result[begin:end] do b = ' '
				}
			}
		}
	}
}

wrap_main :: proc(code, name: string) -> string {
	// Match the existing run-programs native ABI adapter. A conditional
	// entry point can have several mutually exclusive main declarations.
	wrapped, found := strings.replace_all(
		code,
		"main :: proc() -> int {",
		"__b0_main :: proc() -> int {",
	)
	if !found do invalid(name, "expected an integer-returning main")
	wrapped, found = strings.replace(
		wrapped,
		"package main\n",
		"package main\nimport __b0_os \"core:os\"\n",
		1,
	)
	if !found do invalid(name, "expected package main")
	return strings.concatenate(
		{wrapped, "\nmain :: proc() { __b0_os.exit(__b0_main()) }\n"},
	)
}

prepare_upstream :: proc(root, output: string, manifest: ^strings.Builder) {
	Upstream_Case :: struct {
		name, source, namespace: string,
		files, tests:            []string,
	}
	cases := []Upstream_Case {
		{
			"core/bytes",
			"core/bytes",
			"test_core_bytes",
			{"test_core_bytes.odin", "test_core_bytes_fixes.odin"},
			{"test_index_byte_sanity", "test_split_multi_mixed_lengths"},
		},
		{
			"core/encoding/hex",
			"core/encoding/hex",
			"test_core_hex",
			{
				"test_core_hex.odin",
				"test_core_hex_fixes.odin",
				"test_core_hex_review.odin",
			},
			{"hex_encode", "hex_decode", "hex_decode_into_buffer"},
		},
		{
			"internal/aggregates",
			"internal",
			"test_internal",
			{
				"test_small_parameter_copy.odin",
				"test_soa_equal.odin",
				"test_imported_proc_groups.odin",
				"test_imported_proc_groups",
			},
			{
				"test_small_parameter_copy",
				"test_soa_fixed_equal",
				"test_soa_fixed_equal_padding",
				"test_use_imported_proc_group_as_argument",
			},
		},
	}
	for item in cases {
		src := join(root, "Odin", "tests", item.source)
		dst := join(output, "upstream", item.name)
		check(os.make_directory_all(dst), dst)
		for file in item.files {
			src_path := join(src, file)
			dst_path := join(dst, file)
			err :=
				os.copy_directory_all(dst_path, src_path) if os.is_directory(src_path) else os.copy_file(dst_path, src_path)
			check(err, src_path)
		}

		driver: strings.Builder
		fmt.sbprintf(&driver, "package %s\n\n", item.namespace)
		append(&driver.buf, "import \"core:testing\"\n\nmain :: proc() {\n")
		append(&driver.buf, "\tt := testing.T{seed = 1}\n")
		for test in item.tests {
			fmt.sbprintf(&driver, "\t%s(&t)\n", test)
		}
		append(&driver.buf, "\tassert(!testing.failed(&t))\n}\n")
		write(join(dst, "b0_entry.odin"), strings.to_string(driver))
		record(manifest, "package", fmt.aprintf("upstream/%s", item.name), dst)
	}
}

record :: proc(
	manifest: ^strings.Builder,
	kind, id, input: string,
	flags: ..string,
) {
	if strings.contains_any(input, "\t\r\n") do invalid(input, "invalid manifest path")
	fmt.sbprintf(manifest, "%s\t%s\t%s", kind, id, input)
	for flag in flags do fmt.sbprintf(manifest, "\t%s", flag)
	append(&manifest.buf, '\n')
}

read :: proc(path: string) -> string {
	data, err := os.read_entire_file(path, context.allocator)
	check(err, path)
	return string(data)
}

join :: proc(parts: ..string) -> string {
	path, err := filepath.join(parts)
	check(err, parts[0])
	return path
}

write :: proc(path, text: string) {
	check(os.write_entire_file(path, transmute([]byte)text), path)
}

check :: proc(err: os.Error, path: string) {
	if err != nil {
		fmt.eprintfln("%s: %v", path, err)
		os.exit(1)
	}
}

invalid :: proc(path, message: string) -> ! {
	fmt.eprintfln("%s: %s", path, message)
	os.exit(1)
}
