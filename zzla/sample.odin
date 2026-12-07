package zzla

import "core:fmt"
import "core:math"
import "core:mem"
import "core:strings"
import ma "vendor:miniaudio"

// A sample is immutable once handed to the audio thread.
// Data is interleaved stereo float32 at SAMPLE_RATE.
Sample :: struct {
	data:      []f32,
	frames:    int,
	name:      string,
	path:      string, // file it came from / was saved to ("" for synth)
	peak:      f32,
	sum_block: int,
	sum_peak:  []f32, // max |x| per block (both channels)
	sum_rms:   []f32, // rms per block
}

SUM_BLOCK :: 64

sample_make :: proc(frames: int, name := "") -> ^Sample {
	s := new(Sample)
	s.frames = max(frames, 0)
	s.data = make([]f32, s.frames * 2)
	s.name = strings.clone(name)
	return s
}

sample_free :: proc(s: ^Sample) {
	if s == nil do return
	delete(s.data)
	delete(s.sum_peak)
	delete(s.sum_rms)
	delete(s.name)
	delete(s.path)
	free(s)
}

sample_clone :: proc(src: ^Sample, f0 := 0, f1 := -1) -> ^Sample {
	a := clamp(f0, 0, src.frames)
	b := f1 < 0 ? src.frames : clamp(f1, a, src.frames)
	s := sample_make(b - a, src.name)
	copy(s.data, src.data[a * 2:b * 2])
	sample_finalize(s)
	return s
}

// compute peak and waveform summaries; also pre-touches every page
sample_finalize :: proc(s: ^Sample) {
	delete(s.sum_peak)
	delete(s.sum_rms)
	s.sum_block = SUM_BLOCK
	nb := (s.frames + SUM_BLOCK - 1) / SUM_BLOCK
	s.sum_peak = make([]f32, nb)
	s.sum_rms = make([]f32, nb)
	peak: f32 = 0
	for b in 0 ..< nb {
		f0 := b * SUM_BLOCK
		f1 := min(f0 + SUM_BLOCK, s.frames)
		p: f32 = 0
		acc: f32 = 0
		for f in f0 ..< f1 {
			l := s.data[f * 2]
			r := s.data[f * 2 + 1]
			p = max(p, abs(l), abs(r))
			acc += (l * l + r * r) * 0.5
		}
		s.sum_peak[b] = p
		s.sum_rms[b] = math.sqrt(acc / f32(max(f1 - f0, 1)))
		peak = max(peak, p)
	}
	s.peak = peak
}

// peak / rms over a frame range, using the summary when the range is large
sample_range_level :: proc(s: ^Sample, f0, f1: int) -> (peak, rms: f32) {
	if s == nil || s.frames == 0 do return 0, 0
	a := clamp(f0, 0, s.frames)
	b := clamp(f1, a, s.frames)
	if b <= a {
		if a < s.frames {
			v := max(abs(s.data[a * 2]), abs(s.data[a * 2 + 1]))
			return v, v
		}
		return 0, 0
	}
	if b - a >= SUM_BLOCK * 2 && len(s.sum_peak) > 0 {
		ba := a / SUM_BLOCK
		bb := min((b + SUM_BLOCK - 1) / SUM_BLOCK, len(s.sum_peak))
		acc: f32 = 0
		for i in ba ..< bb {
			peak = max(peak, s.sum_peak[i])
			acc += s.sum_rms[i] * s.sum_rms[i]
		}
		rms = math.sqrt(acc / f32(max(bb - ba, 1)))
		return
	}
	acc: f32 = 0
	for f in a ..< b {
		l := s.data[f * 2]
		r := s.data[f * 2 + 1]
		peak = max(peak, abs(l), abs(r))
		acc += (l * l + r * r) * 0.5
	}
	rms = math.sqrt(acc / f32(b - a))
	return
}

// ---------------------------------------------------------------- file io

sample_load_file :: proc(path: string) -> (s: ^Sample, err: string) {
	cfg := ma.decoder_config_init(.f32, 2, SAMPLE_RATE)
	cfg.resampling.linear.lpfOrder = 8
	dec: ma.decoder
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	if r := ma.decoder_init_file(cpath, &cfg, &dec); r != .SUCCESS {
		return nil, fmt.tprintf("cannot decode '%s' (%v)", path, r)
	}
	defer ma.decoder_uninit(&dec)

	buf := make([dynamic]f32, 0, SAMPLE_RATE * 2)
	chunk: [4096 * 2]f32
	for {
		got: u64
		r := ma.decoder_read_pcm_frames(&dec, &chunk[0], 4096, &got)
		if got > 0 do append(&buf, ..chunk[:got * 2])
		if r != .SUCCESS || got == 0 do break
		if len(buf) > SAMPLE_RATE * 2 * 60 * 10 do break // 10 minute cap
	}
	s = new(Sample)
	s.data = buf[:]
	s.frames = len(buf) / 2
	s.name = strings.clone(base_name(path))
	s.path = strings.clone(path)
	sample_finalize(s)
	return s, ""
}

