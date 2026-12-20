class_name Library
extends Node
## The files in the source folder and everything that can be done to them. No UI here.

## fraction is 0..1, or -1 when the total isn't known yet.
signal progress(text: String, fraction: float)
signal busy_changed(busy: bool)
## Files have left the source during a sync or while deleting. Sent at most a few times a second.
signal items_moved

const MONTHS: Array[String] = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
const FULL_MONTHS: Array[String] = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]

## How far the search for files already on the destination has got.
enum ServerCheck { NOT_DONE, RUNNING, INCOMPLETE, DONE }

## What has happened or will happen to each file found in the last scan, for the overview.
enum Fate { DELETED, ON_SERVER, SELECTED, UNDECIDED, KEPT, TO_COPY, MOVED }


class DuplicateSet:
	var items: Array[MediaItem] = []
	var identical := false
	var likeness := 0
	## True once something in it has been moved or deleted, so what is left was meant to be kept.
	var settled := false
	## True once the analysis has chosen which to keep.
	var chosen := false


class SyncReport:
	var result := ""
	var moved_photos := 0
	var moved_videos := 0
	var identical := 0
	var failures: Array[String] = []
	var log_path := ""


## How many photos to look for faces in at a time.
const FACE_BATCH := 60

var settings: AppSettings
var thumbnails: Thumbnails
var statistics := Statistics.new()
## Seconds until the running sync, or the current step of anything else, should finish, or -1 if unknown. Changes once a second.
var time_left := -1.0
var items: Array[MediaItem] = []
## Files or folders that could not be read in the last scan, as "path: reason".
var warnings: Array[String] = []
## The same, for the last search for duplicates.
var duplicate_warnings: Array[String] = []
## The same, for the last look through the destination folders.
var server_warnings: Array[String] = []
var server_check := ServerCheck.NOT_DONE
## When the last complete or partial search finished, as "HH:MM".
var server_check_time := ""
## True once the destination folders have been searched for the files in this library.
var server_checked: bool:
	get:
		return server_check == ServerCheck.DONE
## False when the source drive has no Recycle Bin (network and removable drives).
var has_recycle_bin := false
var busy := false:
	set(value):
		busy = value
		time_left = -1.0
		_step.clear()
		_step_text = ""
		busy_changed.emit(value)

var _job: HelperJob
var _cancelled := false
var _step := StepEstimate.new()
## The latest progress of anything except a sync, which keeps its own.
var _step_text := ""
var _step_fraction := -1.0
var _step_ticked_at := 0.0
var _moved: Dictionary[MediaItem, bool] = {}
## Since the last scan.
var _deleted_count := 0
var _moved_count := 0


## For when another source folder is chosen.
func clear() -> void:
	items = []
	server_check = ServerCheck.NOT_DONE
	warnings = []
	duplicate_warnings = []
	_deleted_count = 0
	_moved_count = 0


func cancel() -> void:
	_cancelled = true
	if _job:
		_job.cancel()


## Reports progress and works out the time left. Text before the "…" names the step, and each step is timed separately.
func _report(text: String, fraction: float) -> void:
	if fraction < 0.0 or text.get_slice("…", 0) != _step_text.get_slice("…", 0):
		_step.clear()
		time_left = -1.0
	if fraction >= 0.0:
		_step.update(fraction, _now())
	_step_text = text
	_step_fraction = fraction
	progress.emit(text, fraction)


## Once a second, so the time left counts down even while one file takes long.
func _process(_delta: float) -> void:
	if _step_text == "" or _step_fraction < 0.0 or _now() - _step_ticked_at < 1.0:
		return
	_step_ticked_at = _now()
	time_left = _step.seconds_left(_now())
	progress.emit(_step_text, _step_fraction)


func _run_job(lines: PackedStringArray, on_line: Callable) -> String:
	_job = HelperJob.new()
	_job.line_received.connect(on_line)
	_job.start(lines)
	var result: String = await _job.finished
	_job = null
	return result


