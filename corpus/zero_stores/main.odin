package main

import "base:runtime"

Padded :: struct { a: u8, b: u64, c: u16 }
Small :: struct { a, b: int }
Big :: struct { p: [5]Padded, x: [40]int, s: string }

sum_bytes :: proc(p: rawptr, n: int) -> int {
	b := ([^]u8)(p)
	s := 0
	for i in 0 ..< n do s = s * 31 + int(b[i])
	return s
}

fill :: proc(p: rawptr, n: int) {
	b := ([^]u8)(p)
	for i in 0 ..< n do b[i] = u8(i * 7 + 1)
}

EV :: struct {
	kind: int,
	a:    [8]int,
}

take :: proc "contextless" (x: int, v: EV) -> int {
	return x + v.kind * 3 + v.a[0] + v.a[7]
}

// A zero argument after a loop: its zeroing must survive the copy back into the slot.
after_loop :: proc "contextless" (x: int) -> int {
	r := 0
	for i in 0 ..< x do r += i
	return r + take(x, {})
}

main :: proc() {
	big: Big
	fill(&big, size_of(Big))
	big = {}
	runtime.print_int(sum_bytes(&big, size_of(Big))); runtime.print_string("\n")
	fill(&big, size_of(Big))
	pb := &big
	pb^ = {}
	pb.x[3] = 9
	runtime.print_int(sum_bytes(&big, size_of(Big))); runtime.print_string("\n")
	sm: Small = {3, 4}
	sm = {}
	runtime.print_int(sm.a + sm.b); runtime.print_string("\n")
	arr: [100]Padded
	fill(&arr, size_of(arr))
	arr = {}
	runtime.print_int(sum_bytes(&arr, size_of(arr))); runtime.print_string("\n")
	fill(&arr, size_of(arr))
	arr[7] = {}
	runtime.print_int(sum_bytes(&arr, size_of(arr))); runtime.print_string("\n")
	runtime.print_int(after_loop(4)); runtime.print_string("\n")
}
