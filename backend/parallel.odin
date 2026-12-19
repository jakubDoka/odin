package backend

import "../vendored/odin-son/utils/arna"
import "base:runtime"
import "core:container/priority_queue"
import "core:mem"
import "core:sync"
import "core:time"

LB_QUEUE_PER_THREAD :: 4

/// With `threads` above one every stage is a job for `threads` worker threads and
/// the thread that calls into the backend only starts stages and waits for them.
/// With one thread nothing is spawned: `jobs.run` calls each stage inline and the
/// procedure tails run where lowering closes each body, in the original order.
lbBackendPool :: struct {
	threads:     int,
	workers:     []lbBackendWorker,
	queue:       []^lbAbiBodyStorage,
	queued:      int,
	closed:      bool,
	mutex:       sync.Mutex,
	not_empty:   sync.Cond,
	free_bodies: ^lbAbiBodyStorage,
	body_mutex:  sync.Mutex,
	// Belongs to whichever single job runs at a time: lowering's own tails and the serial mode.
	emission:    lbAbiEmitStorage,
	profile:     bool,
	timing:      lbBackendTiming,
}

lbBackendWorker :: struct {
	permanent:     mem.Dynamic_Arena,
	temporary:     arna.Allocator,
	lowering_idle: time.Duration,
	emission:      lbAbiEmitStorage,
}

lbBackendTiming :: struct {
	lowering, serial_tail, producer_wait, tail_join, commit: time.Duration,
	call_graph, inline, emission, elf:                       time.Duration,
	emission_worker_time, emission_longest:                  time.Duration,
	largest_ready, scc_done:                                 time.Duration,
	emission_longest_name, largest_name:                     string,
	queued_max, queued_sum, submissions:                     int,
	bodies_created, producer_tasks:                          int,
}

lbReadyQueue :: struct {
	ids:                  []int,
	head, tail, finished: int,
	// Procedures whose stencils are final; the heaviest is emitted first.
	emit:                 priority_queue.Priority_Queue(lbEmitTask),
	emit_left:            int,
	mutex:                sync.Mutex,
	ready:                sync.Cond,
}

lbEmitTask :: struct {
	id, weight: int,
}

lb_backend_start :: proc(pool: ^lbBackendPool, count: int) {
	pool.threads = count
	if count == 1 do return
	heap := runtime.heap_allocator()
	pool.queue = make([]^lbAbiBodyStorage, LB_QUEUE_PER_THREAD * count, heap)
	pool.workers = make([]lbBackendWorker, count, heap)
	for &worker in pool.workers {
		mem.dynamic_arena_init(&worker.permanent, heap, heap)
		err := arna.init(&worker.temporary, 1 << 30)
		assert(err == nil)
	}
}

lb_backend_destroy :: proc(pool: ^lbBackendPool) {
	heap := runtime.heap_allocator()
	for body := pool.free_bodies; body != nil; body = pool.free_bodies {
		pool.free_bodies = body.next_free
		lb_abi_destroy_body_storage(body)
		free(body, heap)
	}
	lb_abi_destroy_emit_storage(&pool.emission)
	for &worker in pool.workers {
		lb_abi_destroy_emit_storage(&worker.emission)
		arna.destroy(&worker.temporary)
		mem.dynamic_arena_destroy(&worker.permanent)
	}
	delete(pool.queue, heap)
	delete(pool.workers, heap)
}

lb_backend_worker_allocators :: proc(
	worker: ^lbBackendWorker,
) -> (
	permanent, temporary: mem.Allocator,
) {
	return mem.dynamic_arena_allocator(&worker.permanent), arna.allocator(&worker.temporary)
}

lb_backend_submit :: proc(
	pool: ^lbBackendPool,
	body: ^lbAbiBodyStorage,
	allocator: mem.Allocator,
) {
	sync.mutex_lock(&pool.mutex)
	defer sync.mutex_unlock(&pool.mutex)
	assert(!pool.closed)
	for pool.queued == len(pool.queue) {
		// Every worker has a backlog, so waiting would idle this one; the
		// smallest procedure delays lowering the least.
		begin: time.Tick
		if pool.profile do begin = time.tick_now()
		small := lb_backend_pop_body(pool, smallest = true)
		sync.mutex_unlock(&pool.mutex)
		lb_body_task_run(small, small.task.result, allocator, &pool.emission)
		lb_backend_release_body(pool, small)
		sync.mutex_lock(&pool.mutex)
		if pool.profile {
			pool.timing.producer_wait += time.tick_since(begin)
			pool.timing.producer_tasks += 1
		}
	}
	pool.queue[pool.queued] = body
	pool.queued += 1
	if pool.profile {
		pool.timing.queued_sum += pool.queued
		pool.timing.queued_max = max(pool.timing.queued_max, pool.queued)
		pool.timing.submissions += 1
	}
	sync.cond_signal(&pool.not_empty)
}

