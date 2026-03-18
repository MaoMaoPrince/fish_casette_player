extends Node2D

enum State { EMPTY, LOADING, STOPPED, PLAYING }

# -- Node refs --
@onready var left_spool:   Sprite2D          = $TapeWindow/LeftSpool
@onready var right_spool:  Sprite2D          = $TapeWindow/RightSpool
@onready var audio_player: AudioStreamPlayer = $AudioStreamPlayer
@onready var cassette_body: Sprite2D         = $TapeWindow/CassetteBody
@onready var tape_window:  Sprite2D          = $TapeWindow
@onready var play_button:  Area2D            = $PlayButton
@onready var stop_button:  Area2D            = $StopButton

# -- Playback state --
var current_state: State = State.EMPTY
var spool_speed: float = 3.0

# -- SFX player (mechanical insert sound, bypasses Tape bus) --
var _sfx_player: AudioStreamPlayer

# -- Tape hiss (AudioStreamGenerator runs every _process frame) --
var _hiss_player:   AudioStreamPlayer
var _hiss_playback: AudioStreamGeneratorPlayback
var _hiss_vol:        float = 0.0   # actual amplitude (smoothed each frame)
var _hiss_vol_target: float = 0.0   # what we're moving towards
var _hiss_hp_state:   float = 0.0   # 1-pole high-pass filter memory
var _pop_env:         float = 0.0   # crackle pop envelope (decays per-sample)
var _crackle_rate:    float = 0.0   # pops per second

# -- Insert sequence --
# Phase 0 = idle  1 = mechanical burst  2 = startup crackle  3 = done
var _seq_phase:    int    = 0
var _seq_timer:    float  = 0.0
var _pending_path: String = ""

const SAMPLE_RATE    := 44100.0
const POP_DECAY      := 0.993       # half-life ~100 samples (~2ms) — audible through LPF
const HISS_VOLUME_DB := -20.0

# -------------------------------------------------------------------------

func _ready() -> void:
	audio_player.finished.connect(_on_audio_finished)
	audio_player.bus = "Tape"
	_setup_sfx_player()
	_setup_hiss_player()
	_update_visuals()

func _setup_sfx_player() -> void:
	_sfx_player = AudioStreamPlayer.new()
	_sfx_player.bus = "Master"   # clean — no lo-fi tape effects on the insert sound
	_sfx_player.volume_db = 0.0
	var stream := load("res://assets/audio/sfx/edit_tape.mp3") as AudioStream
	if stream:
		_sfx_player.stream = stream
	add_child(_sfx_player)

func _setup_hiss_player() -> void:
	var gen := AudioStreamGenerator.new()
	gen.mix_rate     = SAMPLE_RATE
	gen.buffer_length = 0.1          # 100 ms ring buffer
	_hiss_player        = AudioStreamPlayer.new()
	_hiss_player.stream    = gen
	_hiss_player.bus       = "Tape"  # gets lo-fi LPF + distortion + chorus
	_hiss_player.volume_db = HISS_VOLUME_DB
	add_child(_hiss_player)
	_hiss_player.play()
	_hiss_playback = _hiss_player.get_stream_playback()

# -------------------------------------------------------------------------

func _process(delta: float) -> void:
	_tick_sequence(delta)
	_smooth_hiss(delta)
	_fill_hiss_buffer()

	if current_state == State.PLAYING:
		left_spool.rotation  += spool_speed * delta
		right_spool.rotation += spool_speed * delta

# Smoothly move actual hiss amplitude toward target (speed = units/sec)
func _smooth_hiss(delta: float) -> void:
	_hiss_vol = move_toward(_hiss_vol, _hiss_vol_target, delta * 2.5)

# Push audio frames into the generator ring buffer every process tick.
# Generates band-pass noise (tape hiss) + decaying pop spikes (crackle).
func _fill_hiss_buffer() -> void:
	if _hiss_playback == null:
		return
	var frames := _hiss_playback.get_frames_available()
	for _i in frames:
		# White noise → high-pass to emphasise the airy "hiss" quality
		var white := randf_range(-1.0, 1.0)
		_hiss_hp_state += (white - _hiss_hp_state) * 0.12
		var hiss := (white - _hiss_hp_state) * _hiss_vol

		# Crackle pop: random trigger, exponential decay envelope
		if _crackle_rate > 0.0 and randf() < (_crackle_rate / SAMPLE_RATE):
			_pop_env = randf_range(0.6, 1.0) * (1.0 if randf() > 0.5 else -1.0)
		_pop_env *= POP_DECAY

		_hiss_playback.push_frame(Vector2(clamp(hiss + _pop_env, -1.0, 1.0),
										  clamp(hiss + _pop_env, -1.0, 1.0)))

