class_name Thumbnails
extends Node
## Makes, caches and serves thumbnails, and turns them into fingerprints for duplicate checks.

signal thumbnail_ready(item: MediaItem)
## The image is null if the photo can't be decoded.
signal original_ready(item: MediaItem, image: Image)

## Large enough to stay sharp in the duplicate view on a 4K screen.
const CACHE_PX := 860
## Large enough for the faces in a group photo.
const FACES_PX := 1920
## The largest picture a graphics card can show.
const ORIGINAL_PX := 16384
const MAX_TEXTURES := 140
const MAGICK_FORMATS: Array[String] = ["heic", "heif", "avif", "tif", "tiff", "dng", "cr2", "cr3", "crw", "nef", "nrw",
		"arw", "sr2", "srf", "orf", "rw2", "raf", "pef", "srw", "x3f"]

var ffmpeg := "ffmpeg"
var _textures: Dictionary[String, ImageTexture] = {}
var _failed: Dictionary[String, bool] = {}
var _wanted: Array[MediaItem] = []
var _in_progress: Dictionary[String, bool] = {}
var _threads: Array[Thread] = []
var _original_threads: Array[Thread] = []
var _mutex := Mutex.new()
var _wake := Semaphore.new()
var _quit := false
var _cache_dir := ""


func _ready() -> void:
	_cache_dir = ProjectSettings.globalize_path(AppSettings.data_dir.path_join("thumbnails"))
	DirAccess.make_dir_recursive_absolute(_cache_dir)
	for i in clampi(OS.get_processor_count() / 2, 2, 6):
		var thread := Thread.new()
		thread.start(_work)
		_threads.append(thread)


func _exit_tree() -> void:
	_quit = true
	for thread in _threads:
		_wake.post()
	for thread in _threads + _original_threads:
		thread.wait_to_finish()


func get_texture(item: MediaItem) -> ImageTexture:
	var key := item.cache_key()
	var texture: ImageTexture = _textures.get(key)
	if texture:
		# Re-inserting keeps recently drawn thumbnails at the end, away from eviction.
		_textures.erase(key)
		_textures[key] = texture
	return texture


func has_failed(item: MediaItem) -> bool:
	return _failed.has(item.cache_key())


## Replaces the queue, so scrolling past thousands of files doesn't leave a backlog.
func want(items: Array[MediaItem]) -> void:
	_mutex.lock()
	_wanted.clear()
	for item in items:
		var key := item.cache_key()
		if not _textures.has(key) and not _failed.has(key) and not _in_progress.has(key):
			_wanted.append(item)
	var count := _wanted.size()
	_mutex.unlock()
	for i in mini(count, _threads.size()):
		_wake.post()


func _work() -> void:
	while true:
		_wake.wait()
		while not _quit:
			_mutex.lock()
			var item: MediaItem = _wanted.pop_front() if not _wanted.is_empty() else null
			if item:
				_in_progress[item.cache_key()] = true
			_mutex.unlock()
			if item == null:
				break
			if item.is_video and item.duration <= 0.0:
				_probe(item)
			_store.call_deferred(item, load_image(item))
		if _quit:
			return


func _store(item: MediaItem, image: Image) -> void:
	var key := item.cache_key()
	_mutex.lock()
	_in_progress.erase(key)
	if image:
		_textures[key] = ImageTexture.create_from_image(image)
		while _textures.size() > MAX_TEXTURES:
			_textures.erase(_textures.keys()[0])
	else:
		_failed[key] = true
	_mutex.unlock()
	thumbnail_ready.emit(item)


## Thread-safe. Returns the cached thumbnail, making it first if needed, or null if the file can't be decoded.
func load_image(item: MediaItem) -> Image:
	var cached := _cache_dir.path_join("%s_%d.jpg" % [item.cache_key(), CACHE_PX])
	if FileAccess.file_exists(cached):
		var image := _decode(cached)
		if image:
			return image
	var made := _make(item)
	if made == null:
		return null
	_shrink(made)
	made.convert(Image.FORMAT_RGB8)
	var temp := _temp_path("jpg")
	if made.save_jpg(temp, 0.88) == OK and DirAccess.rename_absolute(temp, cached) != OK:
		DirAccess.remove_absolute(temp)
	return made


## Loads a photo from its own file at full size, for showing on its own. Answers with original_ready.
func want_original(item: MediaItem) -> void:
	var thread := Thread.new()
	_original_threads.append(thread)
	thread.start(func() -> void:
		var image := _make(item, ORIGINAL_PX)
		if image:
			_shrink(image, ORIGINAL_PX)
			# Keeps it smooth when shown smaller than it is.
			image.generate_mipmaps()
		_on_original_made.call_deferred(item, image, thread))


