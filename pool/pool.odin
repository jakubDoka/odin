package pool

import "../vendored/odin-son/utils/arna"
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:sync"
import "core:sys/posix"
import "core:thread"

DEFAULT_THREAD_COUNT :: 1
// odinc2 defines this when it builds with -plain-atomics; such a compiler has no
// working atomics, so it must never run two threads.
PLAIN_ATOMICS :: #config(ODINC2_PLAIN_ATOMICS, false)

Stage_Proc :: proc(index: int, data: rawptr)

thread_count :: proc(requested: int) -> (count: int, ok: bool) {
	count = requested if requested > 0 else DEFAULT_THREAD_COUNT
	when PLAIN_ATOMICS {
		if count > 1 {
			fmt.eprintln("odinc2: this compiler was built with -plain-atomics and cannot use -thread-count above 1")
			return 1, false
		}
	}
	return count, true
}

/// Runs `stage(index, data)` for every index below `threads` on worker threads
/// and returns once all of them have. The calling thread only coordinates.
///
/// A count of one is the deliberate exception: no thread is created and the
/// stage runs on the calling thread. The self-built compiler relies on this,
/// because it has no real atomics to wait on, and it keeps the single-thread
/// order and output exactly as without the pool.
run :: proc(threads: int, stage: Stage_Proc, data: rawptr) {
	if threads <= 1 {
		stage(0, data)
		return
	}
	spawn(threads, stage, data)
}

/// Runs work that is serial by nature on one worker thread of a multi-threaded
/// compile, or inline when the compile has a single thread.
serial :: proc(threads: int, stage: Stage_Proc, data: rawptr) {
	if threads <= 1 {
		stage(0, data)
		return
	}
	spawn(1, stage, data)
}

@(private)
spawn :: proc(threads: int, stage: Stage_Proc, data: rawptr) {

	Start :: struct {
		stage:  Stage_Proc,
		data:   rawptr,
		index:  int,
		parent: runtime.Context,
	}
	heap := runtime.heap_allocator()
	starts := make([]Start, threads, heap)
	defer delete(starts, heap)
	handles := make([]^thread.Thread, threads, heap)
	defer delete(handles, heap)

	parent := context
	// thread.create allocates each handle from the context, and a started job may
	// already be allocating from the coordinator's (unsynchronised) allocator.
	context.allocator = heap
	for &start, index in starts {
		start = {stage, data, index, parent}
		handles[index] = thread.create(worker)
		assert(handles[index] != nil)
		handles[index].data = &start
		thread.start(handles[index])
	}
	for handle in handles do thread.destroy(handle)

	worker :: proc(handle: ^thread.Thread) {
		start := (^Start)(handle.data)
		// Jobs read the coordinator's allocators unless they install their own.
		context = start.parent
		if len(worker_arenas) != 0 {
			arenas := &worker_arenas[start.index]
			permanent_arena = &arenas.permanent
			temporary_arena = &arenas.temporary
		}
		arna.init_scratch(1 << 30)
		defer arna.deinit_scratch()
		start.stage(start.index, start.data)
	}
}

GB_CACHE_LINE_SIZE :: 64

// common_memory.cpp:93-102,515-523
Worker_Arenas :: struct {
	permanent: mem.Dynamic_Arena,
	temporary: mem.Dynamic_Arena,
}

@(private) worker_arenas: []Worker_Arenas
@(private, thread_local) permanent_arena: ^mem.Dynamic_Arena
@(private, thread_local) temporary_arena: ^mem.Dynamic_Arena

bind_main_arenas :: proc(permanent, temporary: rawptr) {
	permanent_arena = (^mem.Dynamic_Arena)(permanent)
	temporary_arena = (^mem.Dynamic_Arena)(temporary)
}

init_worker_arenas :: proc(count: int) {
	if count <= 1 do return
	heap := runtime.heap_allocator()
	worker_arenas = make([]Worker_Arenas, count, heap)
	for &arenas in worker_arenas {
		mem.dynamic_arena_init(&arenas.permanent, heap, heap)
		mem.dynamic_arena_init(&arenas.temporary, heap, heap)
	}
}

destroy_worker_arenas :: proc() {
	for &arenas in worker_arenas {
		mem.dynamic_arena_destroy(&arenas.temporary)
		mem.dynamic_arena_destroy(&arenas.permanent)
	}
	delete(worker_arenas, runtime.heap_allocator())
	worker_arenas = nil
}