## Returns "DONE", "CANCELLED" or an error message. The current library is kept unless the scan completes.
func scan(folder: String) -> String:
	busy = true
	_cancelled = false
	var found: Array[MediaItem] = []
	var problems: Array[String] = []
	var state := {"total": 0, "recycles": false}
	_report("Looking for photos and videos…", -1.0)
	var result := await _run_job(["scan", folder, _destinations()], func(f: PackedStringArray) -> void:
		match f[0]:
			"ROOT": state.recycles = f[1] == "1"
			"FOUND": _report("Looking for photos and videos… %s found" % commas(int(f[1])), -1.0)
			"TOTAL": state.total = int(f[1])
			"WARN": problems.append("%s: %s" % [f[1], f[2]])
			"F":
				var item := MediaItem.from_fields(f)
				item.choose_date()
				found.append(item)
				_report("Reading dates… %s of %s" % [commas(found.size()), commas(state.total)], float(found.size()) / maxi(1, state.total))
	)
	if result == "DONE":
		found.sort_custom(MediaItem.by_date)
		items = found
		_deleted_count = 0
		_moved_count = 0
		warnings = problems
		duplicate_warnings = []
		has_recycle_bin = state.recycles
		server_warnings = []
		server_check = ServerCheck.NOT_DONE
	busy = false
	return result


## Marks the files that are already in the destination, going by name, size and modified date. Looks only in the month folders
## that files in this library belong to, including any subfolders.
## Returns "DONE", "CANCELLED" or an error message.
func check_server() -> String:
	server_check = ServerCheck.NOT_DONE
	server_warnings = []
	for item in items:
		item.server_copy = ""
	if _destinations() == "" or items.is_empty():
		return "DONE"
	server_check = ServerCheck.RUNNING
	busy = true
	_cancelled = false
	_report("Looking through %s…" % settings.server_place(), -1.0)
	var snapshot: Array[MediaItem] = items.duplicate()
	var month_folders: Dictionary[String, bool] = {}
	for item in snapshot:
		if (settings.video_destination if item.is_video else settings.photo_destination) != "":
			month_folders[destination_for(item)] = true
	var lines: PackedStringArray = ["existing", settings.source, _destinations(), "\t".join(month_folders.keys())]
	for i in snapshot.size():
		lines.append("\t".join([str(i), str(snapshot[i].size), snapshot[i].modified, snapshot[i].path]))
	var totals := counts(snapshot)
	var state := {"fraction": 0.0}
	if totals.x > 0 and settings.photo_destination == "":
		server_warnings.append("Photos: No destination is set, so they weren't checked")
	if totals.y > 0 and settings.video_destination == "":
		server_warnings.append("Videos: No destination is set, so they weren't checked")
	var result := await _run_job(lines, func(f: PackedStringArray) -> void:
		match f[0]:
			"UNREACHABLE": server_warnings.append("%s: Couldn't be reached, so files already there aren't marked" % f[1])
			"INDEXED":
				# Finding subfolders adds to the total, which mustn't move the bar back.
				state.fraction = maxf(state.fraction, float(f[2]) / float(f[3]))
				_report("Looking through %s… %s files" % [settings.server_place(), commas(int(f[1]))], state.fraction)
			"HAVE": snapshot[int(f[1])].server_copy = f[2]
			"WARN": server_warnings.append("%s: %s" % [f[1], f[2]])
	)
	if result == "CANCELLED":
		server_check = ServerCheck.NOT_DONE
	else:
		server_check = ServerCheck.DONE if result == "DONE" and server_warnings.is_empty() else ServerCheck.INCOMPLETE
		server_check_time = Time.get_time_string_from_system().left(5)
	busy = false
	return result


static func on_server(list: Array) -> Array[MediaItem]:
	var result: Array[MediaItem] = []
	for item: MediaItem in list:
		if item.server_copy != "":
			result.append(item)
	return result


## How many files have each Fate. Every file counts once, so this always adds up to the number found in the last scan.
func fates(sets: Array[DuplicateSet]) -> Array[int]:
	var result: Array[int] = [_deleted_count, 0, 0, 0, 0, 0, _moved_count]
	var by_month := month_fates(sets)
	for key in by_month:
		for fate in result.size():
			result[fate] += by_month[key][fate]
	return result


## The files in sets of duplicates where nothing has been chosen yet, each with its set.
static func undecided_items(sets: Array[DuplicateSet]) -> Dictionary[MediaItem, DuplicateSet]:
	var undecided: Dictionary[MediaItem, DuplicateSet] = {}
	for duplicate_set in sets:
		# Files kept locally are already decided. With one other file left, there is nothing to choose between.
		var others := duplicate_set.items.filter(func(item: MediaItem) -> bool: return not item.keep_local)
		if not duplicate_set.settled and others.size() > 1 and not others.any(func(item: MediaItem) -> bool: return item.checked):
			for item in duplicate_set.items:
				undecided[item] = duplicate_set
	return undecided


