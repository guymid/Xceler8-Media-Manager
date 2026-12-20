class_name MediaView
extends Control
## Scrollable thumbnail cards in titled sections. Draws only what is visible, so large libraries stay quick.
## Must be the child of a ScrollContainer.

signal selection_changed
## The magnifying glass on a photo or the play button on a video was clicked, or the card was double-clicked.
signal view_requested(item: MediaItem)
signal menu_requested(item: MediaItem)
signal keep_toggled(item: MediaItem)
## The pointer moved onto another card, or off the cards. Not when the cards are replaced.
signal hover_changed

const GAP := 14.0
const PAD := 20.0
const HEADER := 50.0
const SECTION_GAP := 22.0
const INSET := 8.0
## The buttons at the top left of each picture. Each shows whether something is true of the file, and makes it so when clicked.
enum Mark { DELETE, MOVE, KEEP }
const MARK_ICONS: Array[String] = ["trash", "move", "home"]
## The same as the Overview's colours for marked for deletion, to copy and kept locally.
const MARK_COLOURS: Array[Color] = [UiKit.MARKED, UiKit.TO_COPY, UiKit.KEEP]
## Why the analysis marked a file for deletion, and so why the file it kept was chosen, by MediaItem.Reason.
const LOST_BY := {
	MediaItem.Reason.LESS_EYE_CONTACT: "less eye contact",
	MediaItem.Reason.SMALLER: "smaller",
	MediaItem.Reason.LOWER_RESOLUTION: "lower resolution",
	MediaItem.Reason.OLDER: "older",
	MediaItem.Reason.OLDER_COPY: "older copy",
}
const WON_BY := {
	MediaItem.Reason.LESS_EYE_CONTACT: "most eye contact",
	MediaItem.Reason.SMALLER: "largest",
	MediaItem.Reason.LOWER_RESOLUTION: "highest resolution",
	MediaItem.Reason.OLDER: "newest",
}
const MARK_SIZE := 26.0
const MARK_GAP := 4.0
const MARKS_WIDTH := MARK_SIZE * 3 + MARK_GAP * 2
## The longest gap between the clicks of a double-click on a card. Windows allows 500 ms unless changed.
const DOUBLE_CLICK_MS := 300


class Section:
	var title := ""
	var subtitle := ""
	var items: Array[MediaItem] = []
	var duplicates: Library.DuplicateSet
	var top := 0.0
	var height := 0.0
	## Space for the title, if there is one.
	var header := 0.0


var thumbnails: Thumbnails:
	set(value):
		thumbnails = value
		thumbnails.thumbnail_ready.connect(func(_item: MediaItem) -> void: queue_redraw())
var card_size := 190.0:
	set(value):
		card_size = value
		_relayout()

var _sections: Array[Section] = []
## Larger cards that show more about the file, for comparing duplicates.
var _detailed := false
var server_place := ""
## Library.destination_for(), giving the month folder a file will be moved to.
var destination_of: Callable
## Off while something is running, which has already decided what to do with each file.
var can_mark := true
## The files in similar sets where nothing has been chosen yet, each with its set, from Library.undecided_items().
var undecided: Dictionary[MediaItem, Library.DuplicateSet] = {}
var _columns := 1
var _card := Vector2.ONE
var _hovered: MediaItem
## The marks of the file last clicked, from before the click, so the second half of a double-click can put them back.
var _before_click := {}
var _scroll: ScrollContainer
var _card_box := UiKit.box(UiKit.PANEL, 12)
var _picture_box := UiKit.box(UiKit.BG, 8)
var _overlay_box := UiKit.box(Color(0, 0, 0, 0.62), 7)
var _state_box := UiKit.box(Color.WHITE, 7)
var _mark_box := UiKit.box(Color(0.04, 0.045, 0.07, 0.78), 7, 0, 0, Color(1, 1, 1, 0.22))
var _warning_box := UiKit.box(UiKit.WARNING, 7)


func _ready() -> void:
	_scroll = get_parent()
	_scroll.get_v_scroll_bar().value_changed.connect(func(_value: float) -> void:
		_hovered = null
		queue_redraw())
	size_flags_horizontal = SIZE_EXPAND_FILL
	resized.connect(_relayout)
	_scroll.resized.connect(queue_redraw)
	mouse_exited.connect(func() -> void: _set_hovered(null))


