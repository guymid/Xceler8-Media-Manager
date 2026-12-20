extends SceneTree
## End-to-end checks against generated files. Never point this at real photos: it deletes and moves things.
## bash tests/make_samples.sh <folder>, then
## godot --headless --path . -s tests/run_tests.gd -- <folder>

var _failures := 0
var _library: Library
var _root := ""


func _initialize() -> void:
	_run()


func _check(condition: bool, what: String) -> void:
	print(("  ok    " if condition else "  FAIL  ") + what)
	if not condition:
		_failures += 1


## Explorer-style copy, which keeps the modified date.
func _copy(from: String, to: String) -> void:
	DirAccess.make_dir_recursive_absolute(to.get_base_dir())
	OS.execute("powershell.exe", ["-NoProfile", "-Command", "Copy-Item -LiteralPath '%s' -Destination '%s'" % [from, to]])


func _find(file_name: String) -> MediaItem:
	for item in _library.items:
		if item.path.get_file() == file_name:
			return item
	return null


func _set_with(sets: Array[Library.DuplicateSet], file_name: String) -> Library.DuplicateSet:
	for duplicate_set in sets:
		for item in duplicate_set.items:
			if item.path.get_file() == file_name:
				return duplicate_set
	return null


func _made(folder: String) -> String:
	DirAccess.make_dir_recursive_absolute(folder)
	return folder


func _hashes(folder: String) -> Dictionary[String, String]:
	var result: Dictionary[String, String] = {}
	for file_name in DirAccess.get_files_at(folder):
		result[folder.path_join(file_name)] = FileAccess.get_sha256(folder.path_join(file_name))
	for sub in DirAccess.get_directories_at(folder):
		result.merge(_hashes(folder.path_join(sub)))
	return result


## Any new deleting or renaming code has to be reviewed and added here.
func _check_deleting_code() -> void:
	var expected := {"helper/helper.cs": 4, "scripts/helper_job.gd": 2, "scripts/library.gd": 1, "scripts/thumbnails.gd": 4}
	var pattern := RegEx.create_from_string("(File|Directory|info|Info)\\.(Delete|Move|Replace)\\(|\\.(remove_absolute|rename_absolute|move_to_trash|rename|remove)\\(|DeleteOnClose|Remove-Item|SHFileOperation\\(")
	var found := {}
	for folder: String in ["helper", "scripts"]:
		for file_name in DirAccess.get_files_at("res://" + folder):
			if file_name.get_extension() in ["cs", "gd", "ps1"]:
				var count := 0
				for line in FileAccess.get_file_as_string("res://%s/%s" % [folder, file_name]).split("\n"):
					if not line.strip_edges().begins_with("//"):
						count += pattern.search_all(line).size()
				if count > 0:
					found[folder + "/" + file_name] = count
	_check(found == expected, "deleting code is only where it was reviewed %s" % found)


