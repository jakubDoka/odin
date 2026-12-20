package main

import "base:intrinsics"
import "core:fmt"
import "core:simd"

arith :: #force_no_inline proc(a, b: $T) -> [5]T {
	return {a + b, a - b, a & b, a | b, a ~ b}
}

compound :: #force_no_inline proc(a, b: $T) -> [5]T {
	r := [5]T{a, a, a, a, a}
	r[0] += b
	r[1] -= b
	r[2] &= b
	r[3] |= b
	r[4] ~= b
	return r
}

// Overlapping operands in a byte buffer at every misalignment.
overlap :: #force_no_inline proc() {
	buf: [64]u8
	for &x, i in buf do x = u8(i * 37 + 11)
	for off in 0 ..< 16 {
		p := (^[16]u8)(&buf[off])
		q := (^[16]u8)(&buf[off + 3])
		p^ = p^ + q^
		q^ -= p^
		r := (^[4]u32)(&buf[off + 1])
		r^ ~= (^[4]u32)(&buf[off + 2])^
		s := (^[2]u64)(&buf[off + 5])
		s^ = s^ - s^ + (^[2]u64)(&buf[off + 7])^
	}
	fmt.println(buf)
}

// The source changes underneath a compound assignment of itself.
self_ops :: #force_no_inline proc(x: [8]i16) -> [8]i16 {
	x := x
	x += x
	x -= {1, 2, 3, 4, 5, 6, 7, 8}
	x ~= x
	x |= {-1, 0, 1, 0, -1, 0, 1, 0}
	return x
}

// Vectors go through pointers: the port's ABI does not pass them by value.
select_bytes :: #force_no_inline proc(out: ^[16]i8, c: ^#simd[16]u8, a, b: ^#simd[16]i8) {
	out^ = simd.to_array(simd.select(c^, a^, b^))
}

select_bools :: #force_no_inline proc(out: ^[16]u8, c: ^#simd[16]bool, a, b: ^#simd[16]u8) {
	out^ = simd.to_array(simd.select(c^, a^, b^))
}

unaligned :: #force_no_inline proc() {
	buf: [32]u8
	for off in 0 ..< 9 {
		f := (^f32)(&buf[off])
		d := (^f64)(&buf[off + 1])
		intrinsics.unaligned_store(f, f32(off) * 1.25)
		intrinsics.unaligned_store(d, f64(off) / 3)
		fmt.println(off, intrinsics.unaligned_load(f), intrinsics.unaligned_load(d))
	}
	fmt.println(buf)
}

main :: proc() {
	a8 := [16]u8{0, 1, 2, 3, 127, 128, 129, 250, 251, 252, 253, 254, 255, 9, 8, 7}
	b8 := [16]u8{255, 255, 1, 2, 1, 128, 200, 10, 5, 4, 3, 2, 1, 0, 9, 8}
	fmt.println(arith(a8, b8), compound(a8, b8))
	a16 := [8]i16{min(i16), -1, 0, 1, max(i16), 300, -300, 7}
	b16 := [8]i16{-1, min(i16), max(i16), 1, 1, -300, 300, 9}
	fmt.println(arith(a16, b16), compound(a16, b16))
	a32 := [4]u32{max(u32), 0, 1 << 31, 12345}
	b32 := [4]u32{1, max(u32), 1 << 31, 54321}
	fmt.println(arith(a32, b32), compound(a32, b32))
	a64 := [2]i64{min(i64), max(i64)}
	b64 := [2]i64{-1, -1}
	fmt.println(arith(a64, b64), compound(a64, b64))
	// Not 16 bytes, or not integers: the loop path.
	fmt.println(arith([3]u32{1, 2, 3}, [3]u32{4, 5, 6}), [4]f32{1, 2, 3, 4} + [4]f32{0.5, 0.5, 0.5, 0.5}, [4]f32{1, 2, 3, 4} - 0.25)
	fmt.println(arith([8]u16be{0 = 1, 1 = 2, 7 = 0xff00}, [8]u16be{0 = 3, 1 = 4, 7 = 0x0101}))
	overlap()
	fmt.println(self_ops({1, -2, 3, -4, 5, -6, 7, -8}))
	c := #simd[16]u8{0, 1, 2, 255, 0, 0, 128, 0, 3, 0, 0, 0, 7, 0, 0, 1}
	x := #simd[16]i8{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16}
	y := #simd[16]i8{-1, -2, -3, -4, -5, -6, -7, -8, -9, -10, -11, -12, -13, -14, -15, -16}
	r1, r2: [16]i8
	select_bytes(&r1, &c, &x, &y)
	select_bytes(&r2, &c, &y, &x)
	fmt.println(r1, r2)
	cb := #simd[16]bool{true, false, true, true, false, false, true, false, true, false, false, false, true, false, false, true}
	r3: [16]u8
	xu, yu := transmute(#simd[16]u8)x, transmute(#simd[16]u8)y
	select_bools(&r3, &cb, &xu, &yu)
	fmt.println(r3)
	unaligned()
}