## The same for each month, "YYYY-MM", but only for the files still there.
func month_fates(sets: Array[DuplicateSet]) -> Dictionary[String, Array]:
	var undecided := undecided_items(sets)
	var result: Dictionary[String, Array] = {}
	for item in items:
		var fate := Fate.TO_COPY
		if item.keep_local:
			fate = Fate.KEPT
		elif item.server_copy != "":
			fate = Fate.ON_SERVER
		elif item.checked:
			fate = Fate.SELECTED
		elif undecided.has(item):
			fate = Fate.UNDECIDED
		var key := item.month_key()
		if not result.has(key):
			result[key] = _no_fates()
		result[key][fate] += 1
	return result


static func _no_fates() -> Array[int]:
	var result: Array[int] = []
	result.resize(Fate.size())
	return result


## Adds the totals for each year, "YYYY", and for everything, under all_key.
static func add_totals(by_month: Dictionary[String, Array], all_key: String) -> Dictionary[String, Array]:
	var result := by_month.duplicate()
	for key in by_month:
		for total_key: String in [key.substr(0, 4), all_key]:
			if not result.has(total_key):
				result[total_key] = _no_fates()
			for fate in Fate.size():
				result[total_key][fate] += by_month[key][fate]
	return result


static func kept(list: Array) -> Array[MediaItem]:
	var result: Array[MediaItem] = []
	for item: MediaItem in list:
		if item.keep_local:
			result.append(item)
	return result


static func not_kept(list: Array) -> Array[MediaItem]:
	var result: Array[MediaItem] = []
	for item: MediaItem in list:
		if not item.keep_local:
			result.append(item)
	return result


## Whether a sync would move this file: it isn't already on the destination, checked for removal or kept locally.
static func will_move(item: MediaItem) -> bool:
	return item.server_copy == "" and not item.checked and not item.keep_local


static func set_kept(item: MediaItem, keep: bool) -> void:
	item.keep_local = keep
	if keep:
		item.checked = false


## True when there is nothing left to sync: every file still in the source is already on the destination, apart from those
## being kept locally.
func only_duplicates_left() -> bool:
	var others := not_kept(items)
	return not others.is_empty() and on_server(others).size() == others.size()


## What a sync would move: everything except files already on the destination, checked for removal or kept locally.
func to_sync() -> Array[MediaItem]:
	return items.filter(will_move)


## "YYYY-MM" to a list of items, oldest month first.
func months() -> Dictionary[String, Array]:
	var result: Dictionary[String, Array] = {}
	for item in items:
		if not result.has(item.month_key()):
			result[item.month_key()] = []
		result[item.month_key()].append(item)
	return result


## Finds identical files, and photos that look alike. Videos are only checked for exact copies.
## Fills sets, and returns "DONE", "CANCELLED" or an error message.
func find_duplicates(sets: Array[DuplicateSet]) -> String:
	busy = true
	_cancelled = false
	duplicate_warnings.clear()
	var snapshot: Array[MediaItem] = items.duplicate()
	var photos: Array[MediaItem] = snapshot.filter(func(item: MediaItem) -> bool: return not item.is_video)
	var prints: Dictionary[MediaItem, String] = {}
	var counter := {"done": 0}
	var mutex := Mutex.new()
	if not photos.is_empty():
		var examine := func(i: int) -> void:
			if _cancelled:
				return
			var text := thumbnails.fingerprint(photos[i])
			mutex.lock()
			prints[photos[i]] = text
			counter.done += 1
			mutex.unlock()
		var group := WorkerThreadPool.add_group_task(examine, photos.size(), clampi(OS.get_processor_count() / 2, 2, 8))
		while not WorkerThreadPool.is_group_task_completed(group):
			_report("Examining photos… %s of %s" % [commas(counter.done), commas(photos.size())], float(counter.done) / photos.size())
			await get_tree().process_frame
		WorkerThreadPool.wait_for_group_task_completion(group)
	if _cancelled:
		busy = false
		return "CANCELLED"

	var lines: PackedStringArray = ["dupes", str(settings.similarity)]
	for i in snapshot.size():
		var item := snapshot[i]
		var text: String = prints.get(item, "")
		if text == "" and not item.is_video:
			duplicate_warnings.append("%s: No preview could be made, so only exact copies can be found" % item.path)
		lines.append("\t".join([str(i), "v" if item.is_video else "p", str(item.size), str(item.duration), text, item.path]))
	var result := await _run_job(lines, func(f: PackedStringArray) -> void:
		match f[0]:
			"HASHED": _report("Checking for exact copies… %s of %s" % [commas(int(f[1])), commas(int(f[2]))], float(f[1]) / float(f[2]))
			"COMPARING": _report("Comparing pictures… %s of %s" % [commas(int(f[1])), commas(int(f[2]))], float(f[1]) / float(f[2]))
			"WARN": duplicate_warnings.append("%s: %s" % [f[1], f[2]])
			"SET":
				var duplicate_set := DuplicateSet.new()
				duplicate_set.identical = f[1] == "1"
				duplicate_set.likeness = int(f[2])
				for id in f[3].split(","):
					duplicate_set.items.append(snapshot[int(id)])
				duplicate_set.items.sort_custom(MediaItem.by_age)
				sets.append(duplicate_set)
	)
	sets.sort_custom(func(a: DuplicateSet, b: DuplicateSet) -> bool: return MediaItem.by_date(a.items[0], b.items[0]))
	busy = false
	return result


