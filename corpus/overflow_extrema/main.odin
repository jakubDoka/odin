package main

import "base:intrinsics"
import "core:fmt"

ops :: #force_no_inline proc(x, y: $T) {
	a, ao := intrinsics.overflow_add(x, y)
	s, so := intrinsics.overflow_sub(x, y)
	m, mo := intrinsics.overflow_mul(x, y)
	fmt.println(x, y, a, ao, s, so, m, mo, intrinsics.saturating_add(x, y), intrinsics.saturating_sub(x, y))
}

grid :: proc($T: typeid) {
	values := [?]T {
		0,
		1,
		2,
		3,
		max(T),
		max(T) - 1,
		max(T) / 2,
		max(T) / 2 + 1,
		max(T) / 3,
		min(T),
		min(T) + 1,
		min(T) / 2,
		T(1) << (8 * size_of(T) / 2),
		T(1) << (8 * size_of(T) / 2) - 1,
		~T(0),
		~T(0) - 1,
	}
	for x in values {
		for y in values {
			ops(x, y)
		}
	}
}

main :: proc() {
	grid(u8)
	grid(i8)
	grid(u16)
	grid(i16)
	grid(u32)
	grid(i32)
	grid(u64)
	grid(i64)
	grid(int)
	grid(uint)
	grid(u128)
	grid(i128)
	grid(u32le)
}
