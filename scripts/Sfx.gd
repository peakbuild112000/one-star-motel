extends Node
## Procedural sound effects + tiny juice helpers. No external audio files.

var _players: Array[AudioStreamPlayer] = []
var _music: AudioStreamPlayer
var _music_time: float = 0.0
var _music_on: bool = false
var _noise_seed: int = 12345


func _ready() -> void:
	for i in 10:
		var p := AudioStreamPlayer.new()
		p.bus = "Master"
		add_child(p)
		_players.append(p)
	_music = AudioStreamPlayer.new()
	_music.volume_db = -10.0
	add_child(_music)
	# music starts/stops based on state


func _process(delta: float) -> void:
	if _music_on and Game.music_enabled:
		if not _music.playing:
			_play_music_tick()
	else:
		if _music.playing:
			_music.stop()


func set_music(on: bool) -> void:
	_music_on = on
	if not on and _music.playing:
		_music.stop()


func _play_music_tick() -> void:
	# A tiny looping bouncy jingle generated on the fly.
	var sr := 22050
	var length := 1.6
	var frames := int(sr * length)
	var playback := AudioStreamGenerator.new()
	playback.mix_rate = sr
	playback.buffer_length = length
	_music.stream = playback
	_music.volume_db = -12.0
	_music.play()
	var pb: AudioStreamGeneratorPlayback = _music.get_stream_playback()
	var notes := [220.0, 277.18, 329.63, 440.0, 329.63, 277.18, 220.0, 277.18]
	var step := frames / notes.size()
	for i in frames:
		var ni: int = clampi(int(i / step), 0, notes.size() - 1)
		var f: float = notes[ni]
		var t := float(i) / sr
		var env := 1.0
		var local := float(i % step) / float(step)
		env = clampf(1.0 - local * 0.9, 0.0, 1.0)
		var s := sin(TAU * f * t) * 0.18 + sin(TAU * f * 2.0 * t) * 0.05
		# little bass thump on beat
		if i % step < 900:
			s += sin(TAU * 110.0 * t) * 0.08 * (1.0 - float(i % step) / 900.0)
		s *= env * 0.35
		pb.push_frame(Vector2(s, s))


func play(name: String, volume: float = 0.0, pitch: float = 1.0) -> void:
	if not Game.sfx_enabled:
		return
	var p := _free_player()
	if p == null:
		return
	var stream := _make_stream(name, pitch)
	if stream == null:
		return
	p.stream = stream
	p.volume_db = volume
	p.pitch_scale = 1.0
	p.play()


func _free_player() -> AudioStreamPlayer:
	for p in _players:
		if not p.playing:
			return p
	return _players[0]


func _make_stream(name: String, pitch: float) -> AudioStreamWAV:
	var sr := 22050
	var data: PackedByteArray
	match name:
		"pickup":
			data = _tone(sr, 0.12, 440.0 * pitch, 880.0 * pitch, 0.35, "up")
		"drop":
			data = _tone(sr, 0.1, 260.0 * pitch, 120.0 * pitch, 0.28, "down")
		"mop":
			data = _noise(sr, 0.16, 0.35) ; _mix_tone(data, sr, 180.0, 0.1)
		"spray":
			data = _noise(sr, 0.22, 0.25)
		"foam":
			data = _noise(sr, 0.28, 0.30) ; _mix_tone(data, sr, 120.0, 0.12)
		"ding":
			data = _tone(sr, 0.35, 880.0 * pitch, 660.0 * pitch, 0.35, "bell")
		"trap":
			data = _tone(sr, 0.12, 180.0, 70.0, 0.5, "down")
		"hit":
			data = _noise(sr, 0.08, 0.4)
		"slip":
			data = _tone(sr, 0.25, 500.0, 1200.0, 0.25, "up")
		"fire":
			data = _noise(sr, 0.18, 0.22)
		"clean":
			data = _tone(sr, 0.2, 523.25, 783.99, 0.28, "up")
		"alert":
			data = _tone(sr, 0.35, 500.0, 700.0, 0.32, "siren")
		"bad":
			data = _tone(sr, 0.3, 180.0, 90.0, 0.35, "down")
		"good":
			data = _tone(sr, 0.35, 440.0, 880.0, 0.3, "up")
		"join":
			data = _tone(sr, 0.2, 330.0, 660.0, 0.28, "up")
		"dash":
			data = _noise(sr, 0.12, 0.2)
		"pop":
			data = _tone(sr, 0.08, 700.0, 300.0, 0.35, "down")
		"tick":
			data = _tone(sr, 0.04, 900.0, 900.0, 0.2, "flat")
		_:
			data = _tone(sr, 0.1, 440.0, 440.0, 0.2, "flat")
	var stream := AudioStreamWAV.new()
	stream.format = AudioStreamWAV.FORMAT_16_BITS
	stream.mix_rate = sr
	stream.stereo = false
	stream.data = data
	return stream


func _tone(sr: int, dur: float, f0: float, f1: float, amp: float, shape: String) -> PackedByteArray:
	var n := int(sr * dur)
	var out := PackedByteArray()
	out.resize(n * 2)
	for i in n:
		var t := float(i) / float(sr)
		var k := float(i) / float(maxi(1, n - 1))
		var f := lerpf(f0, f1, k)
		if shape == "bell":
			f = f0
		var env := pow(1.0 - k, 2.0)
		if shape == "siren":
			env = 0.8
			f = lerpf(f0, f1, 0.5 + 0.5 * sin(TAU * 6.0 * t))
		elif shape == "flat":
			env = 1.0 - k
		var s := sin(TAU * f * t) * amp * env
		if shape == "bell":
			s += sin(TAU * f * 2.0 * t) * amp * 0.25 * env
		var v := int(clampf(s, -1.0, 1.0) * 32767.0)
		out.encode_s16(i * 2, v)
	return out


func _noise(sr: int, dur: float, amp: float) -> PackedByteArray:
	var n := int(sr * dur)
	var out := PackedByteArray()
	out.resize(n * 2)
	var rng := RandomNumberGenerator.new()
	rng.seed = _noise_seed
	_noise_seed += 1
	for i in n:
		var k := float(i) / float(maxi(1, n - 1))
		var env := pow(1.0 - k, 1.5)
		var s := rng.randf_range(-1.0, 1.0) * amp * env
		var v := int(clampf(s, -1.0, 1.0) * 32767.0)
		out.encode_s16(i * 2, v)
	return out


func _mix_tone(data: PackedByteArray, sr: int, freq: float, amp: float) -> void:
	var n := data.size() / 2
	for i in n:
		var t := float(i) / float(sr)
		var k := float(i) / float(maxi(1, n - 1))
		var s := sin(TAU * freq * t) * amp * (1.0 - k)
		var cur := data.decode_s16(i * 2)
		var v := int(clampf(float(cur) / 32767.0 + s, -1.0, 1.0) * 32767.0)
		data.encode_s16(i * 2, v)