## Similar photos that are still to be chosen between.
static func _open_photo_sets(sets: Array[DuplicateSet]) -> Array[DuplicateSet]:
	return sets.filter(func(duplicate_set: DuplicateSet) -> bool:
		return (not duplicate_set.identical and not duplicate_set.settled and not_kept(duplicate_set.items).size() > 1
				and not duplicate_set.items.any(func(item: MediaItem) -> bool: return item.is_video or item.checked)))


## Counts the people in the photos of each similar set with nothing checked yet, and how many look at the camera.
## Returns "DONE", "CANCELLED" or an error message.
func count_faces(sets: Array[DuplicateSet]) -> String:
	busy = true
	_cancelled = false
	var photos: Array[MediaItem] = []
	for duplicate_set in _open_photo_sets(sets):
		for item in not_kept(duplicate_set.items):
			if item.people < 0:
				thumbnails.recall_faces(item)
			if item.people < 0:
				photos.append(item)
	var result := "DONE"
	var models := HelperJob.prepare_face_files() if not photos.is_empty() else ""
	if not photos.is_empty() and models == "":
		result = "The files for finding faces could not be prepared"
	# In batches, so the copies made for this never take up much space.
	var at := 0
	while at < photos.size() and result == "DONE":
		result = await _count_faces_in(photos.slice(at, at + FACE_BATCH), at, photos.size(), models)
		at += FACE_BATCH
	busy = false
	return result


func _count_faces_in(batch: Array[MediaItem], before: int, total: int, models: String) -> String:
	var copies: PackedStringArray = []
	copies.resize(batch.size())
	var state := {"copied": 0, "counted": 0}
	var mutex := Mutex.new()
	# Making the copy is taken as half the work.
	var report := func() -> void:
		_report("Looking at faces… %s of %s" % [commas(before + state.counted), commas(total)], (before + (state.copied + state.counted) / 2.0) / total)
	var copy := func(i: int) -> void:
		var path := "" if _cancelled else thumbnails.make_face_copy(batch[i], i)
		mutex.lock()
		copies[i] = path
		state.copied += 1
		mutex.unlock()
	var group := WorkerThreadPool.add_group_task(copy, batch.size(), clampi(OS.get_processor_count() / 2, 2, 6))
	while not WorkerThreadPool.is_group_task_completed(group):
		report.call()
		await get_tree().process_frame
	WorkerThreadPool.wait_for_group_task_completion(group)
	var result := "CANCELLED"
	if not _cancelled:
		var lines: PackedStringArray = ["faces", models]
		for i in batch.size():
			if copies[i] != "":
				lines.append("%d\t%s" % [i, copies[i]])
		result = await _run_job(lines, func(f: PackedStringArray) -> void:
			match f[0]:
				"FACES":
					var item := batch[int(f[1])]
					item.people = int(f[2])
					item.looking = int(f[3])
					thumbnails.remember_faces(item)
					state.counted += 1
					report.call()
				"WARN": duplicate_warnings.append("%s: Faces couldn't be looked for. %s" % [batch[int(f[1])].path, f[2]])
		)
	for i in batch.size():
		if copies[i] != "":
			thumbnails.drop_face_copy(i)
	return result


