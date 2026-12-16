package checker

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:unicode/utf8"

// The backend scopes context.allocator to per-procedure arenas, so permanent
// data such as cached type offsets must not follow it.
global_permanent_allocator: Allocator

permanent_allocator :: proc() -> Allocator {
	if global_permanent_allocator.procedure == nil do return heap_allocator()
	return global_permanent_allocator
}
temporary_allocator :: proc() -> Allocator {return context.temp_allocator}
heap_allocator :: runtime.heap_allocator

permanent_alloc_item :: proc($T: typeid) -> ^T {
	p, err := new(T, permanent_allocator())
	shim_alloc_assert(err)
	return p
}

permanent_alloc_array :: proc($T: typeid, count: int) -> [^]T {
	s, err := make([]T, count, permanent_allocator())
	shim_alloc_assert(err)
	return raw_data(s)
}

permanent_slice_make :: proc($T: typeid, count: int) -> []T {
	p := permanent_alloc_array(T, count)
	return p[:count]
}

temporary_alloc_item :: proc($T: typeid) -> ^T {
	p, err := new(T, temporary_allocator())
	shim_alloc_assert(err)
	return p
}

temporary_alloc_array :: proc($T: typeid, count: int) -> [^]T {
	s, err := make([]T, count, temporary_allocator())
	shim_alloc_assert(err)
	return raw_data(s)
}

temporary_slice_make :: proc($T: typeid, count: int) -> []T {
	p := temporary_alloc_array(T, count)
	return p[:count]
}

@(private)
shim_alloc_assert :: proc(err: mem.Allocator_Error, loc := #caller_location) {
	assert(err == nil, "checker shim allocation failed", loc)
}

MapIndex :: u32
MAP_SENTINEL :: max(MapIndex)

map_init :: proc(h: ^PtrMap($K, $V), capacity := 16) {
	map_reserve(h, capacity)
}

map_destroy :: proc(h: ^PtrMap($K, $V)) {
	delete(h.indices)
	delete(h.entries)
	h^ = {}
}

map_reserve :: proc(h: ^PtrMap($K, $V), capacity: int) {
	if h.indices == nil {
		m, err := make(map[K]int, capacity, heap_allocator())
		shim_alloc_assert(err)
		h.indices = m
	} else {
		shim_alloc_assert(reserve(&h.indices, capacity))
	}
	if h.entries.allocator.procedure == nil {
		h.entries.allocator = heap_allocator()
	}
	shim_alloc_assert(reserve(&h.entries, capacity))
}

map_get :: proc {
	map_get_ordered,
	map_get_canonical,
}

map_get_ordered :: proc(h: ^PtrMap($K, $V), key: K) -> ^V {
	index, found := h.indices[key]
	if !found {
		return nil
	}
	return &h.entries[index].value
}

map_try_get :: proc(h: ^PtrMap($K, $V), key: K, found_index: ^MapIndex) -> ^V {
	index, found := h.indices[key]
	if found_index != nil {
		found_index^ = MapIndex(index) if found else MAP_SENTINEL
	}
	if !found {
		return nil
	}
	return &h.entries[index].value
}

map_set_internal_from_try_get :: proc(
	h: ^PtrMap($K, $V),
	key: K,
	value: V,
	found_index: MapIndex,
) {
	if found_index != MAP_SENTINEL {
		assert(h.entries[found_index].key == key)
		h.entries[found_index].value = value
	} else {
		map_set_ordered(h, key, value)
	}
}

map_must_get :: proc {
	map_must_get_ordered,
	map_must_get_canonical,
}

map_must_get_ordered :: proc(h: ^PtrMap($K, $V), key: K) -> ^V {
	p := map_get_ordered(h, key)
	assert(p != nil)
	return p
}

map_set :: proc {
	map_set_ordered,
	map_set_canonical,
}

map_set_ordered :: proc(h: ^PtrMap($K, $V), key: K, value: V) {
	p := map_get_ordered(h, key)
	if p != nil {
		p^ = value
		return
	}
	if h.indices == nil {
		map_init(h)
	}
	index := len(h.entries)
	_, err := append(&h.entries, PtrMapEntry(K, V){key, value})
	shim_alloc_assert(err)
	shim_map_insert(&h.indices, key, index)
}