// common_memory.cpp:573-611. Resolve the arena on each call: an allocator
// stored in a shared container can be used by a worker other than its creator.
@(private)
thread_arena_allocator_proc :: proc(
	data: rawptr, mode: mem.Allocator_Mode, size, alignment: int,
	old_memory: rawptr, old_size: int, loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	arena := permanent_arena if data == nil else temporary_arena
	if arena == nil {
		heap := runtime.heap_allocator()
		return heap.procedure(heap.data, mode, size, alignment, old_memory, old_size, loc)
	}
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		return mem.dynamic_arena_alloc_bytes(arena, size, alignment, loc)
	case .Free:
		return nil, nil
	case .Resize, .Resize_Non_Zeroed:
		if size == 0 do return nil, nil
		if size <= old_size do return ([^]byte)(old_memory)[:size], nil
		bytes, err := mem.dynamic_arena_alloc_bytes(arena, size, alignment, loc)
		if err == nil do copy(bytes, ([^]byte)(old_memory)[:old_size])
		return bytes, err
	case .Free_All:
		panic("use arena_free_all directly")
	case .Query_Features:
		if old_memory != nil {
			(^mem.Allocator_Mode_Set)(old_memory)^ = {
				.Alloc, .Alloc_Non_Zeroed, .Free, .Resize, .Resize_Non_Zeroed, .Query_Features,
			}
		}
		return nil, nil
	case .Query_Info:
		return nil, .Mode_Not_Implemented
	}
	unreachable()
}

permanent_allocator :: proc() -> mem.Allocator {
	return {thread_arena_allocator_proc, nil}
}

temporary_allocator :: proc() -> mem.Allocator {
	return {thread_arena_allocator_proc, rawptr(uintptr(1))}
}

// threading.cpp:41-83
WorkerTaskProc :: proc(data: rawptr) -> int
WorkerTask :: struct {
	do_work: WorkerTaskProc,
	data:    rawptr,
	group:   ^TaskGroup, // or none
}
TaskRingBuffer :: struct {
	size:   int,
	buffer: []WorkerTask,
}
// NOTE(bill, 2026-10-02): each on cache lines of its own as "thieves" take from `top` whilst the owner works at `bottom`
TaskQueue :: struct #align(2 * GB_CACHE_LINE_SIZE) {
	top:    int,
	_:      [2 * GB_CACHE_LINE_SIZE - size_of(int)]byte,
	bottom: int,
	_:      [2 * GB_CACHE_LINE_SIZE - size_of(int)]byte,
	ring:   ^TaskRingBuffer,
}
Thread :: struct {
	idx:           int,
	queue:         TaskQueue,
	pool:          ^ThreadPool,
	using _: struct #align(2 * GB_CACHE_LINE_SIZE) {
		waiting_futex: ^i32,
		waiting_value: i32,
		waiting_for:   i32,
	},
}

// thread_pool.cpp:16-19
@(private, thread_local)
current_thread: ^Thread

// thread_pool.cpp:26-49
GrabState :: enum {
	Grab_Success = 0,
	Grab_Empty   = 1,
	Grab_Failed  = 2,
}
ThreadPool :: struct {
	threads_allocator: mem.Allocator,
	threads:           []Thread,
	running:           bool,
	// NOTE: on separate cache lines, as every task changes `tasks_left`
	using _: struct #align(2 * GB_CACHE_LINE_SIZE) {
		tasks_available: i32, // bumped to wake a sleeping worker
		sleeping:        i32, // workers asleep on `tasks_available`, or about to be
	},
	using _: struct #align(2 * GB_CACHE_LINE_SIZE) {
		tasks_left: i32,
	},
	workers_left:    i32,
}
// NOTE(bill): how many times an idle worker looks for a task before sleeping, so one adding small tasks
// one after another keeps the workers busy rather than waking one for each
THREAD_POOL_SPIN_COUNT :: 64
TaskGroup :: struct #align(GB_CACHE_LINE_SIZE) {
	tasks_left: i32,
}

// thread_pool.cpp:51-60
@(private)
thread_pool_task_done :: proc(pool: ^ThreadPool, task: WorkerTask) {
	if task.group != nil &&
	   sync.atomic_sub_explicit(&task.group.tasks_left, 1, .Acq_Rel) == 1 {
		sync.futex_broadcast((^sync.Futex)(&task.group.tasks_left))
	}
	sync.atomic_sub_explicit(&pool.tasks_left, 1, .Release)
}

current_thread_index :: proc() -> int {
	return current_thread.idx if current_thread != nil else 0
}

