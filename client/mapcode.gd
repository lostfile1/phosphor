extends RefCounted
## Map share codes: a whole map as one line of text to paste to a friend.
## "PHM1:" then the map text, gzip-compressed, in URL-safe base64 without
## padding. The server reads the same codes (server/mapcode.go).

const PREFIX := "PHM1:"
const MAX_TEXT := 512000  # the server's own limit on a map's size


static func encode(text: String) -> String:
	var packed := text.to_utf8_buffer().compress(FileAccess.COMPRESSION_GZIP)
	return PREFIX + Marshalls.raw_to_base64(packed).replace("+", "-").replace("/", "_").replace("=", "")


## The map text in a code, or "" if it is not a valid code. Spaces and line
## breaks are ignored, so a code that was wrapped by a chat program still works.
static func decode(code: String) -> String:
	var c := ""
	for ch in code.strip_edges():
		if ch != " " and ch != "\n" and ch != "\r" and ch != "\t":
			c += ch
	if not c.begins_with(PREFIX):
		return ""
	var b64 := c.substr(PREFIX.length()).replace("-", "+").replace("_", "/")
	while b64.length() % 4 != 0:
		b64 += "="
	var packed := Marshalls.base64_to_raw(b64)
	if packed.is_empty():
		return ""
	var raw := packed.decompress_dynamic(MAX_TEXT, FileAccess.COMPRESSION_GZIP)
	if raw.is_empty():
		return ""
	return raw.get_string_from_utf8()