// returns true if it previously existed
map_set_if_not_previously_exists :: proc(
	h: ^PtrMap($K, $V),
	key: K,
	value: V,
) -> bool {
	if map_get_ordered(h, key) != nil {
		return true
	}
	map_set_ordered(h, key, value)
	return false
}

map_remove :: proc(h: ^PtrMap($K, $V), key: K) {
	index, found := h.indices[key]
	if !found {
		return
	}
	delete_key(&h.indices, key)
	ordered_remove(&h.entries, index)
	for i in index ..< len(h.entries) {
		h.indices[h.entries[i].key] = i
	}
}

map_clear :: proc(h: ^PtrMap($K, $V)) {
	clear(&h.indices)
	clear(&h.entries)
}

multi_map_find_first :: proc(
	h: ^MultiMap($K, $V),
	key: K,
) -> ^MultiMapEntry(K, V) {
	index := h.first[key]
	return &h.entries[index - 1] if index != 0 else nil
}

multi_map_find_next :: proc(
	h: ^MultiMap($K, $V),
	e: ^MultiMapEntry(K, V),
) -> ^MultiMapEntry(K, V) {
	return &h.entries[e.next - 1] if e.next != 0 else nil
}

multi_map_count :: proc(h: ^MultiMap($K, $V), key: K) -> int {
	count := 0
	for e := multi_map_find_first(h, key);
	    e != nil;
	    e = multi_map_find_next(h, e) {
		count += 1
	}
	return count
}

multi_map_get_all :: proc(h: ^MultiMap($K, $V), key: K, items: [^]V) {
	i := 0
	for e := multi_map_find_first(h, key);
	    e != nil;
	    e = multi_map_find_next(h, e) {
		items[i] = e.value
		i += 1
	}
}

multi_map_insert :: proc(h: ^MultiMap($K, $V), key: K, value: V) {
	if h.first == nil {
		multi_map_init(h)
	}
	head := h.first[key]
	_, err := append(&h.entries, MultiMapEntry(K, V){key = key, value = value})
	shim_alloc_assert(err)
	index := len(h.entries)
	if head == 0 {
		shim_map_insert(&h.first, key, index)
		return
	}
	tail := head
	for h.entries[tail - 1].next != 0 {
		tail = h.entries[tail - 1].next
	}
	h.entries[tail - 1].next = index
}

multi_map_remove_all :: proc(h: ^MultiMap($K, $V), key: K) {
	if _, found := h.first[key]; !found {
		return
	}
	clear(&h.first)
	count := 0
	for e in h.entries {
		if e.key == key {
			continue
		}
		h.entries[count] = e
		count += 1
	}
	shim_alloc_assert(resize(&h.entries, count))

	for i := count - 1; i >= 0; i -= 1 {
		e := &h.entries[i]
		e.next = h.first[e.key]
		shim_map_insert(&h.first, e.key, i + 1)
	}
}

multi_map_init :: proc(h: ^MultiMap($K, $V), capacity := 16) {
	assert(h.first == nil)
	indices, map_err := make(map[K]int, capacity, heap_allocator())
	shim_alloc_assert(map_err)
	entries, array_err := make(
		[dynamic]MultiMapEntry(K, V),
		0,
		capacity,
		heap_allocator(),
	)
	shim_alloc_assert(array_err)
	h.first, h.entries = indices, entries
}

multi_map_destroy :: proc(h: ^MultiMap($K, $V)) {
	delete(h.first)
	delete(h.entries)
	h^ = {}
}

multi_map_clear :: proc(h: ^MultiMap($K, $V)) {
	clear(&h.first)
	clear(&h.entries)
}

