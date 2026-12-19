package backend

import "../checker"
import "core:fmt"
import "core:strings"
import "core:slice"
import "core:sync"

lbUnsupportedFeature :: enum {
	Objective_C,
	Asm_Template,
	Must_Tail,
	Foreign_ABI,
	Atomic,
	Atomic_Fence,
	Thread_Local,
	Volatile,
	Non_Temporal,
	SIMD,
	Inline_Asm,
	Alloca,
	Return_Address,
	Frame_Address,
	Stack_Address,
	C_Varargs,
	Wasm_Intrinsic,
	Syscall,
	Naked_Procedure,
	Foreign_F16,
	Builtin,
}

@(rodata)
lb_unsupported_feature_names := [lbUnsupportedFeature]string {
	.Objective_C     = "Objective-C",
	.Asm_Template    = "assembly template",
	.Must_Tail       = "#must_tail",
	.Foreign_ABI     = "foreign ABI",
	.Atomic          = "atomic operation",
	.Atomic_Fence    = "atomic fence",
	.Thread_Local    = "thread-local storage",
	.Volatile        = "volatile memory access",
	.Non_Temporal    = "non-temporal memory access",
	.SIMD            = "SIMD operation",
	.Inline_Asm      = "inline assembly",
	.Alloca          = "alloca",
	.Return_Address  = "return address",
	.Frame_Address   = "frame address",
	.Stack_Address   = "stack address",
	.C_Varargs       = "C varargs intrinsic",
	.Wasm_Intrinsic  = "WebAssembly intrinsic",
	.Syscall         = "system call",
	.Naked_Procedure = "naked procedure",
	.Foreign_F16     = "f16 in a foreign call",
	.Builtin         = "builtin",
}

lbUnsupportedDiagnostic :: struct {
	feature: lbUnsupportedFeature,
	pos:     checker.TokenPos,
	detail:  string,
}

lb_report_unsupported :: proc(m: ^lbModule) -> bool {
	if m.backend_pool.threads > 1 {
		slice.sort_by(m.unsupported_diagnostics[:], proc(a, b: lbUnsupportedDiagnostic) -> bool {
			if a.pos.file_id != b.pos.file_id do return a.pos.file_id < b.pos.file_id
			if a.pos.offset != b.pos.offset do return a.pos.offset < b.pos.offset
			if a.feature != b.feature do return a.feature < b.feature
			return a.detail < b.detail
		})
	}
	strict := m.gen != nil && m.gen.unsupported_error
	severity := "error" if strict else "warning"
	suffix := "" if strict else "; replaced with a trap"
	for diagnostic in m.unsupported_diagnostics {
		pos := diagnostic.pos
		location := "<generated>:"
		if pos.line > 0 &&
		   pos.file_id >= 0 &&
		   checker.get_file_path_string(pos.file_id) != "" {
			location = string(checker.token_pos_to_string(pos))
		}
		fmt.eprintf(
			"%s %s: unsupported %s",
			location,
			severity,
			lb_unsupported_feature_names[diagnostic.feature],
		)
		if diagnostic.detail != "" do fmt.eprintf(" (%s)", diagnostic.detail)
		fmt.eprintf("%s\n", suffix)
	}
	return !strict || len(m.unsupported_diagnostics) == 0
}

lb_emit_unsupported :: proc(
	p: ^lbProcedure,
	feature: lbUnsupportedFeature,
	pos: checker.TokenPos,
	detail := "",
) {
	if p.current == nil || p.current.terminated do return
	pos := pos
	if pos.line <= 0 && p.curr_expr != nil do pos = checker.ast_token(p.curr_expr).pos
	if pos.line <= 0 && p.curr_stmt != nil do pos = checker.ast_token(p.curr_stmt).pos
	if pos.line <= 0 && p.entity != nil do pos = p.entity.token.pos

	p.current.unsupported = lbUnsupportedDiagnostic {
		feature = feature,
		pos     = pos,
		detail  = strings.clone(detail, p.module.allocator),
	}
	lb_emit_trap(p)
}

lb_record_unsupported :: proc(
	m: ^lbModule,
	diagnostic: lbUnsupportedDiagnostic,
) {
	assert(m != nil)
	sync.mutex_lock(&m.unsupported_mutex)
	defer sync.mutex_unlock(&m.unsupported_mutex)
	if m.unsupported_seen == nil {
		m.unsupported_seen = make(
			map[lbUnsupportedDiagnostic]struct{},
			m.allocator,
		)
		m.unsupported_diagnostics.allocator = m.allocator
	}
	if diagnostic not_in m.unsupported_seen {
		m.unsupported_seen[diagnostic] = {}
		append(&m.unsupported_diagnostics, diagnostic)
	}
}

lb_emit_unsupported_value :: proc(
	p: ^lbProcedure,
	feature: lbUnsupportedFeature,
	pos: checker.TokenPos,
	type: ^Type,
	detail := "",
) -> lbValue {
	lb_emit_unsupported(p, feature, pos, detail)
	// Callers unwind lowering on a closed path; there is no value to materialize.
	return {type = type}
}

lb_emit_unsupported_addr :: proc(
	p: ^lbProcedure,
	feature: lbUnsupportedFeature,
	pos: checker.TokenPos,
	type: ^Type,
	detail := "",
) -> lbAddr {
	lb_emit_unsupported(p, feature, pos, detail)
	return {type = type}
}

lb_trap_thread_local_access :: proc(
	p: ^lbProcedure,
	e: ^checker.Entity,
) -> bool {
	e := checker.strip_entity_wrapping(e)
	if e == nil ||
	   e.kind != checker.Entity_Variable ||
	   e.Variable.thread_local_model == "" ||
	   p.module.gen.plain_atomics {
		return false
	}
	lb_emit_unsupported(p, .Thread_Local, {}, e.token.string)
	return true
}