# -------------------------------------------------------------------------
# Insert sequence state machine
# -------------------------------------------------------------------------

func _tick_sequence(delta: float) -> void:
	if _seq_phase == 0:
		return
	_seq_timer -= delta

	match _seq_phase:
		1:
			# Mechanical burst — loud static crunch
			_crackle_rate = 120.0
			if _seq_timer <= 0.0:
				_seq_phase       = 2
				_seq_timer       = 1.1
				_hiss_vol_target = 0.35   # crackle settles a bit
		2:
			# Startup crackle — pops taper off as tape "warms up"
			var t := 1.0 - (_seq_timer / 1.1)          # 0 → 1 over the phase
			_crackle_rate    = lerpf(80.0, 2.0, t)
			_hiss_vol_target = lerpf(0.35, 0.2, t)
			if _seq_timer <= 0.0:
				_begin_playback()

func _begin_playback() -> void:
	_seq_phase    = 0
	_crackle_rate = 2.5          # occasional gentle pop while playing
	var stream := load(_pending_path) as AudioStream
	if stream:
		audio_player.stream = stream
		audio_player.play()
		current_state    = State.PLAYING
		_hiss_vol_target = 0.18  # soft continuous hiss under music
	else:
		current_state    = State.EMPTY
		_hiss_vol_target = 0.0
	_pending_path = ""
	_update_visuals()

# -------------------------------------------------------------------------
# Public API
# -------------------------------------------------------------------------

func load_tape(audio_path: String) -> void:
	# Interrupt anything currently playing
	if current_state == State.PLAYING or current_state == State.LOADING:
		audio_player.stop()
		_seq_phase = 0
	# Kick off the insert sequence; _begin_playback() fires at the end
	_pending_path    = audio_path
	_seq_phase       = 1
	_seq_timer       = 0.28      # mechanical burst duration
	_hiss_vol_target = 0.75      # loud static on insert
	current_state    = State.LOADING
	# Play the real mechanical insert sound (clean, no tape bus effects)
	if _sfx_player and _sfx_player.stream:
		_sfx_player.play()
	_update_visuals()

func play_tape() -> void:
	# Resume from STOPPED (manual play button after a stop)
	if current_state == State.STOPPED:
		audio_player.play()
		current_state    = State.PLAYING
		_hiss_vol_target = 0.18
		_crackle_rate    = 2.5
		_update_visuals()

func stop_tape() -> void:
	if current_state == State.PLAYING or current_state == State.LOADING:
		audio_player.stop()
		_seq_phase       = 0
		_pending_path    = ""
		_crackle_rate    = 0.0
		_hiss_vol_target = 0.0
		current_state    = State.STOPPED
		_update_visuals()

func highlight_window(on: bool) -> void:
	tape_window.self_modulate = Color(1.4, 1.4, 0.5) if on else Color.WHITE

# -------------------------------------------------------------------------

func _update_visuals() -> void:
	var has_tape := current_state != State.EMPTY
	cassette_body.visible = has_tape
	left_spool.visible    = has_tape
	right_spool.visible   = has_tape

func _input(event: InputEvent) -> void:
	if not (event is InputEventMouseButton
			and event.pressed
			and event.button_index == MOUSE_BUTTON_LEFT):
		return
	var mouse_pos := get_global_mouse_position()
	var play_rect := Rect2(play_button.global_position - Vector2(20.0, 15.0), Vector2(40.0, 30.0))
	var stop_rect := Rect2(stop_button.global_position - Vector2(15.0, 15.0), Vector2(30.0, 30.0))
	if play_rect.has_point(mouse_pos):
		play_tape()
	elif stop_rect.has_point(mouse_pos):
		stop_tape()

func _on_audio_finished() -> void:
	current_state    = State.STOPPED
	_hiss_vol_target = 0.0
	_crackle_rate    = 0.0
	_update_visuals()
