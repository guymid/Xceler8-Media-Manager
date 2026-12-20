class_name Viewer
extends ColorRect
## Shows one photo or video nearly full screen, over everything else. Videos start playing straight away.
## Arrows at the sides, and the Left and Right keys, step through the files shown behind it, and the mark
## buttons at the top left mark the file being shown.

const EDGE := 24
## How long the arrows stay after opening, or after the mouse was last near them.
const ARROWS_STAY_MS := 2000
## How close to the side of the picture the mouse must be to bring the arrows back.
const ARROWS_NEAR := 180.0

var _item: MediaItem
## The files that the arrows step through, and where the one shown is among them.
var _items: Array[MediaItem] = []
var _index := 0
var _thumbnails: Thumbnails
var _view: MediaView
var _file_name: Label
var _details: Label
var _close: Button
var _page: VBoxContainer
var _stage: Control
var _message: Label
var _marks: MarkBar
## What will happen to the file, at the top right.
var _state: PanelContainer
var _state_text: Label
var _previous: Arrow
var _next: Arrow
var _arrows_until := 0
var _photo: TextureRect
var _player: VideoPlayer
var _controls: HBoxContainer
var _play: Button
var _slider: HSlider
var _time: Label
## The slider is being moved to follow the video, rather than by the user.
var _following := false


static func open(parent: Control, item: MediaItem, thumbnails: Thumbnails, view: MediaView = null) -> Viewer:
	var viewer := Viewer.new()
	viewer._item = item
	viewer._thumbnails = thumbnails
	viewer._view = view
	if view:
		viewer._items = view.shown_items()
	viewer._index = viewer._items.find(item)
	if viewer._index < 0:
		viewer._items = [item]
		viewer._index = 0
	viewer.color = Color(0.03, 0.035, 0.06, 0.82)
	viewer.set_anchors_preset(PRESET_FULL_RECT)
	parent.add_child(viewer)
	return viewer


func _ready() -> void:
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", UiKit.box(UiKit.PANEL, 16, 14, 12, UiKit.HOVER))
	var edges := UiKit.margin(panel, EDGE, EDGE)
	edges.set_anchors_preset(PRESET_FULL_RECT)
	# Lets clicks beside the panel through to this, which closes it.
	edges.mouse_filter = MOUSE_FILTER_IGNORE
	add_child(edges)
	_page = UiKit.column(10)
	panel.add_child(_page)

	var top := UiKit.row(12)
	_page.add_child(top)
	_file_name = UiKit.label("")
	_file_name.add_theme_font_override("font", UiKit.bold)
	_file_name.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_file_name.size_flags_horizontal = SIZE_EXPAND_FILL
	top.add_child(_file_name)
	_details = UiKit.label("", "MutedLabel")
	top.add_child(_details)
	_close = UiKit.button("", "close")
	_close.tooltip_text = "Close (Esc)"
	_close.pressed.connect(queue_free)
	top.add_child(_close)

	_stage = Control.new()
	_stage.size_flags_vertical = SIZE_EXPAND_FILL
	_stage.clip_contents = true
	_page.add_child(_stage)
	_message = UiKit.label("", "MutedLabel")
	_message.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	_message.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_message.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_message.add_theme_font_size_override("font_size", 17)
	_message.mouse_filter = MOUSE_FILTER_IGNORE
	_stage.add_child(_message)

	if _view:
		_marks = MarkBar.new()
		_marks.view = _view
		_marks.position = Vector2(12, 12)
		_marks.changed.connect(_show_state)
		_stage.add_child(_marks)
		_state = PanelContainer.new()
		_state.set_anchors_and_offsets_preset(PRESET_TOP_RIGHT)
		_state.grow_horizontal = GROW_DIRECTION_BEGIN
		_state.offset_right = -12
		_state.offset_top = 12
		_state.mouse_default_cursor_shape = CURSOR_POINTING_HAND
		_state.tooltip_text = "Click to change: delete, move, keep"
		# The only place to do it for a video, where clicking the picture pauses it.
		_state.gui_input.connect(_cycle_on_click)
		_state_text = UiKit.label("")
		_state_text.add_theme_font_override("font", UiKit.bold)
		_state_text.add_theme_font_size_override("font_size", 17)
		_state_text.add_theme_color_override("font_color", UiKit.BG)
		_state.add_child(_state_text)
		_stage.add_child(_state)
	_previous = Arrow.new()
	_previous.step = -1
	_next = Arrow.new()
	_next.step = 1
	for arrow: Arrow in [_previous, _next]:
		arrow.clicked.connect(_go)
		_stage.add_child(arrow)

	_thumbnails.original_ready.connect(_on_original_ready)
	_arrows_until = Time.get_ticks_msec() + ARROWS_STAY_MS
	_show(_item)


