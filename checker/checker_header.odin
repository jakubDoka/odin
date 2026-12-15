package checker

import "core:mem"

make_expr_info :: proc(
	mode: AddressingMode,
	type: ^Type,
	value: ExactValue,
	is_lhs: bool,
) -> ^ExprInfo {
	ei := permanent_alloc_item(ExprInfo)
	ei.mode = mode
	ei.type = type
	ei.value = value
	ei.is_lhs = is_lhs
	return ei
}

make_attribute_context :: proc(
	link_prefix, link_suffix: string,
) -> AttributeContext {
	ac: AttributeContext
	ac.link_prefix = link_prefix
	ac.link_suffix = link_suffix
	return ac
}

scope_map_max_load :: proc(cap: u32) -> u32 {
	return cap - (cap >> 2) // 75%
}

scope_map_insert_for_rehash :: proc(
	keys: [^]InternedString,
	slots: [^]ScopeMapSlot,
	mask: u32,
	key: InternedString,
	hash: u32,
	value: ^Entity,
) -> ^Entity {
	key, hash, value := key, hash, value
	pos := hash & mask
	dist: u32
	for {
		s := &slots[pos]
		if s.hash == 0 {
			keys[pos] = key
			s.hash = hash
			s.value = value
			return nil
		}
		existing_dist := (pos - s.hash) & mask
		if dist > existing_dist {
			tmp_key := keys[pos]
			tmp_hash := s.hash
			tmp_value := s.value
			keys[pos] = key
			s.hash = hash
			s.value = value
			hash = tmp_hash
			value = tmp_value
			key = tmp_key
			dist = existing_dist
		}
		dist += 1
		pos = (pos + 1) & mask
	}
}

scope_map_allocate_entries :: proc(
	cap: u32,
	keys: ^^InternedString,
	slots: ^^ScopeMapSlot,
) {
	size := (size_of(InternedString) + size_of(ScopeMapSlot)) * int(cap)
	data, err := mem.alloc(size, 8, permanent_allocator())
	shim_alloc_assert(err)
	keys^ = cast(^InternedString)data
	slots^ = cast(^ScopeMapSlot)(uintptr(keys^) +
		uintptr(cap) * size_of(InternedString))

	// *keys  = permanent_alloc_array<String>(cap);
	// *slots = permanent_alloc_array<ScopeMapSlot>(cap);
}

scope_map_grow :: proc(m: ^ScopeMap) {
	new_cap := max(m.cap << 1, u32(SCOPE_MAP_MIN_CAP))
	new_mask := new_cap - 1
	new_keys: ^InternedString
	new_slots: ^ScopeMapSlot
	scope_map_allocate_entries(new_cap, &new_keys, &new_slots)
	if m.count > 0 {
		for i: u32 = 0; i < m.cap; i += 1 {
			if m.slots[i].hash != 0 {
				scope_map_insert_for_rehash(
					cast([^]InternedString)new_keys,
					cast([^]ScopeMapSlot)new_slots,
					new_mask,
					m.keys[i],
					m.slots[i].hash,
					m.slots[i].value,
				)
			}
		}
	}
	m.slots = cast([^]ScopeMapSlot)new_slots
	m.keys = cast([^]InternedString)new_keys
	m.cap = new_cap
}

scope_map_reserve :: proc(m: ^ScopeMap, capacity: int) {
	if capacity <= 0 {return}
	new_cap := u32(capacity) - 1
	new_cap |= new_cap >> 1
	new_cap |= new_cap >> 2
	new_cap |= new_cap >> 4
	new_cap |= new_cap >> 8
	new_cap |= new_cap >> 16
	new_cap = max(new_cap + 1, u32(SCOPE_MAP_MIN_CAP))
	if m.cap < new_cap {
		scope_map_allocate_entries(
			new_cap,
			cast(^^InternedString)&m.keys,
			cast(^^ScopeMapSlot)&m.slots,
		)
		m.cap = new_cap
	}
}

