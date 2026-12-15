package checker

is_power_of_two :: proc(x: i64) -> bool {
	if x <= 0 {
		return false
	}
	return (x & (x - 1)) == 0
}

is_power_of_two_u64 :: proc(x: u64) -> bool {
	if x == 0 {
		return false
	}
	return (x & (x - 1)) == 0
}

align_formula :: proc(size, align: i64) -> i64 {
	result := size + align - 1
	return result - i64(u64(result) % u64(align))
}

next_pow2 :: proc(n: i64) -> i64 {
	if n <= 0 {return 0}
	n := n - 1
	n |= n >> 1
	n |= n >> 2
	n |= n >> 4
	n |= n >> 8
	n |= n >> 16
	n |= n >> 32
	n += 1
	return n
}
