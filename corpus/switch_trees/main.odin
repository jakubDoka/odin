package main

import "core:fmt"

Color :: enum i16 {
	Red     = -300,
	Orange  = -7,
	Yellow  = 0,
	Green   = 5,
	Blue    = 6,
	Indigo  = 900,
	Violet  = 32000,
	Black   = -32768,
	White   = 32767,
}

sparse :: #force_no_inline proc(x: int) -> int {
	switch x {
	case -1000000:
		return 1
	case -5:
		return 2
	case 0:
		return 3
	case 1, 2:
		return 4
	case 17:
		return 5
	case 1000:
		return 6
	case 1 << 40:
		return 7
	case min(int):
		return 8
	case max(int):
		return 9
	}
	return -1
}

// The default sits in the middle and a case falls through into it.
with_default :: #force_no_inline proc(x: u8) -> (r: int) {
	switch x {
	case 0:
		r = 10
	case 255:
		r = 11
	case 128:
		r = 12
		fallthrough
	case:
		r += 100
	case 127:
		r = 13
	case 1, 3, 5, 7, 9:
		r = 14
		if x == 5 do break
		r += 1
	case 200:
		r = 15
		fallthrough
	case 201:
		r += 16
	}
	return
}

// Unsigned keys above the signed range must order as unsigned.
big_unsigned :: #force_no_inline proc(x: u64) -> int {
	switch x {
	case 0:
		return 0
	case 1:
		return 1
	case 0x7fff_ffff_ffff_ffff:
		return 2
	case 0x8000_0000_0000_0000:
		return 3
	case 0x8000_0000_0000_0001:
		return 4
	case max(u64):
		return 5
	case max(u64) - 1:
		return 6
	case 12345:
		return 7
	}
	return -1
}

colors :: #force_no_inline proc(c: Color) -> string {
	switch c {
	case .Red:
		return "red"
	case .Orange:
		return "orange"
	case .Yellow:
		return "yellow"
	case .Green:
		return "green"
	case .Blue:
		return "blue"
	case .Indigo:
		return "indigo"
	case .Violet:
		return "violet"
	case .Black:
		return "black"
	case .White:
		return "white"
	}
	return "?"
}

// Ranges keep the linear chain.
ranged :: #force_no_inline proc(x: rune) -> int {
	switch x {
	case 'a' ..= 'f':
		return 1
	case 'A':
		return 2
	case 'B':
		return 3
	case 'C':
		return 4
	case 'D':
		return 5
	case 'E':
		return 6
	case 'F':
		return 7
	case '0' ..< '9':
		return 8
	}
	return 0
}

// A labelled switch inside a loop: break leaves the switch, continue the loop.
labelled :: #force_no_inline proc(xs: []i32) -> (sum: i32) {
	loop: for x in xs {
		sw: switch x {
		case 1:
			sum += 1
		case 2:
			sum += 20
			break sw
		case 3:
			continue loop
		case 4:
			sum += 400
		case 5:
			break loop
		case 6:
			sum += 6000
		case 7:
			sum += 70000
		case 8:
			sum -= 1
		}
		sum *= 2
	}
	return
}

// Evaluated once even though many cases are tested.
counter := 0
tag :: proc(x: i32) -> i32 {
	counter += 1
	return x
}

side_effect :: #force_no_inline proc(x: i32) -> int {
	switch tag(x) {
	case 10:
		return 1
	case 20:
		return 2
	case 30:
		return 3
	case 40:
		return 4
	case 50:
		return 5
	case 60:
		return 6
	case 70:
		return 7
	case 80:
		return 8
	}
	return 0
}

main :: proc() {
	for x in ([?]int{-1000000, -1000001, -5, -4, 0, 1, 2, 3, 16, 17, 18, 1000, 1 << 40, min(int), max(int), max(int) - 1}) {
		fmt.println("sparse", x, sparse(x))
	}
	for x in 0 ..= 255 {
		fmt.println("default", x, with_default(u8(x)))
	}
	for x in ([?]u64{0, 1, 2, 12345, 0x7fff_ffff_ffff_ffff, 0x8000_0000_0000_0000, 0x8000_0000_0000_0001, 0x8000_0000_0000_0002, max(u64), max(u64) - 1, max(u64) - 2}) {
		fmt.println("unsigned", x, big_unsigned(x))
	}
	for x in min(i16) ..= max(i16) {
		name := colors(Color(x))
		if name != "?" do fmt.println("color", x, name)
	}
	for x in rune(0) ..< 128 {
		fmt.println("ranged", x, ranged(x))
	}
	fmt.println("labelled", labelled({1, 2, 3, 4, 6, 7, 8, 9, 1, 5, 7}))
	for x in i32(0) ..= 90 {
		r := side_effect(x)
		if r != 0 do fmt.println("side", x, r)
	}
	fmt.println("counter", counter)
}