// thread_pool.cpp:62-90
thread_pool_init :: proc(pool: ^ThreadPool, worker_count: int, worker_name: string) {
	pool.threads_allocator = permanent_allocator()
	pool.threads = make([]Thread, worker_count + 1, pool.threads_allocator)
	pool.workers_left = i32(worker_count)

	// NOTE: this needs to be initialized before any thread starts
	sync.atomic_store_explicit(&pool.running, true, .Seq_Cst)

	// Setup the frontend driver and its workers. The compiler launches them
	// through jobs.run, so the coordinator does not run checker tasks.
	thread_init(pool, &pool.threads[0], 0)
	for i in 1 ..< len(pool.threads) {
		thread_init(pool, &pool.threads[i], i)
	}
}

thread_pool_destroy :: proc(pool: ^ThreadPool) {
	sync.atomic_store_explicit(&pool.running, false, .Seq_Cst)
	for &t in pool.threads do thread_queue_destroy(&t.queue)
	delete(pool.threads, pool.threads_allocator)
}

thread_pool_bind :: proc(pool: ^ThreadPool, index: int) {
	current_thread = &pool.threads[index]
}

thread_pool_unbind :: proc() {
	current_thread = nil
}

thread_pool_thread_count :: proc(pool: ^ThreadPool) -> int {
	return len(pool.threads)
}

thread_pool_stop :: proc(pool: ^ThreadPool) {
	sync.atomic_store_explicit(&pool.running, false, .Seq_Cst)
	sync.atomic_add(&pool.tasks_available, 1)
	sync.futex_broadcast((^sync.Futex)(&pool.tasks_available))
	for remaining := sync.atomic_load(&pool.workers_left); remaining != 0; remaining = sync.atomic_load(&pool.workers_left) {
		sync.futex_wait((^sync.Futex)(&pool.workers_left), u32(remaining))
	}
}

// thread_pool.cpp:92-126
@(private)
task_ring_grow :: proc(ring: ^TaskRingBuffer, bottom, top: int) -> ^TaskRingBuffer {
	new_ring := task_ring_init(ring.size * 2)
	for i in top ..< bottom {
		new_ring.buffer[i % new_ring.size] = ring.buffer[i % ring.size]
	}
	return new_ring
}

@(private)
thread_pool_queue_push :: proc(t: ^Thread, task: WorkerTask) {
	bot := sync.atomic_load_explicit(&t.queue.bottom, .Relaxed)
	top := sync.atomic_load_explicit(&t.queue.top, .Acquire)
	cur_ring := sync.atomic_load_explicit(&t.queue.ring, .Relaxed)

	size := bot - top
	if size > cur_ring.size - 1 {
		// Queue is full
		new_ring := task_ring_grow(sync.atomic_load(&t.queue.ring), bot, top)
		sync.atomic_store(&t.queue.ring, new_ring)
		cur_ring = sync.atomic_load_explicit(&t.queue.ring, .Relaxed)
	}

	cur_ring.buffer[bot % cur_ring.size] = task
	sync.atomic_thread_fence(.Release)
	sync.atomic_add_explicit(&t.pool.tasks_left, 1, .Release)
	sync.atomic_store_explicit(&t.queue.bottom, bot + 1, .Relaxed)

	// NOTE(bill): one sleeping worker per task; waking them all made a loop adding small tasks mostly
	// wake-ups, as they were back asleep before the next. The fence pairs with the one in the worker loop.
	sync.atomic_thread_fence(.Seq_Cst)
	if sync.atomic_load_explicit(&t.pool.sleeping, .Relaxed) > 0 {
		sync.atomic_add(&t.pool.tasks_available, 1)
		sync.futex_signal((^sync.Futex)(&t.pool.tasks_available))
	}
}

// thread_pool.cpp:128-159
@(private)
thread_pool_queue_take :: proc(t: ^Thread, task: ^WorkerTask) -> GrabState {
	bot := sync.atomic_load_explicit(&t.queue.bottom, .Relaxed) - 1
	cur_ring := sync.atomic_load_explicit(&t.queue.ring, .Relaxed)
	sync.atomic_store_explicit(&t.queue.bottom, bot, .Relaxed)
	sync.atomic_thread_fence(.Seq_Cst)

	top := sync.atomic_load_explicit(&t.queue.top, .Relaxed)
	if top <= bot {
		// Queue is not empty
		task^ = cur_ring.buffer[bot % cur_ring.size]
		if top == bot {
			// Only one entry left in queue
			_, ok := sync.atomic_compare_exchange_strong_explicit(&t.queue.top, top, top + 1, .Seq_Cst, .Relaxed)
			if !ok {
				// Race failed
				sync.atomic_store_explicit(&t.queue.bottom, bot + 1, .Relaxed)
				return .Grab_Empty
			}
			sync.atomic_store_explicit(&t.queue.bottom, bot + 1, .Relaxed)
			return .Grab_Success
		}

		// We got a task without hitting a race
		return .Grab_Success
	} else {
		// Queue is empty
		sync.atomic_store_explicit(&t.queue.bottom, bot + 1, .Relaxed)
		return .Grab_Empty
	}
}

