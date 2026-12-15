package checker

DEFAULT_MAX_ERROR_COLLECTOR_COUNT :: 36
DEFAULT_DID_YOU_MEAN_LIMIT :: 10

TargetOsKind :: enum u16 {
	TargetOs_Invalid,
	TargetOs_windows,
	TargetOs_darwin,
	TargetOs_linux,
	TargetOs_freebsd,
	TargetOs_openbsd,
	TargetOs_netbsd,
	TargetOs_wasi,
	TargetOs_js,
	TargetOs_orca,
	TargetOs_freestanding,
	TargetOs_COUNT,
}

TargetOs_Invalid :: TargetOsKind.TargetOs_Invalid
TargetOs_windows :: TargetOsKind.TargetOs_windows
TargetOs_darwin :: TargetOsKind.TargetOs_darwin
TargetOs_linux :: TargetOsKind.TargetOs_linux
TargetOs_freebsd :: TargetOsKind.TargetOs_freebsd
TargetOs_openbsd :: TargetOsKind.TargetOs_openbsd
TargetOs_netbsd :: TargetOsKind.TargetOs_netbsd
TargetOs_wasi :: TargetOsKind.TargetOs_wasi
TargetOs_js :: TargetOsKind.TargetOs_js
TargetOs_orca :: TargetOsKind.TargetOs_orca
TargetOs_freestanding :: TargetOsKind.TargetOs_freestanding
TargetOs_COUNT :: TargetOsKind.TargetOs_COUNT

TargetArchKind :: enum u16 {
	TargetArch_Invalid,
	TargetArch_amd64,
	TargetArch_i386,
	TargetArch_arm32,
	TargetArch_arm64,
	TargetArch_wasm32,
	TargetArch_wasm64p32,
	TargetArch_riscv64,
	TargetArch_COUNT,
}

TargetArch_Invalid :: TargetArchKind.TargetArch_Invalid
TargetArch_amd64 :: TargetArchKind.TargetArch_amd64
TargetArch_i386 :: TargetArchKind.TargetArch_i386
TargetArch_arm32 :: TargetArchKind.TargetArch_arm32
TargetArch_arm64 :: TargetArchKind.TargetArch_arm64
TargetArch_wasm32 :: TargetArchKind.TargetArch_wasm32
TargetArch_wasm64p32 :: TargetArchKind.TargetArch_wasm64p32
TargetArch_riscv64 :: TargetArchKind.TargetArch_riscv64
TargetArch_COUNT :: TargetArchKind.TargetArch_COUNT

TargetEndianKind :: enum u8 {
	TargetEndian_Little,
	TargetEndian_Big,
	TargetEndian_COUNT,
}

TargetEndian_Little :: TargetEndianKind.TargetEndian_Little
TargetEndian_Big :: TargetEndianKind.TargetEndian_Big
TargetEndian_COUNT :: TargetEndianKind.TargetEndian_COUNT

TargetABIKind :: enum u16 {
	TargetABI_Default,
	TargetABI_Win64,
	TargetABI_SysV,
	TargetABI_COUNT,
}

TargetABI_Default :: TargetABIKind.TargetABI_Default
TargetABI_Win64 :: TargetABIKind.TargetABI_Win64
TargetABI_SysV :: TargetABIKind.TargetABI_SysV
TargetABI_COUNT :: TargetABIKind.TargetABI_COUNT

Windows_Subsystem :: enum u8 {
	Windows_Subsystem_UNKNOWN,
	Windows_Subsystem_BOOT_APPLICATION,
	Windows_Subsystem_CONSOLE, // Default,
	Windows_Subsystem_EFI_APPLICATION,
	Windows_Subsystem_EFI_BOOT_SERVICE_DRIVER,
	Windows_Subsystem_EFI_ROM,
	Windows_Subsystem_EFI_RUNTIME_DRIVER,
	Windows_Subsystem_NATIVE,
	Windows_Subsystem_POSIX,
	Windows_Subsystem_WINDOWS,
	Windows_Subsystem_WINDOWSCE,
	Windows_Subsystem_COUNT,
}