// Writes a RIFF/WAVE file.  bits = 32 -> IEEE float, bits = 16 -> PCM.
wav_encode :: proc(data: []f32, channels: int, bits: int, allocator := context.allocator) -> []u8 {
	frames := len(data) / channels
	bps := bits / 8
	data_bytes := frames * channels * bps
	is_float := bits == 32
	fmt_size := is_float ? 18 : 16
	extra := is_float ? 12 : 0 // fact chunk
	total := 12 + 8 + fmt_size + extra + 8 + data_bytes
	out := make([]u8, total, allocator)
	w := 0
	put_str :: proc(out: []u8, w: ^int, s: string) {
		copy(out[w^:], s)
		w^ += len(s)
	}
	put_u32 :: proc(out: []u8, w: ^int, v: u32) {
		out[w^] = u8(v); out[w^ + 1] = u8(v >> 8); out[w^ + 2] = u8(v >> 16); out[w^ + 3] = u8(v >> 24)
		w^ += 4
	}
	put_u16 :: proc(out: []u8, w: ^int, v: u16) {
		out[w^] = u8(v); out[w^ + 1] = u8(v >> 8)
		w^ += 2
	}
	put_str(out, &w, "RIFF")
	put_u32(out, &w, u32(total - 8))
	put_str(out, &w, "WAVE")
	put_str(out, &w, "fmt ")
	put_u32(out, &w, u32(fmt_size))
	put_u16(out, &w, is_float ? 3 : 1)
	put_u16(out, &w, u16(channels))
	put_u32(out, &w, SAMPLE_RATE)
	put_u32(out, &w, u32(SAMPLE_RATE * channels * bps))
	put_u16(out, &w, u16(channels * bps))
	put_u16(out, &w, u16(bits))
	if is_float {
		put_u16(out, &w, 0)
		put_str(out, &w, "fact")
		put_u32(out, &w, 4)
		put_u32(out, &w, u32(frames))
	}
	put_str(out, &w, "data")
	put_u32(out, &w, u32(data_bytes))
	if is_float {
		mem.copy(&out[w], raw_data(data), data_bytes)
	} else {
		for v, i in data {
			x := clampf(v, -1, 1)
			q := i16(math.round(x * 32767))
			out[w + i * 2] = u8(u16(q))
			out[w + i * 2 + 1] = u8(u16(q) >> 8)
		}
	}
	return out
}

sample_save_wav :: proc(s: ^Sample, path: string, bits := 32) -> bool {
	bytes := wav_encode(s.data, 2, bits)
	defer delete(bytes)
	return write_file(path, string(bytes))
}

// ---------------------------------------------------------------- edits (return new samples)

// index of first frame above threshold (linear)
first_frame_above :: proc(s: ^Sample, thr: f32) -> int {
	for f in 0 ..< s.frames {
		if abs(s.data[f * 2]) > thr || abs(s.data[f * 2 + 1]) > thr do return f
	}
	return s.frames
}

last_frame_above :: proc(s: ^Sample, thr: f32) -> int {
	for f := s.frames - 1; f >= 0; f -= 1 {
		if abs(s.data[f * 2]) > thr || abs(s.data[f * 2 + 1]) > thr do return f
	}
	return -1
}

// removes leading audio below lead_db and trailing audio below tail_db.
sample_trim_silence :: proc(s: ^Sample, lead_db: f32 = -60, tail_db: f32 = -60) -> ^Sample {
	a := first_frame_above(s, db_to_lin(lead_db))
	b := last_frame_above(s, db_to_lin(tail_db))
	if a >= s.frames || b < a do return sample_clone(s, 0, 0)
	b = min(s.frames, b + SAMPLE_RATE / 100) // keep 10 ms after the last sound
	out := sample_clone(s, a, b)
	apply_fade(out, 0, out.frames, false, min(out.frames, SAMPLE_RATE / 500))
	return out
}

// linear fade.  fade_in = true -> fades in over the first n frames of [f0, f1)
apply_fade :: proc(s: ^Sample, f0, f1: int, fade_in: bool, n: int) {
	a := clamp(f0, 0, s.frames)
	b := clamp(f1, a, s.frames)
	len_ := min(n, b - a)
	if len_ <= 0 do return
	for i in 0 ..< len_ {
		g := f32(i) / f32(len_)
		f := fade_in ? a + i : b - 1 - i
		s.data[f * 2] *= g
		s.data[f * 2 + 1] *= g
	}
}

