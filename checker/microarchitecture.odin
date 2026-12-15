package checker

// Odin/src/llvm_backend.cpp:34–74.
get_default_microarchitecture :: proc() -> string {
	default_march := "generic"
	if build_context.metrics.arch == TargetArch_amd64 {
		// NOTE(bill): x86-64-v2 is more than enough for everyone
		//
		// x86-64: CMOV, CMPXCHG8B, FPU, FXSR, MMX, FXSR, SCE, SSE, SSE2
		// x86-64-v2: (close to Nehalem) CMPXCHG16B, LAHF-SAHF, POPCNT, SSE3, SSE4.1, SSE4.2, SSSE3
		// x86-64-v3: (close to Haswell) AVX, AVX2, BMI1, BMI2, F16C, FMA, LZCNT, MOVBE, XSAVE
		// x86-64-v4: AVX512F, AVX512BW, AVX512CD, AVX512DQ, AVX512VL
		if build_context.metrics.os == TargetOs_freestanding {
			default_march = "x86-64"
		} else {
			default_march = "x86-64-v2"
		}
	} else if build_context.metrics.arch == TargetArch_i386 {
		default_march = "pentium4"
	} else if build_context.metrics.arch == TargetArch_riscv64 {
		default_march = "generic-rv64"
	} else if build_context.metrics.arch == TargetArch_arm32 {
		// The arm32 triple is `gnueabihf`, and the hard-float ABI passes floating point in the
		// VFP registers. `generic` has no FPU at all. LLVM cannot honor the ABI its own
		// triple asks for and quietly falls back to the soft-float convention.
		//
		// `arm1176jzf-s` is what clang picks by default for this same triple.
		default_march = "arm1176jzf-s"
	}

	return default_march
}

get_final_microarchitecture :: proc() -> string {
	bc := &build_context

	microarch := bc.microarch
	if len(microarch) == 0 {
		microarch = get_default_microarchitecture()
	} else if microarch == "native" {
		panic("-microarch:native requires LLVM host CPU detection")
	}
	return microarch
}
