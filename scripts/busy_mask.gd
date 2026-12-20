class_name BusyMask
extends ColorRect
## Dims the window and blocks clicks while something runs, saying what it is, with progress and a Cancel button.

signal cancel_pressed

var _title: Label
var _text: Label
var _status: Label
var _progress: ProgressBar
var _time_left: Label
var _cancel: Button
var _closed_on_frame := -1


func _init() -> void:
	color = Color(0.03, 0.035, 0.06, 0.72)
	set_anchors_preset(PRESET_FULL_RECT)
	visible = false
	var centre := CenterContainer.new()
	centre.set_anchors_preset(PRESET_FULL_RECT)
	add_child(centre)
	var panel := PanelContainer.new()
	var style := UiKit.box(UiKit.PANEL, 16, 28, 24, UiKit.HOVER)
	style.shadow_color = Color(0, 0, 0, 0.45)
	style.shadow_size = 28
	panel.add_theme_stylebox_override("panel", style)
	panel.custom_minimum_size.x = 560
	centre.add_child(panel)
	var content := UiKit.column(16)
	panel.add_child(content)
	_title = UiKit.label("", "TitleLabel")
	content.add_child(_title)
	_text = UiKit.label("")
	_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_text.custom_minimum_size.x = 500
	content.add_child(_text)
	_progress = ProgressBar.new()
	_progress.max_value = 1.0
	_progress.step = 0.0
	_progress.show_percentage = false
	_progress.custom_minimum_size.y = 8
	content.add_child(_progress)
	var details := UiKit.row()
	content.add_child(details)
	_status = UiKit.label("", "MutedLabel")
	_status.size_flags_horizontal = SIZE_EXPAND_FILL
	_status.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	details.add_child(_status)
	_time_left = UiKit.label("", "MutedLabel")
	details.add_child(_time_left)
	_cancel = UiKit.button("Cancel")
	_cancel.size_flags_horizontal = SIZE_SHRINK_END
	_cancel.pressed.connect(func() -> void: cancel_pressed.emit())
	content.add_child(_cancel)


func open(title: String, text: String) -> void:
	_title.text = title
	_text.text = text
	_status.text = ""
	_time_left.text = ""
	_progress.indeterminate = true
	_cancel.disabled = false
	# One step following straight on from another shouldn't flicker.
	modulate.a = 1.0 if visible or _closed_on_frame == Engine.get_process_frames() else 0.0
	visible = true
	create_tween().tween_property(self, "modulate:a", 1.0, 0.12)


func close() -> void:
	visible = false
	_closed_on_frame = Engine.get_process_frames()


func show_progress(status: String, time_left: String, fraction: float) -> void:
	_status.text = status
	_time_left.text = time_left
	_progress.indeterminate = fraction < 0.0
	if fraction >= 0.0:
		_progress.value = fraction


func show_stopping(status: String) -> void:
	_status.text = status
	_time_left.text = ""
	_cancel.disabled = true