sample_normalized :: proc(s: ^Sample, f0, f1: int, target_db: f32 = -1) -> ^Sample {
	out := sample_clone(s)
	p, _ := sample_range_level(s, f0, f1)
	if p > 1e-6 {
		g := db_to_lin(target_db) / p
		for &v in out.data do v *= g
	}
	sample_finalize(out)
	return out
}

sample_reversed :: proc(s: ^Sample) -> ^Sample {
	out := sample_make(s.frames, s.name)
	for f in 0 ..< s.frames {
		src := s.frames - 1 - f
		out.data[f * 2] = s.data[src * 2]
		out.data[f * 2 + 1] = s.data[src * 2 + 1]
	}
	sample_finalize(out)
	return out
}

sample_faded :: proc(s: ^Sample, f0, f1: int, fade_in: bool) -> ^Sample {
	out := sample_clone(s)
	n := clamp((f1 - f0) / 20, SAMPLE_RATE / 500, SAMPLE_RATE / 2)
	apply_fade(out, f0, f1, fade_in, n)
	sample_finalize(out)
	return out
}

// a slice copy with a tiny fade at both ends to avoid clicks
sample_slice_copy :: proc(s: ^Sample, f0, f1: int, name: string) -> ^Sample {
	out := sample_clone(s, f0, f1)
	delete(out.name)
	out.name = strings.clone(name)
	apply_fade(out, 0, out.frames, true, min(out.frames / 4, SAMPLE_RATE / 2000))
	apply_fade(out, 0, out.frames, false, min(out.frames / 4, SAMPLE_RATE / 500))
	sample_finalize(out)
	return out
}

// ---------------------------------------------------------------- analysis

Analysis :: struct {
	frames:      int,
	seconds:     f64,
	peak_db:     f32,
	rms_db:      f32,
	clipped:     int,
	dc:          f32,
	first_ms:    f64,
	onsets_ms:   [dynamic]f64,
	silent:      bool,
}

// Energy-jump onset detector.  sensitivity 0..1 (higher finds more onsets).
detect_onsets :: proc(s: ^Sample, f0, f1: int, sensitivity: f32 = 0.5, allocator := context.allocator) -> [dynamic]int {
	out := make([dynamic]int, allocator)
	a := clamp(f0, 0, s.frames)
	b := clamp(f1, a, s.frames)
	HOP :: 240 // 5 ms
	ratio := lerpf(10, 1.8, clampf(sensitivity, 0, 1))
	floor := db_to_lin(-50)
	floor2 := floor * floor
	prev1, prev2: f32 = 0, 0
	last := -1_000_000
	min_gap := SAMPLE_RATE * 30 / 1000
	for h := a; h < b; h += HOP {
		e: f32 = 0
		hb := min(h + HOP, b)
		pk: f32 = 0
		for f in h ..< hb {
			m := (s.data[f * 2] + s.data[f * 2 + 1]) * 0.5
			e += m * m
			pk = max(pk, abs(m))
		}
		e /= f32(max(hb - h, 1))
		ref := max(prev1, prev2)
		if e > floor2 && e > ref * ratio * ratio && h - last >= min_gap {
			// refine: first sample in [h - HOP, hb) above 20% of the local peak
			thr := max(pk * 0.2, floor)
			on := h
			for f in max(h - HOP, a) ..< hb {
				m := abs((s.data[f * 2] + s.data[f * 2 + 1]) * 0.5)
				if m >= thr {
					on = f
					break
				}
			}
			if on - last >= min_gap {
				append(&out, on)
				last = on
			}
		}
		prev2 = prev1
		prev1 = e
	}
	return out
}

analyze_sample :: proc(s: ^Sample) -> Analysis {
	an: Analysis
	an.frames = s.frames
	an.seconds = f64(s.frames) / SAMPLE_RATE
	peak: f32 = 0
	acc: f64 = 0
	dc: f64 = 0
	for v in s.data {
		peak = max(peak, abs(v))
		acc += f64(v) * f64(v)
		dc += f64(v)
		if abs(v) >= 0.9999 do an.clipped += 1
	}
	n := max(len(s.data), 1)
	an.peak_db = lin_to_db(peak)
	an.rms_db = lin_to_db(f32(math.sqrt(acc / f64(n))))
	an.dc = f32(dc / f64(n))
	an.silent = peak < db_to_lin(-60)
	ff := first_frame_above(s, db_to_lin(-60))
	an.first_ms = ff < s.frames ? f64(ff) * 1000 / SAMPLE_RATE : -1
	ons := detect_onsets(s, 0, s.frames, 0.5)
	defer delete(ons)
	for o in ons do append(&an.onsets_ms, f64(o) * 1000 / SAMPLE_RATE)
	return an
}
