package zzla

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:sys/posix"
import "core:simd/x86"
import ma "vendor:miniaudio"

// ---------------------------------------------------------------- playback

Audio_Out :: struct {
	ctx:          ma.context_type,
	dev:          ma.device,
	open:         bool,
	backend:      string,
	period:       int,
	engine:       ^Engine,
	odin_ctx:     runtime.Context,
	device_name:  string,
	bluetooth:    bool,
}

@(private = "file", enable_target_feature = "sse")
audio_callback :: proc "c" (dev: ^ma.device, out, inp: rawptr, frames: u32) {
	ao := (^Audio_Out)(dev.pUserData)
	when ODIN_ARCH == .amd64 {
		// flush denormals to zero (FTZ | DAZ)
		x86._mm_setcsr(x86._mm_getcsr() | 0x8040)
	}
	n := int(frames)
	buf := ([^]f32)(out)[:n * 2]
	engine_process(ao.engine, buf, n)
}

backend_label :: proc(b: ma.backend) -> string {
	#partial switch b {
	case .jack: return "jack"
	case .alsa: return "alsa"
	case .pulseaudio: return "pulse"
	case .null: return "null"
	}
	return "other"
}

// Opens the output.  backend_pref: "auto" | "jack" | "alsa" | "pulse" | "null"
audio_out_open :: proc(ao: ^Audio_Out, e: ^Engine, period: int, backend_pref := "auto") -> (ok: bool, err: string) {
	ao.engine = e
	ao.odin_ctx = context
	ao.period = period
	// ask PipeWire for a small quantum before the JACK client connects
	lat := fmt.ctprintf("%d/%d", period, SAMPLE_RATE)
	posix.setenv("PIPEWIRE_LATENCY", lat, true)

	order: []ma.backend
	switch backend_pref {
	case "jack": order = {.jack}
	case "alsa": order = {.alsa}
	case "pulse": order = {.pulseaudio}
	case "null": order = {.null}
	case: order = {.jack, .alsa, .pulseaudio}
	}
	errs := strings.builder_make(context.temp_allocator)
	for b in order {
		backends := [1]ma.backend{b}
		ccfg := ma.context_config_init()
		ccfg.jack.pClientName = "zzla"
		ccfg.pulse.pApplicationName = "zzla"
		ccfg.threadPriority = .realtime
		if ma.context_init(&backends[0], 1, &ccfg, &ao.ctx) != .SUCCESS {
			fmt.sbprintf(&errs, "%s: no context; ", backend_label(b))
			continue
		}
		cfg := ma.device_config_init(.playback)
		cfg.playback.format = .f32
		cfg.playback.channels = 2
		cfg.sampleRate = SAMPLE_RATE
		cfg.periodSizeInFrames = u32(period)
		cfg.periods = 2
		cfg.performanceProfile = .low_latency
		cfg.noPreSilencedOutputBuffer = true
		cfg.noClip = true
		cfg.noFixedSizedCallback = true
		cfg.dataCallback = audio_callback
		cfg.pUserData = ao
		if r := ma.device_init(&ao.ctx, &cfg, &ao.dev); r != .SUCCESS {
			fmt.sbprintf(&errs, "%s: %v; ", backend_label(b), r)
			ma.context_uninit(&ao.ctx)
			continue
		}
		if r := ma.device_start(&ao.dev); r != .SUCCESS {
			fmt.sbprintf(&errs, "%s: start %v; ", backend_label(b), r)
			ma.device_uninit(&ao.dev)
			ma.context_uninit(&ao.ctx)
			continue
		}
		ao.open = true
		ao.backend = backend_label(b)
		ao.period = int(ao.dev.playback.internalPeriodSizeInFrames)
		if ao.period <= 0 do ao.period = period
		// estimated output latency for lining up recorded hits: one period in
		// flight plus one in the device
		e.out_latency = ao.period * 2
		return true, ""
	}
	return false, strings.to_string(errs)
}

audio_out_close :: proc(ao: ^Audio_Out) {
	if !ao.open do return
	ma.device_uninit(&ao.dev)
	ma.context_uninit(&ao.ctx)
	ao.open = false
}

