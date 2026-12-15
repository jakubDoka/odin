package checker

import "core:strings"
import "core:sys/posix"

path_last_element_spelled :: proc(s: string) -> string {
	s := s
	for len(s) > 1 && path_is_separator_spelled(s[len(s) - 1]) {
		when ODIN_OS == .Windows {
			if len(s) == 3 && s[1] == ':' {break}
		}
		s = s[:len(s) - 1]
	}
	i := len(s)
	for i > 0 && !path_is_separator_spelled(s[i - 1]) {
		when ODIN_OS == .Windows {
			if i == 2 && s[1] == ':' {break}
		}
		i -= 1
	}
	return s[i:]
}

path_is_separator_spelled :: proc(c: u8) -> bool {
	when ODIN_OS == .Windows {
		return c == '/' || c == '\\'
	} else {
		return c == '/'
	}
}

path_to_full_path :: proc(a: Allocator, path: string) -> string {
	ok: bool
	result := path_to_fullpath(a, path, &ok)
	if ok || (len(path) > 0 && path[0] == '/') {return result}
	delete(result, a)
	buf: [4096]u8
	cwd := posix.getcwd(raw_data(buf[:]), len(buf))
	if cwd == nil {return ""}
	return strings.concatenate({string(cwd), "/", path}, a)
}

path_extension :: proc(str: string) -> string {
	i := len(str)
	for i > 0 {
		i -= 1
		if str[i] == '/' || str[i] == '\\' {break}
		if str[i] == '.' {return str[i:]}
	}
	return ""
}
