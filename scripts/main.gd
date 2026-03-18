extends Control

@onready var song_list: ItemList = $HSplitContainer/SongPanel/VBoxContainer/SongList
@onready var cassette_player: Node2D = $HSplitContainer/PlayerPanel/CenterContainer/CassettePlayer
@onready var title_label: Label = $HSplitContainer/SongPanel/VBoxContainer/TitleLabel
@onready var player_panel: PanelContainer = $HSplitContainer/PlayerPanel

var music_files: Array[String] = []

func _ready() -> void:
	_setup_audio_bus()
	_scan_music_folder()
	# Double-click a track to load and play it
	song_list.item_activated.connect(_on_song_activated)
	# Set up drag-and-drop: drag tracks from the list onto the player
	song_list.set_drag_forwarding(_get_song_drag_data, _list_can_drop, _list_drop)
	# Containers default to MOUSE_FILTER_STOP, which blocks Godot's drag
	# traversal from ever reaching _can_drop_data on this (Main) node.
	# Setting PASS lets drops bubble up through the player-side containers.
	($HSplitContainer as Control).mouse_filter = Control.MOUSE_FILTER_PASS
	player_panel.mouse_filter = Control.MOUSE_FILTER_PASS
	($HSplitContainer/PlayerPanel/CenterContainer as Control).mouse_filter = Control.MOUSE_FILTER_PASS

# --- Drag-and-drop -------------------------------------------------------

func _get_song_drag_data(at_position: Vector2) -> Variant:
	var idx := song_list.get_item_at_position(at_position, true)
	if idx < 0 or idx >= music_files.size():
		return null
	# Show a small label as the drag preview
	var preview := Label.new()
	preview.text = "♫ " + song_list.get_item_text(idx)
	set_drag_preview(preview)
	return {"index": idx, "path": music_files[idx]}

# The list itself is not a drop target
func _list_can_drop(_at_position: Vector2, _data: Variant) -> bool:
	return false

func _list_drop(_at_position: Vector2, _data: Variant) -> void:
	pass

# Main (root Control) acts as the drop target for the whole screen.
# Godot walks up the Control tree until it finds a node returning true,
# so this catches drops anywhere; we gate it to the player panel area.
func _can_drop_data(_at_position: Vector2, data: Variant) -> bool:
	if not (data is Dictionary and data.has("path")):
		return false
	var over_player := player_panel.get_global_rect().has_point(get_global_mouse_position())
	cassette_player.highlight_window(over_player)
	return over_player

func _drop_data(_at_position: Vector2, data: Variant) -> void:
	cassette_player.highlight_window(false)
	cassette_player.load_tape(data["path"])
	# play_tape() not needed — load_tape runs the insert sequence then auto-plays

func _notification(what: int) -> void:
	# Clean up highlight if drag is cancelled without dropping
	if what == NOTIFICATION_DRAG_END:
		cassette_player.highlight_window(false)

# --- Double-click --------------------------------------------------------

func _on_song_activated(index: int) -> void:
	if index >= 0 and index < music_files.size():
		cassette_player.load_tape(music_files[index])
		# play_tape() not needed — load_tape runs the insert sequence then auto-plays

# --- Setup ---------------------------------------------------------------

func _setup_audio_bus() -> void:
	var tape_bus_idx := AudioServer.bus_count
	AudioServer.add_bus()
	AudioServer.set_bus_name(tape_bus_idx, "Tape")
	AudioServer.set_bus_send(tape_bus_idx, "Master")

	var lpf := AudioEffectLowPassFilter.new()
	lpf.cutoff_hz = 4500.0
	AudioServer.add_bus_effect(tape_bus_idx, lpf)

	var dist := AudioEffectDistortion.new()
	dist.mode = AudioEffectDistortion.MODE_OVERDRIVE
	dist.drive = 0.15
	AudioServer.add_bus_effect(tape_bus_idx, dist)

	var chorus := AudioEffectChorus.new()
	chorus.voice_count = 2
	chorus.set("voice/1/rate_hz", 0.8)
	chorus.set("voice/1/depth_ms", 1.5)
	chorus.set("voice/1/level_db", -6.0)
	AudioServer.add_bus_effect(tape_bus_idx, chorus)

func _scan_music_folder() -> void:
	var dir := DirAccess.open("res://music")
	if dir == null:
		title_label.text = "TAPES\n(put .ogg/.mp3 in res://music/)"
		return

	dir.list_dir_begin()
	var file_name := dir.get_next()
	while file_name != "":
		if not dir.current_is_dir():
			var ext := file_name.get_extension().to_lower()
			if ext in ["ogg", "mp3", "wav"]:
				music_files.append("res://music/" + file_name)
				song_list.add_item(file_name.get_basename())
		file_name = dir.get_next()
	dir.list_dir_end()

	if music_files.is_empty():
		title_label.text = "TAPES\n(no music found)"
