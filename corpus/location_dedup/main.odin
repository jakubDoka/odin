package main

import "core:fmt"

where_am_i :: #force_no_inline proc(loc := #caller_location) -> runtime_loc {
	return {loc.file_path, loc.line, loc.column, loc.procedure}
}

runtime_loc :: struct {
	file:      string,
	line:      i32,
	column:    i32,
	procedure: string,
}

// Each instance has its own procedure name in the same source position.
generic :: proc(x: $T) -> (runtime_loc, rawptr) {
	loc := #location()
	return where_am_i(), rawptr(&loc)
}

twice :: proc() -> [2]runtime_loc {
	// Same line, distinct columns.
	return {where_am_i(), where_am_i()}
}

show :: proc(l: runtime_loc) {
	fmt.println(l.line, l.column, l.procedure, len(l.file) > 0)
}

main :: proc() {
	for _ in 0 ..< 3 {
		show(where_am_i())
	}
	a, _ := generic(1)
	b, _ := generic(1.5)
	c, _ := generic("s")
	d, _ := generic(2)
	show(a); show(b); show(c); show(d)
	for l in twice() do show(l)
	e := #location()
	f := #location(main)
	fmt.println(e.line, e.column, e.procedure, f.line, f.procedure)
	// Bounds checks report locations too.
	arr := []int{1, 2, 3}
	i := 1
	fmt.println(arr[i], arr[i + 1])
}