## Replaces whatever is shown with this file.
func _show(item: MediaItem) -> void:
	_item = item
	for old: Node in [_photo, _player, _controls]:
		if old:
			old.queue_free()
	_photo = null
	_player = null
	_controls = null
	_file_name.text = _item.path.get_file()
	_message.text = "Loading…"
	if _item.is_video:
		_add_player()
	else:
		_add_photo()
		_close.grab_focus.call_deferred()
	_message.visible = _photo == null or _photo.texture == null
	if _marks:
		_marks.item = _item
		_marks.queue_redraw()
	_show_state()
	_previous.visible = _index > 0
	_next.visible = _index < _items.size() - 1
	_previous.tooltip_text = "Previous (Left arrow)"
	_next.tooltip_text = "Next (Right arrow)"
	_show_details()


## The same words and colour as on the file's card, twice the size.
func _show_state() -> void:
	if _state == null:
		return
	_state_text.text = _view.state_text(_item)
	# Matches the mark buttons beside it, at twice the size of those on the cards.
	_state.add_theme_stylebox_override("panel", UiKit.box(Overview.COLOURS[_view.state_of(_item)], 14, 16, 12))


## Clicking the photo or what will happen to the file goes on to the next mark, as clicking a card does.
func _cycle_on_click(event: InputEvent) -> void:
	if not (event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT):
		return
	accept_event()
	if not _view.can_mark:
		return
	_view.cycle_mark(_item)
	_marks.queue_redraw()
	_show_state()


func _go(step: int) -> void:
	var to := _index + step
	if to < 0 or to >= _items.size():
		return
	_index = to
	_show(_items[to])


func _show_details() -> void:
	var parts := PackedStringArray()
	if _items.size() > 1:
		parts.append("%d of %d" % [_index + 1, _items.size()])
	if _item.width > 0:
		parts.append("%d × %d" % [_item.width, _item.height])
	parts.append(String.humanize_size(_item.size))
	_details.text = "  ·  ".join(parts)


func _add_photo() -> void:
	_photo = TextureRect.new()
	_photo.set_anchors_preset(PRESET_FULL_RECT)
	_photo.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_photo.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_photo.texture_filter = TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	# The thumbnail stands in until the original has loaded.
	_photo.texture = _thumbnails.get_texture(_item)
	if _view:
		_photo.mouse_default_cursor_shape = CURSOR_POINTING_HAND
		_photo.gui_input.connect(_cycle_on_click)
	_stage.add_child(_photo)
	# Under the message, marks and arrows.
	_stage.move_child(_photo, 0)
	_thumbnails.want_original(_item)


func _on_original_ready(item: MediaItem, image: Image) -> void:
	if item != _item or _photo == null:
		return
	if image:
		_photo.texture = ImageTexture.create_from_image(image)
	_message.text = "This photo can't be shown"
	_message.visible = _photo.texture == null
	_show_details()