Windows_Subsystem_UNKNOWN :: Windows_Subsystem.Windows_Subsystem_UNKNOWN
Windows_Subsystem_BOOT_APPLICATION ::
	Windows_Subsystem.Windows_Subsystem_BOOT_APPLICATION
Windows_Subsystem_CONSOLE :: Windows_Subsystem.Windows_Subsystem_CONSOLE
Windows_Subsystem_EFI_APPLICATION ::
	Windows_Subsystem.Windows_Subsystem_EFI_APPLICATION
Windows_Subsystem_EFI_BOOT_SERVICE_DRIVER ::
	Windows_Subsystem.Windows_Subsystem_EFI_BOOT_SERVICE_DRIVER
Windows_Subsystem_EFI_ROM :: Windows_Subsystem.Windows_Subsystem_EFI_ROM
Windows_Subsystem_EFI_RUNTIME_DRIVER ::
	Windows_Subsystem.Windows_Subsystem_EFI_RUNTIME_DRIVER
Windows_Subsystem_NATIVE :: Windows_Subsystem.Windows_Subsystem_NATIVE
Windows_Subsystem_POSIX :: Windows_Subsystem.Windows_Subsystem_POSIX
Windows_Subsystem_WINDOWS :: Windows_Subsystem.Windows_Subsystem_WINDOWS
Windows_Subsystem_WINDOWSCE :: Windows_Subsystem.Windows_Subsystem_WINDOWSCE
Windows_Subsystem_COUNT :: Windows_Subsystem.Windows_Subsystem_COUNT

MicroarchFeatureList :: struct {
	microarch: string,
	features:  string,
}

TargetMetrics :: struct {
	os:             TargetOsKind,
	arch:           TargetArchKind,
	ptr_size:       int,
	int_size:       int,
	max_align:      int,
	max_simd_align: int,
	target_triplet: string,
	abi:            TargetABIKind,
}

Subtarget :: enum u32 {
	Subtarget_Default,
	Subtarget_iPhone,
	Subtarget_iPhoneSimulator,
	Subtarget_Android,
	Subtarget_Playdate,
	Subtarget_COUNT,
	Subtarget_Invalid, // NOTE(harold): Must appear after _COUNT as this is not a real subtarget
}

Subtarget_Default :: Subtarget.Subtarget_Default
Subtarget_iPhone :: Subtarget.Subtarget_iPhone
Subtarget_iPhoneSimulator :: Subtarget.Subtarget_iPhoneSimulator
Subtarget_Android :: Subtarget.Subtarget_Android
Subtarget_Playdate :: Subtarget.Subtarget_Playdate
Subtarget_COUNT :: Subtarget.Subtarget_COUNT
Subtarget_Invalid :: Subtarget.Subtarget_Invalid

QueryDataSetKind :: enum i32 {
	QueryDataSet_Invalid,
	QueryDataSet_GlobalDefinitions,
	QueryDataSet_GoToDefinitions,
}

QueryDataSet_Invalid :: QueryDataSetKind.QueryDataSet_Invalid
QueryDataSet_GlobalDefinitions ::
	QueryDataSetKind.QueryDataSet_GlobalDefinitions
QueryDataSet_GoToDefinitions :: QueryDataSetKind.QueryDataSet_GoToDefinitions

QueryDataSetSettings :: struct {
	kind:    QueryDataSetKind,
	ok:      bool,
	compact: bool,
}

BuildModeKind :: enum i32 {
	BuildMode_Executable,
	BuildMode_DynamicLibrary,
	BuildMode_StaticLibrary,
	BuildMode_Object,
	BuildMode_Assembly,
	BuildMode_LLVM_IR,
	BuildMode_COUNT,
}

