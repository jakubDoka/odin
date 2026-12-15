package checker

levenstein_distance_case_insensitive :: proc(a, b: string) -> int {
	w := len(b) + 1
	h := len(a) + 1
	matrix_ := make([]int, w * h, temporary_allocator())
	defer delete(matrix_, temporary_allocator())
	for i in 0 ..= len(a) {
		matrix_[i * w] = i
	}
	for i in 0 ..= len(b) {
		matrix_[i] = i
	}
	for i in 1 ..= len(a) {
		a_c := lower(a[i - 1])
		for j in 1 ..= len(b) {
			b_c := lower(b[j - 1])
			if a_c == b_c {
				matrix_[i * w + j] = matrix_[(i - 1) * w + j - 1]
			} else {
				remove := matrix_[(i - 1) * w + j] + 1
				insert := matrix_[i * w + j - 1] + 1
				substitute := matrix_[(i - 1) * w + j - 1] + 1
				minimum := remove
				if insert < minimum {
					minimum = insert
				}
				if substitute < minimum {
					minimum = substitute
				}
				// Damerau-Levenshtein (transposition extension)
				// NOTE: this is the "optimal string alignment" variant, which is what this
				// matrix supports; the transposition discount only applies when the two
				// characters are actually swapped.
				if i > 1 && j > 1 && a_c == lower(b[j - 2]) && b_c == lower(a[i - 2]) {
					transpose := matrix_[(i - 2) * w + j - 2] + 1
					if transpose < minimum {
						minimum = transpose
					}
				}
				matrix_[i * w + j] = minimum
			}
		}
	}
	return matrix_[len(a) * w + len(b)]

	lower :: proc(c: byte) -> byte {
		return c + ('a' - 'A') if 'A' <= c && c <= 'Z' else c
	}
}

MAX_SMALLEST_DID_YOU_MEAN_DISTANCE :: 2

did_you_mean_make :: proc(
	allocator: Allocator,
	cap: int,
	key: string,
) -> DidYouMeanAnswers {
	d: DidYouMeanAnswers
	d.distances = make([dynamic]DistanceAndTarget, 0, cap, allocator)
	d.key = key
	return d
}

did_you_mean_destroy :: proc(d: ^DidYouMeanAnswers) {
	delete(d.distances)
}

did_you_mean_append :: proc(d: ^DidYouMeanAnswers, target: string) {
	if len(target) == 0 || target == "_" {
		return
	}
	dat: DistanceAndTarget
	dat.target = target
	dat.distance = levenstein_distance_case_insensitive(d.key, target)
	append(&d.distances, dat)
}

did_you_mean_results :: proc(d: ^DidYouMeanAnswers) -> []DistanceAndTarget {
	gb_sort(
		raw_data(d.distances),
		len(d.distances),
		size_of(DistanceAndTarget),
		distance_cmp,
	)
	count := 0
	for i in 0 ..< len(d.distances) {
		distance := d.distances[i].distance
		if distance > MAX_SMALLEST_DID_YOU_MEAN_DISTANCE {
			break
		}
		count += 1
	}
	return d.distances[:count]

	distance_cmp :: proc(a, b: rawptr) -> i32 {
		x := (^DistanceAndTarget)(a).distance
		y := (^DistanceAndTarget)(b).distance
		return -1 if x < y else i32(x > y)
	}
}