func _on_original_made(item: MediaItem, image: Image, thread: Thread) -> void:
	if thread in _original_threads:
		thread.wait_to_finish()
		_original_threads.erase(thread)
	original_ready.emit(item, image)


func _make(item: MediaItem, longest := CACHE_PX) -> Image:
	if item.is_video:
		return _video_frame(item)
	var extension := item.path.get_extension().to_lower()
	if extension in MAGICK_FORMATS:
		var out := _temp_path("jpg")
		return _run_tool("magick", [item.path + "[0]", "-auto-orient", "-thumbnail", "%dx%d>" % [longest, longest], out], out, item)
	var image := _decode(item.path)
	if image:
		item.width = image.get_width()
		item.height = image.get_height()
		_shrink(image, longest)
		_apply_orientation(image, item.orientation)
		return image
	return _still_with_ffmpeg(item)


func _video_frame(item: MediaItem) -> Image:
	var out := _temp_path("jpg")
	var scale := "scale=%d:%d:force_original_aspect_ratio=decrease" % [CACHE_PX, CACHE_PX]
	for at: float in [minf(1.0, item.duration * 0.1), 0.0]:
		OS.execute(ffmpeg, ["-v", "error", "-nostdin", "-y", "-ss", "%.3f" % at, "-i", item.path,
				"-frames:v", "1", "-vf", scale, "-q:v", "3", out])
		var image := _take(out)
		if image:
			return image
	return null


func _run_tool(tool: String, arguments: PackedStringArray, out: String, item: MediaItem) -> Image:
	OS.execute(tool, arguments)
	var image := _take(out)
	return image if image else _still_with_ffmpeg(item)


## No scaling filter here: ffmpeg refuses one when it has to stitch a tiled HEIC together.
func _still_with_ffmpeg(item: MediaItem) -> Image:
	var out := _temp_path("jpg")
	OS.execute(ffmpeg, ["-v", "error", "-nostdin", "-y", "-i", item.path, "-frames:v", "1", "-q:v", "3", out])
	return _take(out)


func _take(path: String) -> Image:
	if not FileAccess.file_exists(path):
		return null
	var image := _decode(path)
	DirAccess.remove_absolute(path)
	return image


func _temp_path(extension: String) -> String:
	return _cache_dir.path_join("tmp_%d_%d.%s" % [OS.get_process_id(), OS.get_thread_caller_id(), extension])


## Goes by the file's contents, since extensions are often wrong.
static func _decode(path: String) -> Image:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null or file.get_length() < 12:
		return null
	var magic := file.get_buffer(12)
	var is_jpg := magic[0] == 0xFF and magic[1] == 0xD8
	var is_png := magic[0] == 0x89 and magic[1] == 0x50
	var is_webp := magic.slice(0, 4).get_string_from_ascii() == "RIFF" and magic.slice(8, 12).get_string_from_ascii() == "WEBP"
	if not (is_jpg or is_png or is_webp):
		return null
	file.seek(0)
	var bytes := file.get_buffer(file.get_length())
	var image := Image.new()
	var error := image.load_jpg_from_buffer(bytes) if is_jpg else (
			image.load_png_from_buffer(bytes) if is_png else image.load_webp_from_buffer(bytes))
	return image if error == OK and not image.is_empty() else null


static func _shrink(image: Image, wanted := CACHE_PX) -> void:
	var longest := maxi(image.get_width(), image.get_height())
	# Halving first is much quicker than one big high-quality resize.
	while longest > wanted * 4:
		image.shrink_x2()
		longest = maxi(image.get_width(), image.get_height())
	if longest > wanted:
		var ratio := float(wanted) / longest
		image.resize(maxi(1, roundi(image.get_width() * ratio)), maxi(1, roundi(image.get_height() * ratio)), Image.INTERPOLATE_LANCZOS)


static func _apply_orientation(image: Image, orientation: int) -> void:
	match orientation:
		2: image.flip_x()
		3: image.rotate_180()
		4: image.flip_y()
		5:
			image.rotate_90(CLOCKWISE)
			image.flip_x()
		6: image.rotate_90(CLOCKWISE)
		7:
			image.rotate_90(CLOCKWISE)
			image.flip_y()
		8: image.rotate_90(COUNTERCLOCKWISE)


# ---------------------------------------------------------------- faces