lb_backend_close :: proc(pool: ^lbBackendPool) {
	if len(pool.workers) == 0 do return
	sync.mutex_lock(&pool.mutex)
	pool.closed = true
	sync.cond_broadcast(&pool.not_empty)
	sync.mutex_unlock(&pool.mutex)
}

lb_backend_run_queue :: proc(worker: ^lbBackendWorker, pool: ^lbBackendPool) {
	for {
		body := lb_backend_next_body(pool, &worker.lowering_idle)
		if body == nil do return
		lb_body_task_run(body, body.task.result, context.allocator, &worker.emission)
		lb_backend_release_body(pool, body)
		arna.reset(&worker.temporary, false)
	}
}

lb_backend_next_body :: proc(
	pool: ^lbBackendPool,
	idle: ^time.Duration = nil,
) -> ^lbAbiBodyStorage {
	sync.mutex_lock(&pool.mutex)
	defer sync.mutex_unlock(&pool.mutex)
	begin: time.Tick
	if pool.profile && idle != nil && pool.queued == 0 && !pool.closed do begin = time.tick_now()
	for pool.queued == 0 && !pool.closed do sync.cond_wait(&pool.not_empty, &pool.mutex)
	if begin != {} do idle^ += time.tick_since(begin)
	if pool.queued == 0 do return nil
	// The largest procedures go first so that none is left running alone at the end.
	return lb_backend_pop_body(pool, smallest = false)
}

lb_backend_pop_body :: proc(pool: ^lbBackendPool, smallest: bool) -> ^lbAbiBodyStorage {
	assert(pool.queued != 0)
	pick := 0
	for body, i in pool.queue[1:pool.queued] {
		size := body.task.ir.gvn
		best := pool.queue[pick].task.ir.gvn
		if smallest ? size < best : size > best do pick = i + 1
	}
	body := pool.queue[pick]
	pool.queued -= 1
	pool.queue[pick] = pool.queue[pool.queued]
	pool.queue[pool.queued] = nil
	return body
}

lb_backend_take_body :: proc(pool: ^lbBackendPool) -> ^lbAbiBodyStorage {
	parallel := len(pool.workers) != 0
	if parallel do sync.mutex_lock(&pool.body_mutex)
	body := pool.free_bodies
	if body != nil {
		pool.free_bodies = body.next_free
		body.next_free = nil
	} else if pool.profile {
		pool.timing.bodies_created += 1
	}
	if parallel do sync.mutex_unlock(&pool.body_mutex)

	if body == nil {
		body = new(lbAbiBodyStorage, runtime.heap_allocator())
		lb_abi_init_body_storage(body)
	}
	return body
}

lb_backend_release_body :: proc(pool: ^lbBackendPool, body: ^lbAbiBodyStorage) {
	lb_abi_reset_body_storage(body)
	body.task = {}
	body.saved = {}
	body.inline_hints = nil
	parallel := len(pool.workers) != 0
	if parallel do sync.mutex_lock(&pool.body_mutex)
	body.next_free = pool.free_bodies
	pool.free_bodies = body
	if parallel do sync.mutex_unlock(&pool.body_mutex)
}

lb_ready_push :: proc(queue: ^lbReadyQueue, id: int) {
	queue.ids[queue.tail] = id
	queue.tail += 1
}

lbReadyItem :: enum {
	Done,
	Inline,
	Emit,
}

/// Inline items unlock further work, so they go before emission; emission tasks
/// only exist when the stage overlaps the two (more than one thread).
lb_ready_pop :: proc(queue: ^lbReadyQueue, parallel: bool) -> (int, lbReadyItem) {
	if parallel {
		sync.mutex_lock(&queue.mutex)
		for queue.head == queue.tail &&
		    priority_queue.len(queue.emit) == 0 &&
		    (queue.finished < len(queue.ids) || queue.emit_left > 0) {
			sync.cond_wait(&queue.ready, &queue.mutex)
		}
	}
	defer if parallel do sync.mutex_unlock(&queue.mutex)
	if queue.head != queue.tail {
		id := queue.ids[queue.head]
		queue.head += 1
		return id, .Inline
	}
	if parallel && priority_queue.len(queue.emit) != 0 {
		queue.emit_left -= 1
		return priority_queue.pop(&queue.emit).id, .Emit
	}
	assert(queue.finished == len(queue.ids) && queue.emit_left == 0)
	return 0, .Done
}
