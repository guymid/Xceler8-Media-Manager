class_name Overview
extends VBoxContainer
## The right panel: one stacked bar showing what has happened or will happen to every file found in the last scan.

## From the bottom of the bar to the top, in the same order as Library.Fate.
const COLOURS: Array[Color] = [UiKit.DELETED, UiKit.ON_SERVER, UiKit.MARKED, UiKit.UNDECIDED, UiKit.KEEP, UiKit.TO_COPY, UiKit.MOVED]
## %s is the destination, as AppSettings.server_place() puts it.
const NAMES: Array[String] = ["Deleted", "Already on %s", "Marked for deletion", "Similar, none marked", "Kept locally", "To move", "Moved to %s"]
const DETAILS: Array[String] = [
	"Files deleted from the source folder since the last scan.",
	"Duplicates of files that are already on %s. A sync leaves them where they are.",
	"Files marked for deletion. A sync leaves them where they are.",
	"Files in sets of duplicates where nothing is marked yet. A sync would move them all.",
	"Files you have marked to keep locally, so they aren't copied or deleted. The marks last until the next scan.",
	"Files a sync will move to %s.",
	"Files moved to %s since the last scan."]
## How far each part continues behind the one below it, whose rounded top lies over it.
const OVERLAP := 8.0
## So that a few files among thousands can still be seen, and pointed at for the tooltip. Too short for the number, which is
## only shown where it fits, so that the bar stays in proportion.
const SMALLEST := 6.0
## The least height for the number at each size.
const SMALL_NUMBER_HEIGHT := 20.0
const LARGE_NUMBER_HEIGHT := 40.0

var counts: Array[int] = [0, 0, 0, 0, 0, 0, 0]

var _server_place := ""
var _names: Array[Label] = [null, null, null, null, null, null, null]
var _total: Label
var _bar: Control
var _percents: Array[Label] = [null, null, null, null, null, null, null]


func _init() -> void:
	add_theme_constant_override("separation", 12)
	var heading := UiKit.column(0)
	add_child(heading)
	heading.add_child(UiKit.label("Overview", "TitleLabel"))
	_total = UiKit.label("", "MutedLabel")
	heading.add_child(_total)
	_bar = Bar.new()
	_bar.overview = self
	_bar.size_flags_vertical = SIZE_EXPAND_FILL
	add_child(_bar)
	var legend := UiKit.column(6)
	add_child(legend)
	for part: int in [6, 5, 4, 3, 2, 1, 0]:
		var line := UiKit.row(8)
		line.mouse_filter = Control.MOUSE_FILTER_PASS
		var swatch := Panel.new()
		swatch.custom_minimum_size = Vector2(10, 10)
		swatch.size_flags_vertical = SIZE_SHRINK_CENTER
		swatch.mouse_filter = Control.MOUSE_FILTER_IGNORE
		swatch.add_theme_stylebox_override("panel", UiKit.box(COLOURS[part], 3))
		line.add_child(swatch)
		var part_name := UiKit.label("", "MutedLabel")
		part_name.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		_names[part] = part_name
		part_name.size_flags_horizontal = SIZE_EXPAND_FILL
		line.add_child(part_name)
		_percents[part] = UiKit.label("")
		_percents[part].add_theme_font_size_override("font_size", 13)
		line.add_child(_percents[part])
		legend.add_child(line)


func set_server_place(server_place: String) -> void:
	_server_place = server_place
	for part in _names.size():
		_names[part].text = _fill(NAMES[part])
		_names[part].get_parent().tooltip_text = _fill(DETAILS[part])


func _fill(text: String) -> String:
	return text.replace("%s", _server_place)


func show_counts(new_counts: Array[int]) -> void:
	counts = new_counts
	var total := _sum()
	_total.text = "%s in the last scan" % Library.plural(total, "file") if total > 0 else ""
	var percents := percentages(counts)
	for part in counts.size():
		_percents[part].text = "–" if total == 0 else ("<1%" if percents[part] == 0 and counts[part] > 0 else "%d%%" % percents[part])
	_bar.queue_redraw()


