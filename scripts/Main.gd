extends Node2D
## One-Star Motel - complete invite-code-only co-op friendslop game.
## Host-authoritative sim, 2D top-down, procedural art/audio/juice.

const W := 1280.0
const H := 720.0
const PLAY_TOP := 70.0
const PLAY_BOTTOM := 690.0
const PLAY_LEFT := 40.0
const PLAY_RIGHT := 1240.0

const ROOM_RECTS := [
	Rect2(70, 110, 320, 220),   # Room 101
	Rect2(480, 110, 320, 220),  # Room 102
	Rect2(890, 110, 320, 220),  # Room 103
	Rect2(70, 390, 520, 260),   # Lobby
	Rect2(690, 390, 520, 260),  # Service / supply
]
const ROOM_NAMES := ["ROOM 101", "ROOM 102", "ROOM 103", "LOBBY", "SUPPLY & SERVICE"]

const PLAYER_R := 18.0
const PLAYER_SPEED := 220.0
const DASH_SPEED := 560.0
const DASH_TIME := 0.16
const DASH_CD := 0.85

enum State { MENU, HOSTING, JOINING, LOBBY, PLAYING, SHIFT_END, MATCH_END }

var state: int = State.MENU
var _ui: Control
var _menu_panel: Control
var _lobby_panel: Control
var _join_panel: Control
var _hud_panel: Control
var _overlay_panel: Control
var _pause_panel: Control
var _status_label: Label
var _name_edit: LineEdit
var _code_edit: LineEdit
var _join_status: Label
var _host_code_label: Label
var _lobby_list: VBoxContainer
var _lobby_info: Label
var _overlay_title: Label
var _overlay_body: Label
var _overlay_button: Button

# sim
var rng := RandomNumberGenerator.new()
var players: Dictionary = {} # id -> player dict
var items: Array = [] # ground items
var messes: Array = [] # mess entities
var particles: Array = []
var float_texts: Array = []
var stars: int = 3
var shift: int = 1
var shift_time_left: float = Game.SHIFT_TIME
var chaos: float = 0.0
var inspector := {"active": false, "warning": 0.0, "stay": 0.0, "x": 640.0, "y": 640.0, "tx": 640.0, "ty": 640.0, "mood": "calm", "seen": 0}
var next_item_id := 1
var next_mess_id := 1
var spawn_timer := 2.5
var inspector_timer := 18.0
var shift_summary := ""
var match_summary := ""
var _shake: float = 0.0
var _hitstop: float = 0.0
var _time_scale: float = 1.0
var _send_timer: float = 0.0
var _pending_start := false
var _last_status := "Welcome to the worst motel on Earth."
var _shift_banner := ""
var _shift_banner_t := 0.0
var _web_dbg_timer := 0.0

# input
var _input_dir := Vector2.ZERO
var _input_dash := false
var _input_use := false
var _input_pick := false
var _input_aim := Vector2.RIGHT
var _use_was_down := false
var _pick_was_down := false
var _dash_was_down := false

# touch controls
var _touch_layer: Control
var _touch_dir := Vector2.ZERO
var _touch_dash := false
var _touch_use := false
var _touch_pick := false
var _joy_active := false
var _joy_index := -1
var _joy_center := Vector2(160, 560)
var _joy_pos := Vector2(160, 560)
var _joy_radius := 70.0

# local player convenience
func me() -> Dictionary:
	return players.get(Net.local_id, {})


func _ready() -> void:
	rng.randomize()
	_build_ui()
	_connect_net()
	_show_menu()
	Sfx.set_music(false)
	get_viewport().size_changed.connect(_fit_ui)
	_fit_ui()


func _fit_ui() -> void:
	if _ui == null:
		return
	var vp := get_viewport_rect().size
	var s := minf(minf(1.0, vp.x / W), vp.y / H)
	_ui.scale = Vector2(s, s)
	_ui.position = (vp - Vector2(W, H) * s) * 0.5


func _connect_net() -> void:
	Net.peer_joined.connect(_on_peer_joined)
	Net.peer_left.connect(_on_peer_left)
	Net.message_received.connect(_on_message)
	Net.status_changed.connect(_on_status)
	Net.connection_failed.connect(_on_connection_failed)
	Net.connected_to_host.connect(_on_connected_to_host)


func _process(delta: float) -> void:
	var real_delta := delta
	if _hitstop > 0.0:
		_hitstop -= real_delta
		delta = 0.0
	if _shake > 0.0:
		_shake = maxf(0.0, _shake - real_delta * 18.0)
	if _shift_banner_t > 0.0:
		_shift_banner_t -= real_delta

	_read_input(real_delta)

	match state:
		State.PLAYING:
			if Net.mode == "client":
				_send_input(delta)
				_client_local_tick(delta)
			else:
				# host or solo
				_simulate(delta)
				_send_timer -= real_delta
				if _send_timer <= 0.0:
					_send_timer = 0.08
					if Net.is_host():
						_broadcast_snapshot()
		State.LOBBY, State.HOSTING:
			pass

	_update_particles(real_delta)
	queue_redraw()
	_sync_ui()
	if OS.has_feature("web"):
		_publish_web_debug(real_delta)


func _publish_web_debug(delta: float) -> void:
	_web_dbg_timer -= delta
	if _web_dbg_timer > 0.0:
		return
	_web_dbg_timer = 0.25
	var cmd := str(JavaScriptBridge.eval("window.__osm_cmd || ''", true))
	if cmd != "":
		JavaScriptBridge.eval("window.__osm_cmd = ''")
		match cmd:
			"solo": _on_solo_pressed()
			"start": _on_start_pressed()
			"host": _on_host_pressed()
	var start_btn := _lobby_panel.find_child("StartBtn", true, false)
	var payload := {
		"state": state,
		"net_mode": Net.mode,
		"lobby_info": _lobby_info.text,
		"start_visible": start_btn.visible if start_btn else false,
		"lobby_visible": _lobby_panel.visible,
		"menu_visible": _menu_panel.visible,
		"status": _last_status,
	}
	JavaScriptBridge.eval("window.__osm = " + JSON.stringify(payload))


# ---------------- UI ----------------

func _build_ui() -> void:
	_ui = Control.new()
	_ui.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_ui.size = Vector2(W, H)
	_ui.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_ui)

	_menu_panel = _panel(Rect2(340, 90, 600, 560), "menu")
	_ui.add_child(_menu_panel)
	_build_menu()

	_join_panel = _panel(Rect2(340, 150, 600, 360), "join")
	_ui.add_child(_join_panel)
	_build_join()

	_lobby_panel = _panel(Rect2(290, 100, 700, 520), "lobby")
	_ui.add_child(_lobby_panel)
	_build_lobby()

	_hud_panel = Control.new()
	_hud_panel.set_anchors_preset(Control.PRESET_FULL_RECT)
	_hud_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_ui.add_child(_hud_panel)

	_overlay_panel = _panel(Rect2(290, 120, 700, 470), "overlay")
	_ui.add_child(_overlay_panel)
	_build_overlay()

	_pause_panel = _panel(Rect2(420, 180, 440, 320), "pause")
	_ui.add_child(_pause_panel)
	_build_pause()

	_status_label = Label.new()
	_status_label.position = Vector2(20, 690)
	_status_label.size = Vector2(1240, 24)
	_status_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_status_label.add_theme_color_override("font_color", Color(1, 0.95, 0.8, 0.9))
	_ui.add_child(_status_label)

	_build_touch_controls()


func _build_touch_controls() -> void:
	_touch_layer = Control.new()
	_touch_layer.name = "TouchLayer"
	_touch_layer.set_anchors_preset(Control.PRESET_FULL_RECT)
	_touch_layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_ui.add_child(_touch_layer)

	var mk_btn := func(label: String, pos: Vector2, size: Vector2, on_down: Callable, on_up: Callable) -> Button:
		var b := Button.new()
		b.text = label
		b.position = pos
		b.size = size
		b.focus_mode = Control.FOCUS_NONE
		b.modulate = Color(1,1,1,0.78)
		b.button_down.connect(on_down)
		b.button_up.connect(on_up)
		_touch_layer.add_child(b)
		return b

	mk_btn.call("DASH", Vector2(1030, 560), Vector2(100, 90), func(): _touch_dash = true, func(): _touch_dash = false)
	mk_btn.call("USE", Vector2(1140, 500), Vector2(110, 100), func(): _touch_use = true, func(): _touch_use = false)
	mk_btn.call("PICK", Vector2(1140, 610), Vector2(110, 80), func(): _touch_pick = true, func(): _touch_pick = false)

	var pause_btn := Button.new()
	pause_btn.text = "PAUSE"
	pause_btn.position = Vector2(1180, 8)
	pause_btn.size = Vector2(84, 40)
	pause_btn.focus_mode = Control.FOCUS_NONE
	pause_btn.pressed.connect(func():
		if state == State.PLAYING:
			_pause_panel.visible = not _pause_panel.visible
	)
	_touch_layer.add_child(pause_btn)

	var hint := Label.new()
	hint.name = "TouchHint"
	hint.text = "Drag left side to move"
	hint.position = Vector2(70, 650)
	hint.add_theme_color_override("font_color", Color(1,1,1,0.45))
	hint.add_theme_font_size_override("font_size", 14)
	_touch_layer.add_child(hint)


func _panel(rect: Rect2, pname: String) -> PanelContainer:
	var p := PanelContainer.new()
	p.name = pname
	p.position = rect.position
	p.size = rect.size
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.12, 0.1, 0.09, 0.94)
	style.border_color = Color(0.95, 0.75, 0.35, 0.9)
	style.set_border_width_all(3)
	style.set_corner_radius_all(14)
	p.add_theme_stylebox_override("panel", style)
	return p


func _vbox(parent: Control, pad: int = 18) -> VBoxContainer:
	var m := MarginContainer.new()
	m.add_theme_constant_override("margin_left", pad)
	m.add_theme_constant_override("margin_right", pad)
	m.add_theme_constant_override("margin_top", pad)
	m.add_theme_constant_override("margin_bottom", pad)
	m.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	m.size_flags_vertical = Control.SIZE_EXPAND_FILL
	parent.add_child(m)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 10)
	v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	m.add_child(v)
	return v


