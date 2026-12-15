package checker_slice

import "core:encoding/json"
import "core:fmt"
import "core:odin/ast"
import "core:odin/parser"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"

PIN :: "709b1cf510c95f4890976aae2f57e06e2efde230"
TARGET_LINES :: 400
WAVE_FILES :: [?]string {
	"types",
	"checker",
	"checker_global",
	"check_stmt",
	"check_type",
	"check_builtin",
	"check_expr",
}

Line_Range :: struct {
	first_line, last_line: int,
}

Annotation :: struct {
	kind:         string,
	line, column: int,
	source_text:  string,
}

Procedure :: struct {
	cpp_name, cpp_signature, cpp_macro, odin_name: string,
	first_line, last_line:                         int,
	status:                                        string,
	hard_reasons:                                  []string,
	annotations:                                   []Annotation,
}

Chunk :: struct {
	id, source, target:                    string,
	first_line, last_line, physical_lines: int,
	status:                                string,
	hard_reasons:                          []string,
	procedures:                            []Procedure,
}

Excluded_Procedure :: struct {
	cpp_name, cpp_signature, cpp_macro: string,
	first_line, last_line:              int,
	reason:                             string,
}

File_Coverage :: struct {
	source, target:      string,
	physical_lines:      int,
	excluded_procedures: [dynamic]Excluded_Procedure,
	unassigned_ranges:   [dynamic]Line_Range,
}

Manifest :: struct {
	version:              int,
	pin, analysis_target: string,
	wave, target_lines:   int,
	chunks:               [dynamic]Chunk,
	files:                [dynamic]File_Coverage,
}

Source_File :: struct {
	path, target:    string,
	lines:           []string,
	tags:            [dynamic]Tag,
	active:          map[int]bool,
	template_starts: map[int]int,
	annotations:     [dynamic]Annotation,
}

Tag :: struct {
	name, path, signature: string,
	scope_kind:            string `json:"scopeKind"`,
	line, end:             int,
}

main :: proc() {
	context.allocator = context.temp_allocator
	if len(os.args) == 2 && os.args[1] == "--help" {
		fmt.println(
			"Usage: slice [Odin checkout [checker directory [output JSON or -]]]",
		)
		return
	}
	if len(os.args) > 4 {
		fail("Usage: slice [Odin checkout [checker directory [output JSON or -]]]")
	}
	checkout := os.args[1] if len(os.args) > 1 else "Odin"
	checker := os.args[2] if len(os.args) > 2 else "odinc2/checker"
	output := os.args[3] if len(os.args) > 3 else "-"

	revision, _ := run({"git", "-C", checkout, "rev-parse", "HEAD"})
	if strings.trim_space(revision) != PIN {
		fail(
			fmt.aprintf(
				"%s: expected Odin at %s, got %s",
				checkout,
				PIN,
				strings.trim_space(revision),
			),
		)
	}
	dirty, _ := run(
		{
			"git",
			"-C",
			checkout,
			"status",
			"--porcelain",
			"--untracked-files=all",
			"--",
			"src",
		},
	)
	if dirty != "" {
		fail(fmt.aprintf("%s/src must match the pin:\n%s", checkout, dirty))
	}

	files := make(map[string]^Source_File)
	for stem in WAVE_FILES {
		path := fmt.aprintf("src/%s.cpp", stem)
		text := read_text(fmt.aprintf("%s/%s", checkout, path))
		file := new(Source_File)
		file.path = path
		file.target = fmt.aprintf("checker/%s.odin", stem)
		file.lines = strings.split(strings.trim_suffix(text, "\n"), "\n")
		file.active = make(map[int]bool)
		file.template_starts = make(map[int]int)
		files[path] = file
	}

	load_tags(checkout, files)
	load_clang_audit(checkout, files)

	manifest := Manifest {
		version         = 1,
		pin             = PIN,
		analysis_target = "linux_amd64",
		wave            = 2,
		target_lines    = TARGET_LINES,
	}
	for stem in WAVE_FILES {
		file := files[fmt.aprintf("src/%s.cpp", stem)]
		odin_path := fmt.aprintf("%s/%s.odin", checker, stem)
		emit_file(&manifest, file, read_odin_procedures(odin_path), stem)
	}

	data, err := json.marshal(
		manifest,
		{pretty = true, use_spaces = true, spaces = 2},
	)
	if err != nil {
		fail(fmt.aprintf("Could not encode manifest: %v", err))
	}
	if output == "-" {
		fmt.println(string(data))
	} else if err := os.write_entire_file(output, data); err != nil {
		fail(fmt.aprintf("%s: %v", output, err))
	}
}

