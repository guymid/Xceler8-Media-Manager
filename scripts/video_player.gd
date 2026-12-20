class_name VideoPlayer
extends Control
## Plays any video ffmpeg can read. Godot only plays Ogg Theora itself, so ffmpeg decodes the picture and the sound as they are
## needed and sends them through pipes. Nothing is written to disk.

signal state_changed
signal failed(reason: String)

## Larger videos are scaled down to this while playing, to keep it smooth.
const MOST_PIXELS := Vector2(2560, 1440)
const MOST_PIXELS_FAST := Vector2(1920, 1080)
const MOST_FPS := 60.0
const SOUND_RATE := 48000
const SOUND_BLOCK := 960
## Turns the brightness and colour that ffmpeg sends (NV12, BT.709) into RGB.
const SHADER := "shader_type canvas_item;
uniform sampler2D chroma : filter_linear, repeat_disable;
void fragment() {
	float y = (texture(TEXTURE, UV).r - 0.0627) * 1.1644;
	vec2 c = texture(chroma, UV).rg - 0.502;
	COLOR = vec4(y + 1.7927 * c.y, y - 0.2132 * c.x - 0.5329 * c.y, y + 2.1124 * c.x, 1.0);
}"


## Reads what one ffmpeg process sends, in equal blocks, on its own thread. Stays only a little ahead.
class Feed:
	var _pid := 0
	var _pipe: FileAccess
	var _thread := Thread.new()
	var _mutex := Mutex.new()
	var _blocks: Array[PackedByteArray] = []
	var _block_size := 0
	var _most := 0
	var _ended := false
	var _stopping := false

	func _init(ffmpeg: String, arguments: PackedStringArray, block_size: int, most: int) -> void:
		_block_size = block_size
		_most = most
		var process := OS.execute_with_pipe(ffmpeg, arguments)
		if process.is_empty():
			_ended = true
			return
		_pid = process.pid
		_pipe = process.stdio
		_thread.start(_read)

	func _read() -> void:
		while not _stopping:
			if waiting() >= _most:
				OS.delay_msec(2)
				continue
			var block := PackedByteArray()
			while block.size() < _block_size and not _stopping:
				var part := _pipe.get_buffer(mini(_block_size - block.size(), 1 << 18))
				if part.is_empty():
					break
				block.append_array(part)
			if block.size() < _block_size:
				break
			_mutex.lock()
			_blocks.append(block)
			_mutex.unlock()
		_mutex.lock()
		_ended = true
		_mutex.unlock()

	func waiting() -> int:
		_mutex.lock()
		var count := _blocks.size()
		_mutex.unlock()
		return count

	## True once everything has been taken.
	func is_finished() -> bool:
		_mutex.lock()
		var finished := _ended and _blocks.is_empty()
		_mutex.unlock()
		return finished

	func take() -> PackedByteArray:
		_mutex.lock()
		var block: PackedByteArray = _blocks.pop_front() if not _blocks.is_empty() else PackedByteArray()
		_mutex.unlock()
		return block

	func stop() -> void:
		_stopping = true
		if _pid > 0 and OS.is_process_running(_pid):
			OS.kill(_pid)
		if _thread.is_started():
			_thread.wait_to_finish()


var ffmpeg := "ffmpeg"
var ffprobe := "ffprobe"
var duration := 0.0
## Seconds into the video.
var position_now := 0.0
var playing := true
var ended := false

var _path := ""
var _size := Vector2i.ZERO
var _fps := 30.0
var _has_sound := false
var _probe_thread := Thread.new()
var _picture: Feed
var _sound: Feed
var _speaker := AudioStreamPlayer.new()
var _playback: AudioStreamGeneratorPlayback
var _sound_room := 0
var _sound_sent := 0
var _started_at := 0.0
var _frames_taken := 0
## Waiting for the first picture after starting or jumping.
var _starting := false
## Where to jump to once the current jump is showing, or -1. Lets the slider be dragged smoothly.
var _jump_to := -1.0
var _brightness: ImageTexture
var _chroma: ImageTexture


