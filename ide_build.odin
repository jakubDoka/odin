#+build freestanding
package odinc2

import "base:runtime"
import "core:crypto/sha2"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:strings"
import "platform"

IDE_File :: struct {
	path:  string,
	bytes: []u8,
	mode:  u32,
}

IDE_Request :: struct {
	version:         u32,
	workspace_epoch: u64,
	build_id:        u64,
	project:         string,
	revision_id:     i64,
	backend:         string,
	entry:           string,
	files:           []IDE_File,
	output_path:     string,
	result_path:     string,
}

IDE_Artifact :: struct {
	path:   string,
	bytes:  u64,
	sha256: string,
}

IDE_Result :: struct {
	version:         u32,
	workspace_epoch: u64,
	build_id:        u64,
	project:         string,
	revision_id:     i64,
	success:         bool,
	artifact:        json.Null,
	diagnostics:     string,
}

IDE_DIAGNOSTIC_LIMIT :: 8192
ide_diagnostic_bytes: [IDE_DIAGNOSTIC_LIMIT]u8
ide_diagnostic_len: int
ide_diagnostic_truncated: bool
ide_diagnostics_active: bool

ide_capture :: proc(text: []u8) {
	remaining := IDE_DIAGNOSTIC_LIMIT - ide_diagnostic_len
	count := min(remaining, len(text))
	copy(ide_diagnostic_bytes[ide_diagnostic_len:ide_diagnostic_len + count], text[:count])
	ide_diagnostic_len += count
	if count < len(text) do ide_diagnostic_truncated = true
}

ide_fmt_sink :: proc(stream: u32, text: []u8) {
	if stream == 2 do ide_capture(text)
}

@(private = "file")
ide_reject :: proc(diagnostic: ^string, message: string) {
	if diagnostic^ == "" do diagnostic^ = message
}

@(private = "file")
ide_path_valid :: proc(path: string) -> bool {
	if len(path) == 0 || strings.has_prefix(path, "/") || strings.contains(path, "\\") ||
	   strings.contains(path, ":") || strings.contains(path, "\x00") {
		return false
	}
	cursor := path
	for part in strings.split_iterator(&cursor, "/") {
		if part == "" || part == "." || part == ".." do return false
	}
	return true
}

@(private = "file")
ide_dir :: proc(path: string) -> string {
	i := strings.last_index_byte(path, '/')
	if i < 0 do return ""
	if i == 0 do return "/"
	return path[:i]
}

@(private = "file")
ide_base :: proc(path: string) -> string {
	i := strings.last_index_byte(path, '/')
	return path if i < 0 else path[i + 1:]
}

@(private = "file")
ide_object_path :: proc(output_path: string, allocator: runtime.Allocator) -> string {
	return strings.concatenate({output_path[:len(output_path) - len(".bp")], ".o"}, allocator)
}

@(private = "file")
IDE_Blueprint_Header :: struct {
	magic:       [4]u8,
	version:     u16,
	flags:       u16,
	entry:       u64,
	payload_len: u32,
	raw_len:     u32,
}

@(private = "file")
ide_wrap_blueprint :: proc(object: []u8, allocator: runtime.Allocator) -> []u8 {
	#assert(size_of(IDE_Blueprint_Header) == 24)
	if len(object) > int(max(u32)) do return nil
	header := IDE_Blueprint_Header{
		magic       = {'T', 'R', 'B', 'P'},
		version     = 1,
		flags       = 0x601,
		entry       = 0,
		payload_len = u32(len(object)),
		raw_len     = u32(len(object)),
	}
	blueprint := make([]u8, size_of(header) + len(object), allocator)
	copy(blueprint[:size_of(header)], mem.ptr_to_bytes(&header))
	copy(blueprint[size_of(header):], object)
	return blueprint
}

@(private = "file")
ide_write_result :: proc(request: IDE_Request, encoded: []u8) -> bool {
	if !strings.has_prefix(request.result_path, "/") ||
	   request.result_path == request.output_path || ide_base(request.result_path) != "result.json" {
		fmt.eprintln("odinc: invalid IDE result path")
		return false
	}
	if err := platform.write_file_atomic(request.result_path, encoded, runtime.heap_allocator()); err != .None {
		fmt.eprintln("odinc: cannot write IDE result")
		return false
	}
	return true
}