func _sum() -> int:
	return counts.reduce(func(sum: int, count: int) -> int: return sum + count, 0)


## Whole percentages that always add up to 100, by rounding up those that lose most from rounding down.
static func percentages(parts: Array[int]) -> Array[int]:
	var total: int = parts.reduce(func(sum: int, count: int) -> int: return sum + count, 0)
	var result: Array[int] = []
	result.resize(parts.size())
	if total == 0:
		return result
	var spare := 100
	for part in parts.size():
		@warning_ignore("integer_division")
		result[part] = parts[part] * 100 / total
		spare -= result[part]
	var order := range(parts.size())
	order.sort_custom(func(a: int, b: int) -> bool: return parts[a] * 100 % total > parts[b] * 100 % total)
	for i in spare:
		result[order[i]] += 1
	return result


## Heights that fill the space exactly. Small parts get the least height that can be seen, taken from the others in proportion.
static func heights(parts: Array[int], space: float, smallest := SMALLEST) -> Array[float]:
	var result: Array[float] = []
	result.resize(parts.size())
	var open: Array[int] = []
	for part in parts.size():
		if parts[part] > 0:
			open.append(part)
	var settled := false
	while not settled and not open.is_empty():
		settled = true
		var total := 0.0
		for part in open:
			total += parts[part]
		for part in open:
			result[part] = space * parts[part] / total
		for part in open.duplicate():
			if result[part] < smallest and open.size() > 1:
				result[part] = smallest
				space -= smallest
				open.erase(part)
				settled = false
				break
	return result


class Bar:
	extends Control
	var overview: Overview

	## Dark text on light parts. On dark ones, such as Deleted, dark text would hardly show.
	static func _number_colour(part: Color) -> Color:
		if part.get_luminance() < 0.25:
			return Color(1, 1, 1, 0.92)
		return part.darkened(0.65 if part.get_luminance() > 0.4 else 0.85)

	## What can be seen of each part.
	func _rects() -> Array[Rect2]:
		var result: Array[Rect2] = []
		var bottom := size.y
		for height in Overview.heights(overview.counts, size.y):
			result.append(Rect2(0, bottom - height, size.x, height))
			bottom -= height
		return result

	func _draw() -> void:
		var rects := _rects()
		if overview._sum() == 0:
			draw_style_box(UiKit.box(UiKit.RAISED, 6), Rect2(Vector2.ZERO, size))
			return
		# From the top down, so each part covers the end of the one above.
		for part: int in range(rects.size() - 1, -1, -1):
			var rect := rects[part]
			if rect.size.y <= 0.0:
				continue
			var is_lowest := is_equal_approx(rect.end.y, size.y)
			draw_style_box(UiKit.box(COLOURS[part], 4), rect if is_lowest else rect.grow_side(SIDE_BOTTOM, OVERLAP))
			if rect.size.y < SMALL_NUMBER_HEIGHT:
				continue
			var font_size := 22 if rect.size.y >= LARGE_NUMBER_HEIGHT else 15
			var baseline := rect.get_center().y + (UiKit.bold.get_ascent(font_size) - UiKit.bold.get_descent(font_size)) / 2.0
			draw_string(UiKit.bold, Vector2(0, baseline), Library.commas(overview.counts[part]), HORIZONTAL_ALIGNMENT_CENTER, size.x, font_size, _number_colour(COLOURS[part]))

	func _get_tooltip(at: Vector2) -> String:
		var rects := _rects()
		for part in rects.size():
			if rects[part].has_point(at):
				return "%s: %s\n%s" % [overview._fill(NAMES[part]), Library.plural(overview.counts[part], "file"), overview._fill(DETAILS[part])]
		return ""
