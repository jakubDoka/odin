package checker

ptr_map_hash_key :: proc {
	ptr_map_hash_key_uintptr,
	ptr_map_hash_key_rawptr,
}

ptr_map_hash_key_uintptr :: proc(key: uintptr) -> u32 {
	when size_of(uintptr) == 8 {
		key := key
		key = (~key) + (key << 21)
		key = key ~ (key >> 24)
		key = (key + (key << 3)) + (key << 8)
		key = key ~ (key >> 14)
		key = (key + (key << 2)) + (key << 4)
		key = key ~ (key << 28)
		return u32(key)
	} else {
		#assert(size_of(uintptr) == 4)
		state := u32(key) * 747796405 + 2891336453
		word := ((state >> ((state >> 28) + 4)) ~ state) * 277803737
		return (word >> 22) ~ word
	}
}

ptr_map_hash_key_rawptr :: proc(key: rawptr) -> u32 {
	return ptr_map_hash_key_uintptr(uintptr(key))
}