func show_sections(sections: Array[Section], detailed: bool, keep_scroll := false) -> void:
	_sections = sections
	_detailed = detailed
	_hovered = null
	_relayout()
	if not keep_scroll:
		_scroll.scroll_vertical = 0


func _relayout() -> void:
	var available := maxf(size.x - PAD * 2, 60.0)
	_columns = maxi(1, floori((available + GAP) / (card_size + GAP)))
	# Cards stretch to fill the row.
	var width := (available - GAP * (_columns - 1)) / _columns
	_card = Vector2(width, width * 0.78 + (74.0 if _detailed else 42.0))
	var y := PAD * 0.5
	for section in _sections:
		section.top = y
		var rows := ceili(section.items.size() / float(_columns))
		section.header = HEADER if section.title != "" else 0.0
		section.height = section.header + rows * (_card.y + GAP)
		y += section.height + SECTION_GAP
	if not is_equal_approx(custom_minimum_size.y, y):
		custom_minimum_size.y = y
	queue_redraw()


func _card_rect(section: Section, index: int) -> Rect2:
	@warning_ignore("integer_division")
	var cell := Vector2(index % _columns, index / _columns)
	return Rect2(cell * (_card + Vector2(GAP, GAP)) + Vector2(PAD, section.top + section.header), _card)


func _text(font: Font, at: Vector2, text: String, width: float, font_size: int, colour: Color) -> void:
	draw_string(font, at, text, HORIZONTAL_ALIGNMENT_LEFT, width, font_size, colour)


func _width(font: Font, text: String, font_size: int) -> float:
	return font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x


func _draw() -> void:
	if thumbnails == null or _scroll == null:
		return
	var top := float(_scroll.scroll_vertical)
	var bottom := top + _scroll.size.y
	var missing: Array[MediaItem] = []
	for section in _sections:
		if section.top + section.height < top:
			continue
		if section.top > bottom:
			break
		var title_width := _width(UiKit.bold, section.title, 17)
		_text(UiKit.bold, Vector2(PAD, section.top + 30), section.title, -1, 17, UiKit.TEXT)
		_text(UiKit.regular, Vector2(PAD + title_width + 12, section.top + 30), section.subtitle, maxf(1, size.x - PAD * 2 - title_width - 12), 13, UiKit.MUTED)
		var row_height := _card.y + GAP
		var first := maxi(0, floori((top - section.top - section.header) / row_height)) * _columns
		var last := mini(section.items.size(), (floori((bottom - section.top - section.header) / row_height) + 1) * _columns)
		for i in range(first, last):
			if not _draw_card(section, section.items[i], _card_rect(section, i)):
				missing.append(section.items[i])
	thumbnails.want(missing)


func _picture_rect(card: Rect2) -> Rect2:
	return Rect2(card.position + Vector2(INSET, INSET), Vector2(card.size.x - INSET * 2, card.size.x * 0.78 - INSET))


## The button that shows the file on its own: a magnifying glass on photos, and the play button with the length on videos.
func _view_rect(item: MediaItem, picture: Rect2) -> Rect2:
	if item.is_video:
		return _length_badge(item, picture)
	return Rect2(picture.end - Vector2(MARK_SIZE + 6, MARK_SIZE + 6), Vector2(MARK_SIZE, MARK_SIZE))


## At the bottom right, or above the date on large cards. Smaller on small cards, to leave
## room for the mark buttons and what will happen to the file above.
func _length_badge(item: MediaItem, picture: Rect2) -> Rect2:
	var length := _duration_text(item.duration)
	var length_width := _width(UiKit.regular, length, 24) + 10.0 if length != "" else 0.0
	var full := Vector2(length_width + 52, 44)
	var corner := picture.end - Vector2(6, 34 if _detailed else 6)
	var state: Dictionary = _state_badge(item, picture)
	var top := maxf(picture.position.y + 8 + MARK_SIZE, state.rect.end.y if state else 0.0)
	var room := Vector2(corner.x - picture.position.x - 6, corner.y - top - 6)
	var shrink := minf(1.0, minf(room.x / full.x, room.y / full.y))
	full *= shrink
	return Rect2(corner - full, full)