func _add_player() -> void:
	_player = VideoPlayer.new()
	_player.ffmpeg = _thumbnails.ffmpeg
	_player.ffprobe = _thumbnails.ffprobe()
	_player.set_anchors_preset(PRESET_FULL_RECT)
	var player := _player
	_player.gui_input.connect(func(event: InputEvent) -> void:
		if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT and player.has_picture():
			player.toggle())
	_stage.add_child(_player)
	_stage.move_child(_player, 0)
	_controls = UiKit.row(14)
	_page.add_child(_controls)
	_play = UiKit.button("", "pause")
	_play.pressed.connect(_player.toggle)
	_play.disabled = true
	_controls.add_child(_play)
	_slider = HSlider.new()
	_slider.step = 0.01
	_slider.editable = false
	_slider.focus_mode = FOCUS_NONE
	_slider.size_flags_horizontal = SIZE_EXPAND_FILL
	_slider.size_flags_vertical = SIZE_SHRINK_CENTER
	_slider.value_changed.connect(func(value: float) -> void:
		if not _following:
			player.jump(value))
	_controls.add_child(_slider)
	_time = UiKit.label("", "MutedLabel")
	_controls.add_child(_time)
	_player.state_changed.connect(_on_player_changed)
	var controls := _controls
	_player.failed.connect(func(reason: String) -> void:
		if player != _player:
			return
		_message.text = reason
		_message.show()
		controls.hide())
	_player.open(_item.path)
	_play.grab_focus.call_deferred()


func _on_player_changed() -> void:
	if _player == null:
		return
	_play.icon = UiKit.icon("pause" if _player.playing else "play")
	_play.tooltip_text = "Pause (Space)" if _player.playing else "Play (Space)"
	if _player.has_picture():
		_message.hide()
		_play.disabled = false
		_slider.editable = _player.duration > 0.0
		if not _play.has_focus():
			_play.grab_focus()


func _process(delta: float) -> void:
	_fade_arrows(delta)
	if _player == null:
		return
	_following = true
	_slider.max_value = maxf(_player.duration, 0.01)
	_slider.value = _player.position_now
	_following = false
	_time.text = "%s / %s" % [_clock(minf(_player.position_now, _player.duration)), _clock(_player.duration)]


## The arrows show for a while after opening, and again whenever the mouse comes near either side of the picture.
func _fade_arrows(delta: float) -> void:
	var mouse := _stage.get_local_mouse_position()
	var inside := mouse.y >= 0 and mouse.y <= _stage.size.y and mouse.x >= 0 and mouse.x <= _stage.size.x
	if inside and (mouse.x < ARROWS_NEAR or mouse.x > _stage.size.x - ARROWS_NEAR):
		_arrows_until = Time.get_ticks_msec() + ARROWS_STAY_MS
	var target := 1.0 if Time.get_ticks_msec() < _arrows_until else 0.0
	for arrow: Arrow in [_previous, _next]:
		arrow.modulate.a = move_toward(arrow.modulate.a, target, delta * 4.0)
		# Hidden arrows let clicks through to the video below.
		arrow.mouse_filter = MOUSE_FILTER_STOP if arrow.modulate.a > 0.05 else MOUSE_FILTER_IGNORE


static func _clock(seconds: float) -> String:
	var whole := floori(seconds)
	@warning_ignore("integer_division")
	var minutes := whole / 60
	if minutes < 60:
		return "%d:%02d" % [minutes, whole % 60]
	@warning_ignore("integer_division")
	return "%d:%02d:%02d" % [minutes / 60, minutes % 60, whole % 60]


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		accept_event()
		queue_free()


## Before the focused button sees them, which would otherwise move the focus.
func _shortcut_input(event: InputEvent) -> void:
	var key := event as InputEventKey
	if key == null or not key.pressed or key.alt_pressed or key.ctrl_pressed or key.shift_pressed or key.meta_pressed:
		return
	if key.keycode == KEY_LEFT or key.keycode == KEY_RIGHT:
		get_viewport().set_input_as_handled()
		_arrows_until = Time.get_ticks_msec() + ARROWS_STAY_MS
		_go(-1 if key.keycode == KEY_LEFT else 1)


func _unhandled_key_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		queue_free()


