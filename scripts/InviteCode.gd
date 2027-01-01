class_name InviteCode
extends RefCounted
## Self-contained invite codes: SD1-XXXX-XXXX-XXXX-XXXX
## The code packs the host endpoint, port, transport flag and a 16-bit party secret.
## Joining is only possible with a valid code; the host rejects any other hello.

const ALPHABET := "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
const PREFIX := "SD1"
const VERSION := 1
const FLAG_TLS := 1
const FLAG_HOSTNAME := 2


static func _crc8(bytes: PackedByteArray) -> int:
	var crc := 0x5A
	for b in bytes:
		crc ^= b
		for _i in 8:
			if crc & 0x80:
				crc = ((crc << 1) ^ 0x1D) & 0xFF
			else:
				crc = (crc << 1) & 0xFF
	return crc


static func _b32_encode(data: PackedByteArray) -> String:
	var out := ""
	var buffer := 0
	var bits := 0
	for b in data:
		buffer = (buffer << 8) | b
		bits += 8
		while bits >= 5:
			bits -= 5
			out += ALPHABET[(buffer >> bits) & 31]
	if bits > 0:
		out += ALPHABET[(buffer << (5 - bits)) & 31]
	return out


static func _b32_decode(text: String) -> PackedByteArray:
	var out := PackedByteArray()
	var buffer := 0
	var bits := 0
	for ch in text:
		var idx := ALPHABET.find(ch)
		if idx < 0:
			return PackedByteArray()
		buffer = (buffer << 5) | idx
		bits += 5
		if bits >= 8:
			bits -= 8
			out.append((buffer >> bits) & 0xFF)
	return out


static func encode_address(ip: String, port: int, secret: int, tls: bool = false) -> String:
	var payload := PackedByteArray()
	payload.append(FLAG_TLS if tls else 0)
	var parts := ip.split(".")
	if parts.size() != 4:
		return ""
	for part in parts:
		payload.append(clampi(int(part), 0, 255))
	payload.append((port >> 8) & 0xFF)
	payload.append(port & 0xFF)
	payload.append((secret >> 8) & 0xFF)
	payload.append(secret & 0xFF)
	payload.append(_crc8(payload))
	return _format(_b32_encode(payload))


static func encode_hostname(host: String, port: int, secret: int, tls: bool = false) -> String:
	var payload := PackedByteArray()
	payload.append(FLAG_TLS if tls else 0)
	payload.append(FLAG_HOSTNAME)
	var host_bytes := host.to_utf8_buffer()
	if host_bytes.size() > 120:
		return ""
	payload.append(host_bytes.size())
	payload.append_array(host_bytes)
	payload.append((port >> 8) & 0xFF)
	payload.append(port & 0xFF)
	payload.append((secret >> 8) & 0xFF)
	payload.append(secret & 0xFF)
	payload.append(_crc8(payload))
	return _format(_b32_encode(payload))


static func _format(raw: String) -> String:
	var groups: Array[String] = []
	var i := 0
	while i < raw.length():
		groups.append(raw.substr(i, 4))
		i += 4
	return PREFIX + "-" + "-".join(groups)


static func normalize(input: String) -> String:
	var cleaned := ""
	for ch in input.to_upper():
		if ALPHABET.find(ch) >= 0:
			cleaned += ch
	if cleaned.begins_with(PREFIX):
		cleaned = cleaned.substr(PREFIX.length())
	return cleaned


static func decode(input: String) -> Dictionary:
	var raw := normalize(input)
	if raw.length() < 8:
		return {"ok": false, "error": "That code is too short. It should look like SD1-XXXX-XXXX-XXXX-XXXX."}
	var bytes := _b32_decode(raw)
	if bytes.size() < 8:
		return {"ok": false, "error": "That invite code is scrambled. Check for typos and try again."}
	# Trim any padding produced by the decoder.
	var expected_size := _payload_size(bytes)
	if expected_size < 0 or bytes.size() < expected_size:
		return {"ok": false, "error": "That invite code is incomplete. Copy the whole code."}
	if expected_size > 0 and bytes.size() > expected_size:
		bytes.resize(expected_size)
	var crc := _crc8(bytes.slice(0, bytes.size() - 1))
	if crc != int(bytes[bytes.size() - 1]):
		return {"ok": false, "error": "That invite code is invalid. Check for typos and try again."}
	var flags := int(bytes[0])
	var hostname_mode := (flags & FLAG_HOSTNAME) != 0
	var tls := (flags & FLAG_TLS) != 0
	var pos := 1
	var host := ""
	if hostname_mode:
		if pos >= bytes.size():
			return {"ok": false, "error": "Invalid invite code."}
		var host_len := int(bytes[pos])
		pos += 1
		if pos + host_len + 4 > bytes.size():
			return {"ok": false, "error": "Invalid invite code."}
		host = bytes.slice(pos, pos + host_len).get_string_from_utf8()
		pos += host_len
	else:
		if pos + 4 + 4 > bytes.size():
			return {"ok": false, "error": "Invalid invite code."}
		host = "%d.%d.%d.%d" % [bytes[pos], bytes[pos + 1], bytes[pos + 2], bytes[pos + 3]]
		pos += 4
	if pos + 4 > bytes.size():
		return {"ok": false, "error": "Invalid invite code."}
	var port := (int(bytes[pos]) << 8) | int(bytes[pos + 1])
	var secret := (int(bytes[pos + 2]) << 8) | int(bytes[pos + 3])
	if port < 1 or port > 65535:
		return {"ok": false, "error": "Invalid port in invite code."}
	var scheme := "wss" if tls else "ws"
	return {
		"ok": true, "host": host, "port": port, "secret": secret, "tls": tls,
		"url": "%s://%s:%d" % [scheme, host, port],
		"endpoint": host if port == (443 if tls else 80) else "%s:%d" % [host, port],
	}


static func _payload_size(bytes: PackedByteArray) -> int:
	if bytes.size() < 2:
		return -1
	var flags := int(bytes[0])
	if (flags & FLAG_HOSTNAME) != 0:
		var host_len := int(bytes[1])
		return 1 + 1 + host_len + 2 + 2 + 1
	return 1 + 4 + 2 + 2 + 1
