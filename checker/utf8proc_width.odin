package checker

utf8proc_charwidth :: proc(r: rune) -> i32 {
	if r < 0 || r >= 0x11_0000 {
		return utf8proc_default_width
	}

	lo, hi := 0, len(utf8proc_width_changes)
	for lo + 1 < hi {
		mid := lo + (hi - lo) / 2
		if utf8proc_width_changes[mid] >> 2 <= u32(r) {
			lo = mid
		} else {
			hi = mid
		}
	}
	return i32(utf8proc_width_changes[lo] & 0b11)
}