## In each similar set of photos with nothing checked yet, keeps the one where the most people look at the camera and checks the
## rest. Between equals, the larger picture wins and then the newer one. Returns how many sets it decided.
static func select_by_faces(sets: Array[DuplicateSet]) -> int:
	var decided := 0
	for duplicate_set in _open_photo_sets(sets):
		var photos := not_kept(duplicate_set.items)
		# One that couldn't be read might have been the best.
		if photos.any(func(item: MediaItem) -> bool: return item.people < 0):
			continue
		var best := photos[0]
		# These are oldest first.
		for item in photos:
			if item.looking > best.looking or (item.looking == best.looking and item.pixels() >= best.pixels()):
				best = item
		if best.looking < 1:
			continue
		MediaItem.choose(photos, best, func(item: MediaItem) -> MediaItem.Reason:
			if item.looking < best.looking:
				return MediaItem.Reason.LESS_EYE_CONTACT
			return MediaItem.Reason.LOWER_RESOLUTION if item.pixels() < best.pixels() else MediaItem.Reason.OLDER)
		duplicate_set.chosen = true
		decided += 1
	return decided


## In each set with nothing checked yet, keeps one file and checks the rest: the largest in a similar set, as the one most
## likely to be the original, and the newest among identical files. Between similar files of the same size the one with more
## pixels wins, and then the newer one. Returns how many sets it decided.
## Files already on the destination start out checked. Among identical files that says nothing about the others, so they are
## still decided. A similar set with any file checked is left alone.
static func select_largest_or_newest(sets: Array[DuplicateSet]) -> int:
	var decided := 0
	for duplicate_set in sets:
		var files := not_kept(duplicate_set.items)
		if duplicate_set.identical:
			files = files.filter(func(item: MediaItem) -> bool: return item.server_copy == "")
		if files.size() < 2 or (files if duplicate_set.identical else duplicate_set.items).any(func(item: MediaItem) -> bool: return item.checked):
			continue
		# These are oldest first, so the newest is kept unless a larger one is found, and the newest of equals wins.
		var keep: MediaItem = files[-1]
		if not duplicate_set.identical:
			for item in files:
				if item.size > keep.size or (item.size == keep.size and item.pixels() >= keep.pixels()):
					keep = item
		MediaItem.choose(files, keep, func(item: MediaItem) -> MediaItem.Reason:
			if duplicate_set.identical:
				return MediaItem.Reason.OLDER_COPY
			if item.size < keep.size:
				return MediaItem.Reason.SMALLER
			return MediaItem.Reason.LOWER_RESOLUTION if item.pixels() < keep.pixels() else MediaItem.Reason.OLDER)
		duplicate_set.chosen = true
		decided += 1
	return decided


## True if this file is checked but has more pixels than every file being kept.
static func is_better_than_kept(item: MediaItem, duplicate_set: DuplicateSet) -> bool:
	if not item.checked or item.pixels() == 0 or item.server_copy != "":
		return false
	var best_kept := -1
	for other in duplicate_set.items:
		if not other.checked:
			if other.pixels() == 0:
				return false
			best_kept = maxi(best_kept, other.pixels())
	return best_kept >= 0 and item.pixels() > best_kept