load_tags :: proc(checkout: string, files: map[string]^Source_File) {
	command := make([dynamic]string)
	append(
		&command,
		binary("CTAGS", "ctags"),
		"--options=NONE",
		"--output-format=json",
		"--fields=+neSs",
		"--kinds-C++=f",
		"--sort=no",
		"-f",
		"-",
	)
	for stem in WAVE_FILES {
		append(&command, fmt.aprintf("%s/src/%s.cpp", checkout, stem))
	}
	tags, _ := run(command[:])
	for line in strings.split_lines_iterator(&tags) {
		if line == "" {
			continue
		}
		tag: Tag
		if err := json.unmarshal(transmute([]u8)line, &tag); err != nil {
			fail(fmt.aprintf("Malformed Ctags JSON: %v: %s", err, line))
		}
		if tag.scope_kind == "function" {
			continue
		}
		file := files[source_path(tag.path)]
		if file == nil ||
		   tag.name == "" ||
		   tag.line < 1 ||
		   tag.end < tag.line ||
		   tag.end > len(file.lines) {
			fail(fmt.aprintf("Invalid Ctags function range: %s", line))
		}
		append(&file.tags, tag)
	}
}

load_clang_audit :: proc(checkout: string, files: map[string]^Source_File) {
	include_dir, _ := run({binary("LLVM_CONFIG", "llvm-config"), "--includedir"})
	source_filter :: `isExpansionInFileMatching("/src/(types|checker|checker_global|check_stmt|check_type|check_builtin|check_expr)[.]cpp$")`
	command := [?]string {
		binary("CLANG_QUERY", "clang-query"),
		"--use-color=false",
		"-c",
		"set traversal IgnoreUnlessSpelledInSource",
		"-c",
		"set bind-root false",
		"-c",
		`match functionDecl(` +
		source_filter +
		`, isDefinition(), unless(cxxMethodDecl(ofClass(cxxRecordDecl(isLambda()))))).bind("definition")`,
		"-c",
		`match gotoStmt(` + source_filter + `).bind("goto")`,
		"-c",
		`match functionTemplateDecl(` +
		source_filter +
		`, has(functionDecl(isDefinition()).bind("templated_definition"))).bind("template")`,
		"-c",
		`match lambdaExpr(` +
		source_filter +
		`, hasAnyCapture(lambdaCapture())).bind("capturing_lambda")`,
		"-c",
		`match binaryOperator(` +
		source_filter +
		`, isAssignmentOperator(), hasLHS(memberExpr(member(fieldDecl(hasName("kind"), hasParent(recordDecl(hasAnyName("Ast", "Entity")))))))).bind("rekind")`,
		fmt.aprintf("%s/src/main.cpp", checkout),
		"--",
		"--target=x86_64-unknown-linux-gnu",
		"-std=c++17",
		"-DNIGHTLY",
		fmt.aprintf("-I%s", strings.trim_space(include_dir)),
		"-fsyntax-only",
		"-Wno-everything",
		"-Wimplicit-fallthrough",
		"-fno-caret-diagnostics",
		"-fno-color-diagnostics",
	}
	matches, diagnostics := run(command[:])
	template_file: ^Source_File
	template_start := 0
	for line in strings.split_lines_iterator(&matches) {
		location, sep, note := strings.partition(line, `: note: "`)
		if sep == "" {
			continue
		}
		kind, binding, _ := strings.partition(note, `" binds here`)
		if binding == "" {
			continue
		}
		file, row, column := locate(files, location)
		if file == nil {
			fail(fmt.aprintf("Unrecognized Clang match location: %s", line))
		}
		switch kind {
		case "definition":
			file.active[row] = true
			continue
		case "template":
			template_file, template_start = file, row
		case "templated_definition":
			if template_file != file || template_start > row {
				fail(fmt.aprintf("Missing Clang template start for: %s", line))
			}
			file.template_starts[row] = template_start
			template_file, template_start = nil, 0
			continue
		}
		text := file.lines[row - 1]
		// Defer and lock guards expand to capturing lambdas; the port has shims for them.
		if kind == "capturing_lambda" &&
		   !strings.has_prefix(text[column - 1:], "[") {
			continue
		}
		// Macro-generated kind writes initialize fresh objects.
		if kind == "rekind" &&
		   !strings.contains(text[column - 1:], "->kind") &&
		   !strings.contains(text[column - 1:], ".kind") {
			continue
		}
		append(
			&file.annotations,
			Annotation{kind, row, column, strings.trim_space(text)},
		)
	}
	if template_file != nil {
		fail("Missing Clang definition for a matched function template")
	}

	for line in strings.split_lines_iterator(&diagnostics) {
		location, sep, _ := strings.partition(
			line,
			": warning: unannotated fall-through between switch labels",
		)
		if sep == "" {
			continue
		}
		file, row, column := locate(files, location)
		if file != nil {
			append(
				&file.annotations,
				Annotation {
					"fallthrough",
					row,
					column,
					strings.trim_space(file.lines[row - 1]),
				},
			)
		}
	}
}

