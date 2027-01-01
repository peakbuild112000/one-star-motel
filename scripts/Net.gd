extends Node
## Invite-code-only networking.
## Host runs a WebSocket server. Clients connect using an invite code that encodes host+port+secret.

signal peer_joined(id: int)
signal peer_left(id: int)
signal message_received(id: int, msg: Dictionary)
signal status_changed(text: String)
signal connection_failed(reason: String)
signal connected_to_host()

const PORT_DEFAULT := 9080

var mode := "none" # none, server, client
var local_id := 1
var port := PORT_DEFAULT
var room_secret := 0
var room_code := ""
var host_url := ""
var connected_ok := false

var _tcp: TCPServer
var _clients: Dictionary = {} # id -> {ws, name, ready}
var _socket: WebSocketPeer
var _next_id := 2
var _hello_sent := false
var _ever_open := false
var _json := JSON.new()


func _process(_delta: float) -> void:
	if mode == "server":
		_poll_server()
	elif mode == "client":
		_poll_client()


func is_host() -> bool:
	return mode == "server"


func is_online() -> bool:
	return mode == "server" or mode == "client"


func peer_count() -> int:
	if mode == "server":
		return 1 + _clients.size()
	if mode == "client":
		return 2 if connected_ok else 1
	return 1


func start_host(p_port: int = PORT_DEFAULT) -> Dictionary:
	stop()
	_tcp = TCPServer.new()
	var err := _tcp.listen(p_port, "0.0.0.0")
	if err != OK:
		_tcp = null
		status_changed.emit("Could not host on port %d (error %d). Is another game already hosting?" % [p_port, err])
		return {"ok": false, "error": "Port %d is busy." % p_port}
	mode = "server"
	port = p_port
	local_id = 1
	connected_ok = true
	_next_id = 2
	_clients.clear()
	room_secret = (randi() % 50000) + 10000
	var ip := _best_lan_ip()
	room_code = InviteCode.encode_address(ip, port, room_secret, false)
	host_url = "ws://%s:%d" % [ip, port]
	status_changed.emit("Hosting. Share your invite code.")
	return {"ok": true, "code": room_code, "ip": ip, "port": port}


func start_client_from_code(code: String) -> Dictionary:
	var decoded := InviteCode.decode(code)
	if not bool(decoded.get("ok", false)):
		var reason := str(decoded.get("error", "Invalid invite code."))
		status_changed.emit(reason)
		return {"ok": false, "error": reason}
	return start_client(str(decoded["url"]), int(decoded["secret"]), code)


func start_client(url: String, secret: int, code: String = "") -> Dictionary:
	stop()
	if not url.begins_with("ws://") and not url.begins_with("wss://"):
		status_changed.emit("Bad invite code (not a valid address).")
		return {"ok": false, "error": "Bad invite code."}
	_socket = WebSocketPeer.new()
	var err := _socket.connect_to_url(url)
	if err != OK:
		_socket = null
		status_changed.emit("Could not connect (error %d)." % err)
		return {"ok": false, "error": "Could not connect."}
	mode = "client"
	host_url = url
	room_secret = secret
	room_code = code
	local_id = 0
	connected_ok = false
	_hello_sent = false
	_ever_open = false
	status_changed.emit("Connecting...")
	return {"ok": true}


func stop() -> void:
	if _socket != null:
		_socket.close(1000, "bye")
		_socket = null
	for id in _clients.keys():
		var c: Dictionary = _clients[id]
		var ws: WebSocketPeer = c["ws"]
		if ws != null:
			ws.close(1000, "host stopped")
	_clients.clear()
	if _tcp != null:
		_tcp.stop()
		_tcp = null
	mode = "none"
	connected_ok = false
	_hello_sent = false
	_ever_open = false
	local_id = 1
	room_code = ""
	host_url = ""
	room_secret = 0


func _poll_server() -> void:
	if _tcp == null:
		return
	while _tcp.is_connection_available():
		var conn := _tcp.take_connection()
		if conn == null:
			continue
		var ws := WebSocketPeer.new()
		ws.accept_stream(conn)
		var id := _next_id
		_next_id += 1
		_clients[id] = {"ws": ws, "name": "Guest", "ok": false}
		status_changed.emit("Someone is joining...")
	var to_remove: Array[int] = []
	for id in _clients.keys():
		var c: Dictionary = _clients[id]
		var ws: WebSocketPeer = c["ws"]
		ws.poll()
		var state := ws.get_ready_state()
		if state == WebSocketPeer.STATE_OPEN:
			while ws.get_available_packet_count() > 0:
				var pkt := ws.get_packet().get_string_from_utf8()
				var parsed = JSON.parse_string(pkt)
				if parsed is Dictionary:
					_handle_server_msg(id, parsed)
		elif state == WebSocketPeer.STATE_CLOSED:
			to_remove.append(id)
	for id in to_remove:
		_remove_client(id)