// Uses the pulse backend just to look at the default sink (Bluetooth?).
detect_default_sink :: proc() -> (name: string, bluetooth: bool) {
	backends := [1]ma.backend{.pulseaudio}
	ctx: ma.context_type
	if ma.context_init(&backends[0], 1, nil, &ctx) != .SUCCESS do return "", false
	defer ma.context_uninit(&ctx)
	pinfos: [^]ma.device_info
	pcount: u32
	cinfos: [^]ma.device_info
	ccount: u32
	if ma.context_get_devices(&ctx, &pinfos, &pcount, &cinfos, &ccount) != .SUCCESS do return "", false
	for i in 0 ..< int(pcount) {
		if !pinfos[i].isDefault do continue
		n := strings.clone_from_cstring(cstring(&pinfos[i].name[0]))
		id := strings.to_lower(string(cstring(&pinfos[i].id.pulse[0])), context.temp_allocator)
		ln := strings.to_lower(n, context.temp_allocator)
		bt := strings.contains(id, "bluez") || strings.contains(ln, "bluetooth") || strings.contains(ln, "airpods") || strings.contains(ln, "buds")
		return n, bt
	}
	return "", false
}

// ---------------------------------------------------------------- capture (recording)

Capture_Source :: struct {
	name:    string,
	id:      ma.device_id,
	monitor: bool,
	is_default: bool,
}

capture_list_sources :: proc(allocator := context.allocator) -> [dynamic]Capture_Source {
	out := make([dynamic]Capture_Source, allocator)
	backends := [1]ma.backend{.pulseaudio}
	ctx: ma.context_type
	if ma.context_init(&backends[0], 1, nil, &ctx) != .SUCCESS do return out
	defer ma.context_uninit(&ctx)
	pinfos: [^]ma.device_info
	pcount: u32
	cinfos: [^]ma.device_info
	ccount: u32
	if ma.context_get_devices(&ctx, &pinfos, &pcount, &cinfos, &ccount) != .SUCCESS do return out
	for i in 0 ..< int(ccount) {
		n := strings.clone_from_cstring(cstring(&cinfos[i].name[0]), allocator)
		id := string(cstring(&cinfos[i].id.pulse[0]))
		mon := strings.has_suffix(id, ".monitor") || strings.has_prefix(n, "Monitor of")
		append(&out, Capture_Source{n, cinfos[i].id, mon, bool(cinfos[i].isDefault)})
	}
	return out
}

Audio_In :: struct {
	ctx:   ma.context_type,
	dev:   ma.device,
	open:  bool,
	ring:  Float_Ring,
	level: u32, // f32 bits, peak since last read
	name:  string,
}

@(private = "file")
capture_callback :: proc "c" (dev: ^ma.device, out, inp: rawptr, frames: u32) {
	ai := (^Audio_In)(dev.pUserData)
	n := int(frames)
	data := ([^]f32)(inp)[:n * 2]
	float_ring_write(&ai.ring, data)
	pk: f32 = 0
	for v in data do pk = max(pk, abs(v))
	cur := transmute(f32)ai.level
	if pk > cur do ai.level = transmute(u32)pk
}

// source_index < 0 -> default input
audio_in_open :: proc(ai: ^Audio_In, src: ^Capture_Source) -> (ok: bool, err: string) {
	float_ring_init(&ai.ring, 1 << 20) // ~10 s stereo
	backends := [1]ma.backend{.pulseaudio}
	ccfg := ma.context_config_init()
	ccfg.pulse.pApplicationName = "zzla"
	if ma.context_init(&backends[0], 1, &ccfg, &ai.ctx) != .SUCCESS {
		float_ring_destroy(&ai.ring)
		return false, "cannot open the pulse/pipewire context for recording"
	}
	cfg := ma.device_config_init(.capture)
	cfg.capture.format = .f32
	cfg.capture.channels = 2
	cfg.sampleRate = SAMPLE_RATE
	cfg.periodSizeInFrames = 512
	cfg.dataCallback = capture_callback
	cfg.pUserData = ai
	if src != nil do cfg.capture.pDeviceID = &src.id
	if r := ma.device_init(&ai.ctx, &cfg, &ai.dev); r != .SUCCESS {
		ma.context_uninit(&ai.ctx)
		float_ring_destroy(&ai.ring)
		return false, fmt.tprintf("cannot open recording device (%v)", r)
	}
	if r := ma.device_start(&ai.dev); r != .SUCCESS {
		ma.device_uninit(&ai.dev)
		ma.context_uninit(&ai.ctx)
		float_ring_destroy(&ai.ring)
		return false, fmt.tprintf("cannot start recording (%v)", r)
	}
	ai.open = true
	ai.name = src != nil ? src.name : "default input"
	return true, ""
}

audio_in_close :: proc(ai: ^Audio_In) {
	if !ai.open do return
	ma.device_uninit(&ai.dev)
	ma.context_uninit(&ai.ctx)
	float_ring_destroy(&ai.ring)
	ai.open = false
}
