package zzla

import "core:sync"

// Lock-free single-producer / single-consumer ring.  N must be a power of two.
Spsc :: struct($T: typeid, $N: int) where N & (N - 1) == 0 {
	head: u64, // written by producer
	_pad0: [56]u8,
	tail: u64, // written by consumer
	_pad1: [56]u8,
	buf:  [N]T,
}

spsc_push :: proc "contextless" (q: ^Spsc($T, $N), v: T) -> bool {
	head := sync.atomic_load_explicit(&q.head, .Relaxed)
	tail := sync.atomic_load_explicit(&q.tail, .Acquire)
	if head - tail >= u64(N) do return false
	q.buf[head & u64(N - 1)] = v
	sync.atomic_store_explicit(&q.head, head + 1, .Release)
	return true
}

spsc_pop :: proc "contextless" (q: ^Spsc($T, $N)) -> (v: T, ok: bool) {
	tail := sync.atomic_load_explicit(&q.tail, .Relaxed)
	head := sync.atomic_load_explicit(&q.head, .Acquire)
	if tail == head do return {}, false
	v = q.buf[tail & u64(N - 1)]
	sync.atomic_store_explicit(&q.tail, tail + 1, .Release)
	return v, true
}

spsc_len :: proc "contextless" (q: ^Spsc($T, $N)) -> int {
	head := sync.atomic_load_explicit(&q.head, .Acquire)
	tail := sync.atomic_load_explicit(&q.tail, .Acquire)
	return int(head - tail)
}

// Lock-free SPSC float ring for audio data (capture -> main thread).
Float_Ring :: struct {
	buf:   []f32,
	mask:  u64,
	head:  u64,
	_pad0: [56]u8,
	tail:  u64,
}

float_ring_init :: proc(r: ^Float_Ring, capacity_pow2: int) {
	r.buf = make([]f32, capacity_pow2)
	r.mask = u64(capacity_pow2 - 1)
	r.head = 0
	r.tail = 0
}

float_ring_destroy :: proc(r: ^Float_Ring) {
	delete(r.buf)
	r.buf = nil
}

// returns number of samples written (drops the rest when full)
float_ring_write :: proc "contextless" (r: ^Float_Ring, data: []f32) -> int {
	head := sync.atomic_load_explicit(&r.head, .Relaxed)
	tail := sync.atomic_load_explicit(&r.tail, .Acquire)
	free := u64(len(r.buf)) - (head - tail)
	n := min(u64(len(data)), free)
	for i in 0 ..< n {
		r.buf[(head + i) & r.mask] = data[i]
	}
	sync.atomic_store_explicit(&r.head, head + n, .Release)
	return int(n)
}

float_ring_read :: proc "contextless" (r: ^Float_Ring, out: []f32) -> int {
	tail := sync.atomic_load_explicit(&r.tail, .Relaxed)
	head := sync.atomic_load_explicit(&r.head, .Acquire)
	n := min(u64(len(out)), head - tail)
	for i in 0 ..< n {
		out[i] = r.buf[(tail + i) & r.mask]
	}
	sync.atomic_store_explicit(&r.tail, tail + n, .Release)
	return int(n)
}

// Display ring: the audio thread overwrites continuously, readers just peek
// at the most recent samples (torn reads are harmless for drawing).
Scope_Ring :: struct {
	buf:  [8192]f32,
	head: u64,
}

scope_write :: #force_inline proc "contextless" (r: ^Scope_Ring, v: f32) {
	h := r.head
	r.buf[h & 8191] = v
	sync.atomic_store_explicit(&r.head, h + 1, .Release)
}

// copy the latest len(out) samples
scope_read_latest :: proc "contextless" (r: ^Scope_Ring, out: []f32) {
	head := sync.atomic_load_explicit(&r.head, .Acquire)
	n := u64(len(out))
	start := head - n if head >= n else 0
	for i in 0 ..< n {
		idx := start + i
		out[i] = idx < head ? r.buf[idx & 8191] : 0
	}
}