func _mark_rect(mark: Mark, picture: Rect2) -> Rect2:
	return Rect2(picture.position + Vector2(8 + mark * (MARK_SIZE + MARK_GAP), 8), Vector2(MARK_SIZE, MARK_SIZE))


## The button at this position on the file's card, or -1.
func _mark_at(item: MediaItem, at: Vector2) -> int:
	var picture := _picture_rect(_rect_of(item))
	for mark: Mark in Mark.values():
		if _mark_rect(mark, picture).grow(MARK_GAP / 2).has_point(at):
			return mark
	return -1


static func is_marked(item: MediaItem, mark: Mark) -> bool:
	match mark:
		Mark.DELETE: return item.checked
		Mark.KEEP: return item.keep_local
	return Library.will_move(item)


## Moving is what happens to a file that is neither to be deleted nor kept, unless it is already on the destination.
func click_mark(item: MediaItem, mark: int) -> void:
	if mark == Mark.KEEP:
		keep_toggled.emit(item)
		return
	if mark == Mark.MOVE and (item.server_copy != "" or Library.will_move(item)):
		return
	var checking := mark == Mark.DELETE and not item.checked
	if item.keep_local:
		keep_toggled.emit(item)
	item.checked = checking
	item.marked_by_hand = checking
	selection_changed.emit()
	queue_redraw()


## The mark after the file's current one, going round delete, move and keep. Files already on the destination can't be moved,
## so they skip it.
static func next_mark(item: MediaItem) -> Mark:
	if item.keep_local:
		return Mark.DELETE
	if item.checked:
		return Mark.KEEP if item.server_copy != "" else Mark.MOVE
	# Moving, or else left on the destination by hand.
	return Mark.KEEP if Library.will_move(item) else Mark.DELETE


## Goes on to the file's next mark, as clicking its card does.
func cycle_mark(item: MediaItem) -> void:
	click_mark(item, next_mark(item))


func _restore_marks(before: Dictionary) -> void:
	var item: MediaItem = before.item
	if item.keep_local != before.keep_local:
		keep_toggled.emit(item)
	item.checked = before.checked
	item.marked_by_hand = before.by_hand
	item.reason = before.reason
	selection_changed.emit()
	queue_redraw()


func mark_tooltip(item: MediaItem, mark: int) -> String:
	match mark:
		Mark.DELETE:
			return "Marked for deletion, so it won't be moved.\nClick to undo." if item.checked else "Mark for deletion"
		Mark.MOVE:
			if item.server_copy != "":
				return "Already on %s, so it won't be moved" % server_place
			return "Will be moved to %s" % server_place if Library.will_move(item) else "Move to %s instead" % server_place
		Mark.KEEP:
			return "Kept locally, so it won't be moved to %s or deleted.\nClick to undo." % server_place if item.keep_local else "Keep locally: don't move this to %s, and don't delete it.\nLasts until the next scan." % server_place
	return ""


## Every file shown, in the order they appear.
func shown_items() -> Array[MediaItem]:
	var items: Array[MediaItem] = []
	for section in _sections:
		for item in section.items:
			if not items.has(item):
				items.append(item)
	return items


func _rect_of(item: MediaItem) -> Rect2:
	for section in _sections:
		var index := section.items.find(item)
		if index >= 0:
			return _card_rect(section, index)
	return Rect2()


## What will happen to the file, decided in the same order as Library.month_fates(), so it matches the Overview.
func state_of(item: MediaItem) -> Library.Fate:
	if item.keep_local:
		return Library.Fate.KEPT
	if item.server_copy != "":
		return Library.Fate.ON_SERVER
	if item.checked:
		return Library.Fate.SELECTED
	if undecided.has(item):
		return Library.Fate.UNDECIDED
	return Library.Fate.TO_COPY


