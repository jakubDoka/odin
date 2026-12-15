package checker

import "core:strings"
import "core:unicode/utf8"

unquote_char :: proc(
	s: string,
	quote: u8,
	rune_: ^rune,
	multiple_bytes: ^bool,
	tail_string: ^string,
) -> bool {
	if s[0] == quote && (quote == '\'' || quote == '"') {
		return false
	} else if s[0] >= 0x80 {
		r, size := utf8.decode_rune_in_string(s)
		rune_^ = r
		if multiple_bytes != nil {multiple_bytes^ = true}
		if tail_string != nil {tail_string^ = s[size:]}
		return true
	} else if s[0] != '\\' {
		rune_^ = rune(s[0])
		if tail_string != nil {tail_string^ = s[1:]}
		return true
	}
	if len(s) <= 1 {return false}
	c := s[1]
	s := s[2:]
	switch c {
	case 'a':
		rune_^ = '\a'
	case 'b':
		rune_^ = '\b'
	case 'e':
		rune_^ = 0x1b
	case 'f':
		rune_^ = '\f'
	case 'n':
		rune_^ = '\n'
	case 'r':
		rune_^ = '\r'
	case 't':
		rune_^ = '\t'
	case 'v':
		rune_^ = '\v'
	case '\\':
		rune_^ = '\\'
	case '\'', '"':
		rune_^ = rune(c)
	case '0', '1', '2', '3', '4', '5', '6', '7':
		r := i32(c - '0')
		if len(s) < 2 {return false}
		for i in 0 ..< 2 {
			ch := s[i]
			d := ch >= '0' && ch <= '9' ? i32(ch) - '0' : i32(transmute(i8)ch) - 'W'
			if d < 0 || d > 7 {return false}
			r = (r << 3) | d
		}
		s = s[2:]
		if r > 0xff {return false}
		rune_^ = rune(r)
	case 'x', 'u', 'U':
		r: u32
		count := 0
		switch c {
		case 'x':
			count = 2
		case 'u':
			count = 4
		case 'U':
			count = 8
		}
		if len(s) < count {return false}
		for i in 0 ..< count {
			ch := s[i]
			d: i32 = -1
			if ch >= '0' && ch <= '9' {
				d = i32(ch - '0')
			} else if ch >= 'a' && ch <= 'f' {
				d = i32(ch - 'a') + 10
			} else if ch >= 'A' && ch <= 'F' {
				d = i32(ch - 'A') + 10
			}
			if d < 0 {return false}
			r = (r << 4) | u32(d)
		}
		s = s[count:]
		if c == 'x' {
			rune_^ = rune(r)
			break
		}
		// Rune is signed in the pinned compiler; its 32-bit shift can produce a negative value.
		signed_r := transmute(i32)r
		if signed_r > 0x10ffff {return false}
		rune_^ = rune(signed_r)
		if multiple_bytes != nil {multiple_bytes^ = true}
	case:
		return false
	}
	if tail_string != nil {tail_string^ = s}
	return true
}

strip_carriage_return :: proc(a: Allocator, s: string) -> string {
	buf := make([]u8, len(s), a)
	i := 0
	for j in 0 ..< len(s) {
		c := s[j]
		if c != '\r' {
			buf[i] = c
			i += 1
		}
	}
	return string(buf[:i])
}

// 0 == failure
// 1 == original memory
// 2 == new allocation
unquote_string :: proc(
	a: Allocator,
	s_: ^string,
	quote: u8 = 0,
	has_carriage_return: bool = false,
) -> i32 {
	s := s_^
	n := len(s)
	quote := quote
	if quote == 0 {
		if n < 2 {return 0}
		quote = s[0]
		if quote != s[n - 1] {return 0}
		s = s[1:n - 1]
	}
	if quote == '`' {
		if strings.contains_rune(s, '`') {return 0}
		if has_carriage_return {
			s_^ = strip_carriage_return(a, s)
			return 2
		}
		s_^ = s
		return 1
	}
	if quote != '"' && quote != '\'' {return 0}
	if strings.contains_rune(s, '\n') {return 0}
	if !strings.contains_rune(s, '\\') &&
	   !strings.contains_rune(s, rune(quote)) {
		if quote == '"' {
			s_^ = s
			return 1
		} else if quote == '\'' {
			r, size := utf8.decode_rune_in_string(s)
			if size == len(s) && (r != -1 || size != 1) {
				s_^ = s
				return 1
			}
		}
	}
	buf := make([]u8, 3 * len(s) / 2, a)
	offset := 0
	for len(s) > 0 {
		tail_string: string
		r: rune
		multiple_bytes := false
		success := unquote_char(s, quote, &r, &multiple_bytes, &tail_string)
		if !success {
			delete(buf, a)
			return 0
		}
		s = tail_string
		if r < 0x80 || !multiple_bytes {
			buf[offset] = u8(r)
			offset += 1
		} else {
			rune_temp, size := utf8.encode_rune(r)
			copy(buf[offset:], rune_temp[:size])
			offset += size
		}
		if quote == '\'' && len(s) != 0 {
			delete(buf, a)
			return 0
		}
	}
	s_^ = string(buf[:offset])
	return 2
}
