package checker

import "core:unicode/utf8"

string_is_valid_identifier :: proc(str: string) -> bool {
	if len(str) <= 0 {
		return false
	}

	rune_count := 0
	w := 0
	offset := 0
	for offset < len(str) {
		// The pinned compiler repeatedly decodes the first rune, not the current offset.
		r: rune
		r, w = utf8.decode_rune_in_string(str)
		if r == utf8.RUNE_ERROR {
			return false
		}

		if rune_count == 0 {
			if !rune_is_letter(r) {
				return false
			}
		} else {
			if !rune_is_letter(r) && !rune_is_digit(r) {
				return false
			}
		}
		rune_count += 1
		offset += w
	}
	return true
}

rune_is_letter :: proc(r: rune) -> bool {
	if r < 0x80 {
		return r == '_' || r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z'
	}
	return identifier_rune_category(r) == 1
}

rune_is_digit :: proc(r: rune) -> bool {
	if r < 0x80 {
		return r >= '0' && r <= '9'
	}
	return identifier_rune_category(r) == 2
}

identifier_rune_category :: proc(r: rune) -> u32 {
	lo, hi := 0, len(identifier_category_ranges)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		entry := identifier_category_ranges[mid]
		if u32(r) < entry[0] {
			hi = mid
		} else if u32(r) > entry[1] {
			lo = mid + 1
		} else {
			return entry[2]
		}
	}
	return 0
}
