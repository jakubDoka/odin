package main

import "base:intrinsics"
import "core:fmt"

// Runtime inputs, so nothing below folds to a constant.
@(rodata)
PATTERNS := [?]u64 {
	0,
	1,
	2,
	3,
	0x80,
	0xff,
	0x100,
	0x8000,
	0xffff,
	0x1_0000,
	0x8000_0000,
	0xffff_ffff,
	0x1_0000_0000,
	0x8000_0000_0000_0000,
	0xffff_ffff_ffff_ffff,
	0x0123_4567_89ab_cdef,
	0xf0f0_0000_0f0f_0000,
	0x0000_0400_0000_0000,
}

@(private)
counts :: #force_no_inline proc(x: $T) -> (int, int, int) {
	return int(intrinsics.count_ones(x)),
		int(intrinsics.count_leading_zeros(x)),
		int(intrinsics.count_trailing_zeros(x))
}

show :: proc(name: string, x: $T) {
	a, b, c := counts(x)
	fmt.println(name, x, a, b, c, intrinsics.reverse_bits(x))
}

main :: proc() {
	for raw in PATTERNS {
		show("u8", u8(raw))
		show("i8", i8(raw))
		show("u16", u16(raw))
		show("i16", i16(raw))
		show("u32", u32(raw))
		show("i32", i32(raw))
		show("u64", raw)
		show("i64", i64(raw))
		show("uint", uint(raw))
		show("u16le", u16le(raw))
		show("u32be", u32be(raw))
		show("u128lo", u128(raw))
		show("u128hi", u128(raw) << 64)
		show("u128mix", u128(raw) << 64 | u128(raw >> 7))
		show("i128", i128(raw) << 61)
	}
}