## Returns the failures. Uses the Recycle Bin where the drive has one.
func delete_items(doomed: Array[MediaItem]) -> Array[String]:
	busy = true
	_cancelled = false
	var failures: Array[String] = []
	doomed = await _confirm_server_copies(doomed, failures)
	var gone: Dictionary[MediaItem, bool] = {}
	var allowed: Array[MediaItem] = []
	for item in doomed:
		# Goes by the path alone, so it takes no time.
		if item.keep_local:
			failures.append("%s: Marked to keep locally" % item.path)
		elif _in_destination(item.path):
			failures.append("%s: Inside a destination folder" % item.path)
		else:
			allowed.append(item)
	var state := {"reported_at": _now()}
	var report := func(done: int) -> void:
		_report("Deleting… %s of %s" % [commas(mini(done + 1, allowed.size())), commas(allowed.size())], float(done) / allowed.size())
	var note_gone := func(item: MediaItem) -> void:
		gone[item] = true
		statistics.add(Statistics.SERVER_DUPLICATES if item.server_copy != "" else Statistics.LOCAL_DUPLICATES, item.is_video)
		if gone.size() % 50 == 0:
			statistics.save()
		if _now() - state.reported_at >= 0.2:
			_take_out_deleted(gone)
			state.reported_at = _now()
	if not _cancelled and not allowed.is_empty() and has_recycle_bin:
		report.call(0)
		var lines: PackedStringArray = ["recycle", _destinations()]
		for i in allowed.size():
			lines.append("%d\t%s" % [i, allowed[i].path])
		var result := await _run_job(lines, func(f: PackedStringArray) -> void:
			var item := allowed[int(f[1])]
			if f[0] == "RECYCLED":
				note_gone.call(item)
			elif f[0] == "FAILED":
				failures.append("%s: %s" % [item.path, f[2]])
			report.call(int(f[1]) + 1)
		)
		if result != "DONE":
			# If it had to be stopped by force, the last file may have gone without that being reported.
			for item in allowed:
				if not gone.has(item) and DirAccess.dir_exists_absolute(item.path.get_base_dir()) and not FileAccess.file_exists(item.path):
					note_gone.call(item)
			if result != "CANCELLED":
				failures.append("The rest: %s" % result)
	elif not allowed.is_empty():
		for i in allowed.size():
			if _cancelled:
				break
			report.call(i)
			await get_tree().process_frame
			var item := allowed[i]
			var error := DirAccess.remove_absolute(item.path)
			if FileAccess.file_exists(item.path):
				failures.append("%s: %s" % [item.path, error_string(error) if error != OK else "The file is still there"])
			else:
				note_gone.call(item)
	statistics.save()
	_take_out_deleted(gone)
	busy = false
	return failures


## Leaves out any file marked as being on the destination whose copy there is gone or no longer matches.
## Other files have nothing to do with the destination, so nothing is checked for them.
func _confirm_server_copies(doomed: Array[MediaItem], failures: Array[String]) -> Array[MediaItem]:
	var lines: PackedStringArray = ["release"]
	for i in doomed.size():
		if doomed[i].server_copy != "":
			lines.append("\t".join([str(i), doomed[i].path, doomed[i].server_copy]))
	if lines.size() == 1:
		return doomed
	var confirmed: Dictionary[MediaItem, bool] = {}
	var reasons: Dictionary[MediaItem, String] = {}
	var message := "Double checking the files are on %s before deleting…" % settings.server_place()
	_report(message, -1.0)
	var result := await _run_job(lines, func(f: PackedStringArray) -> void:
		match f[0]:
			"VERIFYING": _report("%s %s of %s" % [message, commas(int(f[1])), commas(int(f[2]))], (float(f[1]) - 1) / float(f[2]))
			"CONFIRMED": confirmed[doomed[int(f[1])]] = true
			"DIFFERENT": reasons[doomed[int(f[1])]] = f[2]
	)
	if result == "CANCELLED":
		_cancelled = true
		return []
	var safe: Array[MediaItem] = []
	for item in doomed:
		if item.server_copy == "" or confirmed.has(item):
			safe.append(item)
		else:
			failures.append("%s: %s" % [item.path, reasons.get(item, result)])
			# It is no longer known to be on the destination, so a sync may move it.
			item.server_copy = ""
			item.checked = false
	return safe


## Tab separated, for the helper.
func _destinations() -> String:
	var roots: PackedStringArray = []
	for root: String in [settings.photo_destination, settings.video_destination]:
		if root != "" and not root in roots:
			roots.append(root)
	return "\t".join(roots)


func _in_destination(path: String) -> bool:
	for root in _destinations().split("\t", false):
		if _normal(path).begins_with(_normal(root)):
			return true
	return false


static func _now() -> float:
	return Time.get_ticks_msec() / 1000.0


## recent holds megabytes and seconds for the latest files, covering about ten seconds of copying.
static func _note_speed(recent: Array[Vector2], bytes: float, seconds: float) -> void:
	recent.append(Vector2(bytes / 1e6, seconds))
	var total := 0.0
	for entry in recent:
		total += entry.y
	while recent.size() > 1 and total - recent[0].y >= 10.0:
		total -= recent[0].y
		recent.pop_front()


