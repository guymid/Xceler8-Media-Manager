class_name MediaItem
extends RefCounted
## One photo or video in the source folder.

var path := ""
var is_video := false
var size := 0
## Dates are local "YYYY-MM-DD HH:MM:SS" strings, so they sort correctly as text.
var created := ""
var modified := ""
var taken := ""
## The date that decides which month the file belongs to.
var date := ""
var width := 0
var height := 0
var orientation := 1
var duration := 0.0
## Why the analysis checked a file rather than the one it kept, most telling first, so the one that kept a file wins by
## the lowest of its others' reasons.
enum Reason { NONE, LESS_EYE_CONTACT, SMALLER, LOWER_RESOLUTION, OLDER, OLDER_COPY }

## Checked for removal. Never true together with keep_local. Setting it clears marked_by_hand and reason.
var checked := false:
	set(value):
		checked = value
		marked_by_hand = false
		reason = Reason.NONE
## Checked for removal by the user rather than by the analysis. Set after checked, which clears it.
var marked_by_hand := false
## Why the analysis checked it, or NONE. Set after checked, which clears it.
var reason := Reason.NONE
## The files the analysis checked in favour of this one, or empty.
var chosen_over: Array[MediaItem] = []
## Marked to stay in the source folder: never copied and never deleted. Lasts until the next scan.
var keep_local := false
## Where the same file already is in the destination folders, or "".
var server_copy := ""
## How many people are in the photo, and how many of them look at the camera. -1 until that has been worked out, which is only
## done where it helps to choose between similar photos.
var people := -1
var looking := -1


static func from_fields(f: PackedStringArray) -> MediaItem:
	var item := MediaItem.new()
	item.is_video = f[1] == "v"
	item.size = int(f[2])
	item.created = f[3]
	item.modified = f[4]
	item.taken = f[5]
	item.width = int(f[6])
	item.height = int(f[7])
	item.orientation = int(f[8])
	item.duration = float(f[9])
	item.path = f[10]
	return item


## The date taken, or else the earlier of the created and modified dates: copying a file gives it a new creation date but
## keeps its modified date.
func choose_date() -> void:
	if taken != "":
		date = taken
	# Cameras and zip tools write 1980 when they have no real date, so ignore those.
	elif modified < created and modified >= "1981":
		date = modified
	else:
		date = created


func month_key() -> String:
	return date.substr(0, 7)


func pixels() -> int:
	return width * height


## Checks every file but keep, noting why each lost to it, and notes in keep what it was chosen over.
static func choose(files: Array[MediaItem], keep: MediaItem, why: Callable) -> void:
	keep.chosen_over = []
	for item in files:
		if item == keep:
			continue
		item.checked = true
		item.reason = why.call(item)
		item.chosen_over = []
		keep.chosen_over.append(item)
	keep.checked = false


## Whether the analysis's choice of this file over others still stands: they are all still checked by it.
func is_chosen() -> bool:
	return not chosen_over.is_empty() and chosen_over.all(func(other: MediaItem) -> bool: return other.checked and other.reason != Reason.NONE)


## The reason this file was chosen: the most telling of those its others lost by.
func chosen_reason() -> Reason:
	var best := Reason.OLDER_COPY
	for other in chosen_over:
		if other.reason != Reason.NONE:
			best = mini(best, other.reason) as Reason
	return best


func looking_text() -> String:
	return "%d of %d looking at the camera" % [looking, people] if people > 0 else ""


## Changes whenever the file's content is likely to have changed.
func cache_key() -> String:
	return ("%s|%d|%s" % [path.to_lower(), size, modified]).md5_text()


static func by_date(a: MediaItem, b: MediaItem) -> bool:
	return a.path.naturalnocasecmp_to(b.path) < 0 if a.date == b.date else a.date < b.date


## Oldest first by file creation date. Copies of one photo share a date taken, so that can't separate them.
static func by_age(a: MediaItem, b: MediaItem) -> bool:
	if a.created != b.created:
		return a.created < b.created
	if a.modified != b.modified:
		return a.modified < b.modified
	return a.path.naturalnocasecmp_to(b.path) < 0
