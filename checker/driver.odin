package checker

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"

// main.cpp

init_global_thread_pool :: proc() {
	thread_count := max(build_context.thread_count, 1)
	worker_count := thread_count // +1
	thread_pool_init(&global_thread_pool, worker_count, "ThreadPoolWorker")
}

check_defines :: proc(bc: ^BuildContext, c: ^Checker) {
	for entry in bc.defined_values.entries {
		name := entry.key
		if name == "ODINC2_PLAIN_ATOMICS" do continue
		found := false
		for &def in c.info.defineables {
			if def.name == name {
				found = true
				break
			}
		}
		if !found {
			begin_error_block()
			defer end_error_block()
			warning((^Ast)(nil), "given -define:%s is unused in the project", name)
			if !global_ignore_warnings() {
				error_line(
					"\tSuggestion: use the -show-defineables flag for an overview of the possible defines\n",
				)
			}
		}
	}
}

output_overwrites_an_input :: proc(p: ^Parser) -> bool {
	if len(build_context.build_paths) <= int(BuildPath_Output) {
		return false
	}
	out := &build_context.build_paths[BuildPath_Output]
	if len(out.name) == 0 {
		return false
	}
	output_file := path_to_string(heap_allocator(), out^)
	defer delete(output_file, heap_allocator())
	out_id, err := os.stat(output_file, heap_allocator())
	if err != nil {
		return false
	}
	defer os.file_info_delete(out_id, heap_allocator())
	for pkg in p.packages {
		for f in pkg.files {
			id, stat_err := os.stat(f.fullpath, heap_allocator())
			if stat_err == nil {
				same := os.same_file(id, out_id)
				os.file_info_delete(id, heap_allocator())
				if same {
					fmt.eprintf(
						"Output path %s would overwrite the input %s.\n",
						output_file,
						f.fullpath,
					)
					return true
				}
			}
		}
	}
	return false
}

show_defineables :: proc(c: ^Checker) {
	for &def in c.info.defineables {
		if has_ansi_terminal_colours() {
			fmt.print("\x1b[0;90m")
		}
		fmt.printf("%s\n", def.pos_str)
		if def.docs != nil {
			for token in def.docs.list {
				fmt.printf("%s\n", token.string)
			}
		}
		if has_ansi_terminal_colours() {
			fmt.print("\x1b[0m")
		}
		fmt.printf("%s :: %s\n\n", def.name, def.default_value_str)
	}
}

show_import_graph :: proc(c: ^Checker) {
	p := c.parser
	fmt.print("digraph odin_import_graph {\n\tnode [shape=box];\n")
	cluster_counter: i32 = 0
	for coll in library_collections {
		fmt.printf("\tsubgraph cluster_%d {\n", cluster_counter)
		fmt.printf("\t\tlabel = \"%s\";\n", coll.name)
		fmt.print("\t\tnode [style=filled, fillcolor=white];\n")
		if coll.name == "core" {
			fmt.print("\t\tbgcolor = lightsalmon;\n")
		} else if coll.name == "vendor" {
			fmt.print("\t\tbgcolor = lightblue;\n")
		} else if coll.name == "base" {
			fmt.print("\t\tbgcolor = lightcoral;\n")
			fmt.print("\t\tintrinsics;\n")
			fmt.print("\t\tbuiltin;\n")
		}
		for pkg in p.packages {
			if strings.has_prefix(pkg.fullpath, coll.path) {
				fmt.printf("\t\t\"%s\";\n", pkg.fullpath)
			}
		}
		fmt.print("\t}\n")
		cluster_counter += 1
	}
	for pkg in p.packages {
		for i in 0 ..< len(pkg.files) {
			file := pkg.files[i]
			for imp in file.imports {
				assert(imp.kind == Ast_ImportDecl)
				exists := false
				for j := i + 1; j < len(pkg.files); j += 1 {
					other_file := pkg.files[j]
					for other_imp in other_file.imports {
						assert(other_imp.kind == Ast_ImportDecl)
						if imp.ImportDecl.fullpath == other_imp.ImportDecl.fullpath {
							exists = true
							break
						}
					}
					if exists {
						break
					}
				}
				if exists {
					continue
				}
				path := imp.ImportDecl.fullpath
				if imp.ImportDecl.package_ != nil {
					path = imp.ImportDecl.package_.fullpath
				}
				fmt.printf("\t\"%s\" -> \"%s\";\n", pkg.fullpath, path)
			}
		}
	}
	fmt.print("}\n\n")
}