## "" until a file has finished.
static func _speed_text(recent: Array[Vector2]) -> String:
	var total := Vector2.ZERO
	for entry in recent:
		total += entry
	if total.x <= 0.0 or total.y <= 0.0:
		return ""
	var speed := total.x / total.y
	if speed < 1.0:
		return "%d KB/s" % maxi(1, roundi(speed * 1000.0))
	return ("%.1f MB/s" if speed < 10.0 else "%.0f MB/s") % speed


## Such as "1,234 of 9,216 MB".
static func _copied_text(copied: float, total: float) -> String:
	if total < 10e6:
		return "%.1f of %.1f MB" % [copied / 1e6, total / 1e6]
	return "%s of %s MB" % [commas(roundi(copied / 1e6)), commas(roundi(total / 1e6))]


func _take_out_deleted(gone: Dictionary[MediaItem, bool]) -> void:
	if gone.is_empty():
		return
	_forget(gone)
	_deleted_count += gone.size()
	gone.clear()
	items_moved.emit()


func _take_out_moved() -> void:
	if _moved.is_empty():
		return
	_forget(_moved)
	_moved_count += _moved.size()
	_moved.clear()
	statistics.save()
	items_moved.emit()


func _forget(gone: Dictionary[MediaItem, bool]) -> void:
	items = items.filter(func(item: MediaItem) -> bool: return not gone.has(item))


## "" if syncing can go ahead, otherwise what needs fixing.
func sync_problem() -> String:
	var totals := counts(to_sync())
	for check: Array in [["photo", totals.x, settings.photo_destination], ["video", totals.y, settings.video_destination]]:
		var folder: String = check[2]
		if check[1] == 0:
			continue
		if folder == "":
			return "Choose a %s destination folder in Settings first." % check[0]
		if not DirAccess.dir_exists_absolute(folder):
			return "The %s destination can't be reached:\n%s\n\nCheck that %s is on and connected." % [check[0], folder, settings.server_place()]
		if _normal(folder).begins_with(_normal(settings.source)):
			return "The %s destination is inside the source folder. Choose a folder outside it." % check[0]
	if _in_destination(settings.source):
		return "The source folder is inside a destination folder. Files there are never removed, so they can't be moved."
	return ""


static func _normal(folder: String) -> String:
	return folder.replace("\\", "/").simplify_path().trim_suffix("/").to_lower() + "/"


## The month folder a file belongs in, such as "Album 2026/01 Jan", named as chosen in Settings. Used for moving files and
## for finding those already there.
func destination_for(item: MediaItem) -> String:
	var root := settings.video_destination if item.is_video else settings.photo_destination
	var month := int(item.date.substr(5, 2))
	var year := (settings.video_prefix if item.is_video else settings.photo_prefix) + item.date.substr(0, 4)
	return root.path_join(year).path_join(AppSettings.month_folder(month, settings.video_months if item.is_video else settings.photo_months))


