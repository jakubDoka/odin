package checker

import "core:strings"
import "core:unicode/utf16"
import "core:unicode/utf8"

make_string16 :: proc(text: [^]u16, len: int) -> String16 {
	return {text = text, len = len}
}

string_contains_char :: proc(s: string, c: u8) -> bool {
	return strings.index_byte(s, c) >= 0
}

string16_to_string :: proc(a: Allocator, s: String16) -> string {
	if s.len < 1 {
		return ""
	}

	units := s.text[:s.len]
	str := transmute(string16)units
	len := 0
	for i := 0; i < s.len; {
		r, width := utf16.decode_rune_in_string(str[i:])
		if r == utf16.REPLACEMENT_CHAR {
			// The Unix conversion also rejects a literal U+FFFD.
			when ODIN_OS == .Windows {
				if units[i] != u16(utf16.REPLACEMENT_CHAR) {
					return ""
				}
			} else {
				return ""
			}
		}
		i += width
		len += utf8.rune_size(r)
	}
	len += 1 // NOTE(bill): It needs an extra 1 for some reason

	text, err := make([]u8, len + 1, a)
	assert(err == .None)
	len1 := utf16.decode_to_utf8(text[:len], units)
	assert(len1 == len - 1)
	text[len] = 0

	return string(text[:len - 1])
}

@(private = "file")
is_printable :: proc(r: rune) -> bool {
	if r <= 0xff {
		if 0x20 <= r && r <= 0x7e {
			return true
		}
		if 0xa1 <= r && r <= 0xff {
			return r != 0xad
		}
		return false
	}
	return false
}

@(private = "file")
lower_hex := "0123456789abcdef"

quote_to_ascii_string :: proc(
	a: Allocator,
	str: string,
	quote: u8 = '"',
) -> string {
	buf, err := make([dynamic]u8, 0, len(str), a)
	assert(err == .None)
	append(&buf, quote)
	for s := str; len(s) > 0; {
		r := rune(s[0])
		width := 1
		if r >= 0x80 {
			r, width = utf8.decode_rune(s)
		}
		b := s[0]
		s = s[width:]
		if width == 1 && r == utf8.RUNE_ERROR {
			append(&buf, u8('\\'), u8('x'), lower_hex[b >> 4], lower_hex[b & 0xf])
			continue
		}

		if r == rune(quote) || r == '\\' {
			append(&buf, u8('\\'), u8(r))
			continue
		}
		if r < 0x80 && is_printable(r) {
			append(&buf, u8(r))
			continue
		}
		switch r {
		case '\a', '\b', '\f', '\n', '\r', '\t', '\v':
			// The compiler emits both escapes for C0 controls.
			fallthrough
		case:
			if r < ' ' {
				b := u8(r)
				append(&buf, u8('\\'), u8('x'), lower_hex[b >> 4], lower_hex[b & 0xf])
			}
			if r > utf8.MAX_RUNE {
				r = 0xfffd
			}
			if r < 0x10000 {
				append(&buf, '\\', 'u')
				for i := 12; i >= 0; i -= 4 {
					append(&buf, lower_hex[(r >> uint(i)) & 0xf])
				}
			} else {
				append(&buf, '\\', 'U')
				for i := 28; i >= 0; i -= 4 {
					append(&buf, lower_hex[(r >> uint(i)) & 0xf])
				}
			}
		}
	}

	append(&buf, quote)
	return string(buf[:])
}

quote_to_ascii_string16 :: proc(
	a: Allocator,
	str: String16,
	quote: u8 = '"',
) -> string {
	_surr1 :: 0xd800
	_surr2 :: 0xdc00
	s := str.text[:str.len]
	buf, err := make([dynamic]u8, 0, len(s) * 2, a)
	assert(err == .None)
	append(&buf, quote)
	for len(s) > 0 {
		r := rune(s[0])
		width := 1
		if _surr1 <= r && r < _surr2 {
			if len(s) > 1 {
				r = utf16.decode_surrogate_pair(rune(s[0]), rune(s[1]))
				if r != utf16.REPLACEMENT_CHAR {
					width = 2
				}
			} else {
				r = utf16.REPLACEMENT_CHAR
			}
		}
		u := s[0]
		s = s[width:]
		if width == 1 && r == utf16.REPLACEMENT_CHAR {
			append(&buf, '\\', 'u')
			for i := 12; i >= 0; i -= 4 {
				append(&buf, lower_hex[(u >> uint(i)) & 0xf])
			}
			continue
		}

		if r == rune(quote) || r == '\\' {
			append(&buf, '\\', u8(r))
			continue
		}
		if r < 0x80 && is_printable(r) {
			append(&buf, u8(r))
			continue
		}
		switch r {
		case '\a', '\b', '\f', '\n', '\r', '\t', '\v':
			fallthrough
		case:
			if r < ' ' {
				b := u8(r)
				append(&buf, '\\', 'x', lower_hex[b >> 4], lower_hex[b & 0xf])
			}
			if r > utf8.MAX_RUNE {
				r = 0xfffd
			}
			if r < 0x10000 {
				append(&buf, '\\', 'u')
				for i := 12; i >= 0; i -= 4 {
					append(&buf, lower_hex[(r >> uint(i)) & 0xf])
				}
			} else {
				append(&buf, '\\', 'U')
				for i := 28; i >= 0; i -= 4 {
					append(&buf, lower_hex[(r >> uint(i)) & 0xf])
				}
			}
		}
	}

	append(&buf, quote)
	return string(buf[:])
}

quote_to_ascii :: proc {
	quote_to_ascii_string,
	quote_to_ascii_string16,
}

digit_value :: proc(r: rune) -> i32 {
	switch r {
	case '0' ..= '9':
		return i32(r - '0')
	case 'a' ..= 'f':
		return i32(r - 'a' + 10)
	case 'A' ..= 'F':
		return i32(r - 'A' + 10)
	}
	return 16 // NOTE(bill): Larger than highest possible
}

@(private = "file")
u64_digit_value :: proc(r: rune) -> u64 {
	return u64(digit_value(r))
}

u64_from_string :: proc(string: string) -> u64 {
	base: u64 = 10
	has_prefix := false
	if len(string) > 2 && string[0] == '0' {
		has_prefix = true
		switch string[1] {
		case 'b':
			base = 2
		case 'o':
			base = 8
		case 'd':
			base = 10
		case 'z':
			base = 12
		case 'x', 'h':
			base = 16
		case:
			has_prefix = false
		}
	}

	text := transmute([]u8)string
	if has_prefix {
		text = text[2:]
	}

	result: u64 = 0
	for byte in text {
		r := rune(byte)
		if r == '_' {
			continue
		}
		v := u64_digit_value(r)
		if v >= base {
			break
		}
		result *= base
		result += v
	}
	return result
}