func _handle_server_msg(id: int, msg: Dictionary) -> void:
	var t := str(msg.get("t", ""))
	if t == "hello":
		var secret := int(msg.get("secret", -1))
		var cname := Game.sanitize_name(str(msg.get("name", "Guest")))
		if secret != room_secret:
			_send_ws(_clients[id]["ws"], {"t": "nope", "reason": "Wrong invite code."})
			_clients[id]["ws"].close(1008, "bad code")
			return
		if _clients.size() > Game.MAX_PLAYERS - 1:
			# includes this one already
			pass
		# count accepted
		var accepted := 1 # host
		for cid in _clients.keys():
			if bool(_clients[cid].get("ok", false)):
				accepted += 1
		if accepted >= Game.MAX_PLAYERS:
			_send_ws(_clients[id]["ws"], {"t": "nope", "reason": "Motel is full (4/4)."})
			_clients[id]["ws"].close(1008, "full")
			return
		_clients[id]["name"] = cname
		_clients[id]["ok"] = true
		_send_ws(_clients[id]["ws"], {"t": "welcome", "id": id, "host_name": Game.player_name})
		peer_joined.emit(id)
		status_changed.emit("%s joined the motel." % cname)
		# inform others
		broadcast({"t": "peer_joined", "id": id, "name": cname}, id)
		return
	# only accept messages from authenticated peers
	if not bool(_clients.get(id, {}).get("ok", false)):
		return
	message_received.emit(id, msg)


func _remove_client(id: int) -> void:
	if not _clients.has(id):
		return
	var cname := str(_clients[id].get("name", "Guest"))
	_clients.erase(id)
	peer_left.emit(id)
	status_changed.emit("%s left the motel." % cname)
	broadcast({"t": "peer_left", "id": id, "name": cname})


func _poll_client() -> void:
	if _socket == null:
		return
	_socket.poll()
	var state := _socket.get_ready_state()
	if state == WebSocketPeer.STATE_CONNECTING:
		return
	if state == WebSocketPeer.STATE_OPEN:
		if not _ever_open:
			_ever_open = true
			connected_ok = true
			# send hello
			_send_ws(_socket, {"t": "hello", "secret": room_secret, "name": Game.player_name})
			_hello_sent = true
			status_changed.emit("Connected! Checking invite code...")
		while _socket.get_available_packet_count() > 0:
			var pkt := _socket.get_packet().get_string_from_utf8()
			var parsed = JSON.parse_string(pkt)
			if parsed is Dictionary:
				_handle_client_msg(parsed)
	elif state == WebSocketPeer.STATE_CLOSING:
		pass
	else:
		# CLOSED
		var reason := "Connection closed."
		if not _ever_open:
			reason = "Could not reach the host. Check the invite code and make sure the host is online."
		stop()
		connection_failed.emit(reason)


func _handle_client_msg(msg: Dictionary) -> void:
	var t := str(msg.get("t", ""))
	if t == "welcome":
		local_id = int(msg.get("id", 0))
		connected_ok = true
		status_changed.emit("You're in!")
		connected_to_host.emit()
		return
	if t == "nope":
		var reason := str(msg.get("reason", "Invite code didn't work."))
		stop()
		connection_failed.emit(reason)
		return
	message_received.emit(1, msg) # from host


func send_to_host(msg: Dictionary) -> void:
	if mode == "client" and _socket != null and _socket.get_ready_state() == WebSocketPeer.STATE_OPEN:
		_send_ws(_socket, msg)


func send_to(id: int, msg: Dictionary) -> void:
	if mode != "server":
		return
	if not _clients.has(id):
		return
	var ws: WebSocketPeer = _clients[id]["ws"]
	_send_ws(ws, msg)


func broadcast(msg: Dictionary, except_id: int = -1) -> void:
	if mode != "server":
		return
	for id in _clients.keys():
		if id == except_id:
			continue
		if not bool(_clients[id].get("ok", false)):
			continue
		_send_ws(_clients[id]["ws"], msg)


func _send_ws(ws: WebSocketPeer, msg: Dictionary) -> void:
	if ws == null:
		return
	if ws.get_ready_state() != WebSocketPeer.STATE_OPEN:
		return
	ws.send_text(JSON.stringify(msg))


func get_player_list() -> Array:
	# returns array of {id, name}
	var out := []
	out.append({"id": 1, "name": Game.player_name, "is_host": true})
	if mode == "server":
		for id in _clients.keys():
			var c: Dictionary = _clients[id]
			if bool(c.get("ok", false)):
				out.append({"id": id, "name": str(c.get("name", "Guest")), "is_host": false})
	return out


func _best_lan_ip() -> String:
	var addrs := IP.get_local_addresses()
	var fallback := "127.0.0.1"
	for a in addrs:
		if a.begins_with("127."):
			continue
		if ":" in a:
			continue
		# prefer 192.168 / 10. / 172.
		if a.begins_with("192.168.") or a.begins_with("10.") or a.begins_with("172."):
			return a
		fallback = a
	# on web or weird setups, fallback
	return fallback