## What will happen to the file, in words. The short form is for cards too small for the full one. With folder, a file to be
## moved names the folder it will go to, for hovering over the label.
func state_text(item: MediaItem, short := false, folder := false) -> String:
	match state_of(item):
		Library.Fate.KEPT:
			return "Kept locally" if short else "You marked this to be kept locally"
		Library.Fate.ON_SERVER:
			# Only the user unmarks these.
			if not item.checked:
				return "Already there" if short else "Already on %s, and you chose to leave it here" % server_place
			return "Duplicate" if short else "To be deleted locally (duplicate of file in %s)" % server_place
		Library.Fate.SELECTED:
			if short:
				return "To delete"
			# "You marked" only when the user did: the analysis marks files too.
			if item.marked_by_hand:
				return "You marked this to be deleted"
			return "Marked for deletion" + (" (%s)" % LOST_BY[item.reason] if LOST_BY.has(item.reason) else "")
		Library.Fate.UNDECIDED:
			if short:
				return "Choose"
			var reason := "the automatic choice was undone" if undecided[item].chosen else "the analysis was stopped before choosing"
			return "Choose to move, keep locally or delete (%s)" % reason
	if short:
		return "To move"
	var text := "To be moved to %s" % server_place
	if folder and destination_of.is_valid():
		# The year and month folders, as the rest is the same for every file.
		var parts := (destination_of.call(item) as String).replace("\\", "/").split("/", false)
		text = "To be moved to %s on %s" % ["/".join(parts.slice(-2)), server_place]
	if item.is_chosen():
		var why := item.chosen_reason()
		text += " (newest copy)" if why == MediaItem.Reason.OLDER_COPY else " (best of %d: %s)" % [item.chosen_over.size() + 1, WON_BY[why]]
	return text


## The outline of the card, in the colour the Overview uses for what will happen to the file.
func _outline(item: MediaItem) -> Color:
	return Overview.COLOURS[state_of(item)]


## What will happen to the file, at the top right of its picture: on the line of the mark buttons where either form fits, so
## every card's badge sits at the same height, or else just below them. The short form is used where the full one doesn't fit
## on that line, and nothing where neither fits on either line.
## Returns {"rect": Rect2, "text": String}, or {} for nothing.
func _state_badge(item: MediaItem, picture: Rect2) -> Dictionary:
	var right := picture.end.x - 8
	for line in 2:
		var left := picture.position.x + 8 + (MARKS_WIDTH + 8.0 if line == 0 else 0.0)
		for text in [state_text(item), state_text(item, true)]:
			var width := _width(UiKit.bold, text, 12) + 16
			if right - width >= left:
				return {"rect": Rect2(right - width, picture.position.y + 9 + line * (MARK_SIZE + 6), width, 24), "text": text}
	return {}