ide_build :: proc(request_path: string) -> i32 {
	input, read_err := platform.read_file(request_path, runtime.heap_allocator())
	if read_err != .None {
		fmt.eprintln("odinc: cannot read IDE request")
		return 1
	}
	request: IDE_Request
	if json.unmarshal(input, &request) != nil {
		fmt.eprintln("odinc: invalid IDE request JSON")
		return 1
	}
	result := IDE_Result{
		version         = 1,
		workspace_epoch = request.workspace_epoch,
		build_id        = request.build_id,
		project         = request.project,
		revision_id     = request.revision_id,
	}
	diagnostic := ""
	if request.version != 1 || request.workspace_epoch == 0 || request.build_id == 0 ||
	   request.revision_id <= 0 || request.project == "" ||
	   (request.backend != "odinc" && request.backend != "odin_son") || len(request.files) == 0 {
		ide_reject(&diagnostic, "invalid build request identity")
	}
	output_dir := ide_dir(request.output_path)
	if !strings.has_prefix(request.output_path, "/") || !strings.has_suffix(request.output_path, ".bp") ||
	   output_dir == "" || ide_dir(request.result_path) != output_dir ||
	   ide_base(request.result_path) != "result.json" || request.output_path == request.result_path {
		ide_reject(&diagnostic, "invalid build output or result path")
	}
	entry_found := false
	for file, i in request.files {
		if !ide_path_valid(file.path) do ide_reject(&diagnostic, "invalid source path")
		if file.path == request.entry do entry_found = true
		for earlier in request.files[:i] {
			if earlier.path == file.path do ide_reject(&diagnostic, "duplicate source path")
		}
	}
	if !entry_found do ide_reject(&diagnostic, "missing source entry")

	object_path: string
	artifact: IDE_Artifact
	blueprint: []u8
	if diagnostic == "" {
		heap := runtime.heap_allocator()
		memory_files := make([]Memory_Source_File, len(request.files), heap)
		for file, i in request.files {
			virtual_path := strings.concatenate({MEMORY_SOURCE_ROOT, "/", file.path}, heap)
			memory_files[i] = {virtual_path, file.bytes}
		}
		driver_set_memory_sources(memory_files)
		virtual_entry := strings.concatenate({MEMORY_SOURCE_ROOT, "/", request.entry}, heap)
		package_path := strings.clone(ide_dir(virtual_entry), heap)
		object_path = ide_object_path(request.output_path, heap)
		object_flag := strings.concatenate({"-out:", object_path}, heap)
		args := [?]string{
			"build",
			package_path,
			"-build-mode:obj",
			object_flag,
			"-target:freestanding_amd64_sysv",
			"-no-thread-local",
			"-parallelity:1",
			"-ignore-warnings",
			"-define:TRUEOS=true",
		}
		ide_diagnostic_len = 0
		ide_diagnostic_truncated = false
		ide_diagnostics_active = true
		previous_sink := fmt.trueos_sink
		fmt.trueos_sink = ide_fmt_sink
		saved_context := context
		status := run(args[:])
		context = saved_context
		fmt.trueos_sink = previous_sink
		ide_diagnostics_active = false
		if status != 0 {
			diagnostic = strings.to_valid_utf8(string(ide_diagnostic_bytes[:ide_diagnostic_len]), "?")
			if diagnostic == "" do diagnostic = "Odinc compilation failed"
			if ide_diagnostic_truncated do diagnostic = strings.concatenate({diagnostic, "\n[diagnostics truncated]"}, heap)
		}
	}
	if diagnostic == "" {
		object, object_err := platform.read_file(object_path, runtime.heap_allocator(), 64 * 1024 * 1024)
		if object_err != .None || len(object) < 64 || string(object[:4]) != "\x7fELF" {
			diagnostic = "Odinc did not produce a valid native object"
		} else {
			blueprint = ide_wrap_blueprint(object, runtime.heap_allocator())
			if blueprint == nil {
				diagnostic = "compiled object is too large for a Blueprint"
			} else if err := platform.write_file_atomic(request.output_path, blueprint, runtime.heap_allocator()); err != .None {
				diagnostic = "cannot write compiled Blueprint"
			}
		}
	}
	if diagnostic == "" {
		hash: sha2.Context_256
		sha2.init_256(&hash)
		sha2.update(&hash, blueprint)
		digest: [32]u8
		sha2.final(&hash, digest[:])
		hex := "0123456789abcdef"
		encoded := make([]u8, 64)
		for byte, i in digest {
			encoded[i * 2] = hex[byte >> 4]
			encoded[i * 2 + 1] = hex[byte & 15]
		}
		artifact = IDE_Artifact{request.output_path, u64(len(blueprint)), string(encoded)}
		result.success = true
	}
	result.diagnostics = diagnostic
	encoded, marshal_err := json.marshal(result)
	if marshal_err != nil {
		fmt.eprintln("odinc: cannot encode IDE result")
		return 1
	}
	if result.success {
		artifact_json, artifact_err := json.marshal(artifact)
		if artifact_err != nil {
			fmt.eprintln("odinc: cannot encode IDE artifact")
			return 1
		}
		replaced, _ := strings.replace_all(string(encoded), `"artifact":null`, strings.concatenate({`"artifact":`, string(artifact_json)}))
		encoded = transmute([]u8)replaced
	}
	if !ide_write_result(request, encoded) do return 1
	return 0 if result.success else 1
}
