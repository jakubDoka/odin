#+build freestanding
#+private
package runtime

foreign _ {
	trueos_cabi_write :: proc "c" (stream: u32, data: rawptr, len: uintptr) ---
	trueos_cabi_blueprint_shutdown :: proc "c" (data: rawptr, len: uintptr) -> i32 ---
}

_HAS_RAND_BYTES :: false

_stderr_write :: proc "contextless" (data: []byte) -> (int, _OS_Errno) {
	trueos_cabi_write(2, raw_data(data), uintptr(len(data)))
	return len(data), 0
}

_exit :: proc "contextless" (code: int) -> ! {
	reason := "runtime exit"
	_ = trueos_cabi_blueprint_shutdown(raw_data(reason), uintptr(len(reason)))
	for {}
}