## Moves the given files. Others stay in the source folder.
func sync(snapshot: Array[MediaItem]) -> SyncReport:
	busy = true
	_cancelled = false
	warnings.clear()
	duplicate_warnings.clear()
	var report := SyncReport.new()
	var lines: PackedStringArray = ["sync", _destinations()]
	for i in snapshot.size():
		lines.append("\t".join([str(i), snapshot[i].path, destination_for(snapshot[i])]))
	var log_dir := AppSettings.data_dir.path_join("logs")
	DirAccess.make_dir_recursive_absolute(log_dir)
	var stamp := Time.get_datetime_string_from_system().replace("T", " ").replace(":", "-")
	var log_file := FileAccess.open(log_dir.path_join("sync %s.csv" % stamp), FileAccess.WRITE)
	if log_file:
		report.log_path = log_file.get_path_absolute()
		# The byte order mark makes Excel read accented names correctly.
		log_file.store_buffer(PackedByteArray([0xEF, 0xBB, 0xBF]))
		log_file.store_csv_line(["Result", "Source", "Destination or reason"])
	_moved.clear()
	var recent: Array[Vector2] = []
	var estimate := SyncEstimate.new()
	var total_bytes := 0.0
	for item in snapshot:
		total_bytes += item.size
	estimate.begin(total_bytes, snapshot.size())
	# total leaves out files that turn out not to need copying. copied counts finished files, and file_* the current one.
	var current := {"index": -1, "total": total_bytes, "copied": 0.0, "file_bytes": 0.0, "file_seconds": 0.0, "checking": false}
	var show_progress := func() -> void:
		if current.index < 0:
			return
		var parts: PackedStringArray = ["Moving %s of %s" % [commas(current.index + 1), commas(snapshot.size())]]
		# Before any file has finished, the speed comes from the first one.
		var speeds := recent.duplicate()
		if speeds.is_empty() and current.file_seconds >= 1.0:
			_note_speed(speeds, current.file_bytes, current.file_seconds)
		for part: String in [_copied_text(current.copied + current.file_bytes, current.total), _speed_text(speeds)]:
			if part != "":
				parts.append(part)
		# The file has a line to itself.
		progress.emit("  ·  ".join(parts) + "\n" + ("Verifying " if current.checking else "") + snapshot[current.index].path.get_file(), estimate.fraction())
	# Once a second, so the time remaining counts down during a long file and stays readable during quick ones.
	var ticker := Timer.new()
	ticker.timeout.connect(func() -> void:
		time_left = estimate.seconds_left(_now())
		show_progress.call())
	add_child(ticker)
	ticker.start(1.0)
	progress.emit("Starting sync…", 0.0)
	report.result = await _run_job(lines, func(f: PackedStringArray) -> void:
		if f[0] == "EXAMINED":
			progress.emit("Checking destination folders… %s so far" % commas(int(f[1])), -1.0)
			return
		var item := snapshot[int(f[1])]
		var copy_seconds := 0.0
		match f[0]:
			"START":
				current.index = int(f[1])
				estimate.file_started(item.size, _now())
				show_progress.call()
				return
			"COPIED":
				current.file_bytes = minf(float(f[2]), item.size)
				current.file_seconds = float(f[4])
				# The MB copied stands still while the copy is read back, so say what is happening.
				current.checking = float(f[3]) > 0.0
				estimate.file_progress(current.file_bytes, float(f[3]), _now())
				return
			"MOVED":
				if _moved.is_empty():
					get_tree().create_timer(0.15).timeout.connect(_take_out_moved)
				_moved[item] = true
				current.copied += item.size
				copy_seconds = float(f[4])
				_note_speed(recent, float(f[3]), float(f[4]))
				statistics.add(Statistics.MOVED, item.is_video)
				if item.is_video:
					report.moved_videos += 1
				else:
					report.moved_photos += 1
			"IDENTICAL":
				report.identical += 1
				current.total -= item.size
				item.server_copy = f[2]
			"FAILED":
				report.failures.append("%s: %s" % [item.path, f[2]])
				current.total -= item.size
		current.file_bytes = 0.0
		current.file_seconds = 0.0
		current.checking = false
		estimate.file_finished(item.size, _now(), copy_seconds)
		if log_file:
			log_file.store_csv_line([f[0], item.path, f[2]])
			log_file.flush()
	)
	# If it had to be stopped by force, the last file may have been moved without that being reported. An original is only ever
	# removed once its copy is in place.
	if report.result != "DONE" and current.index >= 0:
		var last := snapshot[current.index]
		if not _moved.has(last) and DirAccess.dir_exists_absolute(last.path.get_base_dir()) and not FileAccess.file_exists(last.path):
			_moved[last] = true
			statistics.add(Statistics.MOVED, last.is_video)
			if last.is_video:
				report.moved_videos += 1
			else:
				report.moved_photos += 1
			if log_file:
				log_file.store_csv_line(["MOVED", last.path, destination_for(last)])
	if log_file:
		log_file.close()
	ticker.queue_free()
	time_left = -1.0
	_take_out_moved()
	busy = false
	return report


## x is photos, y is videos.
static func counts(list: Array) -> Vector2i:
	var videos := 0
	for item: MediaItem in list:
		if item.is_video:
			videos += 1
	return Vector2i(list.size() - videos, videos)


static func describe_counts(list: Array) -> String:
	var n := counts(list)
	var parts: PackedStringArray = []
	if n.x > 0 or n.y == 0:
		parts.append(plural(n.x, "photo"))
	if n.y > 0:
		parts.append(plural(n.y, "video"))
	return " · ".join(parts)


static func plural(n: int, noun: String) -> String:
	return "%s %s%s" % [commas(n), noun, "" if n == 1 else "s"]


static func commas(n: int) -> String:
	var digits := str(n)
	var out := ""
	while digits.length() > 3:
		out = "," + digits.right(3) + out
		digits = digits.left(-3)
	return digits + out
