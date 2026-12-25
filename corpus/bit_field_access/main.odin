package main

import "core:fmt"

Kind :: enum u8 {
	A,
	B,
	C,
	D,
}

Signed_Kind :: enum i8 {
	Neg  = -2,
	Zero = 0,
	Pos  = 1,
}

Node :: struct {
	kind, meta: u16,
	using g:    bit_field u32 {
		gvn:          u32  | 26,
		extra_dwords: int  | 4,
		must_spill:   bool | 1,
		tail:         u8   | 1,
	},
	x:          u32,
}

Meta :: bit_field u32 {
	index:      u32  | 23,
	rank:       u8   | 8,
	must_spill: bool | 1,
}

Small :: bit_field u8 {
	a: u8   | 3,
	b: i8   | 3,
	c: Kind | 2,
}

Half :: bit_field u16 {
	lo:  i16         | 5,
	mid: Signed_Kind | 3,
	hi:  u16         | 8,
}

Wide :: bit_field u64 {
	a: u64 | 1,
	b: i64 | 33,
	c: u32 | 30,
}

Full :: bit_field u64 {
	all: u64 | 64,
}

Bytes3 :: bit_field [3]u8 {
	a: u8  | 5,
	b: u16 | 12,
	c: i8  | 7,
}

Bytes16 :: bit_field [16]u8 {
	a: u64 | 60,
	b: u64 | 64,
	c: i8  | 4,
}

Big :: bit_field u128 {
	a: u32 | 20,
	b: i64 | 50,
	c: u64 | 58,
}

Endian :: bit_field u32be {
	a: u16be | 12,
	b: i16be | 9,
	c: u32be | 11,
}

Little :: bit_field u32le {
	a: u16le | 12,
	b: i16le | 9,
	c: u32le | 11,
}

// Rotate a value through all fields so writes clobbering neighbours show up.
@(optimization_mode = "none")
opaque :: proc(x: u64) -> u64 {return x}

mix :: proc(h: ^u64, v: u64) {
	h^ = (h^ ~ v) * 0x100000001b3
}