type_set_exists :: proc {
	type_set_exists_Type,
	type_set_exists_TypeInfoPair,
}
type_set_update :: proc {
	type_set_update_Type,
	type_set_update_TypeInfoPair,
}
type_set_update_with_mutex :: proc {
	type_set_update_with_mutex_Type,
	type_set_update_with_mutex_TypeInfoPair,
}
type_set_add :: proc {
	type_set_add_Type,
	type_set_add_TypeInfoPair,
}

ptr_set_init :: proc(
	s: ^PtrSet($T),
	capacity := 16,
	allocator := context.allocator,
) {
	assert(s.indices == nil)
	indices, map_err := make(map[T]int, capacity, allocator)
	shim_alloc_assert(map_err)
	entries, array_err := make([dynamic]T, 0, capacity, allocator)
	shim_alloc_assert(array_err)
	s.indices, s.entries = indices, entries
}

ptr_set_destroy :: proc(s: ^PtrSet($T)) {
	delete(s.indices)
	delete(s.entries)
	s^ = {}
}

ptr_set_exists :: proc(s: ^PtrSet($T), ptr: T) -> bool {
	return ptr in s.indices
}

ptr_set_update :: proc(s: ^PtrSet($T), ptr: T) -> bool { 	// returns true if it previously existsed
	if ptr_set_exists(s, ptr) {
		return true
	}
	if s.indices == nil {
		ptr_set_init(s)
	}
	_, err := append(&s.entries, ptr)
	shim_alloc_assert(err)
	shim_map_insert(&s.indices, ptr, len(s.entries) - 1)
	return false
}

ptr_set_update_with_mutex :: proc(
	s: ^PtrSet($T),
	ptr: T,
	m: ^RWSpinLock,
) -> bool {
	sync.rw_mutex_lock(m)
	defer sync.rw_mutex_unlock(m)
	return ptr_set_update(s, ptr)
}

ptr_set_add :: proc(s: ^PtrSet($T), ptr: T) -> T {
	ptr_set_update(s, ptr)
	return ptr
}

ptr_set_remove :: proc(s: ^PtrSet($T), ptr: T) {
	index, found := s.indices[ptr]
	if !found {
		return
	}
	delete_key(&s.indices, ptr)
	ordered_remove(&s.entries, index)
	for i in index ..< len(s.entries) {
		s.indices[s.entries[i]] = i
	}
}

ptr_set_clear :: proc(s: ^PtrSet($T)) {
	clear(&s.indices)
	clear(&s.entries)
}

string_map_init :: proc(h: ^StringMap($V), capacity := 16) {
	map_init((^PtrMap(string, V))(h), capacity)
}

string_map_destroy :: proc(h: ^StringMap($V)) {
	map_destroy((^PtrMap(string, V))(h))
}

string_map_get :: proc {
	string_map_get_string,
	string_map_get_cstring,
	string_map_get_hash,
}

string_map_get_string :: proc(h: ^StringMap($V), key: string) -> ^V {
	return map_get_ordered((^PtrMap(string, V))(h), key)
}

string_map_get_cstring :: proc(h: ^StringMap($V), key: cstring) -> ^V {
	return string_map_get_string(h, string(key))
}

string_map_get_hash :: proc(h: ^StringMap($V), key: StringHashKey) -> ^V {
	return string_map_get_string(h, key.string)
}

string_map_set :: proc {
	string_map_set_string,
	string_map_set_cstring,
	string_map_set_hash,
}

string_map_set_string :: proc(h: ^StringMap($V), key: string, value: V) {
	if h.indices == nil {
		string_map_init(h)
	}
	map_set_ordered((^PtrMap(string, V))(h), key, value)
}

string_map_set_cstring :: proc(h: ^StringMap($V), key: cstring, value: V) {
	string_map_set_string(h, string(key), value)
}

string_map_set_hash :: proc(h: ^StringMap($V), key: StringHashKey, value: V) {
	string_map_set_string(h, key.string, value)
}

string_map_must_get :: proc(h: ^StringMap($V), key: string) -> ^V {
	return map_must_get_ordered((^PtrMap(string, V))(h), key)
}

string_map_reserve :: proc(h: ^StringMap($V), capacity: int) {
	map_reserve((^PtrMap(string, V))(h), capacity)
}