## Returns false if the thumbnail still needs loading.
func _draw_card(section: Section, item: MediaItem, rect: Rect2) -> bool:
	var hovered := item == _hovered
	_card_box.bg_color = UiKit.RAISED if hovered else UiKit.PANEL
	var outline := _outline(item)
	_card_box.set_border_width_all(2 if outline.a > 0.0 else 1)
	_card_box.border_color = outline if outline.a > 0.0 else (UiKit.ACCENT if hovered else UiKit.LINE)
	draw_style_box(_card_box.duplicate(), rect)

	var picture := _picture_rect(rect)
	var texture := thumbnails.get_texture(item)
	var failed := thumbnails.has_failed(item)
	if texture:
		_draw_picture(texture, picture, 0.5 if item.checked else 1.0)
	else:
		draw_style_box(_picture_box, picture)
		if failed:
			var kind := UiKit.icon("video" if item.is_video else "image")
			draw_texture_rect(kind, Rect2(picture.get_center() - Vector2(16, 24), Vector2(32, 32)), false, UiKit.MUTED)
			draw_string(UiKit.regular, Vector2(picture.position.x, picture.get_center().y + 26), "No preview", HORIZONTAL_ALIGNMENT_CENTER, picture.size.x, 12, UiKit.MUTED)

	if item.is_video:
		var length := _duration_text(item.duration)
		var badge := _length_badge(item, picture)
		_mark_box.border_color = Color(1, 1, 1, 0.22)
		draw_style_box(_mark_box.duplicate(), badge)
		var unit := badge.size.y / 44
		draw_texture_rect(UiKit.icon("play"), Rect2(badge.position + Vector2(12, 8) * unit, Vector2(28, 28) * unit), false, Color.WHITE)
		_text(UiKit.regular, badge.position + Vector2(46, 31) * unit, length, -1, floori(24 * unit), Color.WHITE)
	else:
		var zoom := _view_rect(item, picture)
		_mark_box.border_color = Color(1, 1, 1, 0.22)
		draw_style_box(_mark_box.duplicate(), zoom)
		draw_texture_rect(UiKit.icon("zoom"), zoom.grow(-4), false, Color.WHITE)

	for mark: Mark in Mark.values():
		var button := _mark_rect(mark, picture)
		var on := is_marked(item, mark)
		_mark_box.border_color = MARK_COLOURS[mark] if on else Color(1, 1, 1, 0.22)
		draw_style_box(_mark_box.duplicate(), button)
		draw_texture_rect(UiKit.icon(MARK_ICONS[mark]), button.grow(-4), false, MARK_COLOURS[mark] if on else Color(0.55, 0.57, 0.64))

	var state := _state_badge(item, picture)
	if state:
		_state_box.bg_color = Overview.COLOURS[state_of(item)]
		draw_style_box(_state_box.duplicate(), state.rect)
		_text(UiKit.bold, state.rect.position + Vector2(8, 17), state.text, -1, 12, UiKit.BG)

	var left := rect.position.x + INSET + 4
	var text_width := rect.size.x - INSET * 2 - 8
	var y := picture.end.y + 20
	_text(UiKit.regular, Vector2(left, y), _fit(item.path.get_file(), text_width, 13), -1, 13, UiKit.TEXT)
	if not _detailed:
		return texture != null or failed

	var dimensions := "%d × %d  ·  " % [item.width, item.height] if item.width > 0 else ""
	_text(UiKit.regular, Vector2(left, y + 18), dimensions + String.humanize_size(item.size), text_width, 12, UiKit.MUTED)
	if item.people > 0:
		_overlay_text(item.looking_text(), Vector2(picture.position.x + 6, picture.end.y - 54), picture.size.x - 12)
	_text(UiKit.regular, Vector2(left, y + 35), _fit(_folder_of(item), text_width, 12), -1, 12, UiKit.MUTED)
	var created := "Created " + pretty_date(item.created)
	_overlay_text(created, Vector2(picture.position.x + 6, picture.end.y - 28), (picture.end.x if item.is_video else _view_rect(item, picture).position.x) - picture.position.x - 12)

	if section.duplicates and Library.is_better_than_kept(item, section.duplicates):
		var width := _width(UiKit.bold, "Higher quality", 12) + 16
		# Below what will happen to the file.
		var badge := Rect2(Vector2(picture.end.x - width - 8, (state.rect.end.y + 6) if state else picture.position.y + 9), Vector2(width, 24))
		draw_style_box(_warning_box, badge)
		_text(UiKit.bold, badge.position + Vector2(8, 17), "Higher quality", -1, 12, UiKit.BG)
	return texture != null or failed


func _overlay_text(text: String, at: Vector2, width: float) -> void:
	var fitted := _fit(text, width - 16, 12)
	draw_style_box(_overlay_box, Rect2(at, Vector2(_width(UiKit.regular, fitted, 12) + 16, 22)))
	_text(UiKit.regular, at + Vector2(8, 16), fitted, -1, 12, Color.WHITE)


## The folder inside the source, which is what tells copies apart.
func _folder_of(item: MediaItem) -> String:
	var folder := item.path.get_base_dir().replace("\\", "/")
	var parts := folder.split("/")
	return "in " + "/".join(parts.slice(-2)) if parts.size() > 1 else folder


## Shows the whole picture, with the card showing around it when it isn't the same shape as the area.
func _draw_picture(texture: Texture2D, area: Rect2, alpha: float) -> void:
	var source := texture.get_size()
	var fitted := source * minf(area.size.x / source.x, area.size.y / source.y)
	var rect := Rect2(area.get_center() - fitted * 0.5, fitted)
	var radius := minf(8.0, minf(rect.size.x, rect.size.y) * 0.45)
	var inner := rect.grow(-radius)
	var corners: Array[Vector2] = [inner.end, Vector2(inner.position.x, inner.end.y), inner.position, Vector2(inner.end.x, inner.position.y)]
	var points := PackedVector2Array()
	var uvs := PackedVector2Array()
	for corner in 4:
		for step in 6:
			var point := corners[corner] + Vector2.from_angle((corner + step / 5.0) * PI / 2) * radius
			points.append(point)
			uvs.append((point - rect.position) / rect.size)
	draw_colored_polygon(points, Color(1, 1, 1, alpha), uvs, texture)