BuildMode_Executable :: BuildModeKind.BuildMode_Executable
BuildMode_DynamicLibrary :: BuildModeKind.BuildMode_DynamicLibrary
BuildMode_StaticLibrary :: BuildModeKind.BuildMode_StaticLibrary
BuildMode_Object :: BuildModeKind.BuildMode_Object
BuildMode_Assembly :: BuildModeKind.BuildMode_Assembly
BuildMode_LLVM_IR :: BuildModeKind.BuildMode_LLVM_IR
BuildMode_COUNT :: BuildModeKind.BuildMode_COUNT

CommandKind :: u64

Command_run :: 1 << 0
Command_build :: 1 << 1
Command_check :: 1 << 2
Command_doc :: 1 << 3
Command_version :: 1 << 4
Command_test :: 1 << 5

Command_strip_semicolon :: 1 << 6
Command_bug_report :: 1 << 7

Command_bundle_android :: 1 << 8
Command_bundle_macos :: 1 << 9
Command_bundle_ios :: 1 << 10
Command_bundle_orca :: 1 << 11

Command__does_check ::
	Command_run |
	Command_build |
	Command_check |
	Command_doc |
	Command_test |
	Command_strip_semicolon
Command__does_build :: Command_run | Command_build | Command_test
Command_all :: ~CommandKind(0)

CmdDocFlag :: u32

CmdDocFlag_Short :: 1 << 0
CmdDocFlag_InSourceOrder :: 1 << 1
CmdDocFlag_AllPackages :: 1 << 2
CmdDocFlag_DocFormat :: 1 << 3

TimingsExportFormat :: enum i32 {
	TimingsExportUnspecified = 0,
	TimingsExportJson        = 1,
	TimingsExportCSV         = 2,
}

TimingsExportUnspecified :: TimingsExportFormat.TimingsExportUnspecified
TimingsExportJson :: TimingsExportFormat.TimingsExportJson
TimingsExportCSV :: TimingsExportFormat.TimingsExportCSV

DependenciesExportFormat :: enum i32 {
	DependenciesExportUnspecified = 0,
	DependenciesExportMake        = 1,
	DependenciesExportJson        = 2,
}

DependenciesExportUnspecified ::
	DependenciesExportFormat.DependenciesExportUnspecified
DependenciesExportMake :: DependenciesExportFormat.DependenciesExportMake
DependenciesExportJson :: DependenciesExportFormat.DependenciesExportJson

ErrorPosStyle :: enum i32 {
	ErrorPosStyle_Default, // path(line:column) msg
	ErrorPosStyle_Unix, // path:line:column: msg
	ErrorPosStyle_COUNT,
}

ErrorPosStyle_Default :: ErrorPosStyle.ErrorPosStyle_Default
ErrorPosStyle_Unix :: ErrorPosStyle.ErrorPosStyle_Unix
ErrorPosStyle_COUNT :: ErrorPosStyle.ErrorPosStyle_COUNT

RelocMode :: enum u8 {
	RelocMode_Default,
	RelocMode_Static,
	RelocMode_PIC,
	RelocMode_DynamicNoPIC,
}

RelocMode_Default :: RelocMode.RelocMode_Default
RelocMode_Static :: RelocMode.RelocMode_Static
RelocMode_PIC :: RelocMode.RelocMode_PIC
RelocMode_DynamicNoPIC :: RelocMode.RelocMode_DynamicNoPIC

StackProtector :: enum u8 {
	StackProtector_None,
	StackProtector_Ssp,
	StackProtector_SspReq,
	StackProtector_SspStrong,
}

StackProtector_None :: StackProtector.StackProtector_None
StackProtector_Ssp :: StackProtector.StackProtector_Ssp
StackProtector_SspReq :: StackProtector.StackProtector_SspReq
StackProtector_SspStrong :: StackProtector.StackProtector_SspStrong