string_map_remove :: proc(h: ^StringMap($V), key: string) {
	map_remove((^PtrMap(string, V))(h), key)
}

string_map_clear :: proc(h: ^StringMap($V)) {
	map_clear((^PtrMap(string, V))(h))
}

string_set_init :: proc(s: ^StringSet, capacity := 16) {
	ptr_set_init(s, capacity, heap_allocator())
}

string_set_destroy :: proc(s: ^StringSet) {
	ptr_set_destroy(s)
}

string_set_exists :: proc(s: ^StringSet, str: string) -> bool {
	return ptr_set_exists(s, str)
}

string_set_add :: proc(s: ^StringSet, str: string) {
	string_set_update(s, str)
}

string_set_update :: proc(s: ^StringSet, str: string) -> bool {
	if s.indices == nil {
		string_set_init(s)
	}
	index, exists := s.indices[str]
	if exists {
		s.entries[index] = str
		return true
	}
	return ptr_set_update(s, str)
}

string_set_remove :: proc(s: ^StringSet, str: string) {
	ptr_set_remove(s, str)
}

string_set_clear :: proc(s: ^StringSet) {
	ptr_set_clear(s)
}

@(private = "file")
shim_map_insert :: proc(m: ^map[$K]$V, key: K, value: V) {
	_, err := map_insert(m, key, value)
	shim_alloc_assert(err)
}

u64_digit_value :: proc(r: rune) -> u64 {
	switch {
	case '0' <= r && r <= '9':
		return u64(r - '0')
	case 'a' <= r && r <= 'f':
		return u64(r - 'a') + 10
	case 'A' <= r && r <= 'F':
		return u64(r - 'A') + 10
	}
	return 16 // NOTE(bill): Larger than highest possible
}

string_hash :: proc(s: string) -> u32 {
	hash := u32(0x811c9dc5)
	for c in transmute([]byte)s {
		hash = (hash ~ u32(c)) * 0x01000193
	}
	hash &= 0x7fff_ffff
	return max(1, hash)
}

string_hash_string :: proc(s: string) -> StringHashKey {
	return {s, string_hash(s)}
}

@(private = "file")
interned_ids: map[string]InternedString

@(private = "file")
interned_strings: [dynamic]string

g_interned_blank_ident: InternedString

init_string_interner :: proc() {
	assert(interned_ids == nil)
	ids, err := make(map[string]InternedString, 16, permanent_allocator())
	shim_alloc_assert(err)
	interned_ids = ids
	interned_strings.allocator = permanent_allocator()
	g_interned_blank_ident = string_interner_insert("_")
}

string_interner_load :: proc(interned: InternedString) -> string {
	if interned.value == 0 {
		return ""
	}
	return interned_strings[interned.value - 1]
}

string_interner_load_cstring :: proc(interned: InternedString) -> cstring {
	if interned.value == 0 {
		return ""
	}
	return cstring(raw_data(string_interner_load(interned)))
}

interned_string_hash :: proc(interned: InternedString) -> u32 {
	return string_hash(string_interner_load(interned))
}

interned_string_is_blank :: proc(interned: InternedString) -> bool {
	return interned.value != 0 && interned == g_interned_blank_ident
}

string_interner_insert :: proc(
	str: string,
	hash: u32 = 0,
	new_hash_: ^u32 = nil,
) -> InternedString {
	if new_hash_ != nil {
		new_hash_^ = string_hash(str) if hash == 0 || str == "" else hash
	}
	if str == "" {
		return {}
	}
	if interned_ids == nil {
		init_string_interner()
	}
	if interned, found := interned_ids[str]; found {
		return interned
	}

	// The interner serves both counted strings and NUL-terminated strings.
	a := interned_strings.allocator
	data, alloc_err := make([]byte, len(str) + 1, a)
	shim_alloc_assert(alloc_err)
	copy(data, str)
	s := string(data[:len(str)])
	_, append_err := append(&interned_strings, s)
	shim_alloc_assert(append_err)
	count := len(interned_strings)
	assert(u64(count) <= u64(max(u32)))
	interned := InternedString{u32(count)}
	shim_map_insert(&interned_ids, s, interned)
	return interned
}

