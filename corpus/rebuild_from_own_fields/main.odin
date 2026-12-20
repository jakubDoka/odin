package main

import "base:runtime"

V :: struct {
	kind:  int,
	a:     [10]int,
	other: int,
}

@(export)
rebuild :: proc "contextless" (v: ^V, k: int) {
	v^ = V{kind = k, other = v.kind + v.other}
}

@(export)
rebuild_local :: proc "contextless" (k: int) -> int {
	v := V{kind = 3, other = 4}
	v.a[2] = k
	v = V{kind = k, other = v.kind * 100 + v.other + v.a[2]}
	return v.kind * 1000 + v.other
}

main :: proc() {
	v := V{kind = 5, other = 7}
	rebuild(&v, 9)
	runtime.print_int(v.kind); runtime.print_string(" ")
	runtime.print_int(v.other); runtime.print_string(" ")
	runtime.print_int(rebuild_local(11)); runtime.print_string("\n")
}
