class_name UiKit
extends RefCounted
## Colours, theme and small builders shared by the interface.

const BG := Color("12141c")
const PANEL := Color("1a1d28")
const RAISED := Color("242837")
const HOVER := Color("2f3447")
const LINE := Color("2c3143")
const TEXT := Color("eef0f7")
const MUTED := Color("9aa1b8")
const ACCENT := Color("7c6cff")
const ACCENT_HOVER := Color("9184ff")
const DANGER := Color("d9465f")
const DANGER_HOVER := Color("e8607a")
const WARNING := Color("f2b84b")
const GOOD := Color("4fd1a5")
## Kept locally.
const KEEP := Color("f3e58a")
## What happens to each file, as the Overview shows it. Cards and their buttons use the same colours.
const DELETED := Color("8e1b2b")
const ON_SERVER := Color("e5484d")
const MARKED := Color("ff8282")
const UNDECIDED := Color("9db8ff")
const TO_COPY := Color("74d3a4")
const MOVED := Color("2f9e6b")

static var regular: SystemFont
static var bold: SystemFont
## Custom drawing does not hold on to textures, so they must be kept here.
static var _icons: Dictionary[String, Texture2D] = {}


static func icon(icon_name: String) -> Texture2D:
	if not _icons.has(icon_name):
		_icons[icon_name] = load("res://icons/%s.svg" % icon_name)
	return _icons[icon_name]


static func box(colour: Color, radius := 10, margin_x := 0.0, margin_y := 0.0, border := Color.TRANSPARENT) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = colour
	style.set_corner_radius_all(radius)
	style.content_margin_left = margin_x
	style.content_margin_right = margin_x
	style.content_margin_top = margin_y
	style.content_margin_bottom = margin_y
	if border.a > 0:
		style.set_border_width_all(1)
		style.border_color = border
	return style


static func _style_button(theme: Theme, type: String, normal: Color, hover: Color, text: Color, border := Color.TRANSPARENT) -> void:
	if type != "Button":
		theme.set_type_variation(type, "Button")
	theme.set_stylebox("normal", type, box(normal, 10, 16, 9, border))
	theme.set_stylebox("hover", type, box(hover, 10, 16, 9, border))
	theme.set_stylebox("pressed", type, box(hover.darkened(0.15), 10, 16, 9, border))
	theme.set_stylebox("disabled", type, box(Color(normal, normal.a * 0.4), 10, 16, 9, Color(border, border.a * 0.5)))
	for state: String in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color",
			"icon_normal_color", "icon_hover_color", "icon_pressed_color", "icon_focus_color"]:
		theme.set_color(state, type, text)
	theme.set_color("font_disabled_color", type, Color(text, 0.35))
	theme.set_color("icon_disabled_color", type, Color(text, 0.35))


