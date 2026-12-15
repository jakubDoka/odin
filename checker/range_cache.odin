package checker

// Integers only
RangeValue :: struct {
	lo: i64,
	hi: i64,
}

RangeCache :: struct {
	ranges: [dynamic]RangeValue,
}

range_cache_make :: proc(a: Allocator) -> RangeCache {
	cache: RangeCache
	cache.ranges = make([dynamic]RangeValue, 0, 0, a)
	return cache
}

range_cache_destroy :: proc(c: ^RangeCache) {
	delete(c.ranges)
}

range_cache_add_index :: proc(c: ^RangeCache, index: i64) -> bool {
	for i in 0 ..< len(c.ranges) {
		v := c.ranges[i]
		if v.lo <= index && index <= v.hi {
			return false
		}
	}
	v := RangeValue{index, index}
	append(&c.ranges, v)
	return true
}

range_cache_add_range :: proc(c: ^RangeCache, lo: i64, hi: i64) -> bool {
	assert(lo <= hi)
	for i in 0 ..< len(c.ranges) {
		v := c.ranges[i]
		if hi < v.lo {
			continue
		}
		if lo > v.hi {
			continue
		}

		if v.hi < hi {
			v.hi = hi
		}
		if lo < v.lo {
			v.lo = lo
		}
		c.ranges[i] = v
		return false
	}
	v := RangeValue{lo, hi}
	append(&c.ranges, v)
	return true
}

// gb_internal bool range_cache_index_exists(RangeCache *c, i64 index) {
// 	for_array(i, c->ranges) {
// 		RangeValue v = c->ranges[i];
// 		if (v.lo <= index && index <= v.hi) {
// 			return true;
// 		}
// 	}
// 	return false;
// }
