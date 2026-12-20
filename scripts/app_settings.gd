class_name AppSettings
extends RefCounted
## Settings remembered between sessions.

## Tests point this at a temporary folder.
static var data_dir := "user://"

var source := ""
var photo_destination := ""
var video_destination := ""
## What the interface calls the place files are moved to.
const DEFAULT_SERVER_NAME := "Destination"
var server_name := DEFAULT_SERVER_NAME
## Goes before the year in the name of a year folder. Can be empty.
var photo_prefix := "Album "
var video_prefix := "Video "
## How month folders are named. Each is also what Settings shows.
const MONTH_FORMATS: Array[String] = ["1", "01", "01 Jan", "January"]
const DEFAULT_MONTH_FORMAT := "01 Jan"
var photo_months := DEFAULT_MONTH_FORMAT
var video_months := DEFAULT_MONTH_FORMAT
var similarity := 90.0
## Unrelated pictures score around 50%, so going much lower would match almost anything.
const LOWEST_SIMILARITY := 65.0
## Look for duplicates as soon as the destination check finishes.
var auto_duplicates := true
var thumb_size := 190.0
var ffmpeg_path := ""
## The welcome has been shown, so it doesn't open by itself again.
var welcome_seen := false


static func month_folder(month: int, format: String) -> String:
	match format:
		"1": return str(month)
		"01": return "%02d" % month
		"January": return Library.FULL_MONTHS[month - 1]
	return "%02d %s" % [month, Library.MONTHS[month - 1]]


## Leaves out what Windows doesn't allow in a folder name.
static func clean_prefix(text: String) -> String:
	var result := ""
	for letter in text:
		if letter.unicode_at(0) >= 32 and not letter in "\\/:*?\"<>|":
			result += letter
	return result.lstrip(" ")


## The server's name for after another word, as in "moved to the destination". Use server_name where it comes first.
func server_place() -> String:
	return "the destination" if server_name.to_lower() == DEFAULT_SERVER_NAME.to_lower() else server_name


static func clean_server_name(text: String) -> String:
	return text.strip_edges() if text.strip_edges() != "" else DEFAULT_SERVER_NAME


func _file() -> String:
	return data_dir.path_join("settings.cfg")


func load_from_disk() -> void:
	var config := ConfigFile.new()
	if config.load(_file()) != OK:
		return
	source = config.get_value("folders", "source", source)
	photo_destination = config.get_value("folders", "photos", photo_destination)
	video_destination = config.get_value("folders", "videos", video_destination)
	server_name = clean_server_name(config.get_value("folders", "server_name", server_name))
	photo_prefix = clean_prefix(config.get_value("folders", "photo_prefix", photo_prefix))
	video_prefix = clean_prefix(config.get_value("folders", "video_prefix", video_prefix))
	photo_months = config.get_value("folders", "photo_months", photo_months)
	if not photo_months in MONTH_FORMATS:
		photo_months = DEFAULT_MONTH_FORMAT
	video_months = config.get_value("folders", "video_months", video_months)
	if not video_months in MONTH_FORMATS:
		video_months = DEFAULT_MONTH_FORMAT
	similarity = clampf(config.get_value("duplicates", "similarity", similarity), LOWEST_SIMILARITY, 100.0)
	auto_duplicates = config.get_value("duplicates", "automatic", auto_duplicates)
	thumb_size = clampf(config.get_value("library", "thumb_size", thumb_size), 120.0, 320.0)
	ffmpeg_path = config.get_value("tools", "ffmpeg", ffmpeg_path)
	welcome_seen = config.get_value("app", "welcome_seen", welcome_seen)


func save() -> Error:
	var config := ConfigFile.new()
	config.set_value("folders", "source", source)
	config.set_value("folders", "photos", photo_destination)
	config.set_value("folders", "videos", video_destination)
	config.set_value("folders", "server_name", server_name)
	config.set_value("folders", "photo_prefix", photo_prefix)
	config.set_value("folders", "video_prefix", video_prefix)
	config.set_value("folders", "photo_months", photo_months)
	config.set_value("folders", "video_months", video_months)
	config.set_value("duplicates", "similarity", similarity)
	config.set_value("duplicates", "automatic", auto_duplicates)
	config.set_value("library", "thumb_size", thumb_size)
	config.set_value("tools", "ffmpeg", ffmpeg_path)
	config.set_value("app", "welcome_seen", welcome_seen)
	return config.save(_file())
