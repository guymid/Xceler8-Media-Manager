class_name SyncEstimate
extends RefCounted
## Works out how long the rest of a sync will take from how fast recent files, and the current one, have gone. All times are in seconds.

## Every file costs some time whatever its size. This allows for it, expressed as extra bytes.
const PER_FILE := 2e6
const WINDOW := 60.0
## Less than this is too little to judge by.
const SHORTEST := 2.0

var _total := 0.0
var _left := 0.0
var _current := 0.0
## Work done on the current file.
var _in_file := 0.0
var _file_started_at := 0.0
## How much of the time for a file goes on copying it. The rest is reading the copy back to check it.
var _copy_share := 0.5
var _done := 0.0
var _rate := 0.0
var _estimated_at := 0.0
## [work done so far, time] after each recent file.
var _marks: Array[Array] = []


func begin(total_bytes: float, files: int) -> void:
	_left = total_bytes + files * PER_FILE
	_total = _left


func file_started(bytes: float, now: float) -> void:
	_current = bytes + PER_FILE
	_in_file = 0.0
	_file_started_at = now
	if _marks.is_empty():
		_marks.append([0.0, now])


func file_progress(copied: float, checked: float, now: float) -> void:
	_in_file = minf(_current, copied * _copy_share + checked * (1.0 - _copy_share))
	_measure(now)


## copy_seconds leaves out the time spent checking the copy.
func file_finished(bytes: float, now: float, copy_seconds := 0.0) -> void:
	if copy_seconds > 0.0 and now - _file_started_at >= 1.0:
		_copy_share = clampf(copy_seconds / (now - _file_started_at), 0.1, 1.0)
	_done += bytes + PER_FILE
	_left = maxf(0.0, _left - bytes - PER_FILE)
	_current = 0.0
	_in_file = 0.0
	_marks.append([_done, now])
	while _marks.size() > 2 and now - _marks[1][1] >= WINDOW:
		_marks.pop_front()
	_measure(now)


func _measure(now: float) -> void:
	var elapsed: float = now - _marks[0][1]
	if elapsed >= SHORTEST:
		_rate = (_done + _in_file - _marks[0][0]) / elapsed
		_estimated_at = now


## How much of the whole sync is done, from 0 to 1.
func fraction() -> float:
	return clampf(1.0 - (_left - _in_file) / _total, 0.0, 1.0) if _total > 0.0 else 0.0


## -1 until enough has been moved to judge by.
func seconds_left(now: float) -> float:
	if _rate <= 0.0:
		return -1.0
	# Counts down during a file, but never below what the files after it need.
	return maxf((_left - _current) / _rate, (_left - _in_file) / _rate - (now - _estimated_at))


static func describe(seconds: float) -> String:
	if seconds < 0.0:
		return ""
	var whole := roundi(seconds)
	if whole < 1:
		return "Almost done"
	@warning_ignore("integer_division")
	var minutes := whole / 60
	if minutes < 60:
		return "%d min %02d s left" % [minutes, whole % 60]
	@warning_ignore("integer_division")
	return "%d h %02d min %02d s left" % [minutes / 60, minutes % 60, whole % 60]
