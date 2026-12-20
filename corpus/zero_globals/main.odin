package main

import "core:fmt"

Node :: struct {
	next:  ^Node,
	value: int,
}

// All zero: these belong in .bss.
big: [16 << 20]u8
counter: int
zero_struct: struct {
	a: [3]f64,
	b: u8,
	c: i128,
}
@(thread_local)
tls_zero: [64]int

// Initialised or relocated data stays in .data, interleaved with the above.
first := Node{nil, 7}
second := Node{&first, 9}
explicit_zero := 0
words := [4]u32{1, 0, 0, 2}
name := "zero_globals"
proc_ptr := square
nil_ptr: ^Node = nil
aligned: struct #align(64) {
	x: [5]u8,
}
after_big := [2]u64{0xdead_beef, 0}

square :: proc(x: int) -> int {return x * x}

touch :: #force_no_inline proc(p: []u8, step: int) -> (sum: int) {
	for i := 0; i < len(p); i += step {
		sum += int(p[i])
		p[i] = u8(i)
	}
	return
}

main :: proc() {
	fmt.println(touch(big[:], 4093))
	fmt.println(touch(big[:], 4093))
	fmt.println(big[len(big) - 1], big[0], big[4093])
	counter += 3
	zero_struct.c -= 1
	zero_struct.a[2] = 1.5
	tls_zero[63] = 11
	fmt.println(counter, zero_struct, tls_zero[63], tls_zero[0])
	fmt.println(second.next.value, second.value, explicit_zero, words, name, proc_ptr(5), nil_ptr == nil)
	fmt.println(uintptr(&aligned) % 64, aligned, after_big)
	fmt.println(uintptr(&zero_struct) % align_of(type_of(zero_struct)))
}
