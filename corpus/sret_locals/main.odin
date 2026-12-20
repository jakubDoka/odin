package main

import "core:fmt"

Big :: struct {
	a: [6]int,
	s: string,
}

saved: ^Big

make_big :: #force_no_inline proc(seed: int) -> (b: Big) {
	for &x, i in b.a do x = seed * 10 + i
	b.s = "made"
	return
}

// Reads its input while writing the result field by field.
shift_big :: #force_no_inline proc(src: ^Big) -> (b: Big) {
	for i in 0 ..< len(b.a) {
		b.a[i] = src.a[(i + 1) % len(b.a)] + 1
	}
	b.s = src.s
	return
}

// Writes through a pointer it was given, then returns from it.
via_saved :: #force_no_inline proc(n: int) -> Big {
	if saved != nil do saved.a[0] = n
	r := saved^ if saved != nil else Big{}
	r.a[5] = n * 2
	return r
}

panicky :: #force_no_inline proc(ok: bool) -> (b: Big, err: bool) {
	b.a[0] = 42
	if !ok do return {}, true
	return
}

main :: proc() {
	// Fresh local, passed directly.
	x := make_big(3)
	fmt.println(x)

	// Aliasing assignments must still read the old value.
	x = shift_big(&x)
	fmt.println(x)

	// A fresh local whose initialiser reads the outer variable of the same name.
	{
		x := shift_big(&x)
		fmt.println(x)
	}

	saved = &x
	y := via_saved(5)
	fmt.println(x.a[0], y)
	x = via_saved(6)
	fmt.println(x)

	// Loop-carried fresh locals.
	total := 0
	for i in 0 ..< 4 {
		z := make_big(i)
		saved = &z
		w := via_saved(i)
		total += z.a[0] + w.a[5] + w.a[0]
	}
	fmt.println(total)

	b, err := panicky(true)
	fmt.println(b.a[0], err)
	b, err = panicky(false)
	fmt.println(b, err)
}
