extends Node
## Global game config + shared helpers.

const PORT := 9080
const MAX_PLAYERS := 4
const SHIFT_TIME := 75.0
const SHIFTS_TO_WIN := 3
const INSPECTOR_WARN := 7.0
const INSPECTOR_STAY := 11.0
const MAX_CHAOS := 100.0

const PLAYER_COLORS := [
	{"name": "Mango", "body": Color("#ffb347"), "dark": Color("#c96a1a"), "light": Color("#ffe0a3")},
	{"name": "Mint", "body": Color("#6ee7a8"), "dark": Color("#2e9b66"), "light": Color("#c8f7de")},
	{"name": "Bubble", "body": Color("#7dc8ff"), "dark": Color("#3477b8"), "light": Color("#cfeeff")},
	{"name": "Plum", "body": Color("#d39bff"), "dark": Color("#7f52b3"), "light": Color("#efd8ff")},
]

const ITEM_DEFS := {
	"mop": {"name": "Mop Launcher", "color": Color("#7fd7ff"), "icon": "MOP", "desc": "Bonks mess & pushes guests. Satisfying."},
	"extinguisher": {"name": "Fire Extinguisher", "color": Color("#ff6b6b"), "icon": "FOAM", "desc": "Puts out fire. Also rocket-boosts you."},
	"spray": {"name": "Suspicious Spray", "color": Color("#b7ff5a"), "icon": "SPRAY", "desc": "Hides a mess for 5s... then it comes back worse."},
	"trap": {"name": "Raccoon Trap", "color": Color("#ffd166"), "icon": "TRAP", "desc": "Drop it. Raccoon snaps. Comedy ensues."},
	"bell": {"name": "Room Bell", "color": Color("#ffe28a"), "icon": "DING", "desc": "Shockwave stuns chaos nearby. DING!"},
}

const ITEM_ORDER := ["mop", "extinguisher", "spray", "trap", "bell"]

var player_name: String = ""
var code_secret: int = 0
var local_peer_id: int = 1
var last_room_code: String = ""
var last_join_code: String = ""

# settings
var music_enabled: bool = true
var sfx_enabled: bool = true
var shake_enabled: bool = true


func _ready() -> void:
	randomize()
	player_name = _default_name()
	code_secret = (randi() % 60000) + 1000


func _default_name() -> String:
	var names := ["New Hire", "Mop Goblin", "Night Clerk", "Towel Bandit", "Lobby Gremlin", "Bed Bug"]
	return names[randi() % names.size()]


func color_for(slot: int) -> Dictionary:
	return PLAYER_COLORS[clampi(slot, 0, PLAYER_COLORS.size() - 1)]


func item_def(id: String) -> Dictionary:
	return ITEM_DEFS.get(id, ITEM_DEFS["mop"])


func sanitize_name(raw: String) -> String:
	var out := ""
	for ch in raw.strip_edges():
		if out.length() >= 14:
			break
		var code := ch.unicode_at(0)
		if code >= 32 and code <= 126:
			out += ch
	out = out.strip_edges()
	if out == "":
		out = _default_name()
	return out
