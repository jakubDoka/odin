#+build freestanding
#+private
package runtime

import "base:intrinsics"

foreign _ {
	sys_alloc_aligned :: proc "c" (size, alignment: uintptr) -> rawptr ---
	sys_dealloc :: proc "c" (ptr: rawptr) ---
}

@(private = "file")
Heap_Header :: struct {
	size: int,
}

@(private = "file")
HEAP_ALIGNMENT :: 16

heap_pointer :: proc "contextless" (block: rawptr) -> rawptr {
	return rawptr(uintptr(block) + size_of(Heap_Header))
}

heap_header :: proc "contextless" (ptr: rawptr) -> ^Heap_Header {
	return (^Heap_Header)(uintptr(ptr) - size_of(Heap_Header))
}

_heap_alloc :: proc "contextless" (size: int, zero_memory := true) -> rawptr {
	if size < 0 || size > max(int) - size_of(Heap_Header) do return nil
	block := sys_alloc_aligned(uintptr(size + size_of(Heap_Header)), HEAP_ALIGNMENT)
	if block == nil do return nil
	ptr := heap_pointer(block)
	heap_header(ptr)^ = {size}
	if zero_memory do intrinsics.mem_zero(ptr, size)
	return ptr
}

_heap_resize :: proc "contextless" (ptr: rawptr, new_size: int) -> rawptr {
	if ptr == nil do return _heap_alloc(new_size)
	if new_size < 0 do return nil
	old_size := heap_header(ptr).size
	next := _heap_alloc(new_size, false)
	if next == nil do return nil
	intrinsics.mem_copy_non_overlapping(next, ptr, min(old_size, new_size))
	_heap_free(ptr)
	return next
}

_heap_free :: proc "contextless" (ptr: rawptr) {
	if ptr == nil do return
	block := uintptr(ptr) - size_of(Heap_Header)
	sys_dealloc(rawptr(block))
}
