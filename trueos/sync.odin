#+build freestanding
#+private
package sync

import "core:time"

_current_thread_id :: proc "contextless" () -> int {
	return 1
}

_futex_wait :: proc "contextless" (f: ^Futex, expected: u32) -> bool {
	return true
}

_futex_wait_with_timeout :: proc "contextless" (f: ^Futex, expected: u32, duration: time.Duration) -> bool {
	return false
}

_futex_signal :: proc "contextless" (f: ^Futex) {}

_futex_broadcast :: proc "contextless" (f: ^Futex) {}