## Thread-safe. Makes an upright copy of a photo for finding faces in, and returns its path or "". Goes with drop_face_copy.
func make_face_copy(item: MediaItem, number: int) -> String:
	var image := _make(item, FACES_PX)
	if image == null:
		return ""
	_shrink(image, FACES_PX)
	image.convert(Image.FORMAT_RGB8)
	var path := _cache_dir.path_join("faces_%d_%d.jpg" % [OS.get_process_id(), number])
	return path if image.save_jpg(path, 0.92) == OK else ""


func drop_face_copy(number: int) -> void:
	DirAccess.remove_absolute(_cache_dir.path_join("faces_%d_%d.jpg" % [OS.get_process_id(), number]))


func _faces_file(item: MediaItem) -> String:
	return _cache_dir.path_join(item.cache_key() + "_faces1.txt")


## Fills in people and looking if they were worked out before.
func recall_faces(item: MediaItem) -> void:
	var numbers := FileAccess.get_file_as_string(_faces_file(item)).split(" ") if FileAccess.file_exists(_faces_file(item)) else PackedStringArray()
	if numbers.size() == 2:
		item.people = int(numbers[0])
		item.looking = int(numbers[1])


func remember_faces(item: MediaItem) -> void:
	var file := FileAccess.open(_faces_file(item), FileAccess.WRITE)
	if file:
		file.store_string("%d %d" % [item.people, item.looking])


# ---------------------------------------------------------------- fingerprints

## Thread-safe. Hex fingerprint of a photo, "" if it can't be decoded.
func fingerprint(item: MediaItem) -> String:
	var image := load_image(item)
	return frame_print(image) if image else ""


## Where ffmpeg is and whether it runs: {"path": the ffmpeg.exe found, or "", "problem": what is wrong, or ""}.
## An empty setting means the one Windows finds on the PATH. Can take a moment, so call it off the main thread.
static func find_ffmpeg(setting: String) -> Dictionary:
	var path := setting
	if setting == "":
		var output := []
		if OS.execute("where.exe", ["ffmpeg"], output) != 0:
			return {"path": "", "problem": "Not found"}
		path = "".join(output).strip_edges().split("\n")[0].strip_edges()
	elif not FileAccess.file_exists(setting):
		return {"path": "", "problem": "That file can't be found"}
	if OS.execute(path, ["-version"], []) != 0:
		return {"path": "", "problem": "That file doesn't run as ffmpeg"}
	var problem := ""
	if setting != "" and not FileAccess.file_exists(setting.get_base_dir().path_join("ffprobe.exe")):
		problem = "ffprobe.exe isn't in the same folder, so the length of some videos can't be read"
	return {"path": path, "problem": problem}


func ffprobe() -> String:
	return ffmpeg.get_base_dir().path_join("ffprobe.exe") if ffmpeg.is_absolute_path() else "ffprobe"


## Finds the length of a video whose format the scan can't read, such as AVI or MKV.
func _probe(item: MediaItem) -> void:
	var output := []
	OS.execute(ffprobe(), ["-v", "error", "-select_streams", "v:0", "-show_entries", "stream=width,height:format=duration",
			"-of", "default=noprint_wrappers=1", item.path], output)
	for line: String in "".join(output).split("\n"):
		var pair := line.strip_edges().split("=")
		if pair.size() == 2:
			match pair[0]:
				"width": item.width = int(pair[1])
				"height": item.height = int(pair[1])
				"duration": item.duration = float(pair[1])


## 128 bits saying where the picture gets darker, across then down, followed by a 4x4 colour grid.
static func frame_print(source: Image) -> String:
	var grey: Image = source.duplicate()
	grey.convert(Image.FORMAT_L8)
	var across: Image = grey.duplicate()
	across.resize(9, 8, Image.INTERPOLATE_LANCZOS)
	grey.resize(8, 9, Image.INTERPOLATE_LANCZOS)
	var a := across.get_data()
	var d := grey.get_data()
	var bytes := PackedByteArray()
	bytes.resize(16)
	for y in 8:
		for x in 8:
			# The margin stops noise in flat areas from flipping bits.
			if a[y * 9 + x] > a[y * 9 + x + 1] + 2:
				bytes[y] |= 1 << x
			if d[y * 8 + x] > d[(y + 1) * 8 + x] + 2:
				bytes[8 + y] |= 1 << x
	var colour: Image = source.duplicate()
	colour.convert(Image.FORMAT_RGB8)
	colour.resize(4, 4, Image.INTERPOLATE_LANCZOS)
	bytes.append_array(colour.get_data())
	return bytes.hex_encode()
