package main

import "base:runtime"
import "core:simd"

out :: proc(x: i64) {
	runtime.print_i64(x)
	runtime.print_string(" ")
}

@(export) d8 :: proc "contextless" (x: i8) -> i64 { return i64(x / 4) * 1000 + i64(x % 4) * 100 + i64(x %% 8) * 10 + i64(x / -2) + i64(x * 8) * 7 }
@(export) d16 :: proc "contextless" (x: i16) -> i64 { return i64(x / 16) * 1000 + i64(x % 16) * 100 + i64(x %% 4) * 10 + i64(x / -8) + i64(x * 4) * 7 }
@(export) d32 :: proc "contextless" (x: i32) -> i64 { return i64(x / 1024) * 1000 + i64(x % 8) * 100 + i64(x %% 2) * 10 + i64(x / -2) + i64(x / 2) * 3 + i64(x % 2) * 5 }
@(export) d64 :: proc "contextless" (x: i64) -> i64 { return (x / 64) * 3 + (x % 64) * 5 + (x %% 64) * 7 + (x / -64) * 11 + (x % -64) * 13 + x * 32 }
@(export) u8f :: proc "contextless" (x: u8) -> i64 { return i64(x / 4) * 1000 + i64(x % 128) * 100 + i64(x %% 8) + i64(x * 2) }
@(export) u16f :: proc "contextless" (x: u16) -> i64 { return i64(x / 256) * 1000 + i64(x % 32) * 10 + i64(x * 16) }
@(export) u32f :: proc "contextless" (x: u32) -> i64 { return i64(x / 2) * 3 + i64(x % 1024) * 5 + i64(x * 8) }
@(export) u64f :: proc "contextless" (x: u64) -> i64 { return i64(x / 0x8000_0000_0000_0000) * 7 + i64(x / 8) + i64(x % 4096) * 3 + i64(x * 16) }

@(export) bools :: proc "contextless" (a, b: int, p: ^bool) -> i64 {
	r: i64
	if a < b && b != 7 do r += 1
	if !(a == b) do r += 2
	if p^ && a > 3 do r += 4
	c := a < b
	d := !c
	if d == false do r += 8
	if (a > 0) == (b > 0) do r += 16
	if (a != 0) != c do r += 32
	e := c && !(b == 3) || a == 5
	if e do r += 64
	return r
}

Vec :: #simd[16]u8

@(export) lanes :: proc "contextless" (h: Vec, n: u8) -> (u16, u16) {
	mask := simd.lanes_eq(h, Vec(n))
	return transmute(u16)simd.extract_lsbs(mask), transmute(u16)simd.extract_msbs(mask)
}

@(export) msbs_raw :: proc "contextless" (h: Vec) -> u16 {
	return transmute(u16)simd.extract_msbs(h)
}

@(export) lsbs_raw :: proc "contextless" (h: Vec) -> u16 {
	return transmute(u16)simd.extract_lsbs(h)
}

Iter :: struct {
	haystack: []Vec,
	i:        int,
	mask:     u16,
	needle:   u8,
}

next :: proc(it: ^Iter) -> (int, bool) {
	for {
		if it.mask != 0 {
			idx := (it.i - 1) * 16 + int(intrinsics_ctz(it.mask))
			it.mask &= it.mask - 1
			return idx, true
		}
		if it.i < len(it.haystack) {
			mask := simd.lanes_eq(it.haystack[it.i], Vec(it.needle))
			it.mask = transmute(u16)simd.extract_lsbs(mask)
			it.i += 1
		} else {
			return -1, false
		}
	}
}

intrinsics_ctz :: proc(x: u16) -> u16 {
	n: u16
	y := x
	for y & 1 == 0 {
		y >>= 1
		n += 1
	}
	return n
}

main :: proc() {
	vals := [?]i64{0, 1, -1, 2, -2, 3, -3, 7, -7, 8, -8, 63, -63, 64, -64, 65, -65, 100, -100, 127, -128, 255, 1000, -1000, 32767, -32768, 65535, 0x7fff_ffff, -0x8000_0000, 0xffff_ffff, 0x7fff_ffff_ffff_ffff, -0x8000_0000_0000_0000, -0x7fff_ffff_ffff_ffff, 123456789, -987654321}
	for v in vals {
		out(d8(i8(v))); out(d16(i16(v))); out(d32(i32(v))); out(d64(v))
		out(u8f(u8(v))); out(u16f(u16(v))); out(u32f(u32(v))); out(u64f(u64(v)))
		runtime.print_string("\n")
	}
	t, f := true, false
	for a in -2 ..= 8 {
		for b in -2 ..= 8 {
			out(bools(a, b, &t)); out(bools(a, b, &f))
		}
	}
	runtime.print_string("\n")
	hs := [?]Vec{
		{7, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15},
		{0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 7},
		{7, 7, 0x80, 7, 0xff, 7, 6, 7, 0x87, 9, 7, 11, 12, 7, 14, 7},
		{0, 1, 2, 3, 4, 5, 6, 0x80, 8, 9, 10, 11, 12, 13, 14, 0xff},
	}
	needles := [?]u8{7, 0x80, 0xff, 0, 200}
	for h in hs {
		for n in needles {
			a, b := lanes(h, n)
			out(i64(a)); out(i64(b))
		}
		out(i64(msbs_raw(h))); out(i64(lsbs_raw(h)))
	}
	runtime.print_string("\n")
	for n in needles {
		it := Iter{haystack = hs[:], needle = n}
		for i in next(&it) do out(i64(i))
		runtime.print_string("| ")
	}
	runtime.print_string("\n")
}