scope_map_insert :: proc(
	m: ^ScopeMap,
	key: InternedString,
	hash: u32,
	value: ^Entity,
) -> ^Entity {
	key, hash, value := key, hash, value
	if m.count >= scope_map_max_load(m.cap) {scope_map_grow(m)}
	mask := m.cap - 1
	pos := hash & mask
	dist: u32
	for {
		s := &m.slots[pos]
		if s.hash == 0 {
			m.keys[pos] = key
			s.hash = hash
			s.value = value
			m.count += 1
			return nil
		}
		if s.hash == hash && m.keys[pos] == key {
			old := s.value
			s.value = value
			return old
		}
		existing_dist := (pos - s.hash) & mask
		if dist > existing_dist {
			tmp_key := m.keys[pos]
			tmp_hash := s.hash
			tmp_value := s.value
			m.keys[pos] = key
			s.hash = hash
			s.value = value
			key = tmp_key
			hash = tmp_hash
			value = tmp_value
			dist = existing_dist
		}
		dist += 1
		pos = (pos + 1) & mask
	}
}

scope_map_get :: proc(
	m: ^ScopeMap,
	key: InternedString,
	hash: u32,
) -> ^Entity {
	if m.count == 0 {return nil}
	mask := m.cap - 1
	pos := hash & mask
	dist: u32
	for {
		s := &m.slots[pos]
		curr_hash := s.hash
		if curr_hash == 0 {return nil}
		existing_dist := (pos - curr_hash) & mask
		if dist > existing_dist {return nil}
		if curr_hash == hash && m.keys[pos] == key {return s.value}
		dist += 1
		pos = (pos + 1) & mask
	}
}

// NOTE: the key must be present; never grows, so lookups that do not lock see either value
scope_map_replace :: proc(
	m: ^ScopeMap,
	key: InternedString,
	hash: u32,
	value: ^Entity,
) {
	mask := m.cap - 1
	for pos := hash & mask;; pos = (pos + 1) & mask {
		s := &m.slots[pos]
		assert(s.hash != 0)
		if s.hash == hash && m.keys[pos] == key {
			s.value = value
			return
		}
	}
}

scope_map_clear :: proc(m: ^ScopeMap) {
	mem.zero(m.slots, size_of(ScopeMapSlot) * int(m.cap))
	m.count = 0
}

// IMPORTANT NOTE: an iteration snapshots the table pointer and capacity when it is constructed,
// so that inserting into the map while iterating it cannot invalidate the iteration.
// `scope_map_insert` may grow the map - rehashing into a newly allocated table - at any time, and
// `begin`/`end` are both created before the loop body runs: without the snapshot, `end` would
// keep the capacity that `begin` saw while `operator++`/`operator*` read the reallocated table,
// walking past the end of it. An iteration therefore walks the table it began on: a slot written
// in place (an insert that does not rehash) is seen when the walk reaches it, while the entries
// written into a table that a rehash replaced are not.
ScopeMapIterator_operator_increment :: proc(
	this: ^ScopeMapIterator,
) -> ^ScopeMapIterator {
	for {
		this.index += 1
		if this.cap == this.index {return this}
		s := &this.slots[this.index]
		if s.hash != 0 {return this}
	}
}

ScopeMapIterator_operator_equal :: proc(
	this: ^ScopeMapIterator,
	other: ScopeMapIterator,
) -> bool {
	return(
		this.map_ == other.map_ &&
		this.slots == other.slots &&
		this.index == other.index \
	)
}

ScopeMapIterator_operator_cast :: proc(
	this: ^ScopeMapIterator,
) -> [^]ScopeMapSlot {
	return(
		cast([^]ScopeMapSlot)(uintptr(this.slots) +
			uintptr(this.index) * size_of(ScopeMapSlot)) \
	)
}

scope_map_end :: proc(m: ^ScopeMap) -> ScopeMapIterator {
	return {m, m.slots, m.cap, m.cap}
}

scope_map_begin :: proc(m: ^ScopeMap) -> ScopeMapIterator {
	if m.count == 0 {return scope_map_end(m)}
	index: u32
	for index < m.cap {
		if m.slots[index].hash != 0 {break}
		index += 1
	}
	return {m, m.slots, m.cap, index}
}