BuildPath :: enum u8 {
	BuildPath_Main_Package, // Input  Path to the package directory (or file) we're building.
	BuildPath_RC, // Input  Path for .rc  file, can be set with `-resource:`.
	BuildPath_RES, // Output Path for .res file, generated from previous.
	BuildPath_Win_SDK_Bin_Path, // windows_sdk_bin_path
	BuildPath_Win_SDK_UM_Lib, // windows_sdk_um_library_path
	BuildPath_Win_SDK_UCRT_Lib, // windows_sdk_ucrt_library_path
	BuildPath_VS_EXE, // vs_exe_path
	BuildPath_VS_LIB, // vs_library_path
	BuildPath_Output, // Output Path for .exe, .dll, .so, etc. Can be overridden with `-out:`.
	BuildPath_Symbols, // Output Path for .pdb or .dSym file, can be overridden with `-pdb-name:`.
	BuildPathCOUNT,
}

BuildPath_Main_Package :: BuildPath.BuildPath_Main_Package
BuildPath_RC :: BuildPath.BuildPath_RC
BuildPath_RES :: BuildPath.BuildPath_RES
BuildPath_Win_SDK_Bin_Path :: BuildPath.BuildPath_Win_SDK_Bin_Path
BuildPath_Win_SDK_UM_Lib :: BuildPath.BuildPath_Win_SDK_UM_Lib
BuildPath_Win_SDK_UCRT_Lib :: BuildPath.BuildPath_Win_SDK_UCRT_Lib
BuildPath_VS_EXE :: BuildPath.BuildPath_VS_EXE
BuildPath_VS_LIB :: BuildPath.BuildPath_VS_LIB
BuildPath_Output :: BuildPath.BuildPath_Output
BuildPath_Symbols :: BuildPath.BuildPath_Symbols
BuildPathCOUNT :: BuildPath.BuildPathCOUNT

VetFlags :: u64

VetFlag_NONE :: 0
VetFlag_Shadowing :: 1 << 0
VetFlag_UsingStmt :: 1 << 1
VetFlag_UsingParam :: 1 << 2
VetFlag_Style :: 1 << 3
VetFlag_Semicolon :: 1 << 4
VetFlag_UnusedVariables :: 1 << 5
VetFlag_UnusedImports :: 1 << 6
VetFlag_Deprecated :: 1 << 7
VetFlag_Cast :: 1 << 8
VetFlag_Tabs :: 1 << 9
VetFlag_UnusedProcedures :: 1 << 10
VetFlag_ExplicitAllocators :: 1 << 11
VetFlag_WhenShadowing :: 1 << 12
VetFlag_NilDeref :: 1 << 13
VetFlag_Uninitialized :: 1 << 14
VetFlag_AtomicAccess :: 1 << 15

VetFlag_Unused :: VetFlag_UnusedVariables | VetFlag_UnusedImports

VetFlag_All ::
	VetFlag_Unused |
	VetFlag_Shadowing |
	VetFlag_UsingStmt |
	VetFlag_Deprecated |
	VetFlag_Cast |
	VetFlag_WhenShadowing

VetFlag_Using :: VetFlag_UsingStmt | VetFlag_UsingParam

AnalysisFlags :: u64

AnalysisFlag_NONE :: 0
AnalysisFlag_Escape :: 1 << 0
AnalysisFlag_Atomic :: 1 << 1

AnalysisFlag_All :: AnalysisFlag_Escape | AnalysisFlag_Atomic

OptInFeatureFlags :: u64

OptInFeatureFlag_NONE :: 0
OptInFeatureFlag_DynamicLiterals :: 1 << 0

OptInFeatureFlag_GlobalContext :: 1 << 1

OptInFeatureFlag_IntegerDivisionByZero_Trap :: 1 << 2
OptInFeatureFlag_IntegerDivisionByZero_Zero :: 1 << 3
OptInFeatureFlag_IntegerDivisionByZero_Self :: 1 << 4
OptInFeatureFlag_IntegerDivisionByZero_AllBits :: 1 << 5

OptInFeatureFlag_IntegerDivisionByZero_ALL ::
	OptInFeatureFlag_IntegerDivisionByZero_Trap |
	OptInFeatureFlag_IntegerDivisionByZero_Zero |
	OptInFeatureFlag_IntegerDivisionByZero_Self |
	OptInFeatureFlag_IntegerDivisionByZero_AllBits