string_intern_cstring :: proc(str: string, hash_: ^u32 = nil) -> cstring {
	return string_interner_load_cstring(string_interner_insert(str, 0, hash_))
}

string_intern_string :: proc(str: string, hash_: ^u32 = nil) -> string {
	return string_interner_load(string_interner_insert(str, 0, hash_))
}

gb_string_make_reserve :: proc(a: Allocator, capacity: int) -> gbString {
	s, err := strings.builder_make(0, capacity + 1, a)
	shim_alloc_assert(err)
	return s
}

gb_string_make :: proc(a: Allocator, str: string) -> gbString {
	return gb_string_make_length(a, raw_data(str), len(str))
}

gb_string_make_length :: proc(
	a: Allocator,
	init_str: rawptr,
	num_bytes: int,
) -> gbString {
	str, err := strings.builder_make(num_bytes, num_bytes + 1, a)
	shim_alloc_assert(err)
	if init_str != nil {
		copy(str.buf[:], ([^]byte)(init_str)[:num_bytes])
	}
	return str
}

gb_string_free :: proc(str: gbString) {
	s := str
	strings.builder_destroy(&s)
}

gb_string_length :: proc(str: gbString) -> int {
	return len(str.buf)
}

gb_string_capacity :: proc(str: gbString) -> int {
	return max(0, cap(str.buf) - 1)
}

gb_string_clear :: proc(str: ^gbString) {
	clear(&str.buf)
	if cap(str.buf) != 0 {
		raw_data(str.buf)[0] = 0
	}
}

gb_string_append :: proc(str, other: gbString) -> gbString {
	return gb_string_append_length(str, raw_data(other.buf), len(other.buf))
}

gb_string_append_length :: proc(
	str: gbString,
	other: rawptr,
	other_len: int,
) -> gbString {
	if other_len == 0 {
		return str
	}
	s := str
	n := len(s.buf)
	source := ([^]byte)(other)
	base := uintptr(raw_data(s.buf))
	offset := uintptr(source) - base
	shim_alloc_assert(reserve(&s.buf, n + other_len + 1))
	if offset < uintptr(n) {
		source = ([^]byte)(&raw_data(s.buf)[offset])
	}
	shim_alloc_assert(resize(&s.buf, n + other_len))
	copy(s.buf[n:], source[:other_len])
	raw_data(s.buf)[len(s.buf)] = 0
	return s
}

gb_string_appendc :: proc(str: gbString, other: string) -> gbString {
	return gb_string_append_length(str, raw_data(other), len(other))
}

gb_string_append_rune :: proc(str: gbString, r: rune) -> gbString {
	buf, n := utf8.encode_rune(r)
	return gb_string_append_length(str, &buf[0], n)
}

gb_string_append_fmt :: proc(
	str: gbString,
	format: string,
	args: ..any,
) -> gbString {
	if format == "%.17g" && len(args) == 1 {
		value, ok := args[0].(f64)
		if ok {
			return gb_string_append_f64_17g(str, value)
		}
	}
	s := fmt.aprintf(format, ..args, allocator = context.temp_allocator)
	defer delete(s, context.temp_allocator)
	return gb_string_appendc(str, s)
}