locate :: proc(
	files: map[string]^Source_File,
	location: string,
) -> (
	^Source_File,
	int,
	int,
) {
	col_sep := strings.last_index(location, ":")
	if col_sep < 0 {
		return nil, 0, 0
	}
	line_sep := strings.last_index(location[:col_sep], ":")
	if line_sep < 0 {
		return nil, 0, 0
	}
	file := files[source_path(location[:line_sep])]
	if file == nil {
		return nil, 0, 0
	}
	row, row_ok := strconv.parse_int(location[line_sep + 1:col_sep])
	column, column_ok := strconv.parse_int(location[col_sep + 1:])
	if !row_ok ||
	   !column_ok ||
	   row < 1 ||
	   row > len(file.lines) ||
	   column < 1 ||
	   column > len(file.lines[row - 1]) + 1 {
		fail(fmt.aprintf("Invalid Clang location: %s", location))
	}
	return file, row, column
}

source_path :: proc(path: string) -> string {
	i := strings.last_index(path, "/src/")
	return path[i + 1:] if i >= 0 else path
}

read_odin_procedures :: proc(path: string) -> map[string]string {
	file := ast.File {
		fullpath = path,
		src      = read_text(path),
	}
	p := parser.default_parser()
	if !parser.parse_file(&p, &file) ||
	   file.syntax_error_count != 0 ||
	   file.pkg_name != "checker" {
		fail(fmt.aprintf("%s: could not parse checker procedures", path))
	}
	result := make(map[string]string)
	for stmt in file.decls {
		decl, is_decl := stmt.derived.(^ast.Value_Decl)
		if !is_decl || len(decl.names) != 1 || len(decl.values) != 1 {
			continue
		}
		lit, is_proc := decl.values[0].derived.(^ast.Proc_Lit)
		if !is_proc || lit.body == nil {
			continue
		}
		id := decl.names[0].derived.(^ast.Ident)
		if id.name in result {
			fail(fmt.aprintf("%s: duplicate Odin procedure %s", path, id.name))
		}
		result[id.name] = "pending" if is_stub(lit.body) else "translated"
	}
	return result
}

is_stub :: proc(body: ^ast.Stmt) -> bool {
	block, is_block := body.derived.(^ast.Block_Stmt)
	if !is_block || len(block.stmts) != 1 {
		return false
	}
	expr, is_expr := block.stmts[0].derived.(^ast.Expr_Stmt)
	if !is_expr {
		return false
	}
	call, is_call := expr.expr.derived.(^ast.Call_Expr)
	if !is_call || len(call.args) != 0 {
		return false
	}
	callee, is_ident := call.expr.derived.(^ast.Ident)
	return is_ident && callee.name == "unimplemented"
}