export_dependencies :: proc(c: ^Checker) {
	assert(
		build_context.export_dependencies_format != DependenciesExportUnspecified,
	)
	if len(build_context.export_dependencies_file) <= 0 {
		fmt.eprint(
			"No dependency file specified with `-export-dependencies-file`\n",
		)
		exit_with_errors()
		return
	}
	p := c.parser
	fileName := build_context.export_dependencies_file
	f, err := os.open(
		fileName,
		{.Write, .Create, .Trunc},
		os.Permissions_Default_File,
	)
	if err != nil {
		fmt.eprintf("Failed to export dependencies to: %s\n", fileName)
		exit_with_errors()
		return
	}
	defer os.close(f)

	files := make([dynamic]^AstFile, heap_allocator())
	for pkg in p.packages {
		for file in pkg.files {
			append(&files, file)
		}
	}
	gb_sort(raw_data(files), len(files), size_of(^AstFile), file_path_cmp)

	load_files := make([dynamic]^LoadFileCache, heap_allocator())
	for entry in c.info.load_file_cache.entries {
		cache := entry.value
		if cache == nil || !cache.exists {
			continue
		}
		append(&load_files, cache)
	}
	gb_sort(
		raw_data(load_files),
		len(load_files),
		size_of(^LoadFileCache),
		file_cache_sort_cmp,
	)

	if build_context.export_dependencies_format == DependenciesExportMake {
		exe_name := path_to_string(
			heap_allocator(),
			build_context.build_paths[BuildPath_Output],
		)
		defer delete(exe_name, heap_allocator())
		paths := make(
			[dynamic]string,
			0,
			len(files) + len(load_files),
			heap_allocator(),
		)
		defer delete(paths)
		for file in files {
			append(&paths, file.fullpath)
		}
		for cache in load_files {
			append(&paths, cache.path)
		}

		line := gb_string_make(heap_allocator(), "")
		defer {gb_string_free(line)}
		if !make_escape_path(&line, exe_name) {
			fmt.eprintf("Cannot write %s to a make dependency file\n", exe_name)
			exit_with_errors()
			return
		}
		line = gb_string_appendc(line, ":")
		current_line_length := gb_string_length(line)
		for path in paths {
			/* Arbitrary line break value. Maybe make this better? */
			if current_line_length >= 80 - 2 {
				line = gb_string_appendc(line, " \\\n ")
				current_line_length = 1
			}
			line = gb_string_appendc(line, " ")
			before := gb_string_length(line)
			if !make_escape_path(&line, path) {
				fmt.eprintf("Cannot write %s to a make dependency file\n", path)
				exit_with_errors()
				return
			}
			current_line_length += 1 + gb_string_length(line) - before
		}
		line = gb_string_appendc(line, "\n")
		os.write(f, line.buf[:])
	} else if build_context.export_dependencies_format ==
	   DependenciesExportJson {
		out := gb_string_make(heap_allocator(), "")
		defer {gb_string_free(out)}
		out = gb_string_appendc(out, "{\n")
		out = gb_string_appendc(out, "\t\"source_files\": [\n")
		for file, i in files {
			out = gb_string_appendc(out, "\t\t")
			json_escape_string(&out, file.fullpath)
			if i + 1 < len(files) {
				out = gb_string_appendc(out, ",")
			}
			out = gb_string_appendc(out, "\n")
		}
		out = gb_string_appendc(out, "\t],\n")
		out = gb_string_appendc(out, "\t\"load_files\": [\n")
		for cache, i in load_files {
			out = gb_string_appendc(out, "\t\t")
			json_escape_string(&out, cache.path)
			if i + 1 < len(load_files) {
				out = gb_string_appendc(out, ",")
			}
			out = gb_string_appendc(out, "\n")
		}
		out = gb_string_appendc(out, "\t]\n")
		out = gb_string_appendc(out, "}\n")
		os.write(f, out.buf[:])
	}
}

