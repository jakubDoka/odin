package main

import "core:fmt"

@(rodata)
COUNTS := [?]u64{0, 1, 3, 7, 8, 9, 15, 16, 17, 31, 32, 33, 63, 64, 65, 127, 128, 200, 255, 256, 1 << 40, max(u64)}

@(rodata)
VALUES := [?]u64{1, 0x81, 0xdead_beef_cafe_f00d, 0x8000_0000_0000_0000, max(u64)}

shl :: #force_no_inline proc(x: $T, n: $C) -> T {return x << n}
shr :: #force_no_inline proc(x: $T, n: $C) -> T {return x >> n}

// Compound forms go through the assignment path.
shl_assign :: #force_no_inline proc(x: $T, n: $C) -> T {
	x := x
	x <<= n
	return x
}

shr_assign :: #force_no_inline proc(x: $T, n: $C) -> T {
	x := x
	x >>= n
	return x
}

run :: proc(name: string, x: $T, n: $C) {
	fmt.println(name, x, n, shl(x, n), shr(x, n), shl_assign(x, n), shr_assign(x, n))
}

all_counts :: proc(name: string, x: $T) {
	for c in COUNTS {
		run(name, x, u8(c))
		run(name, x, u16(c))
		run(name, x, u32(c))
		run(name, x, c)
		run(name, x, uint(c))
		run(name, x, u128(c))
		run(name, x, u32be(c))
	}
}

main :: proc() {
	for v in VALUES {
		all_counts("u8", u8(v))
		all_counts("i8", i8(v))
		all_counts("u16", u16(v))
		all_counts("i16", i16(v))
		all_counts("u32", u32(v))
		all_counts("i32", i32(v))
		all_counts("u64", v)
		all_counts("i64", i64(v))
		all_counts("int", int(v))
		all_counts("u128", u128(v) << 32)
		all_counts("i128", i128(v) << 70)
		all_counts("i16be", i16be(v))
	}
}