@(private = "file")
gb_string_append_f64_17g :: proc(str: gbString, value: f64) -> gbString {
	if value == 0 {
		return gb_string_appendc(str, "0")
	}

	buf: [1 + 20 + 1 + 17 * 20]byte
	n := 0
	magnitude := value
	if value < 0 {
		buf[n] = '-'
		n += 1
		magnitude = -value
	}

	whole := truncate_u64(magnitude)
	n += len(strconv.write_uint(buf[n:], whole, 10))
	buf[n] = '.'
	n += 1

	// gb__print_f64 truncates each scaled residual and subtracts it before
	// scaling again. Rounding the fraction once produces different digits.
	fraction := magnitude - f64(whole)
	mult := i64(10)
	for _ in 0 ..< 17 {
		digit := truncate_u64(fraction * f64(mult))
		n += len(strconv.write_uint(buf[n:], digit, 10))
		fraction -= f64(digit) / f64(mult)
		mult *= 10
	}
	return gb_string_appendc(str, string(buf[:n]))

	truncate_u64 :: proc(x: f64) -> u64 {
		// The pinned Linux amd64 cast uses signed CVTTSD2SI and ORs in
		// the conversion of x - 2^63 when the first result is negative.
		// An invalid conversion (including NaN) returns the high bit.
		high_bit :: 1 << 63
		limit :: f64(high_bit)
		if -limit <= x && x < limit {
			return u64(i64(x))
		}
		if limit <= x && x < 2 * limit {
			return high_bit | u64(i64(x - limit))
		}
		return high_bit
	}
}

make_string :: proc(text: [^]byte, size: int) -> string {
	return string(text[:size])
}

make_string_c :: proc {
	make_string_c_cstring,
	make_string_c_builder,
}

make_string_c_cstring :: proc(text: cstring) -> string {
	return string(text)
}

make_string_c_builder :: proc(text: gbString) -> string {
	return string(cstring(raw_data(text.buf)))
}

copy_string :: proc(a: Allocator, str: string) -> string {
	s, err := make([]byte, len(str) + 1, a)
	shim_alloc_assert(err)
	copy(s, str)
	return string(s[:len(str)])
}

alloc_cstring :: proc(a: Allocator, str: string) -> cstring {
	s, err := strings.clone_to_cstring(str, a)
	shim_alloc_assert(err)
	return s
}

mutex_lock :: proc {
	sync.mutex_lock,
	sync.recursive_mutex_lock,
	sync.rw_mutex_lock,
}
mutex_unlock :: proc {
	sync.mutex_unlock,
	sync.recursive_mutex_unlock,
	sync.rw_mutex_unlock,
}
mutex_try_lock :: proc {
	sync.mutex_try_lock,
	sync.recursive_mutex_try_lock,
	sync.rw_mutex_try_lock,
}
rw_mutex_lock :: sync.rw_mutex_lock
rw_mutex_unlock :: sync.rw_mutex_unlock
rw_mutex_try_lock :: sync.rw_mutex_try_lock
rw_mutex_shared_lock :: sync.rw_mutex_shared_lock
rw_mutex_shared_unlock :: sync.rw_mutex_shared_unlock
rw_mutex_try_shared_lock :: sync.rw_mutex_try_shared_lock
rwlock_acquire_read :: sync.rw_mutex_shared_lock
rwlock_release_read :: sync.rw_mutex_shared_unlock
rwlock_acquire_write :: sync.rw_mutex_lock
rwlock_release_write :: sync.rw_mutex_unlock

futex_signal :: proc(addr: ^Futex) {
	sync.futex_signal((^sync.Futex)(addr))
}

futex_broadcast :: proc(addr: ^Futex) {
	sync.futex_broadcast((^sync.Futex)(addr))
}

wait_signal_until_available :: proc(ws: ^Wait_Signal) {
	// With no other producer, only an already signalled wait can succeed.
	assert(sync.atomic_load(&ws.futex) != 0, "unsignalled checker wait")
}

wait_signal_set :: proc(ws: ^Wait_Signal) {
	sync.atomic_store(&ws.futex, 1)
	futex_broadcast(&ws.futex)
}

current_thread_index :: proc() -> int {return 0}

thread_pool_thread_count :: proc(pool: ^ThreadPool) -> int {return 1}

thread_wait_for_owner :: proc(futex: ^Futex, value, owner: i32) -> bool {
	if sync.atomic_load(futex) != value {
		return true
	}
	assert(
		owner == i32(current_thread_index() + 1),
		"unsignalled checker wait has no current-thread owner",
	)
	return false
}

mpsc_init :: proc(q: ^MPSCQueue($T), allocator := context.allocator) {
	assert(q.items.allocator.procedure == nil)
	q.items.allocator = allocator
	q.read_index = 0
}