print_show_unused :: proc(c: ^Checker) {
	info := &c.info
	unused := make(
		[dynamic]^Entity,
		0,
		len(info.entities),
		permanent_allocator(),
	)
	for e in info.entities {
		if e == nil {
			continue
		}
		if e.pkg == nil || e.pkg.scope == nil {
			continue
		}
		if (sync.atomic_load(&e.pkg.scope.flags) & ScopeFlag_Builtin) != 0 {
			continue
		}
		#partial switch e.kind {
		case Entity_Invalid, Entity_Builtin, Entity_Nil, Entity_Label:
			continue
		case Entity_Constant,
		     Entity_Variable,
		     Entity_TypeName,
		     Entity_Procedure,
		     Entity_ProcGroup,
		     Entity_ImportName,
		     Entity_LibraryName,
		     Entity_AsmTemplate:
		// Fine
		}
		if (sync.atomic_load(&e.scope.flags) & (ScopeFlag_Pkg | ScopeFlag_File)) == 0 {
			continue
		}
		if len(e.token.string) == 0 {
			continue
		}
		if e.token.string == "_" {
			continue
		}
		if sync.atomic_load_explicit(&e.min_dep_count, .Relaxed) > 0 {
			continue
		}
		append(&unused, e)
	}
	gb_sort(
		raw_data(unused),
		len(unused),
		size_of(^Entity),
		cmp_entities_for_printing,
	)
	print_usage_line(0, "Unused Package Declarations")
	curr_pkg: ^AstPackage
	curr_entity_kind := Entity_Invalid
	for e in unused {
		if curr_pkg != e.pkg {
			curr_pkg = e.pkg
			curr_entity_kind = Entity_Invalid
			print_usage_line(0, "")
			print_usage_line(0, "package %s", curr_pkg.name)
		}
		if curr_entity_kind != e.kind {
			curr_entity_kind = e.kind
			print_usage_line(1, "%s", print_entity_names[e.kind])
		}
		if build_context.show_unused_with_location {
			pos := e.token.pos
			print_usage_line(
				2,
				"%s %s",
				string(token_pos_to_string(pos)),
				e.token.string,
			)
		} else {
			print_usage_line(2, "%s", e.token.string)
		}
	}
	print_usage_line(0, "")
}

// NOTE(Jeroen): Naively turns a Path into a string.
path_to_string :: proc(a: Allocator, path: Path) -> string {
	if len(path.basename) + len(path.name) + len(path.ext) == 0 {
		return ""
	}
	n := len(path.basename) + 1 + len(path.name) + 1
	if len(path.ext) > 0 {
		n += len(path.ext) + 1
	}
	str := make([]u8, n, a)
	i := copy(str, transmute([]u8)path.basename)
	str[i] = '/'
	i += 1
	i += copy(str[i:], transmute([]u8)path.name)
	if len(path.ext) > 0 {
		str[i] = '.'
		i += 1
		i += copy(str[i:], transmute([]u8)path.ext)
	}
	str[i] = 0
	return string(str[:i])
}

file_path_cmp :: proc(a, b: rawptr) -> i32 {
	x := (^^AstFile)(a)^
	y := (^^AstFile)(b)^
	return i32(strings.compare(x.fullpath, y.fullpath))
}

make_escape_path :: proc(s: ^gbString, path: string) -> bool {
	for i in 0 ..< len(path) {
		c := path[i]
		if c == '\n' || c == '\r' || c == 0 {
			return false
		}
		if c == ' ' || c == '\t' || c == '#' {
			for k := i; k > 0 && path[k - 1] == '\\'; k -= 1 {
				s^ = gb_string_appendc(s^, "\\")
			}
			s^ = gb_string_appendc(s^, "\\")
		} else if c == '$' {
			s^ = gb_string_appendc(s^, "$")
		}
		s^ = gb_string_append_length(s^, &c, 1)
	}
	return true
}

json_escape_string :: proc(s: ^gbString, str: string) {
	s^ = gb_string_appendc(s^, "\"")
	for i in 0 ..< len(str) {
		s^ = json_escape_char(s^, str[i])
	}
	s^ = gb_string_appendc(s^, "\"")
}

print_entity_kind_ordering := [int(Entity_Count)]i32 {
	-1,
	0,
	1,
	4,
	2,
	3,
	-1,
	-1,
	-1,
	-1,
	-1,
	5,
}
print_entity_names := [int(Entity_Count)]string {
	"",
	"constants",
	"variables",
	"types",
	"procedures",
	"proc_group",
	"",
	"import names",
	"library names",
	"",
	"",
	"asm templates",
}

cmp_entities_for_printing :: proc(a, b: rawptr) -> i32 {
	assert(a != nil)
	assert(b != nil)
	x := (^^Entity)(a)^
	y := (^^Entity)(b)^
	res: i32
	if x.pkg != y.pkg {
		if x.pkg == nil {
			return -1
		}
		if y.pkg == nil {
			return 1
		}
		res = i32(strings.compare(x.pkg.name, y.pkg.name))
		if res != 0 {
			return res
		}
	}
	ox := print_entity_kind_ordering[x.kind]
	oy := print_entity_kind_ordering[y.kind]
	res = ox - oy
	if res == 0 {
		res = i32(strings.compare(x.token.string, y.token.string))
	}
	return res
}

print_usage_line :: proc(indent: i32, format: string, args: ..any) {
	for i: i32 = 0; i < indent; i += 1 {
		fmt.print("\t")
	}
	fmt.printf(format, ..args)
	fmt.print("\n")
}