// thread_pool.cpp:161-215
@(private)
thread_pool_queue_steal :: proc(t: ^Thread, task: ^WorkerTask) -> GrabState {
	top := sync.atomic_load_explicit(&t.queue.top, .Acquire)
	sync.atomic_thread_fence(.Seq_Cst)
	bot := sync.atomic_load_explicit(&t.queue.bottom, .Acquire)

	ret := GrabState.Grab_Empty
	if top < bot {
		// Queue is not empty. Odin's Consume maps to LLVM monotonic, not C++ consume.
		cur_ring := sync.atomic_load_explicit(&t.queue.ring, .Acquire)
		task^ = cur_ring.buffer[top % cur_ring.size]
		_, ok := sync.atomic_compare_exchange_strong_explicit(&t.queue.top, top, top + 1, .Seq_Cst, .Relaxed)
		if !ok {
			ret = .Grab_Failed
		} else {
			ret = .Grab_Success
		}
	}
	return ret
}

@(private)
thread_pool_queue_has_tasks :: proc(t: ^Thread) -> bool {
	return sync.atomic_load_explicit(&t.queue.top, .Acquire) <
	       sync.atomic_load_explicit(&t.queue.bottom, .Acquire)
}

// Runs a task from another thread's queue; false if none had one
@(private)
thread_pool_steal :: proc(pool: ^ThreadPool) -> bool {
	idx := current_thread.idx
	for _ in pool.threads {
		idx = (idx + 1) % len(pool.threads)
		t := &pool.threads[idx]
		if !thread_pool_queue_has_tasks(t) do continue

		task: WorkerTask
		switch thread_pool_queue_steal(t, &task) {
		case .Grab_Empty:
			continue
		case .Grab_Success:
			task.do_work(task.data)
			thread_pool_task_done(pool, task)
			if sync.atomic_load_explicit(&pool.tasks_left, .Acquire) == 0 {
				sync.futex_signal((^sync.Futex)(&pool.tasks_left))
			}
			return true
		case .Grab_Failed:
			// NOTE: another thread took it, so there may be more
			return true
		}
	}
	return false
}

// thread_pool.cpp:218-225
thread_pool_add_task_pool :: proc(pool: ^ThreadPool, work: WorkerTaskProc, data: rawptr) -> bool {
	task := WorkerTask{do_work = work, data = data}
	thread_pool_queue_push(current_thread, task)
	return true
}

// thread_pool.cpp:227-265
thread_wait_for_owner :: proc(futex: ^i32, value, owner: i32) -> bool {
	if sync.atomic_load(futex) != value do return true
	self := current_thread
	if self != nil && owner > 0 {
		me := i32(self.idx) + 1
		if owner == me do return false
		sync.atomic_store(&self.waiting_futex, futex)
		sync.atomic_store(&self.waiting_value, value)
		sync.atomic_store(&self.waiting_for, owner)

		// NOTE(bill): a thread counts as waiting only while what it waits on is unchanged
		// when it clears its own `waiting_for` only once it has woken
		threads := self.pool.threads
		t := owner
		for i := 0; i <= len(threads); i += 1 {
			if t == me {
				sync.atomic_store(&self.waiting_for, 0)
				return false
			}
			other := &threads[t - 1]
			next := sync.atomic_load(&other.waiting_for)
			f := sync.atomic_load(&other.waiting_futex)
			if next == 0 || f == nil || sync.atomic_load(f) != sync.atomic_load(&other.waiting_value) {
				break
			}
			t = next
		}
	}
	for sync.atomic_load(futex) == value {
		sync.futex_wait((^sync.Futex)(futex), u32(value))
	}
	if self != nil do sync.atomic_store(&self.waiting_for, 0)
	return true
}

