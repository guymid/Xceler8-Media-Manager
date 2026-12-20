class_name FolderBars
extends Control
## Drawn over the folder tree: the number of files on each row, and between that and the name a thin bar showing what will happen to the files there, in the colours of the
## Overview. Every bar is the same width, however many files there are.

const WIDTH := 88.0
const HEIGHT := 2.0
## Just past "All in source", the longest name.
const LEFT := 94.0
## Between the bar and the longest number.
const GAP := 6.0
const RIGHT := 4.0
const SCROLL_BAR := 14.0
const NUMBER_SIZE := 13
## Enough for a few files among thousands to still be seen.
const SMALLEST := 2.0

## The key of each year or month to its number of files with each Library.Fate.
var counts: Dictionary[String, Array] = {}:
	set(value):
		counts = value
		queue_redraw()

var _tree: Tree


func _init(tree: Tree) -> void:
	_tree = tree
	mouse_filter = MOUSE_FILTER_IGNORE
	clip_contents = true
	set_anchors_preset(PRESET_FULL_RECT)
	# Follows scrolling, folding and rows being added or removed.
	tree.draw.connect(queue_redraw)
	tree.add_child(self)


## Room for four figures.
static func number_width() -> float:
	return ceilf(_width_of("9,999", NUMBER_SIZE))


## The width the tree needs, so that nothing moves when the scroll bar appears.
static func tree_width() -> float:
	return LEFT + WIDTH + GAP + number_width() + RIGHT + SCROLL_BAR


## Longer numbers are made smaller to fit in the same space.
static func number_size(text: String) -> int:
	var font_size := NUMBER_SIZE
	while font_size > 7 and _width_of(text, font_size) > number_width():
		font_size -= 1
	return font_size


static func _width_of(text: String, font_size: int) -> float:
	return UiKit.regular.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x


func _draw() -> void:
	var item := _tree.get_root()
	if item == null or _tree.hide_root:
		return
	# The names are centred in their rows, and the bars stand on the same line as the letters.
	var font := _tree.get_theme_font("font")
	var font_size := _tree.get_theme_font_size("font_size")
	var baseline := (font.get_ascent(font_size) - font.get_descent(font_size)) / 2
	while item:
		var key: String = item.get_metadata(0)
		if counts.has(key):
			var row := _tree.get_item_area_rect(item)
			var at := Vector2(LEFT, roundf(row.get_center().y + baseline) - HEIGHT)
			if at.y > size.y:
				break
			var widths := Overview.heights(counts[key], WIDTH, SMALLEST)
			for part in widths.size():
				if widths[part] > 0.0:
					draw_rect(Rect2(at, Vector2(widths[part], HEIGHT)), Overview.COLOURS[part])
					at.x += widths[part]
			var number := Library.commas(counts[key].reduce(func(sum: int, count: int) -> int: return sum + count, 0))
			var font_size_used := number_size(number)
			var number_left := LEFT + WIDTH + GAP + number_width() - _width_of(number, font_size_used)
			draw_string(UiKit.regular, Vector2(number_left, at.y + HEIGHT), number, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size_used, UiKit.MUTED)
		item = item.get_next_visible()
