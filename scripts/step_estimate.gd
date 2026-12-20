class_name StepEstimate
extends RefCounted
## Works out how long the rest of a step will take from how fast its progress bar has moved lately. All times are in seconds.

const WINDOW := 20.0
## Less than this is too little to judge by.
const SHORTEST := 2.0

## [fraction done, time], at most two a second.
var _marks: Array[Vector2] = []


func clear() -> void:
	_marks.clear()


func update(fraction: float, now: float) -> void:
	if _marks.is_empty() or (fraction > _marks[-1].x and now - _marks[-1].y >= 0.5):
		_marks.append(Vector2(fraction, now))
	while _marks.size() > 2 and now - _marks[1].y >= WINDOW:
		_marks.pop_front()


## -1 until there is enough to judge by.
func seconds_left(now: float) -> float:
	if _marks.size() < 2 or now - _marks[0].y < SHORTEST:
		return -1.0
	var latest := _marks[-1]
	var rest := (1.0 - latest.x) * (latest.y - _marks[0].y) / (latest.x - _marks[0].x)
	# Counts down between updates, but doesn't claim to be nearly done when one item is slow.
	return maxf(rest / 2.0, rest - (now - latest.y))