// thread_pool.cpp:268-289
thread_pool_wait_pool :: proc(pool: ^ThreadPool) {
	task: WorkerTask
	for sync.atomic_load_explicit(&pool.tasks_left, .Acquire) != 0 {
		// if we've got tasks on our queue, run them
		for thread_pool_queue_take(current_thread, &task) == .Grab_Success {
			task.do_work(task.data)
			thread_pool_task_done(pool, task)
		}
		// This must follow the take, so a change to rem_tasks cannot strand the wait.
		rem_tasks := sync.atomic_load_explicit(&pool.tasks_left, .Acquire)
		if rem_tasks == 0 do return
		sync.futex_wait((^sync.Futex)(&pool.tasks_left), u32(rem_tasks))
	}
}

// thread_pool.cpp:291-319
thread_pool_add_task_group :: proc(group: ^TaskGroup, work: WorkerTaskProc, data: rawptr) -> bool {
	sync.atomic_add_explicit(&group.tasks_left, 1, .Relaxed)
	task := WorkerTask{work, data, group}
	thread_pool_queue_push(current_thread, task)
	return true
}

thread_pool_wait_group :: proc(group: ^TaskGroup) {
	pool := current_thread.pool
	task: WorkerTask
	for {
		left := sync.atomic_load_explicit(&group.tasks_left, .Acquire)
		if left == 0 do return
		if thread_pool_queue_take(current_thread, &task) == .Grab_Success {
			task.do_work(task.data)
			thread_pool_task_done(pool, task)
			if sync.atomic_load_explicit(&pool.tasks_left, .Acquire) == 0 {
				sync.futex_signal((^sync.Futex)(&pool.tasks_left))
			}
			continue
		}
		if thread_pool_steal(pool) do continue
		sync.futex_wait((^sync.Futex)(&group.tasks_left), u32(left))
	}
}

// threading.cpp:605-615; thread_pool.cpp:321-370
thread_pool_thread_proc :: proc(pool: ^ThreadPool, index: int) {
	when ODIN_OS == .Linux {
		// NOTE: Don't permit any signal delivery to threads on Linux.
		mask: posix.sigset_t
		posix.sigfillset(&mask)
		status := posix.pthread_sigmask(.BLOCK, &mask, nil)
		assert(status == nil, "failed to block signals")
	}
	thread_pool_bind(pool, index)
	defer thread_pool_unbind()
	defer if sync.atomic_sub(&pool.workers_left, 1) == 1 {
		sync.futex_signal((^sync.Futex)(&pool.workers_left))
	}

	task: WorkerTask
	worker_loop: for sync.atomic_load_explicit(&pool.running, .Seq_Cst) {
		// If we've got tasks to process, work through them
		finished_tasks := 0
		for thread_pool_queue_take(current_thread, &task) == .Grab_Success {
			task.do_work(task.data)
			thread_pool_task_done(pool, task)
			finished_tasks += 1
		}
		if finished_tasks > 0 && sync.atomic_load_explicit(&pool.tasks_left, .Acquire) == 0 {
			sync.futex_signal((^sync.Futex)(&pool.tasks_left))
		}

		// If there's still work somewhere and we don't have it, steal it
		for _ in 0 ..< THREAD_POOL_SPIN_COUNT {
			if thread_pool_steal(pool) do continue worker_loop
			sync.cpu_relax()
		}

		// If we've done all our work, and there's nothing to steal, go to sleep
		epoch := sync.atomic_load(&pool.tasks_available)
		sync.atomic_add_explicit(&pool.sleeping, 1, .Relaxed)
		sync.atomic_thread_fence(.Seq_Cst)
		// NOTE: a task added before `sleeping` was raised woke nobody, so look again
		has_tasks := false
		for &t in pool.threads do has_tasks |= thread_pool_queue_has_tasks(&t)
		if !has_tasks && sync.atomic_load(&pool.running) {
			sync.futex_wait((^sync.Futex)(&pool.tasks_available), u32(epoch))
		}
		sync.atomic_sub_explicit(&pool.sleeping, 1, .Relaxed)
	}
}

// threading.cpp:619-647
@(private)
task_ring_init :: proc(size: int) -> ^TaskRingBuffer {
	heap := runtime.heap_allocator()
	ring := new(TaskRingBuffer, heap)
	ring.size = size
	ring.buffer = make([]WorkerTask, size, heap)
	return ring
}

@(private)
thread_queue_destroy :: proc(q: ^TaskQueue) {
	heap := runtime.heap_allocator()
	delete(q.ring.buffer, heap)
	free(q.ring, heap)
}

@(private)
thread_init :: proc(pool: ^ThreadPool, t: ^Thread, idx: int) {
	t^ = {}
	// Size must be a power of 2
	t.queue.ring = task_ring_init(1 << 14)
	t.pool = pool
	t.idx = idx
}