OptInFeatureFlag_ForceTypeAssert :: 1 << 6
OptInFeatureFlag_UsingStmt :: 1 << 7

SanitizerFlags :: u32

SanitizerFlag_NONE :: 0
SanitizerFlag_Address :: 1 << 0
SanitizerFlag_Memory :: 1 << 1
SanitizerFlag_Thread :: 1 << 2

PathPrefixMap :: struct {
	from: string,
	to:   string,
}

BuildCacheData :: struct {
	crc:               u64,
	cache_dir:         string,

	// manifests
	files_path:        string,
	args_path:         string,
	env_path:          string,
	outputs_path:      string,
	copy_already_done: bool,
}

LTOKind :: enum i32 {
	LTO_None,
	LTO_Thin,
	LTO_Thin_Files,
}

LTO_None :: LTOKind.LTO_None
LTO_Thin :: LTOKind.LTO_Thin
LTO_Thin_Files :: LTOKind.LTO_Thin_Files

LinkerChoice :: enum i32 {
	Linker_Invalid = -1,
	Linker_Default = 0, // radlink on Windows
	Linker_lld,
	Linker_msvc,
	Linker_radlink,
	Linker_mold,
	Linker_COUNT,
}

Linker_Invalid :: LinkerChoice.Linker_Invalid
Linker_Default :: LinkerChoice.Linker_Default
Linker_lld :: LinkerChoice.Linker_lld
Linker_msvc :: LinkerChoice.Linker_msvc
Linker_radlink :: LinkerChoice.Linker_radlink
Linker_mold :: LinkerChoice.Linker_mold
Linker_COUNT :: LinkerChoice.Linker_COUNT

SourceCodeLocationInfo :: enum u8 {
	SourceCodeLocationInfo_Normal     = 0,
	SourceCodeLocationInfo_Obfuscated = 1,
	SourceCodeLocationInfo_Filename   = 2,
	SourceCodeLocationInfo_None       = 3,
}

SourceCodeLocationInfo_Normal ::
	SourceCodeLocationInfo.SourceCodeLocationInfo_Normal
SourceCodeLocationInfo_Obfuscated ::
	SourceCodeLocationInfo.SourceCodeLocationInfo_Obfuscated
SourceCodeLocationInfo_Filename ::
	SourceCodeLocationInfo.SourceCodeLocationInfo_Filename
SourceCodeLocationInfo_None ::
	SourceCodeLocationInfo.SourceCodeLocationInfo_None

IntegerDivisionByZeroKind :: enum u8 {
	IntegerDivisionByZero_Trap,
	IntegerDivisionByZero_Zero,
	IntegerDivisionByZero_Self,
	IntegerDivisionByZero_AllBits,
}

IntegerDivisionByZero_Trap ::
	IntegerDivisionByZeroKind.IntegerDivisionByZero_Trap
IntegerDivisionByZero_Zero ::
	IntegerDivisionByZeroKind.IntegerDivisionByZero_Zero
IntegerDivisionByZero_Self ::
	IntegerDivisionByZeroKind.IntegerDivisionByZero_Self
IntegerDivisionByZero_AllBits ::
	IntegerDivisionByZeroKind.IntegerDivisionByZero_AllBits

// values of BuildContext.optimization_level;
// matches Odin_Optimization_Mode in checker.cpp
OptimizationLevel :: enum i32 {
	OptimizationLevel_None       = -1,
	OptimizationLevel_Minimal    = 0,
	OptimizationLevel_Size       = 1,
	OptimizationLevel_Speed      = 2,
	OptimizationLevel_Aggressive = 3,
}

OptimizationLevel_None :: OptimizationLevel.OptimizationLevel_None
OptimizationLevel_Minimal :: OptimizationLevel.OptimizationLevel_Minimal
OptimizationLevel_Size :: OptimizationLevel.OptimizationLevel_Size
OptimizationLevel_Speed :: OptimizationLevel.OptimizationLevel_Speed
OptimizationLevel_Aggressive :: OptimizationLevel.OptimizationLevel_Aggressive