emit_file :: proc(
	manifest: ^Manifest,
	file: ^Source_File,
	odin: map[string]string,
	stem: string,
) {
	coverage := File_Coverage {
		source         = file.path,
		target         = file.target,
		physical_lines = len(file.lines),
	}
	slice.sort_by(file.tags[:], proc(a, b: Tag) -> bool {return a.line < b.line})
	slice.sort_by(file.annotations[:], proc(a, b: Annotation) -> bool {
		if a.line != b.line {return a.line < b.line}
		if a.column != b.column {return a.column < b.column}
		return a.kind < b.kind
	})
	procs := make([dynamic]Procedure)
	mapped := make(map[string]bool)
	last_end := 0
	for tag in file.tags {
		cpp_name, cpp_macro := tag.name, ""
		switch tag.name {
		case "WORKER_TASK_PROC", "DECL_ATTRIBUTE_PROC", "GB_COMPARE_PROC":
			cpp_macro = tag.name
			cpp_name, _, _ = strings.partition(
				strings.trim_prefix(tag.signature, "("),
				",",
			)
			cpp_name, _, _ = strings.partition(cpp_name, ")")
			cpp_name = strings.trim_space(cpp_name)
		}
		first := file.template_starts[tag.line] or_else tag.line
		reason := ""
		if !file.active[tag.line] {
			reason = "inactive"
		} else if stem == "checker" &&
		   (cpp_name == "handle_raddbg_type_view" ||
				   cpp_name == "raddbg_type_view_cmp") {
			reason = "no_frozen_raddbg_stub"
		}
		if reason != "" {
			append(
				&coverage.excluded_procedures,
				Excluded_Procedure {
					cpp_name,
					tag.signature,
					cpp_macro,
					first,
					tag.end,
					reason,
				},
			)
			delete_key(&file.active, tag.line)
			continue
		}

		odin_name := frozen_name(file.path, cpp_name, tag.line)
		status, exists := odin[odin_name]
		if !exists || mapped[odin_name] {
			fail(
				fmt.aprintf(
					"%s:%d: C++ %s (%s) does not uniquely match Odin %s",
					file.path,
					tag.line,
					cpp_name,
					tag.signature,
					odin_name,
				),
			)
		}
		if first <= last_end {
			fail(
				fmt.aprintf(
					"%s:%d: overlapping active Ctags functions",
					file.path,
					first,
				),
			)
		}
		last_end = tag.end
		mapped[odin_name] = true
		delete_key(&file.active, tag.line)

		reasons: [dynamic]string
		annotations: [dynamic]Annotation
		for note in file.annotations {
			if first <= note.line && note.line <= tag.end {
				if len(annotations) == 0 || annotations[len(annotations) - 1] != note {
					append(&annotations, note)
				}
				if note.kind != "fallthrough" &&
				   !slice.contains(reasons[:], note.kind) {
					append(&reasons, note.kind)
				}
			}
		}
		if tag.end - first + 1 > TARGET_LINES {
			append(&reasons, "oversized")
		}
		append(
			&procs,
			Procedure {
				cpp_name,
				tag.signature,
				cpp_macro,
				odin_name,
				first,
				tag.end,
				status,
				reasons[:],
				annotations[:],
			},
		)
	}
	for line in file.active {
		fail(
			fmt.aprintf(
				"%s:%d: Clang found an active definition without a Ctags range",
				file.path,
				line,
			),
		)
	}
	for name in odin {
		if !mapped[name] {
			fail(
				fmt.aprintf(
					"%s: Odin procedure %s has no active C++ definition",
					file.target,
					name,
				),
			)
		}
	}
	if len(procs) == 0 {
		fail(fmt.aprintf("%s: no matching procedures", file.path))
	}

	previous_end := 0
	for i := 0; i < len(procs); {
		j := i + 1
		first := procs[i].first_line
		for ; j < len(procs); j += 1 {
			if procs[j].last_line - first + 1 > TARGET_LINES {
				break
			}
			// Keep unassigned definitions out of workers' source ranges.
			blocked := false
			for excluded in coverage.excluded_procedures {
				if procs[j - 1].last_line < excluded.first_line &&
				   excluded.last_line < procs[j].first_line {
					blocked = true
					break
				}
			}
			if blocked {
				break
			}
		}
		last := procs[j - 1].last_line
		// Include immediately leading line comments when there's room.
		for first > previous_end + 1 &&
		    last - first + 2 <= TARGET_LINES &&
		    strings.has_prefix(strings.trim_space(file.lines[first - 2]), "//") {
			first -= 1
		}
		if previous_end + 1 < first {
			append(
				&coverage.unassigned_ranges,
				Line_Range{previous_end + 1, first - 1},
			)
		}
		previous_end = last

		reasons: [dynamic]string
		status := procs[i].status
		for procedure in procs[i:j] {
			if procedure.status != status {
				status = "mixed"
			}
			for reason in procedure.hard_reasons {
				if !slice.contains(reasons[:], reason) {
					append(&reasons, reason)
				}
			}
		}
		append(
			&manifest.chunks,
			Chunk {
				id = fmt.aprintf("%s-%05d", stem, procs[i].first_line),
				source = file.path,
				target = file.target,
				first_line = first,
				last_line = last,
				physical_lines = last - first + 1,
				status = status,
				hard_reasons = reasons[:],
				procedures = procs[i:j],
			},
		)
		i = j
	}
	if previous_end < len(file.lines) {
		append(
			&coverage.unassigned_ranges,
			Line_Range{previous_end + 1, len(file.lines)},
		)
	}
	append(&manifest.files, coverage)
}

binary :: proc(env, default: string) -> string {
	value, _ := os.lookup_env(env, context.allocator)
	return value if value != "" else default
}

run :: proc(args: []string) -> (string, string) {
	command := make([dynamic]string)
	append(&command, "timeout", "-k", "5s", "300s")
	append(&command, ..args)
	state, stdout, stderr, err := os.process_exec(
		{command = command[:]},
		context.allocator,
	)
	if err != nil || !state.exited || state.exit_code != 0 {
		fail(
			fmt.aprintf(
				"%s failed (exit %d): %v\n%s\n%s",
				strings.join(args, " "),
				state.exit_code,
				err,
				string(stderr),
				string(stdout),
			),
		)
	}
	return string(stdout), string(stderr)
}

read_text :: proc(path: string) -> string {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fail(fmt.aprintf("%s: %v", path, err))
	}
	return string(data)
}

fail :: proc(message: string) {
	fmt.fprintln(os.stderr, message)
	os.exit(1)
}