mpsc_destroy :: proc(q: ^MPSCQueue($T)) {
	assert(mpsc_count(q) == 0)
	delete(q.items)
	q^ = {}
}

mpsc_enqueue :: proc(q: ^MPSCQueue($T), value: T) -> int {
	fifo_push(&q.items, &q.read_index, value)
	return mpsc_count(q)
}

mpsc_dequeue :: proc(q: ^MPSCQueue($T), value_: ^T) -> bool {
	return fifo_pop(&q.items, &q.read_index, value_)
}

mpsc_count :: proc(q: ^MPSCQueue($T)) -> int {
	return len(q.items) - q.read_index
}

mpmc_init :: proc(q: ^MPMCQueue($T), size_i: int) {
	assert(q.items.allocator.procedure == nil)
	items, err := make([dynamic]T, 0, max(8, size_i), heap_allocator())
	shim_alloc_assert(err)
	q.items = items
	q.read_index = 0
}

mpmc_destroy :: proc(q: ^MPMCQueue($T)) {
	delete(q.items)
	q^ = {}
}

mpmc_enqueue :: proc(q: ^MPMCQueue($T), data: T) -> i32 {
	count := len(q.items) - q.read_index
	assert(count < int(max(i32)))
	fifo_push(&q.items, &q.read_index, data)
	return i32(count)
}

mpmc_dequeue :: proc(q: ^MPMCQueue($T), data_: ^T) -> bool {
	return fifo_pop(&q.items, &q.read_index, data_)
}

@(private = "file")
fifo_push :: proc(items: ^[dynamic]$T, read_index: ^int, value: T) {
	if len(items^) == cap(items^) && read_index^ >= len(items^) / 2 {
		pending := len(items^) - read_index^
		copy(items^[:pending], items^[read_index^:])
		shim_alloc_assert(resize(items, pending))
		read_index^ = 0
	}
	_, err := append(items, value)
	shim_alloc_assert(err)
}

@(private = "file")
fifo_pop :: proc(items: ^[dynamic]$T, read_index: ^int, value: ^T) -> bool {
	if read_index^ == len(items^) {
		return false
	}
	if value != nil {
		value^ = items^[read_index^]
	}
	items^[read_index^] = {}
	read_index^ += 1
	if read_index^ == len(items^) {
		clear(items)
		read_index^ = 0
	}
	return true
}

global_thread_pool: ThreadPool

thread_pool_add_task :: proc {
	thread_pool_add_task_pool,
	thread_pool_add_task_group,
	thread_pool_add_task_global,
}
thread_pool_wait :: proc {
	thread_pool_wait_pool,
	thread_pool_wait_group,
	thread_pool_wait_global,
}

thread_pool_init :: proc(
	pool: ^ThreadPool,
	worker_count: int,
	worker_name: string,
) {
	assert(worker_count >= 0)
	mpmc_init(&pool.tasks, 16)
}

thread_pool_destroy :: proc(pool: ^ThreadPool) {
	assert(len(pool.tasks.items) == pool.tasks.read_index)
	mpmc_destroy(&pool.tasks)
}

thread_pool_add_task_pool :: proc(
	pool: ^ThreadPool,
	work: WorkerTaskProc,
	data: rawptr,
) -> bool {
	assert(work != nil)
	mpmc_enqueue(&pool.tasks, WorkerTask{do_work = work, data = data})
	return true
}

thread_pool_add_task_group :: proc(
	group: ^TaskGroup,
	work: WorkerTaskProc,
	data: rawptr,
) -> bool {
	assert(work != nil)
	sync.atomic_add_explicit(&group.tasks_left, 1, .Relaxed)
	mpmc_enqueue(&global_thread_pool.tasks, WorkerTask{work, data, group})
	return true
}

thread_pool_add_task_global :: proc(
	work: WorkerTaskProc,
	data: rawptr,
) -> bool {
	return thread_pool_add_task_pool(&global_thread_pool, work, data)
}

