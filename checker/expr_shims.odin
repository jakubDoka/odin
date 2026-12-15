package checker

import "core:hash"
import "core:strings"

obfuscate_string :: proc(s, prefix: string) -> string {
	if len(s) == 0 {return s}
	h := hash.fnv64a(transmute([]u8)s)
	res := gb_string_make(permanent_allocator(), prefix)
	res = gb_string_append_fmt(res, "x%x", h)
	return strings.to_string(res)
}

obfuscate_i32 :: proc(i: i32) -> i32 {
	i := i
	x := transmute(i32)u32(hash.fnv64a((cast([^]u8)&i)[:size_of(i)]))
	if x < 0 {x = transmute(i32)(u32(1) - transmute(u32)x)}
	return x
}

last_path_element :: proc(path: string) -> string {
	count := 0
	for length := len(path);
	    length > 0 && path[length - 1] != '/';
	    length -= 1 {count += 1}
	if count > 0 {return path[len(path) - count:]}
	return ""
}