func _title(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l.add_theme_font_size_override("font_size", 34)
	l.add_theme_color_override("font_color", Color(1, 0.86, 0.42))
	return l


func _label(text: String, size := 18, color := Color(0.96, 0.93, 0.86)) -> Label:
	var l := Label.new()
	l.text = text
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", color)
	return l


func _button(text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(0, 44)
	b.pressed.connect(cb)
	return b


func _build_menu() -> void:
	var v := _vbox(_menu_panel, 22)
	v.add_child(_title("ONE-STAR MOTEL"))
	v.add_child(_label("A friendslop co-op where you hide the chaos from the inspector.", 17, Color(0.95, 0.84, 0.65)))
	v.add_child(_label("Multiplayer is invite-code only. No lobby browser. No randoms. Just your gremlins.", 14, Color(0.85, 0.8, 0.72)))

	var name_row := HBoxContainer.new()
	name_row.alignment = BoxContainer.ALIGNMENT_CENTER
	var nl := Label.new()
	nl.text = "Your name: "
	name_row.add_child(nl)
	_name_edit = LineEdit.new()
	_name_edit.text = Game.player_name
	_name_edit.custom_minimum_size = Vector2(220, 36)
	_name_edit.max_length = 14
	name_row.add_child(_name_edit)
	v.add_child(name_row)

	v.add_child(_button("HOST (GET INVITE CODE)", _on_host_pressed))
	v.add_child(_button("JOIN WITH INVITE CODE", _on_join_menu_pressed))
	v.add_child(_button("PLAY SOLO (PRACTICE)", _on_solo_pressed))
	v.add_child(_button("HOW TO PLAY", _on_how_pressed))

	var settings := HBoxContainer.new()
	settings.alignment = BoxContainer.ALIGNMENT_CENTER
	var music_btn := CheckButton.new()
	music_btn.text = "Music"
	music_btn.button_pressed = Game.music_enabled
	music_btn.toggled.connect(func(vv: bool): Game.music_enabled = vv)
	settings.add_child(music_btn)
	var sfx_btn := CheckButton.new()
	sfx_btn.text = "SFX"
	sfx_btn.button_pressed = Game.sfx_enabled
	sfx_btn.toggled.connect(func(vv: bool): Game.sfx_enabled = vv)
	settings.add_child(sfx_btn)
	var shake_btn := CheckButton.new()
	shake_btn.text = "Screen shake"
	shake_btn.button_pressed = Game.shake_enabled
	shake_btn.toggled.connect(func(vv: bool): Game.shake_enabled = vv)
	settings.add_child(shake_btn)
	v.add_child(settings)

	v.add_child(_button("QUIT", func(): get_tree().quit()))
	v.add_child(_label("Tip: host on your PC, send the code to friends, they paste it to join.", 13, Color(0.8, 0.75, 0.65)))
	if OS.has_feature("web"):
		v.add_child(_label("Web/mobile: joining works great. Hosting is desktop-only (browsers can't open a server).", 12, Color(1, 0.85, 0.55)))


func _build_join() -> void:
	var v := _vbox(_join_panel, 22)
	v.add_child(_title("JOIN A MOTEL"))
	v.add_child(_label("Paste the invite code from your host.", 16))
	_code_edit = LineEdit.new()
	_code_edit.placeholder_text = "SD1-XXXX-XXXX-XXXX-XXXX"
	_code_edit.custom_minimum_size = Vector2(0, 44)
	_code_edit.alignment = HORIZONTAL_ALIGNMENT_CENTER
	_code_edit.text = Game.last_join_code
	v.add_child(_code_edit)
	_join_status = _label("", 14, Color(1, 0.85, 0.5))
	v.add_child(_join_status)
	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_theme_constant_override("separation", 12)
	var join_btn := _button("JOIN", _on_join_pressed)
	join_btn.custom_minimum_size = Vector2(160, 44)
	var back_btn := _button("BACK", _on_back_menu)
	back_btn.custom_minimum_size = Vector2(160, 44)
	row.add_child(join_btn)
	row.add_child(back_btn)
	v.add_child(row)
	v.add_child(_label("Invite-code only. If it fails: make sure host is online and you copied the full code.", 13, Color(0.8, 0.75, 0.65)))


func _build_lobby() -> void:
	var v := _vbox(_lobby_panel, 22)
	v.add_child(_title("MOTEL LOBBY"))
	_lobby_info = _label("", 16, Color(0.95, 0.9, 0.75))
	v.add_child(_lobby_info)
	_host_code_label = _label("", 20, Color(1, 0.93, 0.5))
	v.add_child(_host_code_label)

	var code_row := HBoxContainer.new()
	code_row.alignment = BoxContainer.ALIGNMENT_CENTER
	var copy_btn := _button("COPY CODE", _on_copy_code)
	copy_btn.name = "CopyBtn"
	copy_btn.custom_minimum_size = Vector2(180, 40)
	code_row.add_child(copy_btn)
	v.add_child(code_row)

	v.add_child(_label("Crew:", 16, Color(1, 0.85, 0.45)))
	_lobby_list = VBoxContainer.new()
	_lobby_list.add_theme_constant_override("separation", 4)
	v.add_child(_lobby_list)

	var row := HBoxContainer.new()
	row.alignment = BoxContainer.ALIGNMENT_CENTER
	row.add_theme_constant_override("separation", 12)
	var start_btn := _button("START SHIFT", _on_start_pressed)
	start_btn.name = "StartBtn"
	start_btn.custom_minimum_size = Vector2(180, 44)
	var leave_btn := _button("LEAVE", _on_leave_pressed)
	leave_btn.custom_minimum_size = Vector2(180, 44)
	row.add_child(start_btn)
	row.add_child(leave_btn)
	v.add_child(row)
	v.add_child(_label("1-4 players. Friends join with the invite code. Solo works too.", 13, Color(0.8, 0.75, 0.65)))


func _build_overlay() -> void:
	var v := _vbox(_overlay_panel, 24)
	_overlay_title = _title("")
	v.add_child(_overlay_title)
	_overlay_body = _label("", 18)
	v.add_child(_overlay_body)
	_overlay_button = _button("OK", _on_overlay_ok)
	v.add_child(_overlay_button)
	var back := _button("BACK TO MENU", _on_back_menu)
	v.add_child(back)


func _build_pause() -> void:
	var v := _vbox(_pause_panel, 20)
	v.add_child(_title("PAUSED"))
	var resume := _button("RESUME", func(): _pause_panel.visible = false)
	v.add_child(resume)
	var leave := _button("LEAVE TO MENU", _on_leave_pressed)
	v.add_child(leave)
	_pause_panel.visible = false


func _sync_ui() -> void:
	_menu_panel.visible = state == State.MENU
	_join_panel.visible = state == State.JOINING
	_lobby_panel.visible = state in [State.HOSTING, State.LOBBY]
	_overlay_panel.visible = state in [State.SHIFT_END, State.MATCH_END] or (state == State.MENU and _overlay_title.text == "HOW TO PLAY" and _overlay_panel.get_meta("show_how", false))
	# hide overlay in normal menu
	if state == State.MENU:
		_overlay_panel.visible = _overlay_panel.get_meta("show_how", false)
	_hud_panel.visible = state == State.PLAYING
	_status_label.text = _last_status
	if _touch_layer:
		_touch_layer.visible = state == State.PLAYING
		# show hint only on touch/mobile
		var hint := _touch_layer.find_child("TouchHint", true, false)
		if hint:
			var show_touch := DisplayServer.is_touchscreen_available() or OS.has_feature("web") or OS.has_feature("mobile")
			hint.visible = show_touch

	if _lobby_panel.visible:
		var i_can_start := Net.is_host() or Net.mode == "none"
		if Net.mode == "none":
			_host_code_label.text = "(solo practice — no invite code)"
			_lobby_info.text = "Solo practice. Click START SHIFT when you're ready."
		elif Net.is_host():
			_host_code_label.text = Net.room_code
			_lobby_info.text = "Share this invite code with friends. They join by pasting it."
		else:
			_host_code_label.text = ""
			_lobby_info.text = "You're in the motel. Waiting for the host to start the shift..."
		_refresh_lobby_list()
		var start_btn := _lobby_panel.find_child("StartBtn", true, false)
		if start_btn:
			start_btn.visible = i_can_start
		var copy_btn := _lobby_panel.find_child("CopyBtn", true, false)
		if copy_btn:
			copy_btn.visible = Net.is_host()

	if state == State.JOINING:
		pass


func _refresh_lobby_list() -> void:
	for c in _lobby_list.get_children():
		c.queue_free()
	var list: Array = []
	if Net.is_host() or Net.mode == "none":
		list = Net.get_player_list() if Net.is_host() else [{"id": 1, "name": Game.player_name, "is_host": true}]
	else:
		# client shows what host told us
		for id in players.keys():
			list.append({"id": id, "name": players[id].get("name", "Guest"), "is_host": id == 1})
		if list.is_empty():
			list.append({"id": Net.local_id, "name": Game.player_name, "is_host": false})
	for i in list.size():
		var p: Dictionary = list[i]
		var col: Dictionary = Game.color_for(i)
		var l := Label.new()
		l.text = "%s %s" % ["[HOST]" if bool(p.get("is_host", false)) else "[CREW]", str(p.get("name", "Guest"))]
		l.add_theme_color_override("font_color", col["body"])
		l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_lobby_list.add_child(l)


func _show_menu() -> void:
	state = State.MENU
	_overlay_panel.set_meta("show_how", false)
	_pause_panel.visible = false
	Sfx.set_music(false)
	_last_status = "Invite-code only multiplayer. Host a motel or join with a code."


func _on_host_pressed() -> void:
	Game.player_name = Game.sanitize_name(_name_edit.text)
	_name_edit.text = Game.player_name
	var res := Net.start_host(Game.PORT_DEFAULT)
	if not bool(res.get("ok", false)):
		_last_status = str(res.get("error", "Could not host."))
		return
	state = State.LOBBY
	_setup_players_host()
	_last_status = "Hosting! Share the invite code."
	Sfx.play("good")


func _on_join_menu_pressed() -> void:
	Game.player_name = Game.sanitize_name(_name_edit.text)
	_name_edit.text = Game.player_name
	_join_status.text = ""
	state = State.JOINING
	_overlay_panel.set_meta("show_how", false)


func _on_join_pressed() -> void:
	var code := _code_edit.text.strip_edges()
	if code == "":
		_join_status.text = "Paste an invite code first."
		return
	Game.last_join_code = code
	_join_status.text = "Connecting..."
	var res := Net.start_client_from_code(code)
	if not bool(res.get("ok", false)):
		_join_status.text = str(res.get("error", "Could not join."))
		return
	# wait for welcome


func _on_solo_pressed() -> void:
	Game.player_name = Game.sanitize_name(_name_edit.text)
	Net.stop()
	state = State.LOBBY
	_setup_players_solo()
	_last_status = "Solo practice. Try not to burn the motel down."
	Sfx.play("good")


func _on_how_pressed() -> void:
	_overlay_title.text = "HOW TO PLAY"
	_overlay_body.text = "You run a terrible motel.\n\nMOVE: WASD / Arrow keys / left stick\nDASH: Space / Shift / A button\nUSE ITEM: E / Left click / X button\nPICK/DROP: F / Y button (or walk over items)\nPAUSE: Esc\n\nFix disasters before the CHAOS meter hits 100.\nFires spread. Slime makes you slip. Raccoons cause trouble.\nWhen the INSPECTOR shows up, hide the mess fast!\n\nItems:\nMop Launcher = bonk & clean\nExtinguisher = foam fires + rocket boost\nSuspicious Spray = hides mess... temporarily\nRaccoon Trap = catches raccoons\nRoom Bell = DING shockwave\n\n3 shifts. Keep your stars. Don't get a one-star review."
	_overlay_button.text = "GOT IT"
	_overlay_panel.set_meta("show_how", true)
	_overlay_panel.visible = true


func _on_overlay_ok() -> void:
	if _overlay_panel.get_meta("show_how", false):
		_overlay_panel.set_meta("show_how", false)
		return
	if state == State.SHIFT_END:
		if Net.is_host() or Net.mode == "none":
			_next_after_shift()
	elif state == State.MATCH_END:
		if Net.is_host() or Net.mode == "none":
			_go_lobby()
			if Net.is_host():
				Net.broadcast({"t": "return_lobby", "players": _players_payload()})
		else:
			_last_status = "Waiting for host..."


func _on_copy_code() -> void:
	if Net.room_code != "":
		DisplayServer.clipboard_set(Net.room_code)
		_last_status = "Invite code copied!"


func _on_start_pressed() -> void:
	if not (Net.is_host() or Net.mode == "none"):
		return
	_start_match()
	if Net.is_host():
		Net.broadcast({"t": "start_match"})


func _on_leave_pressed() -> void:
	Net.stop()
	players.clear()
	items.clear()
	messes.clear()
	particles.clear()
	float_texts.clear()
	_pause_panel.visible = false
	_show_menu()


func _on_back_menu() -> void:
	Net.stop()
	_pause_panel.visible = false
	_show_menu()


func _go_lobby() -> void:
	state = State.LOBBY
	if Net.mode == "none":
		_setup_players_solo()
	else:
		_setup_players_host()
	_pause_panel.visible = false
	Sfx.set_music(false)

# ------------- networking / lobby -------------

func _setup_players_solo() -> void:
	players.clear()
	_add_player(1, Game.player_name, 0)
	Net.local_id = 1


func _setup_players_host() -> void:
	players.clear()
	_add_player(1, Game.player_name, 0)
	# existing peers already connected will be in Net; add them
	var list := Net.get_player_list()
	for i in list.size():
		var p: Dictionary = list[i]
		var id := int(p["id"])
		if id == 1:
			continue
		_add_player(id, str(p["name"]), i % 4)
	_sync_lobby_to_clients()


func _add_player(id: int, pname: String, slot: int) -> void:
	var spawn := _spawn_for_slot(slot)
	players[id] = {
		"id": id,
		"name": pname,
		"slot": slot,
		"pos": spawn,
		"vel": Vector2.ZERO,
		"dir": Vector2.DOWN,
		"dash_cd": 0.0,
		"dash_t": 0.0,
		"stun": 0.0,
		"item": "",
		"score": 0,
		"fixes": 0,
		"slip": 0.0,
		"anim": 0.0,
		"face": 1.0,
		"deadpan": 0.0,
	}


func _spawn_for_slot(slot: int) -> Vector2:
	var spots := [Vector2(200, 520), Vector2(360, 520), Vector2(520, 520), Vector2(280, 580)]
	return spots[clampi(slot, 0, spots.size() - 1)]


func _on_peer_joined(id: int) -> void:
	if not Net.is_host():
		return
	var slot := players.size() % 4
	var cname := "Guest"
	for c in Net._clients.keys():
		if int(c) == id:
			cname = str(Net._clients[c].get("name", "Guest"))
	_add_player(id, cname, slot)
	_sync_lobby_to_clients()
	Sfx.play("join")
	_spawn_float(Vector2(640, 360), "%s clocked in!" % cname, Color(0.9, 1, 0.7))


func _on_peer_left(id: int) -> void:
	if players.has(id):
		var cname := str(players[id].get("name", "Guest"))
		players.erase(id)
		_spawn_float(Vector2(640, 360), "%s rage quit the motel." % cname, Color(1, 0.7, 0.6))
	if Net.is_host():
		_sync_lobby_to_clients()


func _on_status(text: String) -> void:
	_last_status = text


func _on_connection_failed(reason: String) -> void:
	_last_status = reason
	if state == State.JOINING:
		_join_status.text = reason
	else:
		_show_menu()
		_last_status = reason
	Sfx.play("bad")


func _on_connected_to_host() -> void:
	state = State.LOBBY
	_join_status.text = "Joined!"
	_last_status = "In the lobby. Waiting for host."
	Sfx.play("join")


func _sync_lobby_to_clients() -> void:
	if not Net.is_host():
		return
	var plist := []
	for id in players.keys():
		var p: Dictionary = players[id]
		plist.append({"id": id, "name": p["name"], "slot": p["slot"]})
	Net.broadcast({"t": "lobby", "players": plist, "room_code": Net.room_code})


func _on_message(id: int, msg: Dictionary) -> void:
	var t := str(msg.get("t", ""))
	match t:
		"lobby":
			if Net.is_host():
				return
			var plist: Array = msg.get("players", [])
			var seen := {}
			for entry in plist:
				if not (entry is Dictionary):
					continue
				var pid := int(entry.get("id", 0))
				seen[pid] = true
				if not players.has(pid):
					_add_player(pid, str(entry.get("name", "Guest")), int(entry.get("slot", 0)))
				else:
					players[pid]["name"] = str(entry.get("name", players[pid]["name"]))
					players[pid]["slot"] = int(entry.get("slot", players[pid]["slot"]))
			for pid in players.keys():
				if not seen.has(pid):
					players.erase(pid)
			state = State.LOBBY
		"start_match":
			if not Net.is_host():
				_client_start_match(msg)
		"start_shift":
			if not Net.is_host():
				_client_start_shift(msg)
		"in":
			if Net.is_host():
				_apply_input(id, msg)
		"snap":
			if not Net.is_host():
				_apply_snapshot(msg)
		"event":
			_apply_event(msg)
		"shift_end":
			if not Net.is_host():
				_apply_shift_end(msg)
		"match_end":
			if not Net.is_host():
				_apply_match_end(msg)
		"return_lobby":
			if not Net.is_host():
				players.clear()
				var plist: Array = msg.get("players", [])
				for entry in plist:
					if entry is Dictionary:
						_add_player(int(entry.get("id", 0)), str(entry.get("name", "Guest")), int(entry.get("slot", 0)))
				state = State.LOBBY
				_pause_panel.visible = false
				Sfx.set_music(false)


# ------------- match flow -------------

func _start_match() -> void:
	stars = 3
	shift = 1
	match_summary = ""
	_start_shift()


func _start_shift() -> void:
	state = State.PLAYING
	_pause_panel.visible = false
	shift_time_left = Game.SHIFT_TIME
	chaos = 10.0
	messes.clear()
	items.clear()
	particles.clear()
	float_texts.clear()
	inspector = {"active": false, "warning": 0.0, "stay": 0.0, "x": 640.0, "y": 660.0, "tx": 640.0, "ty": 520.0, "mood": "calm", "seen": 0}
	spawn_timer = 1.5
	inspector_timer = 18.0 + rng.randf() * 6.0
	next_item_id = 1
	next_mess_id = 1
	_shift_banner = "SHIFT %d / %d" % [shift, Game.SHIFTS_TO_WIN]
	_shift_banner_t = 2.2
	Sfx.set_music(true)
	Sfx.play("good")

	# reset player positions / items
	var i := 0
	for id in players.keys():
		var p: Dictionary = players[id]
		p["pos"] = _spawn_for_slot(int(p.get("slot", i)))
		p["vel"] = Vector2.ZERO
		p["dir"] = Vector2.DOWN
		p["dash_cd"] = 0.0
		p["dash_t"] = 0.0
		p["stun"] = 0.0
		p["item"] = ""
		p["slip"] = 0.0
		i += 1

	# spawn starter items
	_spawn_item("mop", Vector2(820, 520))
	_spawn_item("extinguisher", Vector2(980, 470))
	_spawn_item("spray", Vector2(1120, 560))
	_spawn_item("trap", Vector2(860, 600))
	_spawn_item("bell", Vector2(1040, 610))

	# a little starting mess
	_spawn_mess("slime", Vector2(260, 220))
	_spawn_mess("fire", Vector2(620, 220))

	if Net.is_host():
		Net.broadcast(_shift_start_msg())


func _shift_start_msg() -> Dictionary:
	return {
		"t": "start_shift",
		"shift": shift,
		"stars": stars,
		"players": _players_payload(),
		"items": _items_payload(),
		"messes": _messes_payload(),
		"chaos": chaos,
		"shift_time_left": shift_time_left,
	}


func _client_start_match(_msg: Dictionary) -> void:
	stars = 3
	shift = 1
	match_summary = ""
	state = State.PLAYING


func _client_start_shift(msg: Dictionary) -> void:
	state = State.PLAYING
	_pause_panel.visible = false
	shift = int(msg.get("shift", 1))
	stars = int(msg.get("stars", 3))
	chaos = float(msg.get("chaos", 10.0))
	shift_time_left = float(msg.get("shift_time_left", Game.SHIFT_TIME))
	_apply_players_payload(msg.get("players", []))
	_apply_items_payload(msg.get("items", []))
	_apply_messes_payload(msg.get("messes", []))
	inspector = {"active": false, "warning": 0.0, "stay": 0.0, "x": 640.0, "y": 660.0, "tx": 640.0, "ty": 520.0, "mood": "calm", "seen": 0}
	_shift_banner = "SHIFT %d / %d" % [shift, Game.SHIFTS_TO_WIN]
	_shift_banner_t = 2.2
	Sfx.set_music(true)
	Sfx.play("good")


func _end_shift() -> void:
	if not Net.is_host():
		return
	# score: stars based on chaos and inspector sightings
	var lost_star := false
	var reasons: Array[String] = []
	if chaos >= 90.0:
		lost_star = true
		reasons.append("Chaos meter was basically a crime scene.")
	if inspector.get("seen", 0) > 0:
		lost_star = true
		reasons.append("The inspector saw the mess. With his eyes.")
	if messes.size() >= 6:
		lost_star = true
		reasons.append("Too many disasters left alive.")
	if lost_star:
		stars = maxi(0, stars - 1)
		Sfx.play("bad")
	else:
		Sfx.play("good")

	if reasons.is_empty():
		reasons.append("Somehow... acceptable. The inspector is confused but impressed.")
	shift_summary = "Shift %d complete!\nStars left: %s\n%s" % [shift, _stars_text(stars), "\n".join(reasons)]
	state = State.SHIFT_END
	_overlay_title.text = "SHIFT %d REPORT" % shift
	_overlay_body.text = shift_summary + "\n\n" + _score_line()
	_overlay_button.text = "NEXT SHIFT" if shift < Game.SHIFTS_TO_WIN else "SEE FINAL REVIEW"
	_overlay_panel.set_meta("show_how", false)
	Sfx.set_music(false)
	Net.broadcast({"t": "shift_end", "shift": shift, "stars": stars, "summary": shift_summary, "next": _overlay_button.text, "players": _players_payload()})


func _apply_shift_end(msg: Dictionary) -> void:
	shift = int(msg.get("shift", shift))
	stars = int(msg.get("stars", stars))
	shift_summary = str(msg.get("summary", ""))
	_apply_players_payload(msg.get("players", []))
	state = State.SHIFT_END
	_overlay_title.text = "SHIFT %d REPORT" % shift
	_overlay_body.text = shift_summary + "\n\n" + _score_line()
	_overlay_button.text = str(msg.get("next", "OK"))
	_overlay_panel.set_meta("show_how", false)
	Sfx.set_music(false)


func _next_after_shift() -> void:
	if shift >= Game.SHIFTS_TO_WIN:
		_end_match()
	else:
		shift += 1
		_start_shift()


func _end_match() -> void:
	state = State.MATCH_END
	Sfx.set_music(false)
	var headline := ""
	if stars >= 3:
		headline = "MIRACLE: ONE-STAR MOTEL SOMEHOW GETS 'NOT A BIOHAZARD'"
	elif stars == 2:
		headline = "MOTEL SURVIVES WITH 2 STARS AND SEVERAL CRIMES"
	elif stars == 1:
		headline = "BARELY LEGAL: MOTEL KEEPS 1 SAD STAR"
	else:
		headline = "ZERO STARS. THE INSPECTOR LEFT IN TEARS."

	var top_name := Game.player_name
	var top_score := -1
	for id in players.keys():
		var p: Dictionary = players[id]
		if int(p.get("fixes", 0)) > top_score:
			top_score = int(p.get("fixes", 0))
			top_name = str(p.get("name", "Someone"))
	match_summary = "%s\n\nFinal stars: %s\nMVP: %s (%d fixes)\n\n%s" % [headline, _stars_text(stars), top_name, maxi(0, top_score), _score_line()]
	_overlay_title.text = "FINAL REVIEW"
	_overlay_body.text = match_summary
	_overlay_button.text = "PLAY AGAIN"
	_overlay_panel.set_meta("show_how", false)
	if stars > 0:
		Sfx.play("good")
	else:
		Sfx.play("bad")
	Net.broadcast({"t": "match_end", "summary": match_summary, "stars": stars, "players": _players_payload()})


func _apply_match_end(msg: Dictionary) -> void:
	state = State.MATCH_END
	stars = int(msg.get("stars", stars))
	match_summary = str(msg.get("summary", ""))
	_apply_players_payload(msg.get("players", []))
	_overlay_title.text = "FINAL REVIEW"
	_overlay_body.text = match_summary
	_overlay_button.text = "PLAY AGAIN"
	_overlay_panel.set_meta("show_how", false)
	Sfx.set_music(false)


func _stars_text(n: int) -> String:
	var s := ""
	for i in 5:
		s += "★" if i < n else "☆"
	return s


func _score_line() -> String:
	var parts: Array[String] = []
	for id in players.keys():
		var p: Dictionary = players[id]
		parts.append("%s: %d fixes" % [str(p.get("name", "P")), int(p.get("fixes", 0))])
	if parts.is_empty():
		return ""
	return "Crew stats: " + " | ".join(parts)


func _on_overlay_ok_pressed() -> void:
	_on_overlay_ok()

# ------------- input -------------

func _apply_local_input_for_host(delta: float) -> void:
	var p: Dictionary = players.get(Net.local_id, {})
	if p.is_empty():
		return
	var inp := {
		"dx": _input_dir.x,
		"dy": _input_dir.y,
		"dash": _input_dash,
		"use": _input_use,
		"pick": _input_pick,
		"ax": _input_aim.x,
		"ay": _input_aim.y,
	}
	_apply_player_input(p, inp, delta)
	# consume one-shot inputs for host so they don't repeat every frame
	_input_dash = false
	_input_use = false
	_input_pick = false


func _read_input(_delta: float) -> void:
	_input_dir = Vector2.ZERO
	_input_dash = false
	_input_use = false
	_input_pick = false
	if _pause_panel.visible:
		_touch_dir = Vector2.ZERO
		return
	if state != State.PLAYING:
		_touch_dir = Vector2.ZERO
		return
	if not _ui_focus_free():
		return

	_input_dir.x = Input.get_action_strength("move_right") - Input.get_action_strength("move_left")
	_input_dir.y = Input.get_action_strength("move_down") - Input.get_action_strength("move_up")
	if _input_dir.length() > 1.0:
		_input_dir = _input_dir.normalized()
	# merge touch joystick
	if _touch_dir.length() > 0.05:
		_input_dir = _touch_dir
		if _input_dir.length() > 1.0:
			_input_dir = _input_dir.normalized()

	var dash_down := Input.is_action_pressed("dash") or _touch_dash
	var use_down := Input.is_action_pressed("use") or _touch_use
	var pick_down := Input.is_action_pressed("pickup") or _touch_pick
	_input_dash = dash_down and not _dash_was_down
	_input_use = use_down and not _use_was_down
	_input_pick = pick_down and not _pick_was_down
	_dash_was_down = dash_down
	_use_was_down = use_down
	_pick_was_down = pick_down

	# aim toward mouse (desktop) else movement dir
	var mouse := get_local_mouse_position()
	var myp := _player_pos(Net.local_id)
	var using_touch := DisplayServer.is_touchscreen_available() or _joy_active or _touch_dir.length() > 0.05
	if not using_touch and mouse.distance_to(myp) > 10.0:
		_input_aim = (mouse - myp).normalized()
	elif _input_dir.length() > 0.1:
		_input_aim = _input_dir.normalized()


func _ui_focus_free() -> bool:
	var f := get_viewport().gui_get_focus_owner()
	if f is LineEdit or f is TextEdit:
		return false
	return true


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("pause"):
		if state == State.PLAYING:
			_pause_panel.visible = not _pause_panel.visible
		elif _pause_panel.visible:
			_pause_panel.visible = false

	# Quick keyboard shortcuts (menus and lobby)
	if event is InputEventKey and event.pressed and not event.echo and _ui_focus_free():
		var k := event as InputEventKey
		if state == State.MENU:
			match k.keycode:
				KEY_1: _on_host_pressed()
				KEY_2: _on_join_menu_pressed()
				KEY_3: _on_solo_pressed()
				KEY_4: _on_how_pressed()
		elif state == State.LOBBY or state == State.HOSTING:
			if (k.keycode == KEY_ENTER or k.keycode == KEY_KP_ENTER) and (Net.is_host() or Net.mode == "none"):
				_on_start_pressed()

	# Touch joystick (left side of screen)
	if event is InputEventScreenTouch:
		var ev := event as InputEventScreenTouch
		if ev.pressed:
			if ev.position.x < W * 0.45 and ev.position.y > 120 and state == State.PLAYING:
				_joy_active = true
				_joy_index = ev.index
				_joy_center = ev.position
				_joy_pos = ev.position
				_touch_dir = Vector2.ZERO
		else:
			if ev.index == _joy_index:
				_joy_active = false
				_joy_index = -1
				_touch_dir = Vector2.ZERO
	elif event is InputEventScreenDrag:
		var evd := event as InputEventScreenDrag
		if _joy_active and evd.index == _joy_index:
			_joy_pos = evd.position
			var delta_vec := _joy_pos - _joy_center
			if delta_vec.length() > _joy_radius:
				delta_vec = delta_vec.normalized() * _joy_radius
				_joy_pos = _joy_center + delta_vec
			_touch_dir = delta_vec / _joy_radius
			if _touch_dir.length() < 0.12:
				_touch_dir = Vector2.ZERO


func _player_pos(id: int) -> Vector2:
	if players.has(id):
		return players[id].get("pos", Vector2(640, 360))
	return Vector2(640, 360)


func _send_input(_delta: float) -> void:
	if not Net.is_online() or Net.is_host():
		return
	# send input periodically/when changed; simple always-send small packet
	var msg := {
		"t": "in",
		"dx": snappedf(_input_dir.x, 0.01),
		"dy": snappedf(_input_dir.y, 0.01),
		"dash": _input_dash,
		"use": _input_use,
		"pick": _input_pick,
		"ax": snappedf(_input_aim.x, 0.01),
		"ay": snappedf(_input_aim.y, 0.01),
	}
	Net.send_to_host(msg)
	# local prediction for feel
	_predict_local(_delta, msg)


func _predict_local(delta: float, inp: Dictionary) -> void:
	var p: Dictionary = players.get(Net.local_id, {})
	if p.is_empty():
		return
	# only movement prediction on client; actions are host-authoritative
	_apply_player_input(p, inp, delta, false)


func _client_local_tick(delta: float) -> void:
	var p: Dictionary = players.get(Net.local_id, {})
	if p.is_empty():
		return
	# integrate locally for responsiveness
	p["dash_cd"] = maxf(0.0, float(p.get("dash_cd", 0.0)) - delta)
	p["dash_t"] = maxf(0.0, float(p.get("dash_t", 0.0)) - delta)
	p["stun"] = maxf(0.0, float(p.get("stun", 0.0)) - delta)
	p["slip"] = maxf(0.0, float(p.get("slip", 0.0)) - delta)
	p["pos"] = _clamp_walkable(p["pos"] + p["vel"] * delta)
	if float(p.get("dash_t", 0.0)) <= 0.0:
		p["vel"] = p["vel"].move_toward(Vector2.ZERO, delta * 900.0)
	p["anim"] = float(p.get("anim", 0.0)) + delta * (6.0 if p["vel"].length() > 20.0 else 1.0)


func _apply_input(id: int, msg: Dictionary) -> void:
	if not players.has(id):
		return
	_apply_player_input(players[id], msg, 1.0 / 60.0)


func _apply_player_input(p: Dictionary, inp: Dictionary, delta: float, do_actions: bool = true) -> void:
	if float(p.get("stun", 0.0)) > 0.0:
		return
	var dir := Vector2(float(inp.get("dx", 0.0)), float(inp.get("dy", 0.0)))
	if dir.length() > 1.0:
		dir = dir.normalized()
	var aim := Vector2(float(inp.get("ax", p["dir"].x)), float(inp.get("ay", p["dir"].y)))
	if aim.length() > 0.01:
		p["dir"] = aim.normalized()
		if absf(p["dir"].x) > 0.1:
			p["face"] = signf(p["dir"].x)

	var speed := PLAYER_SPEED
	if float(p.get("slip", 0.0)) > 0.0:
		speed *= 0.75
	if float(p.get("dash_t", 0.0)) > 0.0:
		speed = DASH_SPEED
	var want_vel := dir * speed
	p["vel"] = p["vel"].lerp(want_vel, clampf(delta * 12.0, 0.0, 1.0))
	if dir.length() > 0.1:
		p["anim"] = float(p.get("anim", 0.0)) + delta * 10.0

	# dash
	if bool(inp.get("dash", false)) and float(p.get("dash_cd", 0.0)) <= 0.0 and dir.length() > 0.1:
		p["dash_t"] = DASH_TIME
		p["dash_cd"] = DASH_CD
		p["vel"] = dir.normalized() * DASH_SPEED
		Sfx.play("dash", -6.0)
		_spawn_dust(p["pos"], Color(1, 1, 1, 0.6))

	if not do_actions:
		return
	# pick/drop
	if bool(inp.get("pick", false)):
		_try_pick_or_drop(p)

	# use
	if bool(inp.get("use", false)):
		_try_use_item(p)


func _clamp_walkable(pos: Vector2) -> Vector2:
	var x := clampf(pos.x, PLAY_LEFT + PLAYER_R, PLAY_RIGHT - PLAYER_R)
	var y := clampf(pos.y, PLAY_TOP + PLAYER_R, PLAY_BOTTOM - PLAYER_R)
	# keep out of center divider walls lightly by clamping inside overall play area; rooms are open
	return Vector2(x, y)


# ------------- items / messes -------------

func _spawn_item(kind: String, pos: Vector2) -> void:
	items.append({
		"id": next_item_id,
		"kind": kind,
		"pos": pos,
		"vx": 0.0,
		"vy": 0.0,
		"cd": 0.0,
		"bob": rng.randf() * TAU,
	})
	next_item_id += 1


func _spawn_mess(kind: String, pos: Vector2) -> void:
	var hp := 1.0
	var radius := 26.0
	if kind == "fire":
		hp = 3.0
		radius = 28.0
	elif kind == "slime":
		hp = 2.0
		radius = 34.0
	elif kind == "raccoon":
		hp = 2.0
		radius = 24.0
	messes.append({
		"id": next_mess_id,
		"kind": kind,
		"pos": _clamp_walkable(pos),
		"radius": radius,
		"hp": hp,
		"max_hp": hp,
		"age": 0.0,
		"hidden_until": 0.0,
		"angry": 0.0,
		"dir": Vector2(rng.randf_range(-1, 1), rng.randf_range(-1, 1)).normalized(),
	})
	next_mess_id += 1
	Sfx.play("pop", -4.0)
	_spawn_float(pos, _mess_label(kind), _mess_color(kind))


func _mess_label(kind: String) -> String:
	match kind:
		"fire": return "FIRE!"
		"slime": return "SLIME!"
		"raccoon": return "RACCOON!"
		_: return "MESS!"


func _mess_color(kind: String) -> Color:
	match kind:
		"fire": return Color(1, 0.55, 0.2)
		"slime": return Color(0.6, 1, 0.3)
		"raccoon": return Color(0.8, 0.75, 0.7)
		_: return Color(1,1,1)


func _try_pick_or_drop(p: Dictionary) -> void:
	var held := str(p.get("item", ""))
	if held != "":
		# drop
		_spawn_item(held, p["pos"] + p["dir"] * 24.0)
		p["item"] = ""
		Sfx.play("drop")
		return
	# find nearest item
	var best_i := -1
	var best_d := 44.0
	for i in items.size():
		var it: Dictionary = items[i]
		var d: float = p["pos"].distance_to(it["pos"])
		if d < best_d:
			best_d = d
			best_i = i
	if best_i >= 0:
		p["item"] = str(items[best_i]["kind"])
		items.remove_at(best_i)
		Sfx.play("pickup")
		_spawn_float(p["pos"] + Vector2(0, -28), "Got %s!" % Game.item_def(str(p["item"]))["name"], Color(1, 1, 0.8))


func _try_use_item(p: Dictionary) -> void:
	var kind := str(p.get("item", ""))
	if kind == "":
		# shove/punch small clean attempt
		_try_bare_hands(p)
		return
	match kind:
		"mop":
			_use_mop(p)
		"extinguisher":
			_use_extinguisher(p)
		"spray":
			_use_spray(p)
		"trap":
			_use_trap(p)
		"bell":
			_use_bell(p)


func _try_bare_hands(p: Dictionary) -> void:
	# tiny clean/stun
	var target = _nearest_mess(p["pos"] + p["dir"] * 26.0, 34.0)
	if target != null:
		_damage_mess(target, 0.5, p)
		Sfx.play("hit", -8.0)
		_spawn_dust(target["pos"], Color(1,1,1,0.5))


func _use_mop(p: Dictionary) -> void:
	Sfx.play("mop", -3.0)
	_shake = maxf(_shake, 3.0)
	_spawn_swing(p["pos"], p["dir"], Color(0.6, 0.9, 1.0))
	var hit_any := false
	for m in messes:
		var d: float = (m["pos"] - (p["pos"] + p["dir"] * 34.0)).length()
		if d < 46.0:
			_damage_mess(m, 1.0, p)
			hit_any = true
			if str(m.get("kind", "")) == "raccoon":
				m["pos"] += p["dir"] * 50.0
				m["angry"] = 0.8
	# push other players a bit (funny)
	for id in players.keys():
		if int(id) == int(p["id"]):
			continue
		var o: Dictionary = players[id]
		if o["pos"].distance_to(p["pos"] + p["dir"] * 34.0) < 40.0:
			o["vel"] += p["dir"] * 260.0
			o["stun"] = 0.15
			_spawn_float(o["pos"], "BONK!", Color(1, 0.9, 0.5))
			hit_any = true
	if not hit_any:
		_spawn_float(p["pos"] + Vector2(0,-30), "whiff", Color(0.8,0.8,0.8))


func _use_extinguisher(p: Dictionary) -> void:
	Sfx.play("foam", -2.0)
	_shake = maxf(_shake, 4.0)
	# foam cone
	for i in 10:
		var ang: float = (p["dir"] as Vector2).angle() + rng.randf_range(-0.5, 0.5)
		var spd := rng.randf_range(120, 320)
		particles.append({"pos": p["pos"] + p["dir"] * 20.0, "vel": Vector2.RIGHT.rotated(ang) * spd, "life": rng.randf_range(0.25, 0.5), "max": 0.5, "color": Color(0.9, 0.95, 1.0, 0.9), "size": rng.randf_range(5, 10)})
	# extinguish fires / clean slime a bit
	for m in messes:
		var to_m: Vector2 = m["pos"] - p["pos"]
		if to_m.length() < 90.0 and p["dir"].dot(to_m.normalized()) > 0.2:
			if str(m["kind"]) == "fire":
				_damage_mess(m, 2.0, p)
			else:
				_damage_mess(m, 0.5, p)
	# rocket boost player backward-ish
	p["vel"] = -p["dir"] * 420.0 + p["vel"] * 0.2
	p["dash_t"] = 0.12
	_spawn_float(p["pos"] + Vector2(0,-30), "FWOOOOSH", Color(0.8, 0.95, 1.0))


func _use_spray(p: Dictionary) -> void:
	Sfx.play("spray", -4.0)
	_shake = maxf(_shake, 2.0)
	for i in 8:
		var ang: float = (p["dir"] as Vector2).angle() + rng.randf_range(-0.7, 0.7)
		particles.append({"pos": p["pos"] + p["dir"] * 18.0, "vel": Vector2.RIGHT.rotated(ang) * rng.randf_range(60, 180), "life": 0.4, "max": 0.4, "color": Color(0.75, 1.0, 0.4, 0.8), "size": rng.randf_range(4, 8)})
	var target = _nearest_mess(p["pos"] + p["dir"] * 40.0, 70.0)
	if target != null:
		target["hidden_until"] = 5.0
		target["angry"] = float(target.get("angry", 0.0)) + 1.0
		_spawn_float(target["pos"] + Vector2(0,-20), "HIDDEN (suspicious)", Color(0.8, 1.0, 0.5))
		# it comes back worse later (handled in update)
	else:
		_spawn_float(p["pos"] + Vector2(0,-28), "smells like lies", Color(0.8, 1.0, 0.5))


func _use_trap(p: Dictionary) -> void:
	Sfx.play("drop")
	_spawn_item("trap_set", p["pos"] + p["dir"] * 28.0)
	p["item"] = ""
	_spawn_float(p["pos"] + Vector2(0,-28), "Trap placed!", Color(1, 0.9, 0.5))


func _use_bell(p: Dictionary) -> void:
	Sfx.play("ding", 0.0, 1.0)
	_shake = maxf(_shake, 6.0)
	_spawn_ring(p["pos"], Color(1, 0.95, 0.5))
	_spawn_float(p["pos"] + Vector2(0,-34), "DING!!!", Color(1, 0.95, 0.4))
	for m in messes:
		if m["pos"].distance_to(p["pos"]) < 120.0:
			if str(m["kind"]) == "raccoon":
				_damage_mess(m, 1.0, p)
				m["angry"] = 1.5
			else:
				m["hidden_until"] = maxf(float(m.get("hidden_until", 0.0)), 1.5)
	# stun inspector slightly if active
	if inspector.get("active", false) and Vector2(float(inspector["x"]), float(inspector["y"])).distance_to(p["pos"]) < 140.0:
		inspector["stay"] = maxf(0.0, float(inspector["stay"]) - 1.5)
		_spawn_float(Vector2(inspector["x"], inspector["y"] - 30), "startled!", Color(1,0.8,0.4))


func _nearest_mess(pos: Vector2, radius: float):
	var best = null
	var best_d := radius
	for m in messes:
		if float(m.get("hidden_until", 0.0)) > 0.0:
			continue
		var d: float = pos.distance_to(m["pos"])
		if d < best_d:
			best_d = d
			best = m
	return best


func _damage_mess(m: Dictionary, amount: float, who: Dictionary) -> void:
	m["hp"] = float(m.get("hp", 1.0)) - amount
	_spawn_dust(m["pos"], _mess_color(str(m.get("kind",""))))
	if float(m["hp"]) <= 0.0:
		_kill_mess(m, who)
	else:
		Sfx.play("hit", -6.0)


func _kill_mess(m: Dictionary, who: Dictionary) -> void:
	var kind := str(m.get("kind", ""))
	m["dead"] = true
	chaos = maxf(0.0, chaos - 8.0)
	if who != null and not who.is_empty():
		who["fixes"] = int(who.get("fixes", 0)) + 1
		who["score"] = int(who.get("score", 0)) + 10
	Sfx.play("clean")
	_spawn_float(m["pos"] + Vector2(0, -24), "CLEAN!", Color(0.6, 1.0, 0.7))
	for i in 10:
		var ang := rng.randf() * TAU
		particles.append({"pos": m["pos"], "vel": Vector2.RIGHT.rotated(ang) * rng.randf_range(40, 160), "life": 0.5, "max": 0.5, "color": _mess_color(kind), "size": rng.randf_range(4, 8)})
	# raccoon may leave behind a trap reward? nah keep simple

# ------------- simulation (host) -------------

func _simulate(delta: float) -> void:
	if state != State.PLAYING:
		return
	if _pause_panel.visible:
		return

	shift_time_left -= delta
	if shift_time_left <= 0.0:
		shift_time_left = 0.0
		_end_shift()
		return

	# update players
	for id in players.keys():
		var p: Dictionary = players[id]
		if int(id) == Net.local_id:
			_apply_local_input_for_host(delta)
		_tick_player(p, delta)

	# update messes
	_tick_messes(delta)

	# spawn logic
	spawn_timer -= delta
	if spawn_timer <= 0.0:
		spawn_timer = rng.randf_range(3.5, 6.0)
		_spawn_random_disaster()

	# inspector logic
	_tick_inspector(delta)

	# chaos from messes
	var mess_pressure := 0.0
	for m in messes:
		if float(m.get("hidden_until", 0.0)) > 0.0:
			continue
		match str(m.get("kind", "")):
			"fire": mess_pressure += 2.8
			"slime": mess_pressure += 1.4
			"raccoon": mess_pressure += 2.0
			_: mess_pressure += 1.0
	chaos = clampf(chaos + mess_pressure * delta * 0.35 - delta * 0.4, 0.0, 100.0)

	if chaos >= 100.0:
		# disaster!
		chaos = 100.0
		stars = maxi(0, stars - 1)
		shift_summary = "Shift %d collapsed!\nThe chaos meter maxed out. The lobby is on fire. The raccoon owns the motel now.\nStars left: %s" % [shift, _stars_text(stars)]
		state = State.SHIFT_END
		_overlay_title.text = "TOTAL MELTDOWN"
		_overlay_body.text = shift_summary + "\n\n" + _score_line()
		_overlay_button.text = "NEXT SHIFT" if shift < Game.SHIFTS_TO_WIN else "SEE FINAL REVIEW"
		_overlay_panel.set_meta("show_how", false)
		Sfx.set_music(false)
		Sfx.play("bad")
		_shake = 10.0
		Net.broadcast({"t": "shift_end", "shift": shift, "stars": stars, "summary": shift_summary, "next": _overlay_button.text, "players": _players_payload()})
		return

	# cleanup dead messes
	var alive_messes: Array = []
	for m in messes:
		if not bool(m.get("dead", false)):
			alive_messes.append(m)
	messes = alive_messes

	# items: settle trap interactions
	_tick_items(delta)


func _tick_player(p: Dictionary, delta: float) -> void:
	p["dash_cd"] = maxf(0.0, float(p.get("dash_cd", 0.0)) - delta)
	p["dash_t"] = maxf(0.0, float(p.get("dash_t", 0.0)) - delta)
	p["stun"] = maxf(0.0, float(p.get("stun", 0.0)) - delta)
	p["slip"] = maxf(0.0, float(p.get("slip", 0.0)) - delta)
	p["deadpan"] = maxf(0.0, float(p.get("deadpan", 0.0)) - delta)
	# slip from slime
	for m in messes:
		if str(m.get("kind","")) == "slime" and float(m.get("hidden_until", 0.0)) <= 0.0:
			if p["pos"].distance_to(m["pos"]) < float(m.get("radius", 30.0)) + 10.0:
				p["slip"] = 0.5
				if rng.randf() < delta * 2.0:
					p["vel"] += Vector2(rng.randf_range(-1,1), rng.randf_range(-1,1)) * 120.0
	# integrate movement
	p["pos"] = _clamp_walkable(p["pos"] + p["vel"] * delta)
	# friction
	if float(p.get("dash_t", 0.0)) <= 0.0:
		p["vel"] = p["vel"].move_toward(Vector2.ZERO, delta * 900.0)
	# keep anim ticking a bit
	p["anim"] = float(p.get("anim", 0.0)) + delta * (6.0 if p["vel"].length() > 20.0 else 1.0)


func _tick_messes(delta: float) -> void:
	for m in messes:
		m["age"] = float(m.get("age", 0.0)) + delta
		m["hidden_until"] = maxf(0.0, float(m.get("hidden_until", 0.0)) - delta)
		var kind := str(m.get("kind", ""))
		if kind == "raccoon":
			_tick_raccoon(m, delta)
		elif kind == "fire":
			_tick_fire(m, delta)
		elif kind == "slime":
			# slime can come back worse after spray
			if float(m.get("angry", 0.0)) > 0.0 and float(m.get("hidden_until", 0.0)) <= 0.01 and float(m.get("was_hidden", 0.0)) > 0.0:
				# returned worse
				m["radius"] = minf(52.0, float(m.get("radius", 34.0)) + 8.0)
				m["hp"] = minf(float(m.get("max_hp", 2.0)) + 1.0, 4.0)
				m["max_hp"] = maxf(float(m.get("max_hp",2.0)), m["hp"])
				m["angry"] = 0.0
				m["was_hidden"] = 0.0
				_spawn_float(m["pos"], "IT'S BACK WORSE!", Color(0.7, 1.0, 0.3))
				Sfx.play("slip")
				chaos += 5.0
			if float(m.get("hidden_until", 0.0)) > 0.0:
				m["was_hidden"] = 1.0
		# hidden spray timer for any mess
		if kind != "slime" and float(m.get("angry", 0.0)) > 0.0 and float(m.get("hidden_until", 0.0)) <= 0.01 and float(m.get("was_hidden", 0.0)) > 0.0:
			m["hp"] = minf(float(m.get("max_hp", 2.0)) + 0.5, 5.0)
			m["max_hp"] = maxf(float(m.get("max_hp",2.0)), m["hp"])
			m["angry"] = 0.0
			m["was_hidden"] = 0.0
			_spawn_float(m["pos"], "SURPRISE!", Color(1,0.7,0.4))
			chaos += 4.0
		if float(m.get("hidden_until", 0.0)) > 0.0:
			m["was_hidden"] = 1.0


func _tick_raccoon(m: Dictionary, delta: float) -> void:
	# raccoon scurries around, knocks things loose, can be trapped
	var dir := Vector2(float(m["dir"].x), float(m["dir"].y))
	if dir.length() < 0.1:
		dir = Vector2.RIGHT
	# chase nearest item or random
	var target := Vector2(640, 360)
	var best_d := 9999.0
	for it in items:
		if str(it.get("kind","")) == "trap_set":
			continue
		var d: float = m["pos"].distance_to(it["pos"])
		if d < best_d:
			best_d = d
			target = it["pos"]
	# sometimes run from players
	for id in players.keys():
		var p: Dictionary = players[id]
		var d: float = m["pos"].distance_to(p["pos"])
		if d < 120.0:
			target = m["pos"] + (m["pos"] - p["pos"]).normalized() * 100.0
			best_d = d
	if best_d > 9000:
		# wander
		if rng.randf() < delta * 1.5:
			m["dir"] = Vector2(rng.randf_range(-1,1), rng.randf_range(-1,1)).normalized()
		target = m["pos"] + dir * 60.0
	var move_dir: Vector2 = (target - m["pos"]).normalized()
	var spd := 95.0 + float(m.get("angry", 0.0)) * 60.0
	m["pos"] += move_dir * spd * delta
	m["pos"] = _clamp_walkable(m["pos"])
	m["dir"] = move_dir
	# knock items around
	for it in items:
		if it["pos"].distance_to(m["pos"]) < 24.0 and str(it.get("kind","")) != "trap_set":
			it["vx"] = rng.randf_range(-120, 120)
			it["vy"] = rng.randf_range(-120, 120)
	# trigger trap
	for it in items:
		if str(it.get("kind","")) == "trap_set" and it["pos"].distance_to(m["pos"]) < 26.0:
			_damage_mess(m, 2.0, {})
			it["dead"] = true
			Sfx.play("trap")
			_shake = maxf(_shake, 5.0)
			_spawn_float(m["pos"], "GOTCHA!", Color(1, 0.9, 0.4))
			break
	# occasional chaos
	if rng.randf() < delta * 0.2:
		chaos += 1.0


func _tick_fire(m: Dictionary, delta: float) -> void:
	# fire spreads slowly
	if float(m.get("hidden_until", 0.0)) > 0.0:
		return
	m["spread_cd"] = maxf(0.0, float(m.get("spread_cd", 8.0)) - delta)
	if float(m.get("spread_cd", 0.0)) <= 0.0 and messes.size() < 10:
		m["spread_cd"] = rng.randf_range(8.0, 14.0)
		var off := Vector2(rng.randf_range(-90, 90), rng.randf_range(-90, 90))
		var np: Vector2 = _clamp_walkable(m["pos"] + off)
		# don't spawn on top of existing
		var ok := true
		for o in messes:
			if o["pos"].distance_to(np) < 40.0:
				ok = false
				break
		if ok:
			_spawn_mess("fire", np)
			_spawn_float(np, "IT SPREAD!", Color(1,0.5,0.2))
	# visual pop
	if rng.randf() < delta * 4.0:
		particles.append({"pos": m["pos"] + Vector2(rng.randf_range(-10,10), rng.randf_range(-10,10)), "vel": Vector2(rng.randf_range(-20,20), rng.randf_range(-80,-30)), "life": 0.4, "max": 0.4, "color": Color(1, rng.randf_range(0.4,0.8), 0.1, 0.9), "size": rng.randf_range(4,7)})


func _spawn_random_disaster() -> void:
	var kinds := ["fire", "slime", "raccoon", "slime", "fire"]
	var kind: String = kinds[rng.randi() % kinds.size()]
	var pos := Vector2(rng.randf_range(120, 1160), rng.randf_range(150, 620))
	# prefer rooms
	var room_idx := rng.randi() % ROOM_RECTS.size()
	var r: Rect2 = ROOM_RECTS[room_idx]
	pos = Vector2(rng.randf_range(r.position.x + 40, r.end.x - 40), rng.randf_range(r.position.y + 40, r.end.y - 40))
	_spawn_mess(kind, pos)
	# sometimes also drop an item
	if rng.randf() < 0.35:
		var ik: String = Game.ITEM_ORDER[rng.randi() % Game.ITEM_ORDER.size()]
		var ip := Vector2(rng.randf_range(760, 1180), rng.randf_range(430, 630))
		_spawn_item(ik, ip)
		_spawn_float(ip, "Supply drop!", Color(0.8, 0.9, 1.0))


func _tick_inspector(delta: float) -> void:
	if not inspector.get("active", false):
		inspector_timer -= delta
		if inspector_timer <= 3.0 and float(inspector.get("warning", 0.0)) <= 0.0:
			inspector["warning"] = 3.0
			_spawn_float(Vector2(640, 120), "INSPECTOR INCOMING!", Color(1, 0.4, 0.3))
			Sfx.play("alert")
			_shake = maxf(_shake, 4.0)
		if inspector_timer <= 0.0:
			inspector["active"] = true
			inspector["warning"] = 0.0
			inspector["stay"] = Game.INSPECTOR_STAY
			inspector["x"] = 640.0
			inspector["y"] = 670.0
			inspector["tx"] = 640.0
			inspector["ty"] = 520.0
			inspector["seen"] = 0
			_spawn_float(Vector2(640, 140), "INSPECTOR IS HERE!", Color(1, 0.3, 0.3))
			Sfx.play("alert")
	else:
		# move inspector around
		var pos := Vector2(float(inspector["x"]), float(inspector["y"]))
		var target := Vector2(float(inspector["tx"]), float(inspector["ty"]))
		if pos.distance_to(target) < 20.0 or rng.randf() < delta * 0.3:
			# pick a room target, bias toward messy rooms
			var best_r: Rect2 = ROOM_RECTS[rng.randi() % ROOM_RECTS.size()]
			var best_score := -999.0
			for ri in ROOM_RECTS.size():
				var r: Rect2 = ROOM_RECTS[ri]
				var score := rng.randf()
				for m in messes:
					if float(m.get("hidden_until", 0.0)) > 0.0:
						continue
					if r.grow(20).has_point(m["pos"]):
						score += 3.0
				if score > best_score:
					best_score = score
					best_r = r
			inspector["tx"] = rng.randf_range(best_r.position.x + 40, best_r.end.x - 40)
			inspector["ty"] = rng.randf_range(best_r.position.y + 40, best_r.end.y - 40)
		var mv := (target - pos).normalized() * 85.0 * delta
		pos += mv
		inspector["x"] = pos.x
		inspector["y"] = pos.y

		# detect visible mess
		for m in messes:
			if float(m.get("hidden_until", 0.0)) > 0.0:
				continue
			if pos.distance_to(m["pos"]) < 110.0:
				inspector["seen"] = int(inspector.get("seen", 0)) + 1
				chaos = minf(100.0, chaos + delta * 6.0)
				if rng.randf() < delta * 1.2:
					_spawn_float(pos + Vector2(0,-30), "I SAW THAT!", Color(1,0.3,0.3))
					Sfx.play("bad")

		inspector["stay"] = float(inspector["stay"]) - delta
		if float(inspector["stay"]) <= 0.0:
			inspector["active"] = false
			inspector_timer = rng.randf_range(16.0, 24.0)
			_spawn_float(Vector2(640, 140), "Inspector left...", Color(0.8, 1.0, 0.8))
			if int(inspector.get("seen", 0)) <= 0:
				_spawn_float(Vector2(640, 170), "No violations (somehow).", Color(0.7, 1.0, 0.7))
				Sfx.play("good")


func _tick_items(delta: float) -> void:
	var alive: Array = []
	for it in items:
		if bool(it.get("dead", false)):
			continue
		it["vx"] = float(it.get("vx", 0.0)) * 0.88
		it["vy"] = float(it.get("vy", 0.0)) * 0.88
		it["pos"] = _clamp_walkable(Vector2(it["pos"]) + Vector2(float(it["vx"]), float(it["vy"])) * delta)
		it["bob"] = float(it.get("bob", 0.0)) + delta * 3.0
		alive.append(it)
	items = alive

# ------------- snapshots -------------

func _players_payload() -> Array:
	var arr := []
	for id in players.keys():
		var p: Dictionary = players[id]
		arr.append({
			"id": id,
			"name": p.get("name", "Guest"),
			"slot": int(p.get("slot", 0)),
			"x": snappedf(float(p["pos"].x), 0.1),
			"y": snappedf(float(p["pos"].y), 0.1),
			"vx": snappedf(float(p["vel"].x), 0.1),
			"vy": snappedf(float(p["vel"].y), 0.1),
			"dx": snappedf(float(p["dir"].x), 0.01),
			"dy": snappedf(float(p["dir"].y), 0.01),
			"item": str(p.get("item", "")),
			"fixes": int(p.get("fixes", 0)),
			"stun": snappedf(float(p.get("stun", 0.0)), 0.01),
			"dash_t": snappedf(float(p.get("dash_t", 0.0)), 0.01),
			"slip": snappedf(float(p.get("slip", 0.0)), 0.01),
			"face": float(p.get("face", 1.0)),
		})
	return arr


func _items_payload() -> Array:
	var arr := []
	for it in items:
		arr.append({"id": int(it.get("id",0)), "kind": str(it.get("kind","")), "x": snappedf(float(it["pos"].x), 0.1), "y": snappedf(float(it["pos"].y), 0.1)})
	return arr


func _messes_payload() -> Array:
	var arr := []
	for m in messes:
		arr.append({
			"id": int(m.get("id",0)),
			"kind": str(m.get("kind","")),
			"x": snappedf(float(m["pos"].x), 0.1),
			"y": snappedf(float(m["pos"].y), 0.1),
			"hp": snappedf(float(m.get("hp",1.0)), 0.1),
			"max_hp": snappedf(float(m.get("max_hp",1.0)), 0.1),
			"r": snappedf(float(m.get("radius", 24.0)), 0.1),
			"hidden": snappedf(float(m.get("hidden_until", 0.0)), 0.01),
		})
	return arr


func _broadcast_snapshot() -> void:
	if not Net.is_host():
		return
	var msg := {
		"t": "snap",
		"players": _players_payload(),
		"items": _items_payload(),
		"messes": _messes_payload(),
		"chaos": snappedf(chaos, 0.1),
		"stars": stars,
		"shift": shift,
		"time": snappedf(shift_time_left, 0.1),
		"ins": {
			"active": bool(inspector.get("active", false)),
			"warning": float(inspector.get("warning", 0.0)) > 0.0 or (float(inspector_timer) <= 3.0 and not bool(inspector.get("active", false))),
			"x": snappedf(float(inspector.get("x", 640.0)), 0.1),
			"y": snappedf(float(inspector.get("y", 640.0)), 0.1),
		},
		"banner": _shift_banner if _shift_banner_t > 0.0 else "",
	}
	Net.broadcast(msg)


func _apply_snapshot(msg: Dictionary) -> void:
	_apply_players_payload(msg.get("players", []))
	_apply_items_payload(msg.get("items", []))
	_apply_messes_payload(msg.get("messes", []))
	chaos = float(msg.get("chaos", chaos))
	stars = int(msg.get("stars", stars))
	shift = int(msg.get("shift", shift))
	shift_time_left = float(msg.get("time", shift_time_left))
	var ins: Dictionary = msg.get("ins", {})
	inspector["active"] = bool(ins.get("active", false))
	inspector["warning"] = 1.0 if bool(ins.get("warning", false)) else 0.0
	inspector["x"] = float(ins.get("x", inspector.get("x", 640.0)))
	inspector["y"] = float(ins.get("y", inspector.get("y", 640.0)))
	var b := str(msg.get("banner", ""))
	if b != "":
		_shift_banner = b
		_shift_banner_t = 0.5


func _apply_players_payload(arr: Array) -> void:
	var seen := {}
	for entry in arr:
		if not (entry is Dictionary):
			continue
		var id := int(entry.get("id", 0))
		seen[id] = true
		if not players.has(id):
			_add_player(id, str(entry.get("name", "Guest")), int(entry.get("slot", 0)))
		var p: Dictionary = players[id]
		p["name"] = str(entry.get("name", p.get("name", "Guest")))
		p["slot"] = int(entry.get("slot", p.get("slot", 0)))
		var target_pos := Vector2(float(entry.get("x", p["pos"].x)), float(entry.get("y", p["pos"].y)))
		if id == Net.local_id:
			# gentle reconcile
			if p["pos"].distance_to(target_pos) > 40.0:
				p["pos"] = target_pos
			else:
				p["pos"] = p["pos"].lerp(target_pos, 0.25)
		else:
			p["pos"] = p["pos"].lerp(target_pos, 0.5)
		p["vel"] = Vector2(float(entry.get("vx", 0.0)), float(entry.get("vy", 0.0)))
		p["dir"] = Vector2(float(entry.get("dx", p["dir"].x)), float(entry.get("dy", p["dir"].y)))
		p["item"] = str(entry.get("item", ""))
		p["fixes"] = int(entry.get("fixes", 0))
		p["stun"] = float(entry.get("stun", 0.0))
		p["dash_t"] = float(entry.get("dash_t", 0.0))
		p["slip"] = float(entry.get("slip", 0.0))
		p["face"] = float(entry.get("face", 1.0))
	# don't erase local unknowns too aggressively during play except when snapshot is authoritative
	if Net.is_host() == false:
		for id in players.keys():
			if not seen.has(id) and id != Net.local_id:
				players.erase(id)


func _apply_items_payload(arr: Array) -> void:
	var new_items: Array = []
	for entry in arr:
		if not (entry is Dictionary):
			continue
		new_items.append({
			"id": int(entry.get("id", 0)),
			"kind": str(entry.get("kind", "mop")),
			"pos": Vector2(float(entry.get("x", 0)), float(entry.get("y", 0))),
			"vx": 0.0, "vy": 0.0,
			"bob": rng.randf() * TAU,
		})
	items = new_items


func _apply_messes_payload(arr: Array) -> void:
	var new_messes: Array = []
	for entry in arr:
		if not (entry is Dictionary):
			continue
		new_messes.append({
			"id": int(entry.get("id", 0)),
			"kind": str(entry.get("kind", "slime")),
			"pos": Vector2(float(entry.get("x", 0)), float(entry.get("y", 0))),
			"hp": float(entry.get("hp", 1.0)),
			"max_hp": float(entry.get("max_hp", 1.0)),
			"radius": float(entry.get("r", 24.0)),
			"hidden_until": float(entry.get("hidden", 0.0)),
			"age": 0.0,
			"angry": 0.0,
			"dir": Vector2.RIGHT,
		})
	messes = new_messes


func _apply_event(msg: Dictionary) -> void:
	var kind := str(msg.get("kind", ""))
	if kind == "float":
		_spawn_float(Vector2(float(msg.get("x", 640)), float(msg.get("y", 360))), str(msg.get("text", "")), Color(1,1,1))

# ------------- juice helpers -------------

func _spawn_float(pos: Vector2, text: String, color: Color) -> void:
	float_texts.append({"pos": pos, "vel": Vector2(0, -40), "text": text, "color": color, "life": 1.2, "max": 1.2})


func _spawn_dust(pos: Vector2, color: Color) -> void:
	for i in 6:
		var ang := rng.randf() * TAU
		particles.append({"pos": pos + Vector2(rng.randf_range(-6,6), rng.randf_range(-6,6)), "vel": Vector2.RIGHT.rotated(ang) * rng.randf_range(20, 90), "life": rng.randf_range(0.2, 0.45), "max": 0.45, "color": color, "size": rng.randf_range(3, 6)})


func _spawn_swing(pos: Vector2, dir: Vector2, color: Color) -> void:
	for i in 8:
		var a := dir.angle() + lerpf(-0.7, 0.7, float(i) / 7.0)
		particles.append({"pos": pos + dir * 24.0, "vel": Vector2.RIGHT.rotated(a) * rng.randf_range(40, 140), "life": 0.2, "max": 0.2, "color": color, "size": rng.randf_range(3, 5)})


func _spawn_ring(pos: Vector2, color: Color) -> void:
	for i in 18:
		var a := TAU * float(i) / 18.0
		particles.append({"pos": pos, "vel": Vector2.RIGHT.rotated(a) * 180.0, "life": 0.35, "max": 0.35, "color": color, "size": 4.0})


func _update_particles(delta: float) -> void:
	var alive: Array = []
	for p in particles:
		p["life"] = float(p["life"]) - delta
		if float(p["life"]) > 0.0:
			p["pos"] = Vector2(p["pos"]) + Vector2(p["vel"]) * delta
			p["vel"] = Vector2(p["vel"]) * 0.92
			alive.append(p)
	particles = alive
	var alive_t: Array = []
	for t in float_texts:
		t["life"] = float(t["life"]) - delta
		if float(t["life"]) > 0.0:
			t["pos"] = Vector2(t["pos"]) + Vector2(t.get("vel", Vector2(0,-30))) * delta
			alive_t.append(t)
	float_texts = alive_t


# ------------- drawing -------------

func _draw() -> void:
	var shake_off := Vector2.ZERO
	if Game.shake_enabled and _shake > 0.0:
		shake_off = Vector2(rng.randf_range(-_shake, _shake), rng.randf_range(-_shake, _shake))
	draw_set_transform(shake_off)

	# background
	draw_rect(Rect2(0, 0, W, H), Color(0.16, 0.13, 0.12), true)
	_draw_motel()

	# messes under players
	for m in messes:
		_draw_mess(m)
	# items
	for it in items:
		_draw_item(it)
	# players
	var sorted_ids := players.keys()
	sorted_ids.sort_custom(func(a,b): return float(players[a]["pos"].y) < float(players[b]["pos"].y))
	for id in sorted_ids:
		_draw_player(players[id], int(id) == Net.local_id)

	# inspector
	_draw_inspector()

	# particles
	for p in particles:
		var alpha := clampf(float(p["life"]) / maxf(0.01, float(p["max"])), 0.0, 1.0)
		var col: Color = p["color"]
		col.a *= alpha
		draw_circle(Vector2(p["pos"]), float(p["size"]) * (0.5 + 0.5 * alpha), col)

	# float texts
	for t in float_texts:
		var alpha := clampf(float(t["life"]) / maxf(0.01, float(t["max"])), 0.0, 1.0)
		var col: Color = t["color"]
		col.a = alpha
		_draw_text_center(Vector2(t["pos"]), str(t["text"]), 18, col)

	_draw_hud()
	draw_set_transform(Vector2.ZERO)


func _draw_motel() -> void:
	# floor
	draw_rect(Rect2(PLAY_LEFT, PLAY_TOP, PLAY_RIGHT - PLAY_LEFT, PLAY_BOTTOM - PLAY_TOP), Color(0.23, 0.2, 0.18), true)
	draw_rect(Rect2(PLAY_LEFT, PLAY_TOP, PLAY_RIGHT - PLAY_LEFT, PLAY_BOTTOM - PLAY_TOP), Color(0.55, 0.42, 0.28), false, 4.0)

	# rooms
	for i in ROOM_RECTS.size():
		var r: Rect2 = ROOM_RECTS[i]
		var floor_col := Color(0.34, 0.28, 0.24)
		if i == 3:
			floor_col = Color(0.28, 0.26, 0.3) # lobby
		elif i == 4:
			floor_col = Color(0.24, 0.28, 0.25) # supply
		draw_rect(r, floor_col, true)
		draw_rect(r, Color(0.78, 0.67, 0.45), false, 3.0)
		# room label
		_draw_text_center(Vector2(r.get_center().x, r.position.y + 18), ROOM_NAMES[i], 16, Color(1, 0.95, 0.8, 0.25))
		# rug
		var rug := r.grow(-55)
		rug.size.y *= 0.45
		rug.position.y += 30
		var rug_colors: Array = [Color(0.45,0.25,0.25,0.45), Color(0.25,0.35,0.45,0.45), Color(0.35,0.45,0.25,0.45), Color(0.4,0.3,0.45,0.35), Color(0.25,0.4,0.35,0.35)]
		var rug_col: Color = rug_colors[i]
		draw_rect(rug, rug_col, true)

	# doors/gaps (visual)
	for rr in ROOM_RECTS:
		var r2: Rect2 = rr
		# bottom doorway hint
		var door_x: float = r2.get_center().x
		draw_rect(Rect2(door_x - 28, r2.end.y - 3, 56, 6), Color(0.23, 0.2, 0.18), true)

	# front desk
	draw_rect(Rect2(110, 560, 150, 50), Color(0.45, 0.3, 0.2), true)
	draw_rect(Rect2(110, 560, 150, 50), Color(0.8, 0.65, 0.4), false, 2.0)
	_draw_text_center(Vector2(185, 585), "FRONT DESK", 14, Color(1,0.9,0.7,0.8))

	# supply shelf label
	draw_rect(Rect2(980, 430, 180, 36), Color(0.35, 0.28, 0.2), true)
	_draw_text_center(Vector2(1070, 448), "SUPPLY SHELF", 14, Color(1,0.9,0.7,0.8))

	# sign
	draw_rect(Rect2(520, 20, 240, 40), Color(0.5, 0.15, 0.12), true)
	draw_rect(Rect2(520, 20, 240, 40), Color(1, 0.85, 0.4), false, 2.0)
	_draw_text_center(Vector2(640, 40), "ONE-STAR MOTEL", 20, Color(1, 0.92, 0.7))


func _draw_player(p: Dictionary, is_local: bool) -> void:
	var pos: Vector2 = p["pos"]
	var slot := int(p.get("slot", 0))
	var col: Dictionary = Game.color_for(slot)
	var body: Color = col["body"]
	var dark: Color = col["dark"]
	var light: Color = col["light"]
	var dir: Vector2 = p.get("dir", Vector2.DOWN)
	var anim := float(p.get("anim", 0.0))
	var bob := sin(anim * 2.0) * 2.0
	var squash := 1.0 + sin(anim * 2.0) * 0.04
	var stretch := 1.0 - sin(anim * 2.0) * 0.03
	if float(p.get("dash_t", 0.0)) > 0.0:
		stretch = 1.2
		squash = 0.85
	if float(p.get("stun", 0.0)) > 0.0:
		body = body.lightened(0.3)

	# shadow
	draw_circle(pos + Vector2(0, 16), 16.0, Color(0,0,0,0.22))

	# legs
	var step := sin(anim * 4.0) * 4.0
	draw_line(pos + Vector2(-6, 6), pos + Vector2(-8 + step, 18), dark, 4.0)
	draw_line(pos + Vector2(6, 6), pos + Vector2(8 - step, 18), dark, 4.0)

	# body
	var body_size := Vector2(24 * squash, 28 * stretch)
	var body_rect := Rect2(pos.x - body_size.x / 2, pos.y - body_size.y / 2 + bob - 2, body_size.x, body_size.y)
	draw_rect(body_rect, body, true)
	draw_rect(body_rect, dark, false, 2.0)

	# apron
	var apron := Rect2(body_rect.position.x + 3, body_rect.position.y + 10, body_rect.size.x - 6, body_rect.size.y - 10)
	draw_rect(apron, light, true)

	# head
	var head_pos := pos + Vector2(0, -18 + bob)
	draw_circle(head_pos, 11.0, Color(1.0, 0.86, 0.72))
	draw_circle(head_pos, 11.0, dark, false, 2.0)

	# face
	var look := Vector2(clampf(dir.x, -1, 1), clampf(dir.y, -0.5, 0.5))
	var eye_off := Vector2(3.5, 0)
	draw_circle(head_pos + Vector2(-eye_off.x, -1) + look * 1.5, 2.2, Color(0.1,0.1,0.1))
	draw_circle(head_pos + Vector2(eye_off.x, -1) + look * 1.5, 2.2, Color(0.1,0.1,0.1))
	# mouth
	if float(p.get("slip", 0.0)) > 0.0:
		draw_arc(head_pos + Vector2(0, 5), 3.0, 0, PI, 8, Color(0.2,0.1,0.1), 1.5)
	else:
		draw_line(head_pos + Vector2(-3, 5), head_pos + Vector2(3, 5), Color(0.2,0.1,0.1), 1.5)

	# held item
	var held := str(p.get("item", ""))
	if held != "":
		_draw_item_icon(pos + Vector2(16 * float(p.get("face", 1.0)), -2 + bob), held, 0.7)

	# name
	_draw_text_center(pos + Vector2(0, -38 + bob), str(p.get("name", "Guest")), 14, Color(1,1,1,0.95))
	if is_local:
		draw_arc(pos + Vector2(0, 2), 24.0, 0, TAU, 24, Color(1,1,1,0.35), 2.0)


func _draw_item(it: Dictionary) -> void:
	var pos: Vector2 = it["pos"]
	var kind := str(it.get("kind", "mop"))
	var bob := sin(float(it.get("bob", 0.0))) * 3.0
	draw_circle(pos + Vector2(0, 10), 12.0, Color(0,0,0,0.18))
	if kind == "trap_set":
		# drawn trap
		draw_rect(Rect2(pos.x - 14, pos.y - 6 + bob, 28, 12), Color(0.6, 0.55, 0.5), true)
		draw_rect(Rect2(pos.x - 14, pos.y - 6 + bob, 28, 12), Color(1, 0.85, 0.4), false, 2.0)
		draw_line(pos + Vector2(-10, bob), pos + Vector2(10, bob), Color(1,0.9,0.5), 2.0)
		_draw_text_center(pos + Vector2(0, -18 + bob), "TRAP", 12, Color(1,0.9,0.6,0.8))
		return
	_draw_item_icon(pos + Vector2(0, bob), kind, 1.0)
	_draw_text_center(pos + Vector2(0, 22 + bob), Game.item_def(kind)["name"], 12, Color(1,1,1,0.75))


func _draw_item_icon(pos: Vector2, kind: String, scale: float) -> void:
	var def: Dictionary = Game.item_def(kind) if Game.ITEM_DEFS.has(kind) else {"color": Color.WHITE, "icon": "?"}
	var col: Color = def.get("color", Color.WHITE)
	var icon: String = str(def.get("icon", "?"))
	match kind:
		"mop":
			draw_line(pos + Vector2(-8,-18)*scale, pos + Vector2(8,14)*scale, Color(0.75, 0.55, 0.3), 4.0)
			draw_rect(Rect2(pos.x - 10*scale, pos.y + 10*scale, 20*scale, 8*scale), Color(0.7, 0.9, 1.0), true)
		"extinguisher":
			draw_rect(Rect2(pos.x - 8*scale, pos.y - 14*scale, 16*scale, 26*scale), col, true)
			draw_rect(Rect2(pos.x - 8*scale, pos.y - 14*scale, 16*scale, 26*scale), Color(0.3,0.1,0.1), false, 2.0)
			draw_rect(Rect2(pos.x - 2*scale, pos.y - 20*scale, 10*scale, 6*scale), Color(0.8,0.8,0.8), true)
		"spray":
			draw_rect(Rect2(pos.x - 7*scale, pos.y - 10*scale, 14*scale, 22*scale), col, true)
			draw_rect(Rect2(pos.x - 4*scale, pos.y - 18*scale, 8*scale, 8*scale), Color(0.8,0.8,0.8), true)
		"trap":
			draw_rect(Rect2(pos.x - 14*scale, pos.y - 6*scale, 28*scale, 12*scale), col, true)
			draw_arc(pos + Vector2(0, -2*scale), 8.0*scale, PI, TAU, 10, Color(0.5,0.4,0.3), 2.0)
		"bell":
			draw_circle(pos + Vector2(0, 2*scale), 10.0*scale, col)
			draw_rect(Rect2(pos.x - 12*scale, pos.y + 8*scale, 24*scale, 5*scale), Color(0.6,0.45,0.2), true)
			draw_circle(pos + Vector2(0, -6*scale), 3.0*scale, Color(0.9,0.7,0.2))
		_:
			draw_circle(pos, 10*scale, col)
	_draw_text_center(pos + Vector2(0, 2), icon, 10, Color(0,0,0,0.65))


func _draw_mess(m: Dictionary) -> void:
	var pos: Vector2 = m["pos"]
	var kind := str(m.get("kind", "slime"))
	var hidden := float(m.get("hidden_until", 0.0)) > 0.0
	var alpha := 0.35 if hidden else 1.0
	var r := float(m.get("radius", 24.0))
	match kind:
		"fire":
			var pulse := 1.0 + sin(float(m.get("age", 0.0)) * 10.0) * 0.1
			var c1 := Color(1, 0.45, 0.1, alpha)
			var c2 := Color(1, 0.85, 0.2, alpha)
			draw_circle(pos + Vector2(0, 4), r * 0.7, Color(0,0,0,0.2 * alpha))
			# flames
			var pts := PackedVector2Array([
				pos + Vector2(-r*0.6, r*0.3),
				pos + Vector2(-r*0.3, -r*0.6*pulse),
				pos + Vector2(0, -r*pulse),
				pos + Vector2(r*0.3, -r*0.5*pulse),
				pos + Vector2(r*0.6, r*0.3),
			])
			draw_colored_polygon(pts, c1)
			var inner := PackedVector2Array([
				pos + Vector2(-r*0.3, r*0.2),
				pos + Vector2(0, -r*0.6*pulse),
				pos + Vector2(r*0.3, r*0.2),
			])
			draw_colored_polygon(inner, c2)
			_draw_text_center(pos + Vector2(0, -r - 10), "FIRE", 12, Color(1,0.7,0.3,alpha))
		"slime":
			var c := Color(0.45, 0.95, 0.35, 0.7 * alpha)
			draw_circle(pos, r, c)
			draw_circle(pos + Vector2(-r*0.3, -r*0.2), r*0.45, Color(0.65, 1.0, 0.5, 0.55 * alpha))
			draw_circle(pos + Vector2(r*0.35, r*0.1), r*0.35, Color(0.65, 1.0, 0.5, 0.45 * alpha))
			_draw_text_center(pos + Vector2(0, -r - 8), "SLIME", 12, Color(0.7,1.0,0.5,alpha))
		"raccoon":
			var bob := sin(float(m.get("age", 0.0)) * 8.0) * 2.0
			var rc := Color(0.55, 0.5, 0.48, alpha)
			draw_circle(pos + Vector2(0, bob), r * 0.8, rc)
			draw_circle(pos + Vector2(-10, -8 + bob), 6, rc)
			draw_circle(pos + Vector2(10, -8 + bob), 6, rc)
			# mask
			draw_rect(Rect2(pos.x - 12, pos.y - 3 + bob, 24, 7), Color(0.2,0.18,0.18,alpha), true)
			draw_circle(pos + Vector2(-5, bob), 2, Color(1,1,1,alpha))
			draw_circle(pos + Vector2(5, bob), 2, Color(1,1,1,alpha))
			draw_circle(pos + Vector2(-5, bob), 1, Color(0,0,0,alpha))
			draw_circle(pos + Vector2(5, bob), 1, Color(0,0,0,alpha))
			_draw_text_center(pos + Vector2(0, -r - 10), "RACCOON", 12, Color(0.9,0.85,0.8,alpha))
		_:
			draw_circle(pos, r, Color(1,0,1,alpha))

	# hp pips
	var hp := float(m.get("hp", 1.0))
	var max_hp := maxi(1, int(ceil(float(m.get("max_hp", hp)))))
	for i in max_hp:
		var pip_pos := pos + Vector2((float(i) - float(max_hp-1)*0.5) * 10.0, r + 10.0)
		var filled := float(i) < hp
		draw_circle(pip_pos, 3.5, Color(0.3,1.0,0.4,alpha) if filled else Color(0.2,0.2,0.2,alpha * 0.6))

	if hidden:
		_draw_text_center(pos + Vector2(0, 0), "hidden?", 13, Color(1,1,1,0.5))


func _draw_inspector() -> void:
	var show := bool(inspector.get("active", false)) or (float(inspector.get("warning", 0.0)) > 0.0)
	if not show:
		# maybe show warning timer
		if Net.is_host() and inspector_timer <= 3.0 and state == State.PLAYING:
			_draw_text_center(Vector2(640, 100), "INSPECTOR INCOMING: %d" % int(ceil(inspector_timer)), 24, Color(1, 0.45, 0.35, 0.9))
		return
	var pos := Vector2(float(inspector.get("x", 640)), float(inspector.get("y", 640)))
	if bool(inspector.get("active", false)):
		# body
		draw_circle(pos + Vector2(0, 16), 16, Color(0,0,0,0.2))
		draw_rect(Rect2(pos.x - 14, pos.y - 16, 28, 32), Color(0.35, 0.35, 0.5), true)
		draw_rect(Rect2(pos.x - 14, pos.y - 16, 28, 32), Color(0.15,0.15,0.25), false, 2.0)
		draw_circle(pos + Vector2(0, -26), 11, Color(0.95, 0.82, 0.68))
		# clipboard
		draw_rect(Rect2(pos.x + 10, pos.y - 6, 12, 16), Color(0.85, 0.75, 0.55), true)
		# angry eyes
		draw_circle(pos + Vector2(-4, -28), 2, Color(0,0,0))
		draw_circle(pos + Vector2(4, -28), 2, Color(0,0,0))
		draw_line(pos + Vector2(-7,-33), pos + Vector2(-2,-31), Color(0,0,0), 1.5)
		draw_line(pos + Vector2(7,-33), pos + Vector2(2,-31), Color(0,0,0), 1.5)
		_draw_text_center(pos + Vector2(0, -48), "INSPECTOR", 14, Color(1,0.6,0.6))
		_draw_text_center(pos + Vector2(0, 30), "act natural!!", 12, Color(1,0.8,0.6,0.8))
	else:
		_draw_text_center(Vector2(640, 100), "INSPECTOR INCOMING!", 28, Color(1, 0.35, 0.25, 0.9))


func _draw_hud() -> void:
	if state != State.PLAYING:
		return
	# top bar
	draw_rect(Rect2(0, 0, W, 58), Color(0.08, 0.07, 0.07, 0.72), true)

	# stars
	_draw_text_left(Vector2(20, 18), "STARS: " + _stars_text(stars), 24, Color(1, 0.88, 0.35))

	# chaos meter
	var meter_x := 360.0
	var meter_w := 360.0
	_draw_text_left(Vector2(meter_x, 8), "CHAOS METER", 14, Color(1,0.8,0.7))
	draw_rect(Rect2(meter_x, 28, meter_w, 20), Color(0.2,0.15,0.15), true)
	var chaos_col := Color(0.4, 0.9, 0.4)
	if chaos > 50: chaos_col = Color(1.0, 0.8, 0.2)
	if chaos > 75: chaos_col = Color(1.0, 0.35, 0.2)
	draw_rect(Rect2(meter_x, 28, meter_w * (chaos / 100.0), 20), chaos_col, true)
	draw_rect(Rect2(meter_x, 28, meter_w, 20), Color(1,1,1,0.5), false, 2.0)
	_draw_text_center(Vector2(meter_x + meter_w/2, 38), "%d%%" % int(chaos), 14, Color(0.1,0.1,0.1) if chaos > 45 else Color(1,1,1))

	# timer / shift
	_draw_text_left(Vector2(760, 18), "SHIFT %d/%d" % [shift, Game.SHIFTS_TO_WIN], 20, Color(0.9,0.95,1.0))
	var time_col := Color(0.9,0.95,1.0)
	if shift_time_left < 10.0: time_col = Color(1,0.4,0.3)
	_draw_text_left(Vector2(940, 18), "TIME %ds" % int(ceil(shift_time_left)), 24, time_col)

	# controls hint
	_draw_text_left(Vector2(1100, 18), "E: use  F: pick/drop", 14, Color(1,1,1,0.6))

	# held item
	var p: Dictionary = me()
	if not p.is_empty():
		var held := str(p.get("item", ""))
		var item_text := "Hands: empty (walk into items)" if held == "" else "Holding: %s" % Game.item_def(held)["name"]
		_draw_text_left(Vector2(20, 698), item_text, 16, Color(1,0.95,0.8,0.9))
		var fixes := int(p.get("fixes", 0))
		_draw_text_left(Vector2(1080, 698), "Fixes: %d" % fixes, 16, Color(0.8,1.0,0.8,0.9))

	# banner
	if _shift_banner_t > 0.0:
		var a := clampf(_shift_banner_t, 0.0, 1.0)
		_draw_text_center(Vector2(640, 350), _shift_banner, 48, Color(1, 0.9, 0.4, a))

	# inspector warning
	if bool(inspector.get("active", false)):
		_draw_text_center(Vector2(640, 78), "INSPECTOR ON SITE! HIDE THE MESS!", 20, Color(1, 0.45, 0.35, 0.95))

	# touch joystick visual
	if _joy_active or DisplayServer.is_touchscreen_available() or OS.has_feature("web") or OS.has_feature("mobile"):
		var base := _joy_center if _joy_active else Vector2(160, 560)
		var knob := _joy_pos if _joy_active else base
		draw_circle(base, _joy_radius, Color(1,1,1,0.06))
		draw_arc(base, _joy_radius, 0, TAU, 32, Color(1,1,1,0.18), 2.0)
		draw_circle(knob, 28.0, Color(1,1,1,0.18))
		draw_arc(knob, 28.0, 0, TAU, 24, Color(1,1,1,0.35), 2.0)


func _draw_text_center(pos: Vector2, text: String, size: int, color: Color) -> void:
	var font := ThemeDB.fallback_font
	var w := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x
	draw_string(font, pos + Vector2(-w / 2.0, size * 0.35), text, HORIZONTAL_ALIGNMENT_LEFT, -1, size, color)


func _draw_text_left(pos: Vector2, text: String, size: int, color: Color) -> void:
	var font := ThemeDB.fallback_font
	draw_string(font, pos + Vector2(0, size * 0.35), text, HORIZONTAL_ALIGNMENT_LEFT, -1, size, color)
