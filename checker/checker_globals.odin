package checker

// build_settings.cpp
build_context: BuildContext
selected_target_metrics: ^NamedTargetMetrics
selected_subtarget: Subtarget
library_collections: [dynamic]LibraryCollections
WASM_MODULE_NAME_SEPARATOR :: ".."

target_os_names := [int(TargetOs_COUNT)]string {
	"",
	"windows",
	"darwin",
	"linux",
	"freebsd",
	"openbsd",
	"netbsd",
	"wasi",
	"js",
	"orca",
	"freestanding",
}

target_arch_names := [int(TargetArch_COUNT)]string {
	"",
	"amd64",
	"i386",
	"arm32",
	"arm64",
	"wasm32",
	"wasm64p32",
	"riscv64",
}

target_endian_names := [int(TargetEndian_COUNT)]string{"little", "big"}
target_endians: [int(TargetArch_COUNT)]TargetEndianKind

windows_subsystem_names := [int(Windows_Subsystem_COUNT)]string {
	"",
	"BOOT_APPLICATION",
	"CONSOLE", // Default
	"EFI_APPLICATION",
	"EFI_BOOT_SERVICE_DRIVER",
	"EFI_ROM",
	"EFI_RUNTIME_DRIVER",
	"NATIVE",
	"POSIX",
	"WINDOWS",
	"WINDOWSCE",
}

// checker.hpp, checker.cpp, checker_global.cpp
builtin_pkg: ^AstPackage
intrinsics_pkg: ^AstPackage
builtin_proc_pkg_name := [int(BuiltinProcPkg_COUNT)]string {
	"builtin",
	"intrinsics",
}

@(thread_local)
global_group_context: GlobalGroupContext

global_checker_ptr: ^Checker
global_when_trial: ^GlobalWhenTrial
global_groups: GlobalGroupGraph

// tokenizer.cpp
global_file_path_strings: [dynamic]string // index is file id
global_files: [dynamic]^AstFile // index is file id
global_files_mutex: BlockingMutex

empty_token: Token
blank_token := Token {
	kind   = Token_Ident,
	flags  = u8(TokenFlag_Synthesized),
	string = "_",
}

// parser.hpp
proc_calling_convention_strings := [int(ProcCC_MAX)]cstring {
	"",
	"odin",
	"contextless",
	"cdecl",
	"stdcall",
	"fastcall",
	"none",
	"naked",
	"inlineasm",
	"win64",
	"sysv",
	"preserve/none",
	"preserve/most",
	"preserve/all",
	"vectorcall",
}

union_type_kind_strings := [int(UnionType_COUNT)]cstring {
	"(normal)",
	"#maybe",
	"#no_nil",
	"#shared_nil",
}

// error.cpp
global_error_collector: ErrorCollector

@(thread_local)
global_error_context: ErrorContext

// exact_value.cpp
@(rodata)
empty_exact_value: ExactValue

exact_value_kind_string := [int(ExactValue_Count)]cstring {
	"Invalid",
	"Bool",
	"String",
	"Integer",
	"Float",
	"Complex",
	"Quaternion",
	"Pointer",
	"Compound",
	"Procedure",
	"Typeid",
	"String16",
	"AsmTemplate",
	"Variant",
	"Rational",
}

// entity.cpp
global_type_name_objc_metadata_mutex: BlockingMutex

// types.cpp
OdinAtomicMemoryOrder_strings := [int(OdinAtomicMemoryOrder_COUNT)]cstring {
	"Relaxed",
	"Consume",
	"Acquire",
	"Release",
	"Acq_Rel",
	"Seq_Cst",
}

OdinFutexOperation_strings := [int(OdinFutexOperation_COUNT)]cstring {
	"Wait",
	"Wake",
}

OdinFastMathFlag_strings := [int(OdinFastMath_COUNT)]cstring {
	"Allow_Reassoc",
	"No_NaNs",
	"No_Infs",
	"No_Signed_Zeros",
	"Allow_Reciprocal",
	"Allow_Contract",
	"Approx_Func",
}