func _ready() -> void:
	var shader := Shader.new()
	shader.code = SHADER
	var shader_material := ShaderMaterial.new()
	shader_material.shader = shader
	material = shader_material
	var stream := AudioStreamGenerator.new()
	stream.mix_rate = SOUND_RATE
	stream.buffer_length = 0.2
	_speaker.stream = stream
	add_child(_speaker)
	resized.connect(queue_redraw)


func _exit_tree() -> void:
	if _probe_thread.is_started():
		_probe_thread.wait_to_finish()
	_stop_feeds()


func open(path: String) -> void:
	_path = path
	_probe_thread.start(_probe)


func has_picture() -> bool:
	return _brightness != null


func toggle() -> void:
	if ended:
		playing = true
		jump(0.0)
	else:
		playing = not playing
	_speaker.stream_paused = not playing
	state_changed.emit()


func jump(to: float) -> void:
	if _size == Vector2i.ZERO:
		return
	_jump_to = clampf(to, 0.0, maxf(0.0, duration - 0.1))
	position_now = _jump_to
	ended = false


func _probe() -> void:
	var output := []
	OS.execute(ffprobe, ["-v", "quiet", "-show_entries",
			"stream=codec_type,width,height,avg_frame_rate,sample_aspect_ratio:stream_side_data=rotation:format=duration", "-of", "json", _path], output)
	var found: Variant = JSON.parse_string("".join(output))
	_on_probed.call_deferred(found if found is Dictionary else {})


func _on_probed(found: Dictionary) -> void:
	if _probe_thread.is_started():
		_probe_thread.wait_to_finish()
	if not is_inside_tree():
		return
	for stream: Dictionary in found.get("streams", []):
		var kind: String = stream.get("codec_type", "")
		if kind == "audio":
			_has_sound = true
		elif kind == "video" and _size == Vector2i.ZERO:
			var rate := _ratio(stream.get("avg_frame_rate", ""), "/")
			_fps = clampf(rate if rate > 0.0 else 30.0, 1.0, MOST_FPS)
			_size = playing_size(stream, MOST_PIXELS if _fps < 31.0 else MOST_PIXELS_FAST)
	duration = float(found.get("format", {}).get("duration", "0"))
	if _size == Vector2i.ZERO:
		failed.emit("This video can't be played")
		return
	_start(0.0)
	state_changed.emit()


static func _ratio(text: String, separator: String) -> float:
	var parts := text.split(separator)
	return float(parts[0]) / float(parts[1]) if parts.size() == 2 and float(parts[1]) > 0.0 else 0.0


## The size to decode at: upright, with square pixels, and never enlarged. Even numbers, which the format needs.
static func playing_size(stream: Dictionary, largest: Vector2) -> Vector2i:
	var full := Vector2(stream.get("width", 0), stream.get("height", 0))
	if full.x < 1 or full.y < 1:
		return Vector2i.ZERO
	var pixel_shape := _ratio(stream.get("sample_aspect_ratio", ""), ":")
	if pixel_shape > 0.0:
		full.x *= pixel_shape
	for side: Dictionary in stream.get("side_data_list", []):
		if absi(roundi(side.get("rotation", 0))) % 180 == 90:
			full = Vector2(full.y, full.x)
	var most := largest if full.x >= full.y else Vector2(largest.y, largest.x)
	full *= minf(1.0, minf(most.x / full.x, most.y / full.y))
	return Vector2i(maxi(2, roundi(full.x / 2) * 2), maxi(2, roundi(full.y / 2) * 2))


func _stop_feeds() -> void:
	for feed: Feed in [_picture, _sound]:
		if feed:
			feed.stop()
	_picture = null
	_sound = null


