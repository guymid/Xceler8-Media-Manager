class_name Modal
extends ColorRect
## A dimmed overlay holding one dialog. Create it, add content, then `await modal.ask(...)`.

signal closed(choice: int)

var content: VBoxContainer
## In the order given to ask().
var buttons_shown: Array[Button] = []


static func create(parent: Control, title: String, width := 500.0) -> Modal:
	var modal := Modal.new()
	modal.color = Color(0.03, 0.035, 0.06, 0.72)
	modal.set_anchors_preset(PRESET_FULL_RECT)
	var centre := CenterContainer.new()
	centre.set_anchors_preset(PRESET_FULL_RECT)
	modal.add_child(centre)
	var panel := PanelContainer.new()
	var style := UiKit.box(UiKit.PANEL, 16, 28, 24, UiKit.HOVER)
	style.shadow_color = Color(0, 0, 0, 0.45)
	style.shadow_size = 28
	panel.add_theme_stylebox_override("panel", style)
	panel.custom_minimum_size.x = width
	centre.add_child(panel)
	modal.content = UiKit.column(16)
	panel.add_child(modal.content)
	modal.content.add_child(UiKit.label(title, "TitleLabel"))
	parent.add_child(modal)
	modal.modulate.a = 0.0
	modal.create_tween().tween_property(modal, "modulate:a", 1.0, 0.12)
	return modal


func add_text(text: String, muted := false) -> void:
	var label := UiKit.label(text, "MutedLabel" if muted else "")
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.custom_minimum_size.x = 440
	content.add_child(label)


func add_warning(text: String) -> void:
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", UiKit.box(Color(UiKit.WARNING, 0.12), 10, 14, 10, Color(UiKit.WARNING, 0.5)))
	var label := UiKit.label(text)
	label.add_theme_color_override("font_color", UiKit.WARNING)
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.custom_minimum_size.x = 410
	panel.add_child(label)
	content.add_child(panel)


func add_list(lines: Array[String]) -> void:
	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size.y = minf(220, 40 * lines.size() + 8)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	var shown := lines.slice(0, 200)
	if lines.size() > shown.size():
		shown.append("…and %s more" % Library.commas(lines.size() - shown.size()))
	var label := UiKit.label("\n".join(shown), "MutedLabel")
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.size_flags_horizontal = SIZE_EXPAND_FILL
	scroll.add_child(label)
	content.add_child(scroll)


## buttons are [text, variation] pairs. The first is the safe choice: it takes focus, and Escape picks it.
func ask(buttons: Array) -> int:
	var buttons_row := UiKit.row()
	buttons_row.alignment = BoxContainer.ALIGNMENT_END
	for i in buttons.size():
		var button := UiKit.button(buttons[i][0], "", buttons[i][1])
		button.pressed.connect(func() -> void: closed.emit(i))
		buttons_row.add_child(button)
		buttons_shown.append(button)
		if i == 0:
			button.grab_focus.call_deferred()
	content.add_child(buttons_row)
	var choice: int = await closed
	queue_free()
	return choice


func _unhandled_key_input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		get_viewport().set_input_as_handled()
		closed.emit(0)