main :: proc() {
	h: u64 = 0xcbf29ce484222325
	seed := opaque(0x9e3779b97f4a7c15)

	n: Node
	n.kind = 7
	n.x = 0xdeadbeef
	for i in 0 ..< 40 {
		v := seed * u64(i + 1)
		n.gvn = u32(v)
		n.extra_dwords = int(v >> 7)
		n.must_spill = (v >> 3) & 1 == 1
		n.tail = u8(v >> 11)
		mix(&h, u64(n.gvn))
		mix(&h, u64(n.extra_dwords))
		mix(&h, u64(n.must_spill))
		mix(&h, u64(n.tail))
		mix(&h, u64(transmute(u32)n.g))
		mix(&h, u64(n.kind) | u64(n.x) << 16)
		n.gvn += 1
		n.extra_dwords -= 3
		mix(&h, u64(n.gvn) ~ u64(n.extra_dwords))
	}
	fmt.println(
		"node",
		n.gvn,
		n.extra_dwords,
		n.must_spill,
		n.tail,
		n.kind,
		n.x,
		h,
	)

	m: Meta
	ms: [4]Meta
	for i in 0 ..< 30 {
		v := seed ~ (u64(i) * 0x51ed27)
		m.index = u32(v)
		m.rank = u8(v >> 24)
		m.must_spill = i & 1 == 0
		ms[i & 3] = m
		ms[(i + 1) & 3].index = m.index + u32(i)
		mix(&h, u64(m.index))
		mix(&h, u64(m.rank))
		mix(&h, u64(ms[(i + 1) & 3].index))
		mix(&h, u64(transmute(u32)ms[i & 3]))
	}
	fmt.println("meta", m.index, m.rank, m.must_spill, h)

	s: Small
	for i in 0 ..< 20 {
		v := seed >> uint(i)
		s.a = u8(v)
		s.b = i8(v >> 3)
		s.c = Kind(v >> 6 & 3)
		mix(&h, u64(s.a))
		mix(&h, u64(s.b))
		mix(&h, u64(s.c))
		mix(&h, u64(transmute(u8)s))
		s.b = -4
		mix(&h, u64(s.b))
		s.b = 3
		mix(&h, u64(transmute(u8)s))
	}
	fmt.println("small", s.a, s.b, s.c, h)

	hf: Half
	for i in 0 ..< 20 {
		v := seed * u64(i + 3)
		hf.lo = i16(v)
		hf.mid = Signed_Kind(i8(v >> 5) & 3 - 2)
		hf.hi = u16(v >> 8)
		mix(&h, u64(hf.lo))
		mix(&h, u64(hf.mid))
		mix(&h, u64(hf.hi))
		mix(&h, u64(transmute(u16)hf))
	}
	fmt.println("half", hf.lo, hf.mid, hf.hi, h)

	wd: Wide
	fl: Full
	for i in 0 ..< 20 {
		v := seed * u64(i + 5)
		wd.a = v
		wd.b = i64(v >> 1)
		wd.c = u32(v >> 13)
		fl.all = v ~ 0xffff
		mix(&h, wd.a)
		mix(&h, u64(wd.b))
		mix(&h, u64(wd.c))
		mix(&h, transmute(u64)wd)
		mix(&h, fl.all)
		fl.all = 0
		mix(&h, transmute(u64)fl)
	}
	fmt.println("wide", wd.a, wd.b, wd.c, fl.all, h)

	b3: Bytes3
	for i in 0 ..< 20 {
		v := seed * u64(i + 7)
		b3.a = u8(v)
		b3.b = u16(v >> 5)
		b3.c = i8(v >> 17)
		mix(&h, u64(b3.a))
		mix(&h, u64(b3.b))
		mix(&h, u64(b3.c))
		raw := transmute([3]u8)b3
		mix(&h, u64(raw[0]) | u64(raw[1]) << 8 | u64(raw[2]) << 16)
	}
	fmt.println("bytes3", b3.a, b3.b, b3.c, h)

	b16: Bytes16
	for i in 0 ..< 20 {
		v := seed * u64(i + 11)
		b16.a = v
		b16.b = ~v
		b16.c = i8(v >> 9)
		mix(&h, b16.a)
		mix(&h, b16.b)
		mix(&h, u64(b16.c))
		raw := transmute([2]u64)b16
		mix(&h, raw[0] ~ raw[1])
	}
	fmt.println("bytes16", b16.a, b16.b, b16.c, h)

	bg: Big
	for i in 0 ..< 20 {
		v := seed * u64(i + 13)
		bg.a = u32(v)
		bg.b = i64(v >> 2)
		bg.c = v >> 4
		mix(&h, u64(bg.a))
		mix(&h, u64(bg.b))
		mix(&h, bg.c)
		raw := transmute(u128)bg
		mix(&h, u64(raw) ~ u64(raw >> 64))
	}
	fmt.println("big", bg.a, bg.b, bg.c, h)

	en: Endian
	for i in 0 ..< 20 {
		v := seed * u64(i + 17)
		en.a = u16be(v)
		en.b = i16be(v >> 12)
		en.c = u32be(v >> 21)
		mix(&h, u64(en.a))
		mix(&h, u64(en.b))
		mix(&h, u64(en.c))
		mix(&h, u64(transmute(u32)en))
	}
	fmt.println("endian", en.a, en.b, en.c, h)

	le: Little
	for i in 0 ..< 20 {
		v := seed * u64(i + 19)
		le.a = u16le(v)
		le.b = i16le(v >> 12)
		le.c = u32le(v >> 21)
		mix(&h, u64(le.a))
		mix(&h, u64(le.b))
		mix(&h, u64(le.c))
		mix(&h, u64(transmute(u32)le))
	}
	fmt.println("little", le.a, le.b, le.c, h)

	ptrs := [2]^Meta{&ms[0], &ms[1]}
	for i in 0 ..< 10 {
		p := ptrs[i & 1]
		p.rank += 1
		p.index ~= u32(i) << 20
		p.must_spill = !p.must_spill
		mix(&h, u64(p.rank) | u64(p.index) << 8 | u64(p.must_spill) << 40)
	}
	fmt.println("ptrs", h)
}