func _start(at: float) -> void:
	_stop_feeds()
	_speaker.stop()
	_playback = null
	_sound_sent = 0
	_started_at = at
	position_now = at
	_frames_taken = 0
	_starting = true
	ended = false
	var from: PackedStringArray = ["-v", "quiet", "-nostdin", "-ss", "%.3f" % at, "-i", _path]
	var filter := "fps=%.4f:start_time=0,scale=%d:%d:flags=bilinear:out_color_matrix=bt709:out_range=tv,format=nv12" % [_fps, _size.x, _size.y]
	@warning_ignore("integer_division")
	var frame_size := _size.x * _size.y * 3 / 2
	_picture = Feed.new(ffmpeg, from + PackedStringArray(["-map", "0:v:0", "-vf", filter, "-f", "rawvideo", "-"]), frame_size, 8)
	if _has_sound:
		_sound = Feed.new(ffmpeg, from + PackedStringArray(["-map", "0:a:0", "-af", "aresample=async=1:first_pts=0",
				"-ac", "2", "-ar", str(SOUND_RATE), "-f", "f32le", "-"]), SOUND_BLOCK * 8, 25)


func _process(delta: float) -> void:
	if _picture == null:
		return
	if _starting:
		if _picture.waiting() == 0 and not _picture.is_finished():
			return
		if _sound and _sound.waiting() == 0 and not _sound.is_finished():
			return
		_starting = false
		if _picture.is_finished() and not has_picture():
			_stop_feeds()
			failed.emit("This video can't be played")
			return
		_show_due_frame()
		state_changed.emit()
		delta = 0.0
	if _jump_to >= 0.0:
		var to := _jump_to
		_jump_to = -1.0
		_start(to)
		return
	if not playing or ended:
		return
	position_now += delta
	_send_sound()
	_follow_sound()
	_show_due_frame()
	if _picture.is_finished() and (_sound == null or _sound.is_finished()) and position_now >= _started_at + _frames_taken / _fps:
		ended = true
		playing = false
		position_now = maxf(duration, position_now)
		state_changed.emit()


func _send_sound() -> void:
	if _sound == null:
		return
	if _playback == null:
		_speaker.play()
		_playback = _speaker.get_stream_playback()
		_sound_room = _playback.get_frames_available()
	while _sound.waiting() > 0 and _playback.get_frames_available() >= SOUND_BLOCK:
		_playback.push_buffer(_sound.take().to_vector2_array())
		_sound_sent += SOUND_BLOCK


## Keeps the picture in time with what is being heard.
func _follow_sound() -> void:
	if _playback == null:
		return
	var unheard := _sound_room - _playback.get_frames_available()
	if unheard <= 0:
		return
	var heard := _started_at + float(_sound_sent - unheard) / SOUND_RATE - AudioServer.get_output_latency()
	var gap := heard - position_now
	position_now = maxf(_started_at, position_now + (gap if absf(gap) > 0.15 else gap * 0.1))


## Skips frames that are already late.
func _show_due_frame() -> void:
	var frame := PackedByteArray()
	while _picture.waiting() > 0 and _started_at + _frames_taken / _fps <= position_now + 0.004:
		frame = _picture.take()
		_frames_taken += 1
	if frame.is_empty():
		return
	var pixels := _size.x * _size.y
	var brightness := Image.create_from_data(_size.x, _size.y, false, Image.FORMAT_L8, frame.slice(0, pixels))
	@warning_ignore("integer_division")
	var chroma := Image.create_from_data(_size.x / 2, _size.y / 2, false, Image.FORMAT_RG8, frame.slice(pixels))
	if _brightness == null:
		_brightness = ImageTexture.create_from_image(brightness)
		_chroma = ImageTexture.create_from_image(chroma)
		(material as ShaderMaterial).set_shader_parameter("chroma", _chroma)
	else:
		_brightness.update(brightness)
		_chroma.update(chroma)
	queue_redraw()


func _draw() -> void:
	if _brightness:
		var fitted := Vector2(_size) * minf(size.x / _size.x, size.y / _size.y)
		draw_texture_rect(_brightness, Rect2((size - fitted) * 0.5, fitted), false)
