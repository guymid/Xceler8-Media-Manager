class_name Statistics
extends RefCounted
## Running totals of what the app has done, kept between sessions.

const SERVER_DUPLICATES := "server_duplicates_deleted"
const LOCAL_DUPLICATES := "local_duplicates_deleted"
const MOVED := "moved_to_server"

## The day counting began, as "YYYY-MM-DD".
var since := ""
var _photos: Dictionary[String, int] = {}
var _videos: Dictionary[String, int] = {}


func _init() -> void:
	_reset()


func _reset() -> void:
	since = Time.get_date_string_from_system()
	for key: String in [SERVER_DUPLICATES, LOCAL_DUPLICATES, MOVED]:
		_photos[key] = 0
		_videos[key] = 0


func _file() -> String:
	return AppSettings.data_dir.path_join("statistics.cfg")


func load_from_disk() -> void:
	var config := ConfigFile.new()
	if config.load(_file()) != OK:
		return
	since = config.get_value("statistics", "since", since)
	for key: String in _photos.keys():
		_photos[key] = maxi(0, int(config.get_value("photos", key, 0)))
		_videos[key] = maxi(0, int(config.get_value("videos", key, 0)))


func save() -> Error:
	var config := ConfigFile.new()
	config.set_value("statistics", "since", since)
	for key: String in _photos:
		config.set_value("photos", key, _photos[key])
		config.set_value("videos", key, _videos[key])
	return config.save(_file())


## Adds one file. Call save() afterwards.
func add(key: String, is_video: bool) -> void:
	if is_video:
		_videos[key] += 1
	else:
		_photos[key] += 1


func photos(key: String) -> int:
	return _photos[key]


func videos(key: String) -> int:
	return _videos[key]


func clear() -> Error:
	_reset()
	return save()
