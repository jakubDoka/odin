#+build freestanding
#+private
package mem_virtual

foreign _ {
	sys_vmem_reserve :: proc "c" (size: uintptr) -> rawptr ---
	sys_vmem_commit :: proc "c" (ptr: rawptr, size: uintptr) -> i32 ---
	sys_vmem_decommit :: proc "c" (ptr: rawptr, size: uintptr) ---
	sys_vmem_release :: proc "c" (ptr: rawptr, size: uintptr) ---
}

_reserve :: proc "contextless" (size: uint, address_hint: uintptr) -> (data: []byte, err: Allocator_Error) {
	if size == 0 || size > uint(max(int)) do return nil, .Out_Of_Memory
	ptr := sys_vmem_reserve(uintptr(size))
	if ptr == nil do return nil, .Out_Of_Memory
	return (cast([^]byte)ptr)[:size], nil
}

_commit :: proc "contextless" (data: rawptr, size: uint) -> Allocator_Error {
	if sys_vmem_commit(data, uintptr(size)) == 0 do return nil
	return .Out_Of_Memory
}

_decommit :: proc "contextless" (data: rawptr, size: uint) {
	sys_vmem_decommit(data, uintptr(size))
}

_release :: proc "contextless" (data: rawptr, size: uint) {
	sys_vmem_release(data, uintptr(size))
}

_protect :: proc "contextless" (data: rawptr, size: uint, flags: Protect_Flags) -> bool {
	return false
}

_map_file :: proc "contextless" (f: any, size: i64, flags: Map_File_Flags) -> (data: []byte, error: Map_File_Error) {
	return nil, .Map_Failure
}

_unmap_file :: proc "contextless" (data: []byte) {}
