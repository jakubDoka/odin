package backend

import "../checker"
import "../host"
import "../vendored/odin-son/bac"
import "../vendored/odin-son/bac/amd64"
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"

ELF_LIBCALL_BASE :: bac.RELOC_BIG_CONSTANT_BASE - 32
ELF_MEMMOVE_ID :: ELF_LIBCALL_BASE
ELF_MEMSET_ID :: ELF_LIBCALL_BASE + 1

Elf_Binding :: enum {
	Local,
	Global,
	Undefined,
}

Elf_Proc :: struct {
	name:    string,
	binding: Elf_Binding,
	out:     bac.Codegen_Output,
}

Elf_Data :: struct {
	name:         string,
	binding:      Elf_Binding,
	bytes:        []u8,
	align:        int,
	relocs:       []Elf_Data_Reloc,
	// Placed in .tdata or .tbss, addressed relative to the thread pointer.
	thread_local: bool,
}

Elf_Data_Reloc_Kind :: enum {
	Data,
	Proc,
}

Elf_Data_Reloc :: struct {
	offset: u32,
	id:     u32,
	kind:   Elf_Data_Reloc_Kind,
	addend: i64,
}

// Uses the arna thread-local scratch arenas. Output belongs to allocator.
// bac relocation IDs index procs for .Text and data for .Global and .Tls,
// except for the reserved library and constant IDs. Disable emit_got_imports.
// With `debug` the procedures carry bac source locations, variable locations
// and frame deltas, which become DWARF v4 and .eh_frame sections.
emit_elf :: proc(
	procs: []Elf_Proc,
	data: []Elf_Data,
	debug := false,
	// Names the compile unit.
	init_fullpath := "",
	allocator := context.allocator,
) -> []u8 {
	#assert(ODIN_ENDIAN == .Little)
	#assert(size_of(Elf64_Ehdr) == 64)
	#assert(size_of(Elf64_Shdr) == 64)
	#assert(size_of(Elf64_Sym) == 24)
	#assert(size_of(Elf64_Rela) == 24)

	assert(
		len(procs) <= int(ELF_LIBCALL_BASE) && len(data) <= int(ELF_LIBCALL_BASE),
	)
	scratch, _ := host.scratch_begin(allocator)
	// A failed append would truncate the object or spin in the padding loops.
	context.allocator = {checked_allocator_proc, &scratch}

	text, rodata: [dynamic]u8
	proc_off := make([]int, len(procs))
	const_off := make([]int, len(procs))
	rodata_align := 16
	for &prc, i in procs {
		if prc.binding == .Undefined {
			assert(
				len(prc.out.code) == 0 &&
				len(prc.out.constants) == 0 &&
				len(prc.out.relocs) == 0,
			)
			continue
		}

		pad(&text, 16)
		proc_off[i] = len(text)
		append(&text, ..prc.out.code)

		if len(prc.out.constants) > 0 {
			// A shared bac arena may start this blob at an unaligned position.
			// The strictest referenced constant fixes the blob's alignment bias.
			align, bias := 1, 0
			for rel in prc.out.relocs {
				if rel.kind != .Global || rel.id < bac.RELOC_BIG_CONSTANT_BASE do continue
				off := int(rel.id - bac.RELOC_BIG_CONSTANT_BASE)
				assert(2 <= off && off < len(prc.out.constants))
				const_align := int(prc.out.constants[off - 1])
				assert(const_align > 0 && const_align & (const_align - 1) == 0)
				if const_align > align {
					align = const_align
					bias = off % align
				}
			}
			rodata_align = max(rodata_align, align)
			for (len(rodata) + bias) % align != 0 do append(&rodata, 0)
			const_off[i] = len(rodata)
			append(&rodata, ..prc.out.constants)
		}
	}

	// Thread-local definitions get their own pair of sections, the template
	// each thread's block is copied from.
	data_bytes, tdata_bytes: [dynamic]u8
	data_off := make([]int, len(data))
	section_of := make([]Section, len(data))
	data_align, bss_align, bss_size := 1, 1, 0
	tdata_align, tbss_align, tbss_size := 1, 1, 0
	for &item, i in data {
		if item.binding == .Undefined {
			assert(len(item.bytes) == 0 && len(item.relocs) == 0)
			continue
		}

		assert(item.align > 0 && item.align & (item.align - 1) == 0)
		// Definitions that are still all zero and point nowhere occupy no file space.
		if len(item.relocs) == 0 && slice.all_of(item.bytes, 0) {
			align, size := &bss_align, &bss_size
			section_of[i] = .Bss
			if item.thread_local {
				align, size = &tbss_align, &tbss_size
				section_of[i] = .Tbss
			}
			align^ = max(align^, item.align)
			size^ = mem.align_forward_int(size^, item.align)
			data_off[i] = size^
			size^ += len(item.bytes)
			continue
		}

		bytes, align := &data_bytes, &data_align
		section_of[i] = .Data
		if item.thread_local {
			bytes, align = &tdata_bytes, &tdata_align
			section_of[i] = .Tdata
		}
		align^ = max(align^, item.align)
		pad(bytes, item.align)
		data_off[i] = len(bytes)
		append(bytes, ..item.bytes)
	}

	str: [dynamic]u8
	append(&str, 0)
	symtab: [dynamic]Elf64_Sym
	append(&symtab, Elf64_Sym{})
	rodata_sym := u32(len(symtab))
	append(
		&symtab,
		Elf64_Sym{st_info = {bind = .Local, type = .Section}, st_shndx = .Rodata},
	)
	// DWARF refers to code and to its own sections by section symbol.
	text_sym, abbrev_sym, line_sym: u32
	if debug {
		text_sym = u32(len(symtab))
		abbrev_sym, line_sym = text_sym + 1, text_sym + 2
		for shndx in ([]Section{.Text, .Debug_Abbrev, .Debug_Line}) {
			append(
				&symtab,
				Elf64_Sym {
					st_info = {bind = .Local, type = .Section},
					st_shndx = shndx,
				},
			)
		}
	}

	proc_sym := make([]u32, len(procs))
	data_sym := make([]u32, len(data))
	first_global: u32

	for binding in Elf_Binding {
		if binding == .Global do first_global = u32(len(symtab))
		bind: Sym_Bind = .Local if binding == .Local else .Global

		for &prc, i in procs {
			if prc.binding != binding do continue
			assert(binding == .Local || prc.name != "")
			proc_sym[i] = u32(len(symtab))
			append(
				&symtab,
				Elf64_Sym {
					st_name = strtab_add(&str, prc.name),
					st_info = {bind = bind, type = .Func},
					st_shndx = .Null if binding == .Undefined else .Text,
					st_value = u64(proc_off[i]),
					st_size = u64(len(prc.out.code)),
				},
			)
		}

		for &item, i in data {
			if item.binding != binding do continue
			assert(binding == .Local || item.name != "")
			data_sym[i] = u32(len(symtab))
			append(
				&symtab,
				Elf64_Sym {
					st_name = strtab_add(&str, item.name),
					st_info = {
						bind = bind,
						type = .Tls if item.thread_local else .Object,
					},
					st_shndx = section_of[i],
					st_value = u64(data_off[i]),
					st_size = u64(len(item.bytes)),
				},
			)
		}
	}

	lib_names := [2]string{"memmove", "memset"}
	lib_sym: [len(lib_names)]u32
	rels: [dynamic]Elf64_Rela
	for &prc, i in procs {
		for rel in prc.out.relocs {
			assert(rel.size == .r32 && rel.scale_pow == 0)
			assert(4 <= rel.offset && int(rel.offset) <= len(prc.out.code))
			slot := proc_off[i] + int(rel.offset) - 4

			sym: u32
			type := Reloc_Type.X86_64_Pc32
			addend: i64
			switch rel.kind {
			case .Text:
				if rel.id >= ELF_LIBCALL_BASE {
					lib := rel.id - ELF_LIBCALL_BASE
					assert(lib < len(lib_names))
					if lib_sym[lib] == 0 {
						lib_sym[lib] = u32(len(symtab))
						append(
							&symtab,
							Elf64_Sym {
								st_name = strtab_add(&str, lib_names[lib]),
								st_info = {bind = .Global, type = .Func},
							},
						)
					}
					sym = lib_sym[lib]
					type = .X86_64_Plt32
				} else {
					sym = proc_sym[rel.id]
					if procs[rel.id].binding == .Undefined {
						type = .X86_64_Plt32
					}
				}
			case .Global:
				if rel.id >= bac.RELOC_BIG_CONSTANT_BASE {
					off := int(rel.id - bac.RELOC_BIG_CONSTANT_BASE)
					assert(off < len(prc.out.constants))
					sym = rodata_sym
					addend = i64(const_off[i] + off)
				} else {
					assert(!data[rel.id].thread_local)
					sym = data_sym[rel.id]
				}
			case .Tls:
				assert(data[rel.id].thread_local)
				sym = data_sym[rel.id]
				type = .X86_64_Tpoff32
			case .Got:
				panic("ELF emission requires direct bac imports")
			}

			// bac reports the end of the disp32; ELF uses its beginning. Only the
			// pc-relative kinds are relative to that end.
			cur: i32
			mem.copy(&cur, &text[slot], 4)
			addend += i64(cur) - (0 if rel.kind == .Tls else 4)
			mem.zero(&text[slot], 4)

			append(
				&rels,
				Elf64_Rela {
					r_offset = u64(slot),
					r_info = {sym = sym, type = type},
					r_addend = addend,
				},
			)
		}
	}

	data_rels, tdata_rels: [dynamic]Elf64_Rela
	for &item, i in data {
		bytes, rels := &data_bytes, &data_rels
		if item.thread_local do bytes, rels = &tdata_bytes, &tdata_rels
		for rel in item.relocs {
			assert(int(rel.offset) + 8 <= len(item.bytes))
			// The address of a thread-local is not a link-time constant; the
			// frontend initializes such pointers at runtime.
			assert(rel.kind == .Proc || !data[rel.id].thread_local)
			slot := data_off[i] + int(rel.offset)
			sym := proc_sym[rel.id] if rel.kind == .Proc else data_sym[rel.id]
			mem.zero(&bytes[slot], 8)
			append(
				rels,
				Elf64_Rela {
					r_offset = u64(slot),
					r_info = {sym = sym, type = .X86_64_Abs64},
					r_addend = rel.addend,
				},
			)
		}
	}

	dbg: Debug_Sections
	if debug do dbg = emit_debug_sections(procs, proc_sym, text_sym, abbrev_sym, line_sym, len(text), init_fullpath)

	shstr: [dynamic]u8
	append(&shstr, 0)
	name_text := strtab_add(&shstr, ".text")
	name_relatext := strtab_add(&shstr, ".rela.text")
	name_rodata := strtab_add(&shstr, ".rodata")
	name_data := strtab_add(&shstr, ".data")
	name_reladata := strtab_add(&shstr, ".rela.data")
	name_bss := strtab_add(&shstr, ".bss")
	name_tdata := strtab_add(&shstr, ".tdata")
	name_relatdata := strtab_add(&shstr, ".rela.tdata")
	name_tbss := strtab_add(&shstr, ".tbss")
	name_symtab := strtab_add(&shstr, ".symtab")
	name_strtab := strtab_add(&shstr, ".strtab")
	name_shstrtab := strtab_add(&shstr, ".shstrtab")
	name_gnu_stack := strtab_add(&shstr, ".note.GNU-stack")
	debug_names: [Section]u32
	if debug {
		section_names := DEBUG_SECTION_NAMES
		for section in Section.Debug_Abbrev ..= Section.Rela_Eh_Frame {
			debug_names[section] = strtab_add(&shstr, section_names[section])
		}
	}

	b: [dynamic]u8
	ehdr: Elf64_Ehdr
	append(&b, ..mem.ptr_to_bytes(&ehdr))

	pad(&b, 16)
	text_off := eb_bytes(&b, text[:])
	pad(&b, rodata_align)
	rodata_off := eb_bytes(&b, rodata[:])
	pad(&b, data_align)
	data_file_off := eb_bytes(&b, data_bytes[:])
	pad(&b, tdata_align)
	tdata_file_off := eb_bytes(&b, tdata_bytes[:])

	pad(&b, 8)
	rela_off := eb_bytes(&b, mem.slice_to_bytes(rels[:]))
	rela_data_off := eb_bytes(&b, mem.slice_to_bytes(data_rels[:]))
	rela_tdata_off := eb_bytes(&b, mem.slice_to_bytes(tdata_rels[:]))
	sym_off := eb_bytes(&b, mem.slice_to_bytes(symtab[:]))

	strtab_off := eb_bytes(&b, str[:])
	shstrtab_off := eb_bytes(&b, shstr[:])

	debug_offs: [Section]int
	if debug {
		debug_offs[.Debug_Abbrev] = eb_bytes(&b, dbg.abbrev[:])
		debug_offs[.Debug_Info] = eb_bytes(&b, dbg.info[:])
		debug_offs[.Debug_Line] = eb_bytes(&b, dbg.line[:])
		pad(&b, 8)
		debug_offs[.Eh_Frame] = eb_bytes(&b, dbg.eh_frame[:])
		pad(&b, 8)
		debug_offs[.Rela_Debug_Info] = eb_bytes(
			&b,
			mem.slice_to_bytes(dbg.info_rels[:]),
		)
		debug_offs[.Rela_Debug_Line] = eb_bytes(
			&b,
			mem.slice_to_bytes(dbg.line_rels[:]),
		)
		debug_offs[.Rela_Eh_Frame] = eb_bytes(
			&b,
			mem.slice_to_bytes(dbg.eh_rels[:]),
		)
	}

	pad(&b, 8)
	shdrs := [Section]Elf64_Shdr {
		.Null = {},
		.Text = {
			sh_name = name_text,
			sh_type = .Progbits,
			sh_flags = {.Alloc, .Execinstr},
			sh_offset = u64(text_off),
			sh_size = u64(len(text)),
			sh_addralign = 16,
		},
		.Rela_Text = {
			sh_name = name_relatext,
			sh_type = .Rela,
			sh_flags = {.Info_Link},
			sh_offset = u64(rela_off),
			sh_size = u64(len(rels) * size_of(Elf64_Rela)),
			sh_link = u32(Section.Symtab),
			sh_info = u32(Section.Text),
			sh_addralign = 8,
			sh_entsize = size_of(Elf64_Rela),
		},
		.Rodata = {
			sh_name = name_rodata,
			sh_type = .Progbits,
			sh_flags = {.Alloc},
			sh_offset = u64(rodata_off),
			sh_size = u64(len(rodata)),
			sh_addralign = u64(rodata_align),
		},
		.Data = {
			sh_name = name_data,
			sh_type = .Progbits,
			sh_flags = {.Alloc, .Write},
			sh_offset = u64(data_file_off),
			sh_size = u64(len(data_bytes)),
			sh_addralign = u64(data_align),
		},
		.Rela_Data = {
			sh_name = name_reladata,
			sh_type = .Rela,
			sh_flags = {.Info_Link},
			sh_offset = u64(rela_data_off),
			sh_size = u64(len(data_rels) * size_of(Elf64_Rela)),
			sh_link = u32(Section.Symtab),
			sh_info = u32(Section.Data),
			sh_addralign = 8,
			sh_entsize = size_of(Elf64_Rela),
		},
		.Bss = {
			sh_name = name_bss,
			sh_type = .Nobits,
			sh_flags = {.Alloc, .Write},
			sh_offset = u64(len(b)),
			sh_size = u64(bss_size),
			sh_addralign = u64(bss_align),
		},
		.Tdata = {
			sh_name = name_tdata,
			sh_type = .Progbits,
			sh_flags = {.Alloc, .Write, .Tls},
			sh_offset = u64(tdata_file_off),
			sh_size = u64(len(tdata_bytes)),
			sh_addralign = u64(tdata_align),
		},
		.Rela_Tdata = {
			sh_name = name_relatdata,
			sh_type = .Rela,
			sh_flags = {.Info_Link},
			sh_offset = u64(rela_tdata_off),
			sh_size = u64(len(tdata_rels) * size_of(Elf64_Rela)),
			sh_link = u32(Section.Symtab),
			sh_info = u32(Section.Tdata),
			sh_addralign = 8,
			sh_entsize = size_of(Elf64_Rela),
		},
		.Tbss = {
			sh_name = name_tbss,
			sh_type = .Nobits,
			sh_flags = {.Alloc, .Write, .Tls},
			sh_offset = u64(len(b)),
			sh_size = u64(tbss_size),
			sh_addralign = u64(tbss_align),
		},
		.Symtab = {
			sh_name = name_symtab,
			sh_type = .Symtab,
			sh_offset = u64(sym_off),
			sh_size = u64(len(symtab) * size_of(Elf64_Sym)),
			sh_link = u32(Section.Strtab),
			sh_info = first_global,
			sh_addralign = 8,
			sh_entsize = size_of(Elf64_Sym),
		},
		.Strtab = {
			sh_name = name_strtab,
			sh_type = .Strtab,
			sh_offset = u64(strtab_off),
			sh_size = u64(len(str)),
			sh_addralign = 1,
		},
		.Shstrtab = {
			sh_name = name_shstrtab,
			sh_type = .Strtab,
			sh_offset = u64(shstrtab_off),
			sh_size = u64(len(shstr)),
			sh_addralign = 1,
		},
		.Gnu_Stack = {
			sh_name = name_gnu_stack,
			sh_type = .Progbits,
			sh_offset = u64(len(b)),
			sh_addralign = 1,
		},
		.Debug_Abbrev = debug_section(&dbg.abbrev),
		.Debug_Info = debug_section(&dbg.info),
		.Rela_Debug_Info = rela_section(&dbg.info_rels, .Debug_Info),
		.Debug_Line = debug_section(&dbg.line),
		.Rela_Debug_Line = rela_section(&dbg.line_rels, .Debug_Line),
		.Eh_Frame = {
			sh_type = .Progbits,
			sh_flags = {.Alloc},
			sh_size = u64(len(dbg.eh_frame)),
			sh_addralign = 8,
		},
		.Rela_Eh_Frame = rela_section(&dbg.eh_rels, .Eh_Frame),
	}
	for section in Section.Debug_Abbrev ..= Section.Rela_Eh_Frame {
		shdrs[section].sh_name = debug_names[section]
		shdrs[section].sh_offset = u64(debug_offs[section])
	}
	section_count := len(shdrs) if debug else int(Section.Gnu_Stack) + 1
	sh_off := eb_bytes(
		&b,
		mem.ptr_to_bytes(&shdrs)[:section_count * size_of(Elf64_Shdr)],
	)

	ehdr = Elf64_Ehdr {
		e_ident = {
			magic = {0x7f, 'E', 'L', 'F'},
			class = 2,
			data = 1,
			version = 1,
		},
		e_type = 1, // ET_REL
		e_machine = 62, // EM_X86_64
		e_version = 1,
		e_shoff = u64(sh_off),
		e_ehsize = size_of(Elf64_Ehdr),
		e_shentsize = size_of(Elf64_Shdr),
		e_shnum = u16(section_count),
		e_shstrndx = .Shstrtab,
	}
	copy(b[:size_of(Elf64_Ehdr)], mem.ptr_to_bytes(&ehdr))

	return slice.clone(b[:], allocator)

	Elf64_Ehdr :: struct {
		e_ident:     Elf_Ident,
		e_type:      u16,
		e_machine:   u16,
		e_version:   u32,
		e_entry:     u64,
		e_phoff:     u64,
		e_shoff:     u64,
		e_flags:     u32,
		e_ehsize:    u16,
		e_phentsize: u16,
		e_phnum:     u16,
		e_shentsize: u16,
		e_shnum:     u16,
		e_shstrndx:  Section,
	}

	Elf_Ident :: struct {
		magic:      [4]u8,
		class:      u8,
		data:       u8,
		version:    u8,
		osabi:      u8,
		abiversion: u8,
		pad:        [7]u8,
	}

	Elf64_Shdr :: struct {
		sh_name:      u32,
		sh_type:      Sh_Type,
		sh_flags:     bit_set[Sh_Flag;u64],
		sh_addr:      u64,
		sh_offset:    u64,
		sh_size:      u64,
		sh_link:      u32,
		sh_info:      u32,
		sh_addralign: u64,
		sh_entsize:   u64,
	}

	Elf64_Sym :: struct {
		st_name:  u32,
		st_info:  Sym_Info,
		st_other: u8,
		st_shndx: Section,
		st_value: u64,
		st_size:  u64,
	}

	Elf64_Rela :: struct {
		r_offset: u64,
		r_info:   Rel_Info,
		r_addend: i64,
	}

	Sh_Type :: enum u32 {
		Progbits = 1,
		Symtab   = 2,
		Strtab   = 3,
		Rela     = 4,
		Nobits   = 8,
	}

	Sh_Flag :: enum u64 {
		Write,
		Alloc,
		Execinstr,
		Info_Link = 6,
		Tls = 10,
	}

	Sym_Bind :: enum u8 {
		Local,
		Global,
	}

	Sym_Type :: enum u8 {
		Object  = 1,
		Func    = 2,
		Section = 3,
		Tls     = 6,
	}

	Sym_Info :: bit_field u8 {
		type: Sym_Type | 4,
		bind: Sym_Bind | 4,
	}

	Reloc_Type :: enum u32 {
		X86_64_Abs64   = 1,
		X86_64_Pc32    = 2,
		X86_64_Plt32   = 4,
		X86_64_Abs32   = 10,
		X86_64_Tpoff32 = 23,
	}

	Rel_Info :: bit_field u64 {
		type: Reloc_Type | 32,
		sym:  u32        | 32,
	}

	Section :: enum u16 {
		Null,
		Text,
		Rela_Text,
		Rodata,
		Data,
		Rela_Data,
		Bss,
		Tdata,
		Rela_Tdata,
		Tbss,
		Symtab,
		Strtab,
		Shstrtab,
		Gnu_Stack,
		// Only present with debug info, so the plain object keeps its layout.
		Debug_Abbrev,
		Debug_Info,
		Rela_Debug_Info,
		Debug_Line,
		Rela_Debug_Line,
		Eh_Frame,
		Rela_Eh_Frame,
	}

	DEBUG_SECTION_NAMES :: #partial [Section]string {
		.Debug_Abbrev    = ".debug_abbrev",
		.Debug_Info      = ".debug_info",
		.Rela_Debug_Info = ".rela.debug_info",
		.Debug_Line      = ".debug_line",
		.Rela_Debug_Line = ".rela.debug_line",
		.Eh_Frame        = ".eh_frame",
		.Rela_Eh_Frame   = ".rela.eh_frame",
	}

	Debug_Sections :: struct {
		abbrev, info, line, eh_frame:       [dynamic]u8,
		info_rels, line_rels, eh_rels: [dynamic]Elf64_Rela,
	}

	debug_section :: proc(bytes: ^[dynamic]u8) -> Elf64_Shdr {
		return {sh_type = .Progbits, sh_size = u64(len(bytes)), sh_addralign = 1}
	}

	rela_section :: proc(
		rels: ^[dynamic]Elf64_Rela,
		target: Section,
	) -> Elf64_Shdr {
		return {
			sh_type = .Rela,
			sh_flags = {.Info_Link},
			sh_size = u64(len(rels) * size_of(Elf64_Rela)),
			sh_link = u32(Section.Symtab),
			sh_info = u32(target),
			sh_addralign = 8,
			sh_entsize = size_of(Elf64_Rela),
		}
	}

	// Mirrors vendored/odin-son/odinc/elf.odin. Line rows come from the bac
	// source locations, variables from its stack slot locations, and each defined
	// procedure gets an FDE so unwinding works without a frame pointer.
	emit_debug_sections :: proc(
		procs: []Elf_Proc,
		proc_sym: []u32,
		text_sym, abbrev_sym, line_sym: u32,
		text_size: int,
		cu_path: string,
	) -> (
		d: Debug_Sections,
	) {
		abbrev := &d.abbrev
		for entry in DW_ABBREVS {
			uleb(abbrev, u64(entry.code))
			uleb(abbrev, u64(entry.tag))
			append(abbrev, u8(entry.children))
			for attr in entry.attrs {
				if attr == {} do break
				uleb(abbrev, u64(attr.at))
				uleb(abbrev, u64(attr.form))
			}
			append(abbrev, 0, 0)
		}
		append(abbrev, 0)

		files: [dynamic]i32
		file_index := make(map[i32]u64)
		for prc in procs {
			for sloc in prc.out.slocs {
				file := i32(sloc.file)
				if file == 0 || file in file_index do continue
				append(&files, file)
				file_index[file] = u64(len(files))
			}
		}

		line := &d.line
		unit_len_pos := len(line)
		put(line, u32(0))
		prog_base := len(line)
		put(line, u16(4))
		hdr_len_pos := len(line)
		put(line, u32(0))
		hdr_base := len(line)
		append(line, 1, 1, 1, DW_LINE_BASE, DW_LINE_RANGE, DW_OPCODE_BASE)
		append(line, ..[]u8{0, 1, 1, 1, 1, 0, 0, 0, 1, 0, 0, 1})
		append(line, 0)
		for file in files {
			append(line, checker.get_file_path_string(file))
			append(line, 0, 0, 0, 0)
		}
		append(line, 0)
		patch(line, hdr_len_pos, u32(len(line) - hdr_base))

		for prc, i in procs {
			if prc.binding == .Undefined || len(prc.out.slocs) == 0 do continue
			file: u64
			for sloc in prc.out.slocs do if sloc.file != 0 {
				file = file_index[i32(sloc.file)]
				break
			}
			if file == 0 do continue

			append(line, 0, 9, u8(Dw_Lne.Set_Address))
			append(&d.line_rels, abs_rel(len(line), proc_sym[i], .X86_64_Abs64))
			put(line, u64(0))
			append(line, u8(Dw_Lns.Set_File))
			uleb(line, file)

			prev_off, cur_off: u32
			prev_line := i64(1)
			has_row: bool
			for sloc in prc.out.slocs {
				defer cur_off += sloc.range
				// Code without a position continues the previous row.
				if sloc.range == 0 || sloc.line == 0 do continue
				sloc_file := file_index[i32(sloc.file)] if sloc.file != 0 else file
				if has_row && sloc_file == file && i64(sloc.line) == prev_line do continue
				if sloc_file != file {
					file = sloc_file
					append(line, u8(Dw_Lns.Set_File))
					uleb(line, file)
				}
				if cur_off != prev_off {
					append(line, u8(Dw_Lns.Advance_Pc))
					uleb(line, u64(cur_off - prev_off))
					prev_off = cur_off
				}
				if i64(sloc.line) != prev_line {
					append(line, u8(Dw_Lns.Advance_Line))
					sleb(line, i64(sloc.line) - prev_line)
					prev_line = i64(sloc.line)
				}
				append(line, u8(Dw_Lns.Copy))
				has_row = true
			}
			// The rows are cumulative, a gap would shift every later row.
			assert(int(cur_off) == len(prc.out.code), prc.name)

			if cur_off != prev_off {
				append(line, u8(Dw_Lns.Advance_Pc))
				uleb(line, u64(cur_off - prev_off))
			}
			append(line, 0, 1, u8(Dw_Lne.End_Sequence))
		}
		patch(line, unit_len_pos, u32(len(line) - prog_base))

		comp_dir := cu_path[:max(strings.last_index_byte(cu_path, '/'), 0)]

		info := &d.info
		info_len_pos := len(info)
		put(info, u32(0))
		info_base := len(info)
		put(info, u16(4))
		append(&d.info_rels, abs_rel(len(info), abbrev_sym, .X86_64_Abs32))
		put(info, u32(0))
		append(info, 8)

		uleb(info, u64(Dw_Abbrev.Compile_Unit))
		put_str(info, "odinc2")
		put(info, u16(DW_LANG_C99))
		put_str(info, cu_path)
		put_str(info, comp_dir)
		append(&d.info_rels, abs_rel(len(info), text_sym, .X86_64_Abs64))
		put(info, u64(0))
		put(info, u64(text_size))
		append(&d.info_rels, abs_rel(len(info), line_sym, .X86_64_Abs32))
		put(info, u32(0))

		types: Debug_Types
		types.index = make(map[Debug_Type_Key]int)
		for prc in procs {
			for loc in prc.out.dbg_locs do debug_type_ref(&types, debug_type_of(loc.type))
		}
		type_offsets := make([dynamic]u32)
		for i := 0; i < len(types.list); i += 1 {
			append(&type_offsets, u32(len(info) - info_len_pos))
			emit_debug_type(info, &types, types.list[i])
		}
		for ref in types.refs {
			patch(info, ref.offset, type_offsets[ref.index])
		}

		expr: [dynamic]u8
		for prc, i in procs {
			if prc.binding == .Undefined do continue

			uleb(info, u64(Dw_Abbrev.Subprogram))
			put_str(info, prc.name)
			append(&d.info_rels, abs_rel(len(info), proc_sym[i], .X86_64_Abs64))
			put(info, u64(0))
			put(info, u64(len(prc.out.code)))

			// bac keeps every declared variable in its stack slot for the whole
			// procedure, so a single stack pointer relative expression describes it.
			for loc in prc.out.dbg_locs {
				reg := dwarf_reg(loc.reg)
				assert(reg < 32)
				clear(&expr)
				append(&expr, DW_OP_BREG0 + u8(reg))
				sleb(&expr, i64(loc.offset))

				uleb(info, u64(Dw_Abbrev.Variable))
				put_str(info, loc.name)
				put(info, type_offsets[debug_type_ref(&types, debug_type_of(loc.type))])
				uleb(info, u64(len(expr)))
				append(info, ..expr[:])
			}
			append(info, 0)
		}
		append(info, 0)
		patch(info, info_len_pos, u32(len(info) - info_base))

		spec := amd64.AMD64_CFI_SPEC
		eh := &d.eh_frame
		cie_len_pos := len(eh)
		put(eh, u32(0))
		cie_base := len(eh)
		put(eh, u32(0))
		append(eh, 1)
		put_str(eh, "zR")
		uleb(eh, u64(spec.code_align))
		sleb(eh, i64(spec.data_align))
		uleb(eh, u64(spec.return_addr_reg))
		uleb(eh, 1)
		putb(eh, Dw_Eh_Pe{rel = .Pcrel, format = .Sdata4})
		putb(eh, Dw_Cfa.Def_Cfa)
		uleb(eh, u64(spec.cfa_reg))
		uleb(eh, u64(spec.initial_cfa_offset))
		putb(eh, Dw_Cfa_Op{op = .Offset, arg = spec.return_addr_reg})
		uleb(eh, u64(spec.initial_cfa_offset) / u64(-spec.data_align))
		for len(eh) % 8 != 0 do putb(eh, Dw_Cfa.Nop)
		patch(eh, cie_len_pos, u32(len(eh) - cie_base))

		for prc, i in procs {
			if prc.binding == .Undefined || len(prc.out.code) == 0 do continue

			fde_len_pos := len(eh)
			put(eh, u32(0))
			fde_base := len(eh)
			put(eh, u32(len(eh) - cie_len_pos))
			append(&d.eh_rels, abs_rel(len(eh), proc_sym[i], .X86_64_Pc32))
			put(eh, u32(0))
			put(eh, u32(len(prc.out.code)))
			uleb(eh, 0)

			cur: u32
			for op in prc.out.cfi {
				// An advance past the end would take the row outside the FDE.
				if op.offset >= u32(len(prc.out.code)) do continue

				if op.offset > cur {
					delta := (op.offset - cur) / spec.code_align
					switch {
					case delta < 64:
						putb(eh, Dw_Cfa_Op{op = .Advance_Loc, arg = u8(delta)})
					case delta < 0x100:
						append(eh, u8(Dw_Cfa.Advance_Loc1), u8(delta))
					case delta < 0x10000:
						putb(eh, Dw_Cfa.Advance_Loc2)
						put(eh, u16(delta))
					case:
						putb(eh, Dw_Cfa.Advance_Loc4)
						put(eh, delta)
					}
					cur = op.offset
				}

				// bac numbers the saved register by its own index.
				reg := u8(dwarf_reg({kind = amd64.RK_GENERAL, index = u16(op.reg)}))
				switch op.kind {
				case .Def_Cfa_Offset:
					putb(eh, Dw_Cfa.Def_Cfa_Offset)
					uleb(eh, u64(op.arg))
				case .Save_Reg:
					putb(eh, Dw_Cfa_Op{op = .Offset, arg = reg})
					uleb(eh, u64(op.arg) / u64(-spec.data_align))
				case .Restore_Reg:
					putb(eh, Dw_Cfa_Op{op = .Restore, arg = reg})
				case .Remember_State:
					putb(eh, Dw_Cfa.Remember_State)
				case .Restore_State:
					putb(eh, Dw_Cfa.Restore_State)
				}
			}

			for len(eh) % 8 != 0 do putb(eh, Dw_Cfa.Nop)
			patch(eh, fde_len_pos, u32(len(eh) - fde_base))
		}
		put(eh, u32(0))
		return

		abs_rel :: proc(offset: int, sym: u32, type: Reloc_Type) -> Elf64_Rela {
			return {r_offset = u64(offset), r_info = {sym = sym, type = type}}
		}
	}

	Debug_Type :: struct {
		type:   ^checker.Type,
		// A pointer to `type`; checker pointer types are not unique.
		is_ptr: bool,
	}

	// The checker creates structurally identical types more than once, and
	// which copy a procedure sees depends on thread timing, so types are keyed
	// by their canonical identity (the typeid hash) and never by pointer.
	Debug_Type_Key :: struct {
		hash:   u64,
		is_ptr: bool,
	}

	Debug_Types :: struct {
		list:  [dynamic]Debug_Type,
		index: map[Debug_Type_Key]int,
		refs:  [dynamic]Debug_Type_Ref,
	}

	Debug_Type_Ref :: struct {
		offset, index: int,
	}

	debug_type_of :: proc(type: u64) -> Debug_Type {
		t := (^checker.Type)(uintptr(type))
		if bt := checker.base_type(t); bt.kind == .Type_Pointer {
			return {bt.Pointer.elem, true}
		}
		return {t, false}
	}

	// The canonical hash looks through an alias, so the alias is dropped here
	// too; otherwise the emitted name would depend on which copy came first.
	debug_type_unalias :: proc(t: ^checker.Type) -> ^checker.Type {
		t := t
		for t != nil && t.kind == .Type_Named {
			e := t.Named.type_name
			if e == nil || !e.TypeName.is_type_alias do break
			t = t.Named.base
		}
		return t
	}

	debug_type_key :: proc(type: Debug_Type) -> Debug_Type_Key {
		return {checker.type_hash_canonical_type(type.type), type.is_ptr}
	}

	debug_type_ref :: proc(types: ^Debug_Types, type: Debug_Type) -> int {
		type := Debug_Type{debug_type_unalias(type.type), type.is_ptr}
		key := debug_type_key(type)
		if idx, ok := types.index[key]; ok do return idx
		idx := len(types.list)
		append(&types.list, type)
		types.index[key] = idx
		return idx
	}

	emit_debug_type :: proc(
		info: ^[dynamic]u8,
		types: ^Debug_Types,
		type: Debug_Type,
	) {
		ref :: proc(info: ^[dynamic]u8, types: ^Debug_Types, type: Debug_Type) {
			append(
				&types.refs,
				Debug_Type_Ref{len(info), debug_type_ref(types, type)},
			)
			put(info, u32(0))
		}

		member :: proc(
			info: ^[dynamic]u8,
			types: ^Debug_Types,
			name: string,
			type: Debug_Type,
			offset: i64,
		) {
			uleb(info, u64(Dw_Abbrev.Member))
			put_str(info, name)
			ref(info, types, type)
			uleb(info, u64(offset))
		}

		base :: proc(
			info: ^[dynamic]u8,
			name: string,
			encoding: Dw_Ate,
			size: i64,
		) {
			uleb(info, u64(Dw_Abbrev.Base_Type))
			put_str(info, name)
			append(info, u8(encoding), u8(size))
		}

		if type.is_ptr {
			uleb(info, u64(Dw_Abbrev.Pointer_Type))
			append(info, 8)
			ref(info, types, {type.type, false})
			return
		}

		t := type.type
		name := strings.to_string(checker.type_to_string(t, context.allocator))
		size := checker.type_size_of(t)
		bt := checker.base_type(t)
		#partial switch bt.kind {
		case .Type_Basic:
			#partial switch bt.Basic.kind {
			case .Basic_string:
				uleb(info, u64(Dw_Abbrev.Structure_Type))
				put_str(info, name)
				uleb(info, u64(size))
				member(info, types, "data", {checker.t_u8, true}, 0)
				member(info, types, "len", {checker.t_int, false}, 8)
				append(info, 0)
				return
			case .Basic_cstring:
				uleb(info, u64(Dw_Abbrev.Pointer_Type))
				append(info, 8)
				ref(info, types, {checker.t_u8, false})
				return
			case .Basic_any:
				uleb(info, u64(Dw_Abbrev.Structure_Type))
				put_str(info, name)
				uleb(info, u64(size))
				member(info, types, "data", {checker.t_rawptr, false}, 0)
				member(info, types, "id", {checker.t_typeid, false}, 8)
				append(info, 0)
				return
			case .Basic_rawptr:
				base(info, name, .Address, size)
				return
			}
			if checker.is_type_boolean(bt) {
				base(info, name, .Boolean, size)
			} else if checker.is_type_float(bt) {
				base(info, name, .Float, size)
			} else if checker.is_type_rune(bt) {
				base(info, name, .Utf, size)
			} else if checker.is_type_unsigned(bt) ||
			   bt.Basic.kind == .Basic_typeid {
				base(info, name, .Unsigned, size)
			} else if checker.is_type_integer(bt) {
				base(info, name, .Signed, size)
			} else {
				break
			}
			return
		case .Type_Pointer:
			uleb(info, u64(Dw_Abbrev.Pointer_Type))
			append(info, 8)
			ref(info, types, {bt.Pointer.elem, false})
			return
		case .Type_MultiPointer:
			uleb(info, u64(Dw_Abbrev.Pointer_Type))
			append(info, 8)
			ref(info, types, {bt.MultiPointer.elem, false})
			return
		case .Type_Proc:
			base(info, name, .Address, size)
			return
		case .Type_Enum:
			encoding :=
				Dw_Ate.Unsigned if checker.is_type_unsigned(bt.Enum.base_type) else Dw_Ate.Signed
			base(info, name, encoding, size)
			return
		case .Type_BitSet:
			if size <= 8 {
				base(info, name, .Unsigned, size)
				return
			}
		case .Type_Struct:
			uleb(info, u64(Dw_Abbrev.Structure_Type))
			put_str(info, name)
			uleb(info, u64(size))
			for field, i in bt.Struct.fields {
				member(
					info,
					types,
					field.token.string,
					{field.type, false},
					checker.type_offset_of(bt, i64(i)),
				)
			}
			append(info, 0)
			return
		case .Type_Array, .Type_EnumeratedArray:
			elem, count := bt.Array.elem, bt.Array.count
			if bt.kind == .Type_EnumeratedArray do elem, count = bt.EnumeratedArray.elem, bt.EnumeratedArray.count
			uleb(info, u64(Dw_Abbrev.Array_Type))
			ref(info, types, {elem, false})
			uleb(info, u64(Dw_Abbrev.Subrange_Type))
			uleb(info, u64(count))
			append(info, 0)
			return
		case .Type_Slice, .Type_DynamicArray:
			elem := bt.Slice.elem if bt.kind == .Type_Slice else bt.DynamicArray.elem
			uleb(info, u64(Dw_Abbrev.Structure_Type))
			put_str(info, name)
			uleb(info, u64(size))
			member(info, types, "data", {elem, true}, 0)
			member(info, types, "len", {checker.t_int, false}, 8)
			if bt.kind == .Type_DynamicArray {
				member(info, types, "cap", {checker.t_int, false}, 16)
			}
			append(info, 0)
			return
		}

		// Shown by size only, the layout of the rest is not described yet.
		uleb(info, u64(Dw_Abbrev.Structure_Type))
		put_str(info, name)
		uleb(info, u64(size))
		append(info, 0)
	}

	dwarf_reg :: proc(reg: bac.Reg) -> u64 {
		if reg.kind == amd64.RK_VECTOR do return 17 + u64(reg.index)
		assert(reg.kind == amd64.RK_GENERAL)
		@(static, rodata)
		mapping := [16]u8{0, 2, 1, 3, 7, 6, 4, 5, 8, 9, 10, 11, 12, 13, 14, 15}
		return u64(mapping[reg.index])
	}

	Dw_Abbrev :: enum u8 {
		Compile_Unit = 1,
		Base_Type,
		Subprogram,
		Variable,
		Structure_Type,
		Member,
		Pointer_Type,
		Array_Type,
		Subrange_Type,
	}

	Dw_Abbrev_Entry :: struct {
		code:     Dw_Abbrev,
		tag:      Dw_Tag,
		children: bool,
		attrs:    [7]Dw_Attr,
	}

	Dw_Attr :: struct {
		at:   Dw_At,
		form: Dw_Form,
	}

	DW_ABBREVS :: [?]Dw_Abbrev_Entry {
		{
			.Compile_Unit,
			.Compile_Unit,
			true,
			{
				{.Producer, .String},
				{.Language, .Data2},
				{.Name, .String},
				{.Comp_Dir, .String},
				{.Low_Pc, .Addr},
				{.High_Pc, .Data8},
				{.Stmt_List, .Sec_Offset},
			},
		},
		{
			.Base_Type,
			.Base_Type,
			false,
			{
				{.Name, .String},
				{.Encoding, .Data1},
				{.Byte_Size, .Data1},
				{},
				{},
				{},
				{},
			},
		},
		{
			.Subprogram,
			.Subprogram,
			true,
			{{.Name, .String}, {.Low_Pc, .Addr}, {.High_Pc, .Data8}, {}, {}, {}, {}},
		},
		{
			.Variable,
			.Variable,
			false,
			{
				{.Name, .String},
				{.Type, .Ref4},
				{.Location, .Exprloc},
				{},
				{},
				{},
				{},
			},
		},
		{
			.Structure_Type,
			.Structure_Type,
			true,
			{{.Name, .String}, {.Byte_Size, .Udata}, {}, {}, {}, {}, {}},
		},
		{
			.Member,
			.Member,
			false,
			{
				{.Name, .String},
				{.Type, .Ref4},
				{.Data_Member_Location, .Udata},
				{},
				{},
				{},
				{},
			},
		},
		{
			.Pointer_Type,
			.Pointer_Type,
			false,
			{{.Byte_Size, .Data1}, {.Type, .Ref4}, {}, {}, {}, {}, {}},
		},
		{.Array_Type, .Array_Type, true, {{.Type, .Ref4}, {}, {}, {}, {}, {}, {}}},
		{
			.Subrange_Type,
			.Subrange_Type,
			false,
			{{.Count, .Udata}, {}, {}, {}, {}, {}, {}},
		},
	}

	Dw_Tag :: enum u64 {
		Array_Type     = 0x01,
		Member         = 0x0d,
		Pointer_Type   = 0x0f,
		Compile_Unit   = 0x11,
		Structure_Type = 0x13,
		Subrange_Type  = 0x21,
		Base_Type      = 0x24,
		Subprogram     = 0x2e,
		Variable       = 0x34,
	}

	Dw_At :: enum u64 {
		Location             = 0x02,
		Name                 = 0x03,
		Byte_Size            = 0x0b,
		Stmt_List            = 0x10,
		Low_Pc               = 0x11,
		High_Pc              = 0x12,
		Language             = 0x13,
		Comp_Dir             = 0x1b,
		Producer             = 0x25,
		Count                = 0x37,
		Data_Member_Location = 0x38,
		Encoding             = 0x3e,
		Type                 = 0x49,
	}

	Dw_Form :: enum u64 {
		Addr       = 0x01,
		Data2      = 0x05,
		Data8      = 0x07,
		String     = 0x08,
		Data1      = 0x0b,
		Udata      = 0x0f,
		Ref4       = 0x13,
		Sec_Offset = 0x17,
		Exprloc    = 0x18,
	}

	Dw_Ate :: enum u8 {
		Address  = 0x01,
		Boolean  = 0x02,
		Float    = 0x04,
		Signed   = 0x05,
		Unsigned = 0x07,
		Utf      = 0x10,
	}

	DW_LANG_C99 :: 0x000c

	Dw_Lns :: enum u8 {
		Copy         = 1,
		Advance_Pc   = 2,
		Advance_Line = 3,
		Set_File     = 4,
	}

	Dw_Lne :: enum u8 {
		End_Sequence = 1,
		Set_Address  = 2,
	}

	Dw_Eh_Pe :: bit_field u8 {
		format: Dw_Eh_Pe_Format | 4,
		rel:    Dw_Eh_Pe_Rel    | 4,
	}

	Dw_Eh_Pe_Format :: enum u8 {
		Sdata4 = 0xb,
	}

	Dw_Eh_Pe_Rel :: enum u8 {
		Absptr = 0x0,
		Pcrel  = 0x1,
	}

	// The top two bits pick a primary opcode carrying its operand inline;
	// `Extended` means the whole byte is a `Dw_Cfa` instead.
	Dw_Cfa_Op :: bit_field u8 {
		arg: u8          | 6,
		op:  Dw_Cfa_Kind | 2,
	}

	Dw_Cfa_Kind :: enum u8 {
		Extended    = 0,
		Advance_Loc = 1,
		Offset      = 2,
		Restore     = 3,
	}

	Dw_Cfa :: enum u8 {
		Nop            = 0x00,
		Advance_Loc1   = 0x02,
		Advance_Loc2   = 0x03,
		Advance_Loc4   = 0x04,
		Remember_State = 0x0a,
		Restore_State  = 0x0b,
		Def_Cfa        = 0x0c,
		Def_Cfa_Offset = 0x0e,
	}

	DW_LINE_BASE :: 0xfb // -5
	DW_LINE_RANGE :: 14
	DW_OPCODE_BASE :: 13
	DW_OP_BREG0 :: 0x70

	uleb :: bac.uleb
	sleb :: bac.sleb
	putb :: bac.putb

	put :: proc(buf: ^[dynamic]u8, value: $T) {
		value := value
		append(buf, ..mem.ptr_to_bytes(&value))
	}

	put_str :: proc(buf: ^[dynamic]u8, s: string) {
		append(buf, s)
		append(buf, 0)
	}

	patch :: proc(buf: ^[dynamic]u8, at: int, value: u32) {
		value := value
		copy(buf[at:][:4], mem.ptr_to_bytes(&value))
	}

	pad :: proc(buf: ^[dynamic]u8, align: int) {
		for len(buf) % align != 0 do append(buf, 0)
	}

	checked_allocator_proc :: proc(
		data: rawptr,
		mode: runtime.Allocator_Mode,
		size, alignment: int,
		old_memory: rawptr,
		old_size: int,
		loc := #caller_location,
	) -> (
		[]byte,
		runtime.Allocator_Error,
	) {
		inner := (^runtime.Allocator)(data)
		bytes, err := inner.procedure(
			inner.data,
			mode,
			size,
			alignment,
			old_memory,
			old_size,
			loc,
		)
		fmt.assertf(
			err == nil || err == .Mode_Not_Implemented,
			"ELF emission ran out of scratch memory: %v",
			err,
			loc = loc,
		)
		return bytes, err
	}

	eb_bytes :: proc(buf: ^[dynamic]u8, data: []u8) -> int {
		off := len(buf)
		append(buf, ..data)
		return off
	}

	strtab_add :: proc(str: ^[dynamic]u8, name: string) -> u32 {
		if name == "" do return 0
		off := u32(len(str))
		append(str, name)
		append(str, 0)
		return off
	}
}