func _fit(text: String, width: float, font_size: int) -> String:
	if _width(UiKit.regular, text, font_size) <= width:
		return text
	while text.length() > 1 and _width(UiKit.regular, text + "…", font_size) > width:
		text = text.left(-1)
	return text + "…"


static func _duration_text(seconds: float) -> String:
	if seconds <= 0:
		return ""
	var whole := maxi(1, roundi(seconds))
	@warning_ignore("integer_division")
	var minutes := whole / 60
	if minutes < 60:
		return "%d:%02d" % [minutes, whole % 60]
	@warning_ignore("integer_division")
	return "%d:%02d:%02d" % [minutes / 60, minutes % 60, whole % 60]


static func pretty_date(stamp: String) -> String:
	return "%d %s %s, %s" % [int(stamp.substr(8, 2)), Library.MONTHS[int(stamp.substr(5, 2)) - 1], stamp.substr(0, 4), stamp.substr(11, 5)]


func _item_at(at: Vector2) -> MediaItem:
	for section in _sections:
		if at.y < section.top or at.y > section.top + section.height:
			continue
		var local := at - Vector2(PAD, section.top + section.header)
		if local.x < 0 or local.y < 0:
			return null
		var cell := Vector2i(local / (_card + Vector2(GAP, GAP)))
		var index := cell.y * _columns + cell.x
		if cell.x < _columns and index < section.items.size() and _card_rect(section, index).has_point(at):
			return section.items[index]
	return null


func _set_hovered(item: MediaItem) -> void:
	if item == _hovered:
		return
	_hovered = item
	mouse_default_cursor_shape = CURSOR_POINTING_HAND if item else CURSOR_ARROW
	queue_redraw()
	hover_changed.emit()


func _get_tooltip(at: Vector2) -> String:
	var item := _item_at(at)
	if item == null:
		return ""
	if _view_rect(item, _picture_rect(_rect_of(item))).grow(MARK_GAP / 2).has_point(at):
		return "Play this video" if item.is_video else "View this photo"
	var mark := _mark_at(item, at)
	if can_mark and mark >= 0:
		return mark_tooltip(item, mark)
	var state := _state_badge(item, _picture_rect(_rect_of(item)))
	if state and state.rect.has_point(at):
		return state_text(item, false, true)
	var text := item.path + "\n" + String.humanize_size(item.size)
	if item.server_copy != "":
		text += "\nAlready on %s: " % server_place + item.server_copy
	if item.checked and item.server_copy == "":
		text += "\nMarked for deletion, so it won't be moved"
	if item.people > 0:
		text += "\n" + item.looking_text()
	if item.taken != "":
		text += "\nTaken " + pretty_date(item.taken)
	return text + "\nCreated %s\nModified %s" % [pretty_date(item.created), pretty_date(item.modified)]


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		_set_hovered(_item_at(event.position))
	elif event is InputEventMouseButton and event.pressed:
		var item := _item_at(event.position)
		if item == null:
			return
		if event.button_index == MOUSE_BUTTON_LEFT:
			# Only a click on the rest of the card can be put back by the second half of a double-click.
			var before := _before_click
			_before_click = {}
			if _view_rect(item, _picture_rect(_rect_of(item))).grow(MARK_GAP / 2).has_point(event.position):
				view_requested.emit(item)
				accept_event()
				return
			var mark := _mark_at(item, event.position)
			if mark >= 0:
				if can_mark:
					click_mark(item, mark)
				accept_event()
				return
			# Clicking anywhere else goes on to the next mark. A double-click shows it magnified, leaving the mark as it was.
			# Windows' double-click time is slow enough to catch two separate clicks, so this uses its own.
			if before.get("item") == item and Time.get_ticks_msec() - before.time <= DOUBLE_CLICK_MS:
				if before.marked:
					_restore_marks(before)
				view_requested.emit(item)
			else:
				_before_click = {"item": item, "time": Time.get_ticks_msec(), "marked": can_mark, "checked": item.checked,
						"keep_local": item.keep_local, "by_hand": item.marked_by_hand, "reason": item.reason}
				if can_mark:
					cycle_mark(item)
			accept_event()
		elif event.button_index == MOUSE_BUTTON_RIGHT:
			menu_requested.emit(item)
			accept_event()
