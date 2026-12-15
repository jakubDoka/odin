package checker

import "core:slice"
import "core:strings"

filename_without_directory :: proc(s: string) -> string {
	last_separator := max(
		strings.last_index_byte(s, '/'),
		strings.last_index_byte(s, '\\'),
	)
	return s[last_separator + 1:]
}

overlay_path_eq :: proc(a, b: string) -> bool {
	when ODIN_OS == .Windows {
		if len(a) != len(b) {
			return false
		}
		for i in 0 ..< len(a) {
			if ascii_lower(a[i]) != ascii_lower(b[i]) {
				return false
			}
		}
		return true

		ascii_lower :: proc(b: byte) -> byte {
			return b + ('a' - 'A') if 'A' <= b && b <= 'Z' else b
		}
	} else {
		return a == b
	}
}

is_in_doc_writer :: proc() -> bool {
	return false
}

gb_sort :: proc(
	base: rawptr,
	count, size: int,
	cmp: proc(a, b: rawptr) -> i32,
) {
	if count <= 1 || size == 0 {
		return
	}
	assert(size > 0)
	sort_range(([^]byte)(base), 0, count * size, size, cmp)

	// The writer picks representatives after sorting equal keys. Keep the
	// pinned gb_sort pivot, partition, and insertion cutoff for that ordering.
	sort_range :: proc(
		data: [^]byte,
		first, limit, size: int,
		cmp: proc(a, b: rawptr) -> i32,
	) {
		first, limit := first, limit
		for limit - first > 8 * size {
			i, j := first + size, limit - size
			middle := first + ((limit - first) / size / 2) * size
			slice.ptr_swap_non_overlapping(&data[middle], &data[first], size)
			if cmp(&data[i], &data[j]) > 0 {
				slice.ptr_swap_non_overlapping(&data[i], &data[j], size)
			}
			if cmp(&data[first], &data[j]) > 0 {
				slice.ptr_swap_non_overlapping(&data[first], &data[j], size)
			}
			if cmp(&data[i], &data[first]) > 0 {
				slice.ptr_swap_non_overlapping(&data[i], &data[first], size)
			}

			for {
				for i += size; cmp(&data[i], &data[first]) < 0; i += size {}
				for j -= size; cmp(&data[j], &data[first]) > 0; j -= size {}
				if i > j {
					break
				}
				slice.ptr_swap_non_overlapping(&data[i], &data[j], size)
			}
			slice.ptr_swap_non_overlapping(&data[first], &data[j], size)

			if j - first > limit - i {
				sort_range(data, i, limit, size, cmp)
				limit = j
			} else {
				sort_range(data, first, j, size, cmp)
				first = i
			}
		}

		for i := first + size; i < limit; i += size {
			for j := i - size; cmp(&data[j], &data[j + size]) > 0; j -= size {
				slice.ptr_swap_non_overlapping(&data[j], &data[j + size], size)
				if j == first {
					break
				}
			}
		}
	}
}

gb_radix_sort_u64 :: proc(items, temp: [^]u64, count: int) {
	slice.sort(items[:count])
}
