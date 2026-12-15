package checker

signed_integer_mins := [9]i64 {
	0,
	-128,
	-32768,
	0,
	-2147483648,
	0,
	0,
	0,
	min(i64),
}
signed_integer_maxs := [9]i64{0, 127, 32767, 0, 2147483647, 0, 0, 0, max(i64)}
unsigned_integer_maxs := [9]u64 {
	0,
	255,
	65535,
	0,
	4294967295,
	0,
	0,
	0,
	max(u64),
}

f32_to_f16 :: proc(value: f32) -> u16 {
	i := transmute(u32)value
	s := (i >> 16) & 0x00008000
	e := i32((i >> 23) & 0xff) - (127 - 15)
	m := i & 0x007fffff

	if e <= 0 {
		if e < -10 do return u16(s)
		m = (m | 0x00800000) >> uint(1 - e)
		if m & 0x00001000 != 0 {
			m += 0x00002000
		}
		return u16(s | (m >> 13))
	} else if e == 0xff - (127 - 15) {
		if m == 0 {
			return u16(s | 0x7c00) /* NOTE(bill): infinity */
		} else {
			/* NOTE(bill): NAN */
			m >>= 13
			return u16(s | 0x7c00 | m | u32(m == 0))
		}
	} else {
		if m & 0x00001000 != 0 {
			m += 0x00002000
			if m & 0x00800000 != 0 {
				m = 0
				e += 1
			}
		}
		if e > 30 {
			f: f32 = 1e12
			for j := 0; j < 10; j += 1 {
				f *= f /* NOTE(bill): Cause overflow */
			}
			return u16(s | 0x7c00)
		}
		return u16(s | (u32(e) << 10) | (m >> 13))
	}
}

f16_to_f32 :: proc(value: u16) -> f32 {
	magic := transmute(f32)(u32(254 - 15) << 23)
	inf_or_nan := transmute(f32)(u32(127 + 16) << 23)
	u := (u32(value) & 0x7fff) << 13
	f := transmute(f32)u
	f *= magic
	u = transmute(u32)f
	if f >= inf_or_nan {
		u |= 255 << 23
	}
	u |= (u32(value) & 0x8000) << 16
	return transmute(f32)u
}
