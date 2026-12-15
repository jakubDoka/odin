package checker

// NOTE(bill): a directory may hold thousands of files, which are read one at a time otherwise.
// This thread and a few helper tasks take them in turn and this thread only waits for the ones a running helper has taken,
// and the job is freed by whichever of them finishes with it last.
LoadDirectoryPrefetch :: struct {
	files: [dynamic]^LoadFileCache,
	next:  int,
	done:  int,
	refs:  i32,
}

BuiltinTypeIsProc :: proc(t: ^Type) -> bool