func _run() -> void:
	_root = OS.get_cmdline_user_args()[0].replace("\\", "/")
	AppSettings.data_dir = _root.path_join("appdata")
	DirAccess.make_dir_recursive_absolute(AppSettings.data_dir)
	var settings := AppSettings.new()
	settings.source = _root.path_join("source")
	settings.photo_destination = _root.path_join("photos")
	settings.video_destination = _root.path_join("videos")
	var thumbnails := Thumbnails.new()
	_library = Library.new()
	_library.settings = settings
	_library.thumbnails = thumbnails
	root.add_child(thumbnails)
	root.add_child(_library)
	await process_frame

	print("Scan")
	_check(await _library.scan(settings.source) == "DONE", "completes")
	_check(_library.items.size() == 16, "finds 16 media files, ignoring the text file (got %d)" % _library.items.size())
	_check(_find("IMG_001.jpg").month_key() == "2025-01", "uses the date taken")
	_check(_find("sideways.jpg").month_key() == "2005-03", "reads an old date taken")
	_check(_find("clip.mp4").month_key() == "2026-06" and absf(_find("clip.mp4").duration - 6.0) < 0.2, "reads a video's date and length")
	var unusual := _find("Zoë & Łukasz 100%.png")
	_check(unusual != null and unusual.taken == "", "handles unusual names and a missing date taken")
	_check(_library.has_recycle_bin, "sees that this drive has a Recycle Bin")
	_check(await _library.scan(_root.path_join("missing")) != "DONE" and _library.items.size() == 16, "a failed scan keeps the library")

	print("Thumbnails")
	var sideways := thumbnails.load_image(_find("sideways.jpg"))
	_check(sideways.get_height() > sideways.get_width(), "applies rotation")
	_check(thumbnails.load_image(unusual) != null, "handles an unusual name")
	_check(thumbnails.load_image(_find("clip.mp4")) != null, "grabs a video frame")
	_check(thumbnails.load_image(_find("broken.jpg")) == null, "reports a broken file")
	for sample: String in ["real.heic", "grid_image1.heic", "grid_C007.heic"]:
		var path := _root.path_join("../fmt/" + sample)
		if FileAccess.file_exists(path):
			var heic := MediaItem.new()
			heic.path = path
			_check(thumbnails.load_image(heic) != null, "opens HEIC sample " + sample)
			_check(thumbnails._still_with_ffmpeg(heic) != null, "opens it with ffmpeg alone")

	print("Duplicates")
	var sets: Array[Library.DuplicateSet] = []
	_check(await _library.find_duplicates(sets) == "DONE", "completes")
	for duplicate_set in sets:
		print("        set: ", duplicate_set.items.map(func(item: MediaItem) -> String: return item.path.get_file()), " ", duplicate_set.likeness)
	_check(sets.size() == 2, "finds exactly two sets (got %d)" % sets.size())
	var exact := _set_with(sets, "IMG_001.jpg")
	var resized := _set_with(sets, "IMG_004.jpg")
	_check(exact != null and exact.identical, "an exact copy is identical")
	_check(resized != null and not resized.identical, "a resized copy is similar")
	_check(_set_with(sets, "clip.mp4") == null and _set_with(sets, "clip small.mp4") == null, "videos aren't compared for similarity")
	_check(not _library.duplicate_warnings.any(func(text: String) -> bool: return text.contains(".mp4")), "and there is no warning about that")
	var count_all := func(counts: Array[int]) -> int: return counts.reduce(func(sum: int, count: int) -> int: return sum + count, 0)
	var open_counts := _library.fates(sets)
	_check(open_counts[Library.Fate.SELECTED] == 0 and open_counts[Library.Fate.UNDECIDED] > 0 and count_all.call(open_counts) == _library.items.size(), "overview before selecting %s" % [open_counts])
	resized.items[0].checked = true
	var settled_counts := _library.fates(sets)
	var by_folder := Library.add_totals(_library.month_fates(sets), "all")
	_check(by_folder["all"] == settled_counts, "the folder counts add up to the overview before anything is moved or deleted")
	var months_there := _library.months()
	_check(months_there.keys().all(func(key: String) -> bool: return by_folder[key].reduce(func(a: int, b: int) -> int: return a + b) == months_there[key].size()), "every file in a month is counted once")
	_check(settled_counts[Library.Fate.SELECTED] == 1 and settled_counts[Library.Fate.UNDECIDED] == open_counts[Library.Fate.UNDECIDED] - resized.items.size()
			and settled_counts[Library.Fate.TO_COPY] == open_counts[Library.Fate.TO_COPY] + resized.items.size() - 1, "selecting one file settles its set %s" % [settled_counts])
	resized.items[0].checked = false
	_check(Overview.percentages([1, 1, 1, 0] as Array[int]).reduce(func(sum: int, n: int) -> int: return sum + n, 0) == 100, "percentages add up to 100")
	var tall := Overview.heights([1, 5000, 0, 300] as Array[int], 600.0)
	_check(tall[0] == Overview.SMALLEST and is_equal_approx(tall[0] + tall[1] + tall[3], 600.0), "the overview fills its height %s" % [tall])
	var few := Overview.heights([30, 970] as Array[int], 600.0)
	_check(is_equal_approx(few[0], 18.0), "a part too short for its number stays in proportion %s" % [few])
	Library.select_largest_or_newest(sets)
	_check(not resized.items[0].checked and resized.items[-1].checked and resized.items[0].size > resized.items[-1].size, "autoselect keeps the largest similar photo, even when it isn't the newest")
	_check(exact.items.size() == 2 and exact.items[0].checked and not exact.items[1].checked, "autoselect keeps the newest identical file")
	var copies := Library.DuplicateSet.new()
	copies.identical = true
	for i in 4:
		copies.items.append(MediaItem.new())
	var marks := func() -> Array: return copies.items.map(func(item: MediaItem) -> bool: return item.checked)
	copies.items[3].server_copy = "x"
	copies.items[3].checked = true
	_check(Library.select_largest_or_newest([copies] as Array[Library.DuplicateSet]) == 1 and marks.call() == [true, true, false, true], "one already on the server doesn't stop the other copies being decided %s" % [marks.call()])
	copies.items[0].checked = false
	_check(Library.select_largest_or_newest([copies] as Array[Library.DuplicateSet]) == 0 and marks.call() == [false, true, false, true], "leaves a choice between identical files alone")
	for item in resized.items:
		item.checked = item == resized.items[-1]
	var undecided := Library.DuplicateSet.new()
	undecided.items.assign([MediaItem.new(), MediaItem.new()])
	Library.select_largest_or_newest(sets + ([undecided] as Array[Library.DuplicateSet]))
	_check(resized.items[-1].checked and not resized.items[0].checked, "autoselect leaves a similar set with a selection alone")
	_check(undecided.items[0].checked and not undecided.items[-1].checked, "autoselect still fills in a similar set without one")
	# As if the smaller one had been chosen by hand.
	for item in resized.items:
		item.checked = item.path.get_file() == "IMG_004.jpg"
	_check(Library.is_better_than_kept(_find("IMG_004.jpg"), resized), "flags a higher quality file about to be deleted")

	_check(settings.auto_duplicates, "finds duplicates automatically by default")
	settings.auto_duplicates = false
	settings.similarity = 65.0
	settings.save()
	var restored := AppSettings.new()
	restored.load_from_disk()
	_check(restored.server_name == "Destination" and restored.photo_prefix == "Album " and restored.video_prefix == "Video " and restored.photo_months == "01 Jan" and restored.video_months == "01 Jan", "default folder names")
	_check(restored.similarity == 65.0, "remembers 65% similarity")
	_check(restored.server_place() == "the destination", "calls an unnamed server the destination")
	restored.server_name = "Home NAS"
	_check(restored.server_place() == "Home NAS", "but uses a name as it is")
	_check(not restored.auto_duplicates, "remembers automatic duplicates being turned off")
	var loose: Array[Library.DuplicateSet] = []
	var video_copy := MediaItem.new()
	video_copy.path = settings.source.path_join("../clip copy.mp4").simplify_path()
	_copy(_find("clip.mp4").path, video_copy.path)
	video_copy.is_video = true
	video_copy.size = _find("clip.mp4").size
	video_copy.date = _find("clip.mp4").date
	_library.items.append(video_copy)
	await _library.find_duplicates(loose)
	var same_videos := _set_with(loose, "clip copy.mp4")
	_check(same_videos != null and same_videos.identical and same_videos.items.size() == 2 and same_videos == _set_with(loose, "clip.mp4"), "an exact copy of a video is identical")
	_check(_set_with(loose, "clip small.mp4") == null, "videos still aren't similar at 65%")
	_library.items.erase(video_copy)
	DirAccess.remove_absolute(video_copy.path)
	_check(loose.size() >= 3, "works at 65%% (%d sets, %d files)" % [loose.size(), loose.reduce(func(n: int, entry: Library.DuplicateSet) -> int: return n + entry.items.size(), 0)])
	settings.similarity = 90.0

	print("Faces")
	for item in _library.items:
		item.checked = false
	_check(await _library.count_faces(sets) == "DONE" and resized.items.all(func(item: MediaItem) -> bool: return item.people == 0 and item.looking == 0), "photos without people have none")
	_check(_find("clip.mp4").people == -1 and exact.items[0].people == -1, "only looks in similar photos")
	_check(not Array(DirAccess.get_files_at(AppSettings.data_dir.path_join("thumbnails"))).any(func(file_name: String) -> bool: return file_name.begins_with("faces_")), "leaves no copies behind")
	_check(Library.select_by_faces(sets) == 0 and not resized.items.any(func(item: MediaItem) -> bool: return item.checked), "doesn't choose when there are no people")
	var crowd := Library.DuplicateSet.new()
	for numbers: Array in [[3, 1, 900], [3, 3, 500], [3, 2, 900], [3, 3, 400]]:
		var person := MediaItem.new()
		person.people = numbers[0]
		person.looking = numbers[1]
		person.width = numbers[2]
		person.height = 100
		crowd.items.append(person)
	var chosen := func() -> Array: return crowd.items.map(func(item: MediaItem) -> bool: return item.checked)
	_check(Library.select_by_faces([crowd] as Array[Library.DuplicateSet]) == 1 and chosen.call() == [true, false, true, true], "keeps the one with the most people looking, then the largest %s" % [chosen.call()])
	crowd.items[0].looking = 9
	_check(Library.select_by_faces([crowd] as Array[Library.DuplicateSet]) == 0 and chosen.call() == [true, false, true, true], "leaves a set with a selection alone")
	for item in crowd.items:
		item.checked = false
	Library.set_kept(crowd.items[0], true)
	Library.select_by_faces([crowd] as Array[Library.DuplicateSet])
	_check(chosen.call() == [false, false, true, true], "never checks one that is kept locally %s" % [chosen.call()])
	for item in crowd.items:
		item.checked = false
	crowd.items[2].people = -1
	_check(Library.select_by_faces([crowd] as Array[Library.DuplicateSet]) == 0, "doesn't choose when one couldn't be read")
	Library.select_largest_or_newest(sets)

	print("Keep locally")
	var kept := exact.items[0]
	var moves_before := _library.to_sync().size()
	kept.checked = true
	Library.set_kept(kept, true)
	_check(not kept.checked and _library.to_sync().size() == moves_before, "isn't copied, and is no longer checked")
	Library.select_largest_or_newest(sets)
	_check(not kept.checked, "autoselect leaves it alone")
	var counts_kept := _library.fates(sets)
	_check(counts_kept[Library.Fate.KEPT] == 1 and count_all.call(counts_kept) == _library.items.size(), "has its own place in the overview %s" % [counts_kept])
	_check((await _library.delete_items([kept] as Array[MediaItem])).size() == 1 and FileAccess.file_exists(kept.path), "can't be deleted")
	for item in _library.items:
		item.server_copy = "x" if item != kept else ""
	_check(_library.only_duplicates_left() and not Library.not_kept(_library.items).has(kept), "doesn't stop the rest from being finished")
	Library.set_kept(kept, false)
	_check(_library.to_sync().is_empty() == false, "can be undone")
	Library.set_kept(kept, true)
	await _library.scan(settings.source)
	_check(Library.kept(_library.items).is_empty(), "lasts until the next scan")
	sets.clear()
	await _library.find_duplicates(sets)
	exact = _set_with(sets, "IMG_001.jpg")

	print("Delete")
	# Permanent removal is used here so the test leaves nothing in the real Recycle Bin.
	_library.has_recycle_bin = false
	var doomed: Array[MediaItem] = [exact.items[0]]
	var messages: Array[String] = []
	var listen := func(text: String, _fraction: float) -> void: messages.append(text)
	_library.progress.connect(listen)
	_check((await _library.delete_items(doomed)).is_empty() and not FileAccess.file_exists(doomed[0].path), "removes the checked file")
	_library.progress.disconnect(listen)
	_check(_library.items.size() == 15, "forgets it")
	var totals_after: Array[int] = _library.fates([] as Array[Library.DuplicateSet])
	_check(totals_after[Library.Fate.DELETED] == 1 and count_all.call(totals_after) == 16, "the overview still totals the files scanned %s" % [totals_after])
	_check(messages.all(func(text: String) -> bool: return text.begins_with("Deleting")), "goes straight to deleting, without checking the server %s" % [messages])

	print("Folder names")
	var photo := _find("IMG_003.jpg")
	var clip := _find("clip.mp4")
	_check(AppSettings.MONTH_FORMATS.map(func(format: String) -> String: return AppSettings.month_folder(1, format)) == ["1", "01", "01 Jan", "January"], "month formats")
	settings.server_name = "  "
	settings.photo_prefix = ""
	settings.photo_months = "January"
	settings.video_prefix = "Clips "
	settings.video_months = "1"
	settings.save()
	restored = AppSettings.new()
	restored.load_from_disk()
	_check(restored.server_name == "Destination" and restored.photo_prefix == "" and restored.photo_months == "January" and restored.video_prefix == "Clips " and restored.video_months == "1", "remembers them, and a blank name goes back to the default")
	_check(_library.destination_for(photo) == settings.photo_destination.path_join("2026/January") and _library.destination_for(clip) == settings.video_destination.path_join("Clips 2026/6"), "uses them for folders")
	_check(AppSettings.clean_prefix(' a/b\\c:*?"<>|d ') == "abcd ", "drops characters Windows doesn't allow")
	var trees := {
		"clear": ["Album 2024/01 Jan", "Album 2024/02 Feb", "Album 2025/12 Dec", "Album 2025/Party", "Album 198something", "Old", "Paintings 2019", "Holiday 2018", "Wedding 2021"],
		"bare": ["2024/1", "2024/2", "2025/11"],
		"zeros": ["Pics-2024/01", "Pics-2025/02", "Pics-2025/10"],
		"words": ["Clips 2026/march"],
		"mixed": ["Album 2024/01 Jan", "Album 2025/02 Feb", "Video 2024/January", "Video 2025/March"],
		"unclear": ["A 2024/1", "B 2025/1", "C 2023/January"],
		"holiday": ["Holiday 2019/Beach"],
		"only tens": ["Album 2024/10", "Album 2025/11"],
		"one bare year": ["2025/1"],
		"one chosen year": ["Video 2025/01"],
		"one other year": ["Holiday 2019/1"],
		"empty": ["Nothing"]}
	var matches := {}
	for tree: String in trees:
		for folder: String in trees[tree]:
			DirAccess.make_dir_recursive_absolute(_root.path_join("match").path_join(tree).path_join(folder))
		matches[tree] = FolderMatch.find(_root.path_join("match").path_join(tree), "Video ")
	_check(matches == {"clear": {"prefix": "Album ", "months": "01 Jan"}, "bare": {"prefix": "", "months": "1"}, "zeros": {"prefix": "Pics-", "months": "01"},
			"words": {"prefix": "Clips ", "months": "January"}, "mixed": {"prefix": "Video ", "months": "January"}, "unclear": {}, "holiday": {},
			"only tens": {"prefix": "Album "}, "one bare year": {"prefix": "", "months": "1"}, "one chosen year": {"prefix": "Video ", "months": "01"},
			"one other year": {}, "empty": {}}, "recognises how folders are named %s" % [matches])
	var other_format := _made(settings.photo_destination.path_join("2026/January")).path_join("IMG_003.jpg")
	DirAccess.remove_absolute(other_format)
	_copy(photo.path, other_format)
	await _library.check_server()
	_check(photo.server_copy != "", "finds files in folders with the chosen names")
	settings.photo_prefix = "Album "
	settings.photo_months = "01 Jan"
	settings.video_prefix = "Video "
	settings.video_months = "01 Jan"
	await _library.check_server()
	_check(photo.server_copy == "", "and not in folders with other names")
	DirAccess.remove_absolute(other_format)
	_library.server_check = Library.ServerCheck.NOT_DONE

	print("Already on the server")
	_check(_library.server_check == Library.ServerCheck.NOT_DONE, "starts as not checked")
	for item in _library.items:
		item.checked = false
	var renamed := settings.photo_destination.path_join("Album 2025/01 Jan/Trip/IMG_002.jpg")
	_copy(_find("IMG_002.jpg").path, renamed)
	_copy(_find("IMG_001 - Copy.jpg").path, renamed.get_base_dir().path_join("other name.jpg"))
	DirAccess.copy_absolute(_find("IMG_005.jpg").path, _made(settings.photo_destination.path_join("Album 2026/06 Jun")).path_join("IMG_005.jpg"))
	_check(await _library.check_server() == "DONE" and _library.server_checked, "completes")
	_check(_library.on_server(_library.items).size() == 1 and _find("IMG_002.jpg").server_copy.get_file() == "IMG_002.jpg", "finds a copy in a subfolder of its month")
	_check(_find("IMG_001 - Copy.jpg").server_copy == "", "needs the same name")
	_check(_find("IMG_005.jpg").server_copy == "", "needs the same modified date")
	DirAccess.remove_absolute(renamed.get_base_dir().path_join("other name.jpg"))
	DirAccess.remove_absolute(settings.photo_destination.path_join("Album 2026/06 Jun/IMG_005.jpg"))
	var elsewhere := settings.photo_destination.path_join("Album 2019/05 May/IMG_003.jpg")
	_copy(_find("IMG_003.jpg").path, elsewhere)
	await _library.check_server()
	_check(_find("IMG_003.jpg").server_copy == "", "doesn't look in months the source has nothing for")
	DirAccess.remove_absolute(elsewhere)
	_check(_library.destination_for(_find("clip.mp4")).ends_with("videos/Video 2026/06 Jun"), "uses Video year folders for videos")
	var server_clip := _library.destination_for(_find("other.mp4")).path_join("other.mp4")
	_copy(_find("other.mp4").path, server_clip)
	await _library.check_server()
	_check(_find("other.mp4").server_copy != "", "finds a video in its Video folder")
	DirAccess.remove_absolute(server_clip)
	await _library.check_server()
	_check(_find("IMG_003.jpg").server_copy == "", "isn't fooled by a different picture with the same name")
	_check(not _library.to_sync().has(_find("IMG_002.jpg")) and _library.to_sync().size() == 14, "leaves it out of the sync")
	var with_server: Array[Library.DuplicateSet] = []
	await _library.find_duplicates(with_server)
	_check(not with_server.is_empty() and with_server.all(func(entry: Library.DuplicateSet) -> bool: return entry.items.size() > 1), "only lists sets")
	_find("IMG_002.jpg").checked = true

	# Changed on the server after it was marked, without changing size.
	var damaged := FileAccess.open(renamed, FileAccess.READ_WRITE)
	damaged.seek(100000)
	damaged.store_buffer(PackedByteArray([1, 2, 3, 4, 5, 6, 7, 8]))
	damaged.close()
	var kept_path := _find("IMG_002.jpg").path
	var to_delete: Array[MediaItem] = [_find("IMG_002.jpg")]
	_check((await _library.delete_items(to_delete)).size() == 1 and FileAccess.file_exists(kept_path), "keeps the original when the server copy has changed")
	DirAccess.copy_absolute(kept_path, renamed)

	# The source reached by another route must not count as a copy of itself.
	var alias := _root.path_join("alias")
	OS.execute("cmd.exe", ["/c", "mklink", "/J", alias.replace("/", "\\"), settings.source.replace("/", "\\")])
	settings.photo_destination = alias
	await _library.check_server()
	_check(_library.on_server(_library.items).is_empty(), "isn't fooled by the source under another path")
	var pair: Array[MediaItem] = [_find("IMG_004.jpg"), _find("IMG_005.jpg")]
	for item in pair:
		item.server_copy = alias.path_join(item.path.replace("\\", "/").trim_prefix(settings.source + "/"))
	_check((await _library.delete_items(pair)).size() == 2 and FileAccess.file_exists(pair[0].path), "refuses to delete a file that is its own copy")
	DirAccess.remove_absolute(alias)
	settings.photo_destination = _root.path_join("photos")
	for item in _library.items:
		item.checked = false
		item.server_copy = ""
	DirAccess.remove_absolute(renamed)

	print("Sync")
	settings.photo_destination = settings.source.path_join("phone")
	_check(_library.sync_problem() != "", "refuses a destination inside the source")
	settings.photo_destination = _root.path_join("nowhere")
	await _library.check_server()
	_check(_library.server_check == Library.ServerCheck.INCOMPLETE, "an unreachable destination counts as partly checked")
	_check(_library.sync_problem() != "", "refuses an unreachable destination")
	settings.photo_destination = _root.path_join("photos")
	_check(_library.sync_problem() == "", "accepts valid destinations")
	var clash := settings.photo_destination.path_join("Album 2026/01 Jan/IMG_003.jpg")
	var clash_hash := FileAccess.get_sha256(clash)
	var already := settings.photo_destination.path_join("Album 2026/08 Aug/IMG_006.jpg")
	DirAccess.make_dir_recursive_absolute(already.get_base_dir())
	DirAccess.copy_absolute(_find("IMG_006.jpg").path, already)
	var hashes: Dictionary[String, String] = {}
	for item in _library.items:
		hashes[item.path.get_file()] = FileAccess.get_sha256(item.path)
	var modified := FileAccess.get_modified_time(_find("IMG_005.jpg").path)
	var created := _find("IMG_005.jpg").created
	var june := _library.destination_for(_find("IMG_005.jpg"))
	_check(june == settings.photo_destination.path_join("Album 2026/06 Jun"), "builds the month folder name")

	# A file sits where the "Album 2005" folder should go, so that one photo can't be moved.
	var obstacle := FileAccess.open(settings.photo_destination.path_join("Album 2005"), FileAccess.WRITE)
	obstacle.close()
	var updates: Array[int] = []
	var note := func() -> void: updates.append(_library.items.size())
	_library.items_moved.connect(note)
	var sync_messages: Array[String] = []
	var listen_sync := func(text: String, _fraction: float) -> void: sync_messages.append(text)
	_library.progress.connect(listen_sync)
	var report := await _library.sync(_library.to_sync())
	_library.progress.disconnect(listen_sync)
	var moving := sync_messages.filter(func(text: String) -> bool: return text.begins_with("Moving"))
	_check(not moving[0].contains("B/s") and moving[-1].contains("B/s"), "shows the speed once a file has finished: %s" % moving[-1])
	_check(moving.all(func(text: String) -> bool: return text.contains(" MB")) and moving[0].contains("0.0 of "), "shows the MB copied: %s" % moving[0])
	_check(Library._copied_text(1234e6, 9216e6) == "1,234 of 9,216 MB", "writes the MB copied")
	var estimate := SyncEstimate.new()
	estimate.begin(10 * 98e6, 10)
	estimate.file_started(98e6, 100.0)
	_check(estimate.seconds_left(105.0) == -1.0, "has no estimate during the first file")
	var hasty := SyncEstimate.new()
	hasty.begin(1e9, 2)
	hasty.file_started(1000.0, 0.0)
	hasty.file_finished(1000.0, 0.1)
	_check(hasty.seconds_left(0.1) == -1.0, "doesn't guess from one tiny file")
	estimate.file_finished(98e6, 110.0)
	estimate.file_started(98e6, 110.0)
	_check(is_equal_approx(estimate.seconds_left(110.0), 90.0) and is_equal_approx(estimate.seconds_left(114.0), 86.0), "estimates the rest and counts down")
	_check(is_equal_approx(estimate.seconds_left(500.0), 80.0), "a slow file doesn't hide the time the others need")
	_check([-1.0, 0.0, 9.0, 754.0, 4985.0].map(SyncEstimate.describe) == ["", "Almost done", "0 min 09 s left", "12 min 34 s left", "1 h 23 min 05 s left"], "shows minutes and seconds")
	var first_file := SyncEstimate.new()
	first_file.begin(998e6, 1)
	first_file.file_started(998e6, 0.0)
	first_file.file_progress(200e6, 0.0, 4.0)
	_check(is_equal_approx(first_file.seconds_left(4.0), 36.0) and is_equal_approx(first_file.fraction(), 0.1), "estimates during the first file")
	var step := StepEstimate.new()
	step.update(0.0, 0.0)
	_check(step.seconds_left(5.0) == -1.0, "has no estimate before a step moves")
	step.update(0.25, 5.0)
	_check(is_equal_approx(step.seconds_left(5.0), 15.0) and is_equal_approx(step.seconds_left(7.0), 13.0), "estimates other steps")
	var recent: Array[Vector2] = []
	Library._note_speed(recent, 500e6, 10.0)
	var slow := Library._speed_text(recent)
	Library._note_speed(recent, 1000e6, 10.0)
	_check(slow == "50 MB/s" and Library._speed_text(recent) == "100 MB/s", "works out the speed from recent files (%s, then %s)" % [slow, Library._speed_text(recent)])
	_check(not sync_messages.any(func(text: String) -> bool: return text.begins_with("Checking destination")), "doesn't go through the destination for a local source")
	_library.items_moved.disconnect(note)
	# How many updates there are depends on how fast the files move.
	_check(not updates.is_empty() and updates[-1] == 2, "takes out the files that were moved %s" % [updates])
	_check(report.result == "DONE" and report.failures.size() == 1 and FileAccess.file_exists(_find("sideways.jpg").path), "one failure keeps that original and doesn't stop the rest")
	_check(report.moved_photos == 10 and report.moved_videos == 3, "moves 10 photos and 3 videos (got %d and %d)" % [report.moved_photos, report.moved_videos])
	totals_after = _library.fates([] as Array[Library.DuplicateSet])
	_check(totals_after[Library.Fate.MOVED] == 13 and count_all.call(totals_after) == 16, "counts moved files in the overview %s" % [totals_after])
	_check(not _library.only_duplicates_left(), "knows a file still needs moving")
	_check(report.identical == 1 and _library.items.size() == 2 and FileAccess.file_exists(_find("IMG_006.jpg").path), "leaves a file that is already there")
	_check(FileAccess.get_sha256(clash) == clash_hash, "never overwrites")
	_check(FileAccess.get_sha256(clash.get_basename() + " (2).jpg") == hashes["IMG_003.jpg"], "adds a number on a name clash")
	_check(FileAccess.get_sha256(june.path_join("IMG_005.jpg")) == hashes["IMG_005.jpg"], "keeps the contents")
	_check(FileAccess.get_modified_time(june.path_join("IMG_005.jpg")) == modified, "keeps the modified date")
	_check(FileAccess.file_exists(settings.video_destination.path_join("Video 2026/06 Jun/clip.mp4")), "puts videos in the video folder")
	_check(FileAccess.file_exists(report.log_path), "writes a log")
	await _library.scan(settings.photo_destination)
	_check(_find("IMG_005.jpg").created == created, "keeps the created date")
	var moved := {}
	for item in _library.items:
		moved[FileAccess.get_sha256(item.path)] = true
	moved[hashes["sideways.jpg"]] = true
	for file_name in hashes:
		if not file_name.ends_with(".mp4") and not moved.has(hashes[file_name]):
			_check(false, "lost " + file_name)

	print("Nothing in the destination can be deleted")
	_check_deleting_code()
	var hd := Vector2(1920, 1080)
	_check(VideoPlayer.playing_size({"width": 3840.0, "height": 2160.0}, hd) == Vector2i(1920, 1080), "large videos are scaled down to play")
	_check(VideoPlayer.playing_size({"width": 640.0, "height": 361.0}, hd) == Vector2i(640, 362), "small videos aren't enlarged")
	_check(VideoPlayer.playing_size({"width": 3840.0, "height": 2160.0, "side_data_list": [{"rotation": -90.0}]}, hd) == Vector2i(1080, 1920), "videos filmed upright play upright")
	_check(VideoPlayer.playing_size({"width": 720.0, "height": 576.0, "sample_aspect_ratio": "16:15"}, hd) == Vector2i(768, 576), "videos with wide pixels keep their shape")
	var before_attempts := _hashes(settings.photo_destination)
	var real_source := settings.source
	var link := _root.path_join("linked")
	OS.execute("cmd.exe", ["/c", "mklink", "/J", link.replace("/", "\\"), settings.photo_destination.path_join("Album 2026").replace("/", "\\")])
	for route: String in [settings.photo_destination.path_join("Album 2026"), link, "//localhost/" + link.replace(":", "$")]:
		if not DirAccess.dir_exists_absolute(route):
			print("        (skipped, not available: %s)" % route)
			continue
		settings.source = route
		await _library.scan(route)
		var all: Array[MediaItem] = _library.items.duplicate()
		_check(all.size() > 3, "lists the files in " + route)
		# Deleting goes by path alone, so only the destination's own path is tried.
		if route.begins_with(settings.photo_destination):
			_check((await _library.delete_items(all)).size() == all.size(), "refuses to delete from " + route)
		var refused := await _library.sync(all)
		_check(refused.failures.size() == all.size() and refused.moved_photos == 0, "refuses to move out through " + route)
	var share := "//localhost/" + settings.photo_destination.replace(":", "$")
	if DirAccess.dir_exists_absolute(share):
		# A local source, with the destination given as a share that leads back to it.
		var own_destination := settings.photo_destination
		settings.source = own_destination.path_join("Album 2026")
		await _library.scan(settings.source)
		settings.photo_destination = share
		var through_share := await _library.sync(_library.items.duplicate())
		_check(through_share.moved_photos == 0 and through_share.failures.size() > 3, "refuses when the destination is a share of the source's own folder")
		settings.photo_destination = own_destination
	_check(_hashes(settings.photo_destination) == before_attempts, "the destination is untouched")
	settings.source = _root
	await _library.scan(_root)
	_check(_library.items.all(func(item: MediaItem) -> bool: return not _library._in_destination(item.path)), "a destination inside the source isn't listed")
	DirAccess.remove_absolute(link)
	settings.source = real_source

	var protected_file := _made(_root.path_join("protected/Album 2026")).path_join("keep.jpg")
	FileAccess.open(protected_file, FileAccess.WRITE).close()
	var answers: Array[String] = []
	var listed: PackedStringArray = ["recycle", _root.path_join("protected"), "0\t" + protected_file, "1\t" + protected_file.replace("/Album 2026/", "/x/../ALBUM 2026/")]
	await _library._run_job(listed, func(f: PackedStringArray) -> void: answers.append(f[0]))
	_check(answers == ["FAILED", "FAILED"] and FileAccess.file_exists(protected_file), "the Recycle Bin step refuses as well, however the path is written %s" % [answers])

	print("Statistics")
	var totals := _library.statistics
	_check(totals.photos(Statistics.MOVED) == 10 and totals.videos(Statistics.MOVED) == 3, "counts moved photos and videos separately")
	_check(totals.photos(Statistics.LOCAL_DUPLICATES) == 1 and totals.photos(Statistics.SERVER_DUPLICATES) == 0, "counts local duplicates deleted, but not refused deletions")

	print("Only duplicates left")
	DirAccess.remove_absolute(settings.photo_destination.path_join("Album 2005"))
	await _library.scan(settings.source)
	await _library.check_server()
	_check(not DirAccess.dir_exists_absolute(settings.photo_destination.path_join("Album 2005")), "(the year folder doesn't exist yet)")
	await _library.sync(_library.to_sync())
	_check(FileAccess.file_exists(settings.photo_destination.path_join("Album 2005/03 Mar/sideways.jpg")), "creates missing year and month folders")
	_check(_library.only_duplicates_left() and _library.items.size() == 1, "recognises when everything has been moved")
	_check((await _library.delete_items(_library.items.duplicate())).is_empty() and _library.items.is_empty(), "clears the source")
	_check(FileAccess.file_exists(already), "keeps the copy on the server")
	await _library.scan(settings.photo_destination)

	_check(totals.photos(Statistics.SERVER_DUPLICATES) == 1 and totals.photos(Statistics.LOCAL_DUPLICATES) == 1, "counts duplicates already on the server separately")
	var reloaded := Statistics.new()
	reloaded.load_from_disk()
	_check(reloaded.photos(Statistics.MOVED) == 11 and reloaded.videos(Statistics.MOVED) == 3, "remembers the totals")
	reloaded.clear()
	var emptied := Statistics.new()
	emptied.load_from_disk()
	_check(emptied.photos(Statistics.MOVED) == 0 and emptied.photos(Statistics.SERVER_DUPLICATES) == 0, "clears them")

	print("Cancel")
	settings.source = settings.photo_destination
	settings.photo_destination = _root.path_join("second")
	DirAccess.make_dir_recursive_absolute(settings.photo_destination)
	var before := _library.items.size()
	_library.progress.connect(func(text: String, _fraction: float) -> void:
		if text.begins_with("Moving 3 of"):
			_library.cancel())
	_library._job = null
	var cancelled := await _library.sync(_library.to_sync())
	await _library.scan(settings.source)
	var left := _library.items.size()
	await _library.scan(settings.photo_destination)
	_check(left + _library.items.size() == before, "every file is in exactly one place (%d + %d of %d, %s)" % [left, _library.items.size(), before, cancelled.result])

	print("Cancel while the server isn't answering")
	var real_photos := settings.photo_destination
	# An address set aside for documentation, so nothing is there. Windows waits a long time before giving up on it.
	settings.photo_destination = "//192.0.2.1/photos"
	var stuck := _library.to_sync()
	var started := Time.get_ticks_msec()
	create_timer(4.0).timeout.connect(_library.cancel)
	var stopped := await _library.sync(stuck)
	var took := (Time.get_ticks_msec() - started) / 1000.0 - 4.0
	_check(stopped.result == "CANCELLED" and took < 7.0, "stops within seconds (%s, %.1f s)" % [stopped.result, took])
	_check(stopped.moved_photos == 0 and stuck.all(func(item: MediaItem) -> bool: return FileAccess.file_exists(item.path)), "keeps every original")
	settings.photo_destination = real_photos

	print("App closed during a sync")
	# The helper finds the app from the number in the job file's name. This one belongs to no running program.
	var orphan := _root.path_join("job_999999999_1.txt")
	var stranded := _root.path_join("stranded.jpg")
	DirAccess.copy_absolute(_library.items[0].path, stranded)
	var orphan_job := FileAccess.open(orphan, FileAccess.WRITE)
	orphan_job.store_string("sync\n%s\n0\t%s\t%s\n" % [settings.photo_destination, stranded, settings.photo_destination.path_join("orphan")])
	orphan_job.close()
	var output := []
	OS.execute("powershell.exe", ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", ProjectSettings.globalize_path("res://helper/helper.ps1"), orphan], output)
	_check(output[0].strip_edges() == "CANCELLED" and FileAccess.file_exists(stranded) and not DirAccess.dir_exists_absolute(settings.photo_destination.path_join("orphan")), "moves nothing once the app has gone")

	print("FAILED: %d" % _failures if _failures > 0 else "All passed")
	quit(1 if _failures > 0 else 0)