SemanticsFormat :: enum u8 {
	SemanticsFormat_Invalid,
	SemanticsFormat_Json,
	SemanticsFormat_Cbor,
}

SemanticsFormat_Invalid :: SemanticsFormat.SemanticsFormat_Invalid
SemanticsFormat_Json :: SemanticsFormat.SemanticsFormat_Json
SemanticsFormat_Cbor :: SemanticsFormat.SemanticsFormat_Cbor

// This stores the information for the specify architecture of this build
BuildContext :: struct {
	// Constants
	ODIN_OS:                              string, // Target operating system
	ODIN_ARCH:                            string, // Target architecture
	ODIN_VENDOR:                          string, // Compiler vendor
	ODIN_VERSION:                         string, // Compiler version
	ODIN_ROOT:                            string, // Odin ROOT
	ODIN_BUILD_PROJECT_NAME:              string, // Odin main/initial package's directory name
	ODIN_WINDOWS_SUBSYSTEM:               Windows_Subsystem, // .Console, .Windows
	ODIN_DEBUG:                           bool, // Odin in debug mode
	ODIN_DISABLE_ASSERT:                  bool, // Whether the default 'assert' et al is disabled in code or not
	ODIN_DEFAULT_TO_NIL_ALLOCATOR:        bool, // Whether the default allocator is a "nil" allocator or not (i.e. it does nothing)
	ODIN_DEFAULT_TO_PANIC_ALLOCATOR:      bool, // Whether the default allocator is a "panic" allocator or not (i.e. panics on any call to it)
	ODIN_FOREIGN_ERROR_PROCEDURES:        bool,
	ODIN_VALGRIND_SUPPORT:                bool,
	ODIN_ERROR_POS_STYLE:                 ErrorPosStyle,
	endian_kind:                          TargetEndianKind,

	// In bytes
	ptr_size:                             i64, // Size of a pointer, must be >= 4
	int_size:                             i64, // Size of a int/uint, must be >= 4
	max_align:                            i64, // max alignment, must be >= 1 (and typically >= ptr_size)
	max_simd_align:                       i64, // max alignment, must be >= 1 (and typically >= ptr_size)
	command_kind:                         CommandKind,
	command:                              string,
	metrics:                              TargetMetrics,
	show_help:                            bool,
	build_paths:                          [dynamic]Path, // Contains `Path` objects to output filename, pdb, resource and intermediate files.
	// BuildPath enum contains the indices of paths we know *before* the work starts.
	out_filepath:                         string,
	resource_filepath:                    string,
	pdb_filepath:                         string,
	vet_flags:                            u64,
	sanitizer_flags:                      u32,
	vet_packages:                         StringSet,
	strict_style_packages:                StringSet,
	has_resource:                         bool,
	link_flags:                           string,
	extra_linker_flags:                   string,
	extra_assembler_flags:                string,
	microarch:                            string,
	build_mode:                           BuildModeKind,
	keep_executable:                      bool,
	generate_docs:                        bool,
	custom_optimization_level:            bool,
	optimization_level:                   i32,
	show_timings:                         bool,
	export_timings_format:                TimingsExportFormat,
	export_timings_file:                  string,
	export_dependencies_format:           DependenciesExportFormat,
	export_dependencies_file:             string,
	show_unused:                          bool,
	show_unused_with_location:            bool,
	show_more_timings:                    bool,
	show_defineables:                     bool,
	export_defineables_file:              string,
	overlay_file:                         string,
	workspace:                            bool,
	export_semantics_format:              SemanticsFormat,
	export_semantics_file:                string,
	export_semantics_for:                 [dynamic]string, // specific files
	ignore_unused_defineables:            bool,
	show_system_calls:                    bool,
	keep_temp_files:                      bool,
	ignore_unknown_attributes:            bool,
	no_bounds_check:                      bool,
	no_type_assert:                       bool,
	lifetime_markers:                     bool, // Opt-in to llvm.lifetime.* markers on scoped locals.
	dynamic_literals:                     bool, // Opt-in to `#+feature dynamic-literals` project-wide.
	no_output_files:                      bool,
	no_crt:                               bool,
	no_rpath:                             bool,
	no_entry_point:                       bool,
	no_analysis_flags:                    u64, // AnalysisFlags, by -no-<name>-analysis
	no_thread_local:                      bool,
	cross_compiling:                      bool,
	different_os:                         bool,
	keep_object_files:                    bool,
	disallow_do:                          bool,
	show_import_graph:                    bool,
	webkit_switch_workaround:             bool,
	integer_division_by_zero_behaviour:   IntegerDivisionByZeroKind,
	linker_choice:                        LinkerChoice,
	custom_attributes:                    StringSet,
	strict_style:                         bool,
	ignore_warnings:                      bool,
	warnings_as_errors:                   bool,
	hide_error_line:                      bool,
	terse_errors:                         bool,
	json_errors:                          bool,
	has_ansi_terminal_colours:            bool,
	fast_isel:                            bool,
	ignore_lazy:                          bool,
	ignore_llvm_build:                    bool,
	ignore_panic:                         bool,
	ignore_microsoft_magic:               bool,
	linker_map_file:                      bool,
	build_diagnostics:                    bool,
	use_single_module:                    bool,
	use_separate_modules:                 bool,
	lto_kind:                             LTOKind,
	module_per_file:                      bool,
	cached:                               bool,
	build_cache_data:                     BuildCacheData,
	internal_no_inline:                   bool,
	internal_by_value:                    bool,
	internal_weak_monomorphization:       bool,
	internal_ignore_llvm_verification:    bool,
	internal_llvm_no_sroa:                bool,
	internal_global_entity_graph:         bool,
	internal_shuffle_global_entities:     u64, // seed, 0 = no shuffle
	internal_check_global_edges:          bool,
	enable_rvo:                           bool,
	no_threaded_checker:                  bool,
	show_debug_messages:                  bool,
	did_you_mean_limit:                   i32,
	copy_file_contents:                   bool,
	no_rtti:                              bool,
	dynamic_map_calls:                    bool,
	source_code_location_info:            SourceCodeLocationInfo,
	path_prefix_maps:                     [dynamic]PathPrefixMap,
	min_link_libs:                        bool,
	export_linked_libs_path:              string,
	print_linker_flags:                   bool,
	reloc_mode:                           RelocMode,
	stack_protector:                      StackProtector,
	disable_red_zone:                     bool,
	disable_unwind:                       bool,
	no_plt:                               bool,
	max_error_count:                      int,
	bedrock:                              bool,
	disable_non_constant_globals:         bool,
	disable_init_fini:                    bool,
	cmd_doc_flags:                        u32,
	extra_packages:                       [dynamic]string,
	sandbox_roots:                        [dynamic]string,
	test_all_packages:                    bool,
	affinity:                             gbAffinity,
	thread_count:                         int,
	defined_values:                       PtrMap(string, string),
	target_features_set:                  StringSet,
	target_features_string:               string,
	strict_target_features:               bool,
	minimum_os_version_string:            string,
	minimum_os_version_string_given:      bool,
	ODIN_ANDROID_API_LEVEL:               i32,
	ODIN_ANDROID_SDK:                     string,
	ODIN_ANDROID_NDK:                     string,
	ODIN_ANDROID_NDK_TOOLCHAIN:           string,
	ODIN_ANDROID_NDK_TOOLCHAIN_LIB:       string,
	ODIN_ANDROID_NDK_TOOLCHAIN_LIB_LEVEL: string,
	ODIN_ANDROID_NDK_TOOLCHAIN_SYSROOT:   string,
	android_keystore:                     string,
	android_keystore_alias:               string,
	android_keystore_password:            string,
	windows_sdk_root:                     string,
}

NamedTargetMetrics :: struct {
	name:    string,
	metrics: ^TargetMetrics,
}

LibraryCollections :: struct {
	name: string,
	path: string,
}

PathToFullpathResult :: struct {
	result: string,
	ok:     bool,
}