static func make_theme() -> Theme:
	regular = SystemFont.new()
	regular.font_names = ["Segoe UI Variable Text", "Segoe UI", "sans-serif"]
	bold = SystemFont.new()
	bold.font_names = regular.font_names
	bold.font_weight = 600
	var theme := Theme.new()
	theme.default_font = regular
	theme.default_font_size = 15
	_style_button(theme, "Button", RAISED, HOVER, TEXT, LINE)
	_style_button(theme, "AccentButton", ACCENT, ACCENT_HOVER, Color.WHITE)
	_style_button(theme, "DangerButton", DANGER, DANGER_HOVER, Color.WHITE)
	_style_button(theme, "GhostButton", Color.TRANSPARENT, RAISED, MUTED)
	_style_button(theme, "OutlineButton", Color.TRANSPARENT, RAISED, MUTED, Color(MUTED, 0.4))
	var focus := box(Color.TRANSPARENT, 10)
	focus.draw_center = false
	focus.set_border_width_all(2)
	focus.border_color = Color(ACCENT_HOVER, 0.8)
	theme.set_stylebox("focus", "Button", focus)
	theme.set_constant("h_separation", "Button", 8)
	theme.set_constant("icon_max_width", "Button", 18)

	theme.set_color("font_color", "Label", TEXT)
	theme.set_type_variation("MutedLabel", "Label")
	theme.set_color("font_color", "MutedLabel", MUTED)
	theme.set_font_size("font_size", "MutedLabel", 13)
	theme.set_type_variation("TitleLabel", "Label")
	theme.set_font("font", "TitleLabel", bold)
	theme.set_font_size("font_size", "TitleLabel", 22)

	theme.set_stylebox("panel", "PanelContainer", box(PANEL, 14, 0, 0, LINE))

	theme.set_stylebox("panel", "Tree", StyleBoxEmpty.new())
	theme.set_stylebox("focus", "Tree", StyleBoxEmpty.new())
	theme.set_stylebox("cursor", "Tree", StyleBoxEmpty.new())
	theme.set_stylebox("cursor_unfocused", "Tree", StyleBoxEmpty.new())
	theme.set_stylebox("selected", "Tree", box(Color(ACCENT, 0.3), 8))
	theme.set_stylebox("selected_focus", "Tree", box(Color(ACCENT, 0.38), 8))
	theme.set_stylebox("hovered", "Tree", box(RAISED, 8))
	theme.set_stylebox("hovered_dimmed", "Tree", box(RAISED, 8))
	theme.set_stylebox("hovered_selected", "Tree", box(Color(ACCENT, 0.42), 8))
	theme.set_stylebox("hovered_selected_focus", "Tree", box(Color(ACCENT, 0.42), 8))
	theme.set_color("font_color", "Tree", TEXT)
	theme.set_color("font_selected_color", "Tree", Color.WHITE)
	theme.set_color("font_hovered_color", "Tree", Color.WHITE)
	theme.set_constant("draw_guides", "Tree", 0)
	theme.set_constant("draw_relationship_lines", "Tree", 0)
	theme.set_constant("v_separation", "Tree", 8)
	theme.set_constant("item_margin", "Tree", 18)

	theme.set_stylebox("normal", "LineEdit", box(BG, 8, 12, 8, LINE))
	theme.set_stylebox("read_only", "LineEdit", box(BG, 8, 12, 8, LINE))
	var field_focus := box(BG, 8, 12, 8, ACCENT)
	field_focus.draw_center = false
	theme.set_stylebox("focus", "LineEdit", field_focus)
	theme.set_color("font_color", "LineEdit", TEXT)
	theme.set_color("font_placeholder_color", "LineEdit", MUTED)

	theme.set_stylebox("background", "ProgressBar", box(HOVER, 4))
	theme.set_stylebox("fill", "ProgressBar", box(ACCENT, 4))

	for bar: String in ["VScrollBar", "HScrollBar"]:
		theme.set_stylebox("scroll", bar, box(Color.TRANSPARENT, 5, 5, 5))
		# The margins keep the handle big enough to grab in very long lists.
		theme.set_stylebox("grabber", bar, box(HOVER, 5, 0, 22))
		theme.set_stylebox("grabber_highlight", bar, box(MUTED.darkened(0.3), 5, 0, 22))
		theme.set_stylebox("grabber_pressed", bar, box(ACCENT, 5, 0, 22))

	theme.set_stylebox("slider", "HSlider", box(HOVER, 4, 0, 3))
	theme.set_stylebox("grabber_area", "HSlider", box(ACCENT, 4, 0, 3))
	theme.set_stylebox("grabber_area_highlight", "HSlider", box(ACCENT_HOVER, 4, 0, 3))

	for state: String in ["normal", "hover", "pressed", "hover_pressed"]:
		theme.set_stylebox(state, "CheckButton", StyleBoxEmpty.new())
	theme.set_icon("checked", "CheckButton", icon("switch_on"))
	theme.set_icon("unchecked", "CheckButton", icon("switch_off"))
	theme.set_constant("icon_max_width", "CheckButton", 44)

	theme.set_stylebox("panel", "PopupMenu", box(RAISED, 8, 8, 8, HOVER))
	theme.set_stylebox("hover", "PopupMenu", box(ACCENT, 6))
	theme.set_stylebox("panel", "TooltipPanel", box(RAISED, 8, 10, 6, HOVER))
	theme.set_color("font_color", "TooltipLabel", TEXT)
	return theme


static func button(text: String, icon_name := "", variation := "") -> Button:
	var result := Button.new()
	result.text = text
	if icon_name != "":
		result.icon = icon(icon_name)
	result.theme_type_variation = variation
	result.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	return result


static func label(text: String, variation := "") -> Label:
	var result := Label.new()
	result.text = text
	result.theme_type_variation = variation
	return result


static func margin(child: Control, x: int, y: int) -> MarginContainer:
	var result := MarginContainer.new()
	for side: String in ["left", "right"]:
		result.add_theme_constant_override("margin_" + side, x)
	for side: String in ["top", "bottom"]:
		result.add_theme_constant_override("margin_" + side, y)
	result.add_child(child)
	return result


static func row(separation := 10) -> HBoxContainer:
	var result := HBoxContainer.new()
	result.add_theme_constant_override("separation", separation)
	return result


static func column(separation := 10) -> VBoxContainer:
	var result := VBoxContainer.new()
	result.add_theme_constant_override("separation", separation)
	return result