## A large arrow at one side of the picture, centred top to bottom.
class Arrow extends Control:
	signal clicked(step: int)

	const WIDTH := 72.0
	const HEIGHT := 128.0
	const MARGIN := 14.0

	var step := 1
	var _hovered := false
	var _box := UiKit.box(Color(0.04, 0.045, 0.07, 0.62), 16, 0, 0, Color(1, 1, 1, 0.18))

	func _ready() -> void:
		mouse_default_cursor_shape = CURSOR_POINTING_HAND
		var left := step < 0
		anchor_left = 0.0 if left else 1.0
		anchor_right = anchor_left
		anchor_top = 0.5
		anchor_bottom = 0.5
		offset_left = MARGIN if left else -MARGIN - WIDTH
		offset_right = offset_left + WIDTH
		offset_top = -HEIGHT / 2
		offset_bottom = HEIGHT / 2
		mouse_entered.connect(func() -> void:
			_hovered = true
			queue_redraw())
		mouse_exited.connect(func() -> void:
			_hovered = false
			queue_redraw())

	func _draw() -> void:
		_box.bg_color = Color(0.1, 0.11, 0.16, 0.85) if _hovered else Color(0.04, 0.045, 0.07, 0.62)
		draw_style_box(_box, Rect2(Vector2.ZERO, size))
		var centre := size / 2
		var reach := Vector2(11, 26)
		var tip := centre + Vector2(-reach.x if step < 0 else reach.x, 0)
		var back := centre.x + (reach.x if step < 0 else -reach.x)
		var points := PackedVector2Array([Vector2(back, centre.y - reach.y), tip, Vector2(back, centre.y + reach.y)])
		draw_polyline(points, Color.WHITE, 6.0, true)

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
			accept_event()
			clicked.emit(step)


## The delete, move and keep buttons from the cards, at twice the size, for the file being shown.
class MarkBar extends Control:
	## A mark was changed by clicking.
	signal changed

	const SCALE := 2.0

	var view: MediaView
	var item: MediaItem
	var _box := UiKit.box(Color(0.04, 0.045, 0.07, 0.78), 7 * int(SCALE), 0, 0, Color(1, 1, 1, 0.22))

	func _ready() -> void:
		_box.set_border_width_all(int(SCALE))
		size = Vector2(MediaView.MARKS_WIDTH, MediaView.MARK_SIZE) * SCALE
		mouse_default_cursor_shape = CURSOR_POINTING_HAND

	func _button(mark: int) -> Rect2:
		var side := MediaView.MARK_SIZE * SCALE
		return Rect2(Vector2(mark * (side + MediaView.MARK_GAP * SCALE), 0), Vector2(side, side))

	func _mark_at(at: Vector2) -> int:
		for mark: int in MediaView.Mark.values():
			if _button(mark).grow(MediaView.MARK_GAP * SCALE / 2).has_point(at):
				return mark
		return -1

	func _draw() -> void:
		if item == null:
			return
		# Faded while something is running, when the marks can't be changed.
		var alpha := 1.0 if view.can_mark else 0.5
		for mark: MediaView.Mark in MediaView.Mark.values():
			var on := MediaView.is_marked(item, mark)
			var colour := MediaView.MARK_COLOURS[mark] if on else Color(0.55, 0.57, 0.64)
			_box.border_color = MediaView.MARK_COLOURS[mark] if on else Color(1, 1, 1, 0.22)
			var button := _button(mark)
			draw_style_box(_box.duplicate(), button)
			draw_texture_rect(UiKit.icon(MediaView.MARK_ICONS[mark]), button.grow(-4 * SCALE), false, Color(colour, alpha))

	func _get_tooltip(at: Vector2) -> String:
		var mark := _mark_at(at)
		return view.mark_tooltip(item, mark) if item and view.can_mark and mark >= 0 else ""

	func _gui_input(event: InputEvent) -> void:
		if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
			accept_event()
			var mark := _mark_at(event.position)
			if item and view.can_mark and mark >= 0:
				view.click_mark(item, mark)
				queue_redraw()
				changed.emit()