thread_pool_task_done :: proc(pool: ^ThreadPool, task: WorkerTask) {
	if task.group != nil &&
	   sync.atomic_sub_explicit(&task.group.tasks_left, 1, .Acq_Rel) == 1 {
		futex_broadcast(&task.group.tasks_left)
	}
}

thread_pool_wait_pool :: proc(pool: ^ThreadPool) {
	task: WorkerTask
	for mpmc_dequeue(&pool.tasks, &task) {
		task.do_work(task.data)
		thread_pool_task_done(pool, task)
	}
}

thread_pool_wait_group :: proc(group: ^TaskGroup) {
	pool := &global_thread_pool
	for sync.atomic_load_explicit(&group.tasks_left, .Acquire) != 0 {
		task: WorkerTask
		// Waiting on the currently running task's own group would deadlock.
		assert(
			mpmc_dequeue(&pool.tasks, &task),
			"task group cannot complete on the checker thread",
		)
		task.do_work(task.data)
		thread_pool_task_done(pool, task)
	}
}

thread_pool_wait_global :: proc() {
	thread_pool_wait_pool(&global_thread_pool)
}

thread_pool_start_chunks :: proc(
	c: ^ThreadPoolChunks($T),
	items: [^]T,
	count, chunk_size: int,
	work: proc(items: [^]T, count: int),
) {
	assert(chunk_size > 0 && count >= 0 && work != nil)
	assert(c.chunks == nil)
	chunks, err := make(
		[dynamic]ThreadPoolChunk(T),
		0,
		count / chunk_size + 1,
		heap_allocator(),
	)
	shim_alloc_assert(err)
	c.chunks = chunks
	for i := 0; i < count; i += chunk_size {
		_, append_err := append(
			&c.chunks,
			ThreadPoolChunk(T){([^]T)(&items[i]), min(chunk_size, count - i), work},
		)
		shim_alloc_assert(append_err)
	}

	for &chunk in c.chunks {
		thread_pool_add_task(&c.group, thread_pool_chunk_worker_proc, &chunk)
	}

	thread_pool_chunk_worker_proc :: proc(data: rawptr) -> int {
		chunk := (^ThreadPoolChunk(T))(data)
		chunk.proc_(chunk.items, chunk.count)
		return 0
	}
}

thread_pool_wait_chunks :: proc(c: ^ThreadPoolChunks($T)) {
	thread_pool_wait(&c.group)
	delete(c.chunks)
	c.chunks = nil
}

thread_pool_for_chunks :: proc(
	items: [^]$T,
	count, chunk_size: int,
	work: proc(items: [^]T, count: int),
) {
	c: ThreadPoolChunks(T)
	thread_pool_start_chunks(&c, items, count, chunk_size, work)
	thread_pool_wait_chunks(&c)
}

per_thread_array_init :: proc(a: ^PerThreadArray($T), thread_count: int) {
	assert(thread_count >= 1 && a.slots == nil)
	slots, err := make(
		[]PerThreadArraySlot(T),
		thread_count,
		permanent_allocator(),
	)
	shim_alloc_assert(err)
	a.slots = slots
	for &slot in a.slots {
		slot.array.allocator = heap_allocator()
	}
}

per_thread_array_destroy :: proc(a: ^PerThreadArray($T)) {
	for &slot in a.slots {
		delete(slot.array)
		slot.array = nil
	}
}

per_thread_array_add :: proc(a: ^PerThreadArray($T), value: T) {
	_, err := append(&a.slots[current_thread_index()].array, value)
	shim_alloc_assert(err)
}

per_thread_array_count :: proc(a: ^PerThreadArray($T)) -> int {
	count := 0
	for slot in a.slots {
		count += len(slot.array)
	}
	return count
}

per_thread_array_gather :: proc(a: ^PerThreadArray($T), dst: ^[dynamic]T) {
	shim_alloc_assert(reserve(dst, len(dst^) + per_thread_array_count(a)))
	for &slot in a.slots {
		_, err := append(dst, ..slot.array[:])
		shim_alloc_assert(err)
		clear(&slot.array)
	}
}
