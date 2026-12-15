package checker

import "core:unicode/utf8"

string_to_string16 :: proc(a: Allocator, s: string) -> String16 {
	if len(s) < 1 {return {}}
	count := 0
	for i := 0; i < len(s); {
		r, width := utf8.decode_rune(s[i:])
		if r == utf8.RUNE_ERROR {return {}}
		i += width
		count += r < 0x10000 ? 1 : 2
	}
	text, err := make([]u16, count + 1, a)
	assert(err == .None)
	j := 0
	for i := 0; i < len(s); {
		r, width := utf8.decode_rune(s[i:])
		i += width
		if r < 0x10000 {
			text[j] = u16(r)
			j += 1
		} else {
			r -= 0x10000
			text[j] = u16(0xd800 + (r >> 10))
			text[j + 1] = u16(0xdc00 + (r & 0x3ff))
			j += 2
		}
	}
	return {raw_data(text), count}
}

gb_utf8_strnlen :: proc(s: string) -> int {
	count := 0
	i := 0
	for i < len(s) && s[i] != 0 {
		c := s[i]
		inc := 0
		if c < 0x80 {inc = 1
		} else if c & 0xe0 == 0xc0 {inc = 2
		} else if c & 0xf0 == 0xe0 {inc = 3
		} else if c & 0xf8 == 0xf0 {inc = 4
		} else {return -1}
		i += inc
		count += 1
	}
	return count
}
