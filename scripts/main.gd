extends Control
## The main window.

## The key of the tree's top item. Years have "YYYY" and months "YYYY-MM".
const ALL := "all"
## With more files than this, suggests working through the folder in parts.
const MANY_FILES := 250

var settings := AppSettings.new()
var library := Library.new()
var thumbnails := Thumbnails.new()
var duplicate_sets: Array[Library.DuplicateSet] = []

## What the middle panel shows of the files in the year or month selected on the left.
enum Filter { ALL, DUPLICATES, SIMILAR, ON_SERVER, TO_MOVE, TO_DELETE, TO_KEEP }
var filter := Filter.ALL
## A mark has changed since the view was filled, so it may show files the filter no longer covers.
var _marks_outdated := false
## Takes out such files a second after the last mark, even with the pointer still on one.
var _marks_timer: Timer
## True once duplicates have been looked for in these files, with the current settings.
var duplicates_found := false

var _tree: Tree
var _view: MediaView
var _scroll: ScrollContainer
var _title: Label
var _subtitle: Label
var _size_slider: HSlider
var _app_name: Label
var _top_space: Control
var _folder_bars: FolderBars
var _source_label: Label
var _browse: Button
var _rescan: Button
var _duplicates_button: Button
var _sync_button: Button
var _settings_button: Button
var _delete_button: Button
var _empty: VBoxContainer
var _empty_title: Label
var _empty_text: Label
var _empty_button: Button
var _status: Label
var _progress: ProgressBar
var _time_left: Label
var _cancel: Button
var _page: Control
var _mask: BusyMask
## Cancel was pressed, so nothing should follow on from the step that is stopping.
var _cancel_requested := false
var _problems_button: Button
var _server_badge: Button
var _overview: Overview
var _filter_buttons: Array[Button] = []
var _shown: Array[MediaView.Section] = []
var _empty_find: Button
var _syncing := false
## Whether the bottom of All in source > All has been on screen since the last analysis, or since the scan if there hasn't been one.
var _seen_all := false
var _menu: PopupMenu
var _menu_item: MediaItem
var _selected_month := ""
var _quit_when_idle := false
var _scanning := false
## The last folder the suggestion was made for, so scanning it again doesn't repeat it.
var _suggested_for := ""


func _ready() -> void:
	get_tree().auto_accept_quit = false
	theme = UiKit.make_theme()
	RenderingServer.set_default_clear_color(UiKit.BG)
	_fit_window()
	# Covers being moved to a screen with a different resolution.
	get_window().size_changed.connect(_fit_window)
	settings.load_from_disk()
	thumbnails.ffmpeg = settings.ffmpeg_path if settings.ffmpeg_path != "" else "ffmpeg"
	library.settings = settings
	library.statistics.load_from_disk()
	library.thumbnails = thumbnails
	add_child(thumbnails)
	add_child(library)
	library.progress.connect(_on_progress)
	library.items_moved.connect(_on_items_moved)
	library.busy_changed.connect(func(_busy: bool) -> void: _refresh_controls())
	_build()
	_fit_window()
	_refresh_all()
	if not settings.welcome_seen:
		await _on_help()
		settings.welcome_seen = true
		settings.save()
	if settings.photo_destination == "" or settings.video_destination == "":
		await _on_settings("Choose where your photos and videos go.")
	if settings.source != "" and DirAccess.dir_exists_absolute(settings.source):
		_scan()


## The layout is designed for 1080p and scaled by screen height, so it looks the same on a 4K screen.
func _fit_window() -> void:
	var window := get_window()
	var ui_scale := maxf(1.0, DisplayServer.screen_get_size(window.current_screen).y / 1080.0)
	if not is_equal_approx(window.content_scale_factor, ui_scale):
		window.content_scale_factor = ui_scale
	var smallest := Vector2i(Vector2(1280, 620) * ui_scale)
	if window.min_size != smallest:
		window.min_size = smallest
	# In a narrow window the buttons and folder path need the room more than the name does.
	if _app_name != null:
		_app_name.visible = window.size.x / ui_scale >= 1580.0
		_top_space.visible = _app_name.visible


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		settings.save()
		if library.busy:
			# Let the current file finish or be undone, so nothing is left half copied.
			_quit_when_idle = true
			library.cancel()
			_status.text = "Stopping safely…"
			_mask.show_stopping("Stopping safely…")
		else:
			get_tree().quit()


# ---------------------------------------------------------------- layout

func _build() -> void:
	var page := UiKit.column(14)
	var margins := UiKit.margin(page, 18, 16)
	margins.set_anchors_preset(PRESET_FULL_RECT)
	add_child(margins)
	_page = margins

	var top := UiKit.row(10)
	page.add_child(top)
	var logo := TextureRect.new()
	logo.texture = UiKit.icon("logo")
	logo.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	logo.custom_minimum_size = Vector2(34, 34)
	logo.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	top.add_child(logo)
	_app_name = UiKit.label("Xceler8 Media Manager", "TitleLabel")
	top.add_child(_app_name)
	var source_panel := PanelContainer.new()
	source_panel.add_theme_stylebox_override("panel", UiKit.box(UiKit.PANEL, 10, 14, 0, UiKit.LINE))
	source_panel.size_flags_horizontal = SIZE_EXPAND_FILL
	_source_label = UiKit.label("", "MutedLabel")
	_source_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_source_label.mouse_filter = Control.MOUSE_FILTER_PASS
	source_panel.add_child(_source_label)
	top.add_child(source_panel)
	_browse = _top_button(top, "Change source", "folder", "", _on_browse)
	_rescan = _top_button(top, "", "refresh", "", _scan)
	_rescan.tooltip_text = "Scan the source folder again"
	# Shares the spare width with the folder path, so that isn't wider than it needs to be.
	_top_space = Control.new()
	_top_space.size_flags_horizontal = SIZE_EXPAND_FILL
	top.add_child(_top_space)
	_duplicates_button = _top_button(top, "Analyse", "copies", "", _on_duplicates)
	_delete_button = _top_button(top, "", "trash", "DangerButton", _on_delete)
	_delete_button.tooltip_text = "Delete every marked file in the source folder, including any not showing here"
	_sync_button = _top_button(top, "", "move", "AccentButton", _on_sync)
	_top_button(top, "Statistics", "chart", "", _on_statistics)
	_top_button(top, "Help", "help", "", _on_help)
	_settings_button = _top_button(top, "", "settings", "", _on_settings)
	_settings_button.tooltip_text = "Settings"

	var body := UiKit.row(14)
	body.size_flags_vertical = SIZE_EXPAND_FILL
	page.add_child(body)

	var side := PanelContainer.new()
	side.custom_minimum_size.x = FolderBars.tree_width() + 20
	body.add_child(side)
	_tree = Tree.new()
	_tree.hide_root = true
	_tree.select_mode = Tree.SELECT_ROW
	_tree.item_selected.connect(_on_tree_selected)
	# "All in source" has no arrow to click, but the left arrow key would still close it.
	_tree.item_collapsed.connect(func(item: TreeItem) -> void:
		if item == _tree.get_root() and item.collapsed:
			item.set_collapsed.call_deferred(false))
	side.add_child(UiKit.margin(_tree, 10, 12))
	_folder_bars = FolderBars.new(_tree)

	var main_panel := PanelContainer.new()
	main_panel.size_flags_horizontal = SIZE_EXPAND_FILL
	main_panel.add_theme_stylebox_override("panel", UiKit.box(Color("151822"), 14, 0, 0, UiKit.LINE))
	body.add_child(main_panel)
	var main_column := UiKit.column(0)
	main_panel.add_child(main_column)

	# Wraps when the window is narrow.
	var header := HFlowContainer.new()
	header.add_theme_constant_override("h_separation", 12)
	header.add_theme_constant_override("v_separation", 8)
	var heading := UiKit.column(10)
	heading.add_child(header)
	main_column.add_child(UiKit.margin(heading, 20, 12))
	_title = UiKit.label("", "TitleLabel")
	header.add_child(_title)
	_subtitle = UiKit.label("", "MutedLabel")
	_subtitle.size_flags_vertical = SIZE_SHRINK_CENTER
	header.add_child(_subtitle)
	var filters := HFlowContainer.new()
	filters.add_theme_constant_override("h_separation", 4)
	filters.add_theme_constant_override("v_separation", 4)
	heading.add_child(filters)
	for choice: int in Filter.values():
		var button := _top_button(filters, "", "", "", func() -> void:
			filter = choice as Filter
			_refresh_view())
		_filter_buttons.append(button)
	_filter_buttons[Filter.ALL].tooltip_text = "Every file"
	_filter_buttons[Filter.DUPLICATES].tooltip_text = "Files with an identical copy in the source folder"
	_filter_buttons[Filter.SIMILAR].tooltip_text = "Photos that look alike but aren't exact copies. Videos aren't compared this way."
	var right := UiKit.row(10)
	right.alignment = BoxContainer.ALIGNMENT_END
	right.size_flags_horizontal = SIZE_EXPAND_FILL
	header.add_child(right)
	_size_slider = HSlider.new()
	_size_slider.min_value = 120
	_size_slider.max_value = 320
	_size_slider.value = settings.thumb_size
	_size_slider.custom_minimum_size.x = 120
	_size_slider.size_flags_vertical = SIZE_SHRINK_CENTER
	_size_slider.tooltip_text = "Thumbnail size"
	_size_slider.value_changed.connect(func(value: float) -> void:
		settings.thumb_size = value
		if not _compares():
			_view.card_size = value)
	_size_slider.drag_ended.connect(func(_changed: bool) -> void: settings.save())
	right.add_child(_size_slider)

	var stack := Control.new()
	stack.size_flags_vertical = SIZE_EXPAND_FILL
	stack.clip_contents = true
	main_column.add_child(stack)
	_scroll = ScrollContainer.new()
	_scroll.set_anchors_preset(PRESET_FULL_RECT)
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	stack.add_child(_scroll)
	_view = MediaView.new()
	_view.thumbnails = thumbnails
	_view.card_size = settings.thumb_size
	_view.selection_changed.connect(_on_marks_changed)
	_view.view_requested.connect(func(item: MediaItem) -> void: Viewer.open(self, item, thumbnails, _view))
	_view.menu_requested.connect(_on_menu)
	_view.keep_toggled.connect(_on_keep_toggled)
	_view.hover_changed.connect(_refresh_if_marks_outdated)
	_marks_timer = Timer.new()
	_marks_timer.one_shot = true
	_marks_timer.wait_time = 1.0
	_marks_timer.timeout.connect(_refresh_if_marks_outdated)
	add_child(_marks_timer)
	_scroll.add_child(_view)
	_scroll.get_v_scroll_bar().value_changed.connect(func(_value: float) -> void: _note_if_all_seen())
	_scroll.resized.connect(_note_if_all_seen)

	var empty_centre := CenterContainer.new()
	empty_centre.set_anchors_preset(PRESET_FULL_RECT)
	empty_centre.mouse_filter = Control.MOUSE_FILTER_IGNORE
	stack.add_child(empty_centre)
	_empty = UiKit.column(12)
	empty_centre.add_child(_empty)
	var picture := TextureRect.new()
	picture.texture = UiKit.icon("image")
	picture.modulate = Color(UiKit.ACCENT, 0.8)
	picture.custom_minimum_size = Vector2(64, 64)
	picture.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_empty.add_child(picture)
	_empty_title = UiKit.label("", "TitleLabel")
	_empty_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty.add_child(_empty_title)
	_empty_text = UiKit.label("", "MutedLabel")
	_empty_text.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty.add_child(_empty_text)
	_empty_button = UiKit.button("Browse…", "folder", "AccentButton")
	_empty_button.size_flags_horizontal = SIZE_SHRINK_CENTER
	_empty_button.pressed.connect(_on_browse)
	_empty.add_child(_empty_button)
	_empty_find = UiKit.button("Analyse", "copies", "AccentButton")
	_empty_find.size_flags_horizontal = SIZE_SHRINK_CENTER
	_empty_find.pressed.connect(func() -> void: find_duplicates())
	_empty.add_child(_empty_find)

	var overview_panel := PanelContainer.new()
	overview_panel.custom_minimum_size.x = 240
	body.add_child(overview_panel)
	_overview = Overview.new()
	overview_panel.add_child(UiKit.margin(_overview, 16, 14))

	var bottom := UiKit.row(14)
	bottom.custom_minimum_size.y = 36
	page.add_child(bottom)
	_status = UiKit.label("", "MutedLabel")
	_status.size_flags_horizontal = SIZE_EXPAND_FILL
	_status.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	bottom.add_child(_status)
	_server_badge = _top_button(bottom, "", "", "", _on_server_badge)
	_problems_button = _top_button(bottom, "", "", "GhostButton", _on_problems)
	_problems_button.add_theme_color_override("font_color", UiKit.WARNING)
	_time_left = UiKit.label("")
	_time_left.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_time_left.visible = false
	bottom.add_child(_time_left)
	_progress = ProgressBar.new()
	_progress.max_value = 1.0
	_progress.step = 0.0
	_progress.show_percentage = false
	_progress.custom_minimum_size = Vector2(280, 8)
	_progress.size_flags_vertical = SIZE_SHRINK_CENTER
	bottom.add_child(_progress)
	_cancel = _top_button(bottom, "Cancel", "", "", _on_cancel)

	_mask = BusyMask.new()
	_mask.cancel_pressed.connect(_on_cancel)
	add_child(_mask)

	_menu = PopupMenu.new()
	_menu.add_item("Open", 0)
	_menu.add_item("Show in File Explorer", 1)
	_menu.add_check_item("Keep locally", 2)
	_menu.id_pressed.connect(func(id: int) -> void:
		if id == 0:
			OS.shell_open(_menu_item.path)
		elif id == 2:
			if not library.busy:
				_on_keep_toggled(_menu_item)
		else:
			OS.shell_show_in_file_manager(_menu_item.path))
	add_child(_menu)


func _top_button(parent: Control, text: String, icon_name: String, variation: String, action: Callable) -> Button:
	var button := UiKit.button(text, icon_name, variation)
	button.pressed.connect(action)
	parent.add_child(button)
	return button


# ---------------------------------------------------------------- refreshing

func _refresh_all(keep_scroll := false) -> void:
	_fill_tree()
	_refresh_view(keep_scroll)


func _refresh_controls() -> void:
	var busy := library.busy
	var has_items := not library.items.is_empty()
	_source_label.text = settings.source if settings.source != "" else "No source folder chosen"
	_source_label.tooltip_text = settings.source
	_browse.disabled = busy
	_rescan.disabled = busy or settings.source == ""
	var can_delete_all := library.only_duplicates_left()
	_duplicates_button.text = "Delete duplicates" if can_delete_all else "Analyse"
	_duplicates_button.icon = UiKit.icon("trash" if can_delete_all else ("check" if duplicates_found else "copies"))
	_duplicates_button.theme_type_variation = "DangerButton" if can_delete_all else ""
	_duplicates_button.tooltip_text = "Everything left to deal with in the source folder is already on %s.\nDeletes the files marked for deletion." % settings.server_place() if can_delete_all else (
			"Done for these files. Click to analyse them again." if duplicates_found else "Look for identical files and similar photos in the source folder")
	for state: String in ["icon_normal_color", "icon_hover_color", "icon_pressed_color", "icon_focus_color"]:
		if duplicates_found and not can_delete_all:
			_duplicates_button.add_theme_color_override(state, UiKit.GOOD)
		else:
			_duplicates_button.remove_theme_color_override(state)
	_duplicates_button.disabled = busy or not has_items
	_sync_button.text = ("Move %s to " % Library.commas(library.to_sync().size()) if has_items else "Move to ") + settings.server_place()
	_sync_button.disabled = busy or not has_items
	_view.server_place = settings.server_place()
	_view.destination_of = library.destination_for
	_view.can_mark = not busy
	_overview.set_server_place(settings.server_place())
	_settings_button.disabled = busy
	_empty_button.disabled = busy
	_empty_find.disabled = busy
	_size_slider.visible = not _compares() and has_items
	# The mask has its own.
	_progress.visible = busy and not _mask.visible
	_cancel.visible = busy and not _mask.visible
	if not busy:
		_time_left.visible = false
	if not busy:
		_cancel.disabled = false
	var notes := library.warnings.size() + library.duplicate_warnings.size() + library.server_warnings.size()
	_problems_button.visible = not busy and notes > 0
	_problems_button.text = Library.plural(notes, "file or folder note")
	_refresh_server_badge()
	var checked := _checked_items().size()
	_delete_button.text = "Delete %s marked" % Library.commas(checked)
	_delete_button.disabled = busy or checked == 0
	# With only duplicates left, the Delete duplicates button does the same.
	_delete_button.visible = not can_delete_all
	if can_delete_all:
		_duplicates_button.disabled = busy or checked == 0
	var undecided_sets := [] as Array[Library.DuplicateSet] if _syncing else duplicate_sets
	_overview.show_counts(library.fates(undecided_sets))
	_folder_bars.counts = Library.add_totals(library.month_fates(undecided_sets), ALL)
	_view.undecided = Library.undecided_items(undecided_sets)
	_view.queue_redraw()
	_browse.visible = settings.source != "" or has_items
	if _quit_when_idle and not busy:
		get_tree().quit()


func _refresh_server_badge() -> void:
	_server_badge.visible = _scanning or not library.items.is_empty()
	var text := settings.server_name + " not checked"
	var detail := "The source files haven't been compared with %s yet, so files already there aren't marked." % settings.server_place()
	var icon_name := "alert"
	var colour := UiKit.WARNING
	var can_check := settings.photo_destination != "" or settings.video_destination != ""
	match library.server_check:
		Library.ServerCheck.RUNNING:
			text = "Checking %s…" % settings.server_place()
			detail = "Looking for source files that are already on %s." % settings.server_place()
			icon_name = "sync"
			colour = UiKit.ACCENT_HOVER
		Library.ServerCheck.DONE:
			text = settings.server_name + " checked at " + library.server_check_time
			detail = "%s of %s already on %s." % [Library.commas(Library.on_server(library.items).size()), Library.plural(library.items.size(), "file"), settings.server_place()]
			icon_name = "check"
			colour = UiKit.GOOD
		Library.ServerCheck.INCOMPLETE:
			text = settings.server_name + " partly checked"
			detail = "Some of it couldn't be checked at %s:\n%s" % [library.server_check_time, "\n".join(library.server_warnings.slice(0, 5))]
	if not can_check:
		detail = "No destination folders are set. Click to open Settings."
	elif not library.busy:
		detail += "\nClick to check " + ("now." if library.server_check == Library.ServerCheck.NOT_DONE else "again.")
	_server_badge.text = text
	_server_badge.tooltip_text = detail
	_server_badge.icon = UiKit.icon(icon_name)
	_server_badge.disabled = library.busy
	_server_badge.mouse_default_cursor_shape = CURSOR_ARROW if _server_badge.disabled else CURSOR_POINTING_HAND
	for state: String in ["normal", "hover", "pressed", "disabled"]:
		_server_badge.add_theme_stylebox_override(state, UiKit.box(Color(colour, 0.22 if state == "hover" else 0.12), 9, 12, 6, Color(colour, 0.5)))
	for state: String in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color", "font_disabled_color",
			"icon_normal_color", "icon_hover_color", "icon_pressed_color", "icon_focus_color", "icon_disabled_color"]:
		_server_badge.add_theme_color_override(state, colour)
	_server_badge.add_theme_font_size_override("font_size", 13)


func _on_server_badge() -> void:
	if settings.photo_destination == "" and settings.video_destination == "":
		await _on_settings()
	else:
		await _check_server_then_duplicates()


func _fill_tree() -> void:
	var collapsed: Dictionary[String, bool] = {}
	if _tree.get_root():
		for year in _tree.get_root().get_children():
			collapsed[year.get_metadata(0)] = year.collapsed
	_tree.clear()
	var months := library.months()
	var keys := months.keys()
	keys.sort()
	if not _has_selection(keys):
		_selected_month = _next_month(keys)
	var years: Dictionary[String, TreeItem] = {}
	_tree.set_block_signals(true)
	_tree.hide_root = keys.is_empty()
	var root := _tree_item(null, "All in source", ALL)
	root.set_custom_font(0, UiKit.bold)
	root.disable_folding = true
	for key: String in keys:
		var year := key.substr(0, 4)
		if not years.has(year):
			years[year] = _tree_item(root, year, year)
			years[year].set_custom_font(0, UiKit.bold)
		_tree_item(years[year], Library.MONTHS[int(key.substr(5, 2)) - 1], key)
	for year in years:
		years[year].collapsed = collapsed.get(year, false) and not _selected_month.begins_with(year + "-")
	_tree.set_block_signals(false)


## Takes out what has just been moved or deleted. Changes the tree in place, so it keeps its scroll position.
func _on_items_moved() -> void:
	_prune_sets()
	var months := library.months()
	_tree.set_block_signals(true)
	for year in _tree.get_root().get_children():
		for month in year.get_children():
			if not months.has(month.get_metadata(0)):
				month.free()
		if year.get_child_count() == 0:
			year.free()
	_tree.hide_root = months.is_empty()
	var same_month := _has_selection(months.keys())
	if not same_month:
		_selected_month = _next_month(months.keys())
		for year in _tree.get_root().get_children():
			for month in year.get_children():
				if month.get_metadata(0) == _selected_month:
					year.collapsed = false
					month.select(0)
					_tree.scroll_to_item(month)
	_tree.set_block_signals(false)
	_refresh_view(same_month)


## Takes files that are gone out of the duplicate sets, and drops sets with nothing left to compare or decide. A checked file
## keeps its set, or there would be nowhere to find it.
func _prune_sets() -> void:
	if duplicate_sets.is_empty():
		return
	var remaining: Dictionary[MediaItem, bool] = {}
	for item in library.items:
		remaining[item] = true
	for duplicate_set in duplicate_sets:
		var before := duplicate_set.items.size()
		duplicate_set.items = duplicate_set.items.filter(func(item: MediaItem) -> bool: return remaining.has(item))
		duplicate_set.settled = duplicate_set.settled or duplicate_set.items.size() < before
	duplicate_sets = duplicate_sets.filter(func(duplicate_set: Library.DuplicateSet) -> bool: return duplicate_set.items.size() > 1 or (duplicate_set.items.size() == 1 and duplicate_set.items[0].checked))


## The month to show when the chosen one is empty: the next one along, or the latest if there is none.
func _next_month(keys: Array) -> String:
	if keys.is_empty():
		return ""
	keys.sort()
	if _selected_month != "":
		for key: String in keys:
			if key > _selected_month:
				return key
	return keys[-1]


func _has_selection(keys: Array) -> bool:
	return keys.any(_is_selected)


func _is_selected(key: String) -> bool:
	return _selected_month == ALL or (_selected_month != "" and key.begins_with(_selected_month))


func _tree_item(parent: TreeItem, text: String, key: String) -> TreeItem:
	var item := _tree.create_item(parent)
	item.set_text(0, text)
	item.set_metadata(0, key)
	if key == _selected_month:
		item.select(0)
	return item


func _refresh_view(keep_scroll := false) -> void:
	_marks_outdated = false
	_refresh_filters()
	_shown = _sections_for(filter)

	var period := ""
	if not library.items.is_empty():
		period = "All files" if _selected_month == ALL else _selected_month
		if _selected_month.length() == 7:
			period = _month_title(_selected_month)
	_title.text = period
	# The heading already says which month it is.
	if not _compares() and _shown.size() == 1 and _selected_month.length() == 7:
		_shown[0].title = ""
		_shown[0].subtitle = ""
	_view.card_size = 420.0 if _compares() else settings.thumb_size
	_view.show_sections(_shown, _compares(), keep_scroll)
	_note_if_all_seen()

	_empty.visible = _shown.is_empty()
	_empty_button.visible = library.items.is_empty() and not _scanning
	_empty_button.text = "Choose source" if settings.source == "" else "Change source"
	_empty_find.visible = _compares() and not duplicates_found and not library.items.is_empty()
	if not library.items.is_empty():
		var place := "" if _selected_month == ALL else " in " + period
		match filter:
			Filter.ON_SERVER:
				if library.server_check == Library.ServerCheck.NOT_DONE:
					_empty_title.text = settings.server_name + " hasn't been checked"
					_empty_text.text = "So it isn't known yet which files are already there."
				else:
					_empty_title.text = "Nothing is on %s yet%s" % [settings.server_place(), place]
					_empty_text.text = "No files here were found on it."
			Filter.TO_MOVE:
				_empty_title.text = "Nothing to move" + place
				_empty_text.text = "Every file here is already on %s, marked for deletion or kept locally." % settings.server_place()
			Filter.TO_DELETE:
				_empty_title.text = "Nothing to delete" + place
				_empty_text.text = "Click the bin on a file to mark it for deletion."
			Filter.TO_KEEP:
				_empty_title.text = "Nothing to keep" + place
				_empty_text.text = "Click the house on a file to keep it on this PC. That lasts until the next scan."
			_ when not duplicates_found:
				_empty_title.text = "Not analysed yet"
				_empty_text.text = "Analyse looks through the whole source folder for identical files and similar photos."
			Filter.DUPLICATES:
				_empty_title.text = "No local duplicates" + place
				_empty_text.text = "There are no identical copies in the source folder."
			Filter.SIMILAR:
				_empty_title.text = "No similar photos" + place
				_empty_text.text = "No photos here look alike at %d%% similarity. You can lower that in Settings." % roundi(settings.similarity)
	elif settings.source == "":
		_empty_title.text = "Choose a folder to begin"
		_empty_text.text = "Every photo and video inside it, including subfolders, will be sorted by month."
	elif _scanning:
		_empty_title.text = "Scanning…"
		_empty_text.text = settings.source
	else:
		_empty_title.text = "No photos or videos here"
		_empty_text.text = "Choose another folder, or scan again after adding files."
	_refresh_controls()


## The number of files each filter would show, and the summary beside the heading.
func _refresh_filters() -> void:
	var period_items: Array[MediaItem] = library.items.filter(func(item: MediaItem) -> bool: return _is_selected(item.month_key()))
	var names: Array[String] = ["All", "Local duplicates", "Similar", "On " + settings.server_place(), "To move", "To delete", "To keep locally"]
	for choice: Filter in Filter.values():
		var count := 0
		if choice == Filter.DUPLICATES or choice == Filter.SIMILAR:
			for section in _sections_for(choice):
				count += section.items.size()
		else:
			count = period_items.filter(_belongs.bind(choice)).size()
		var button := _filter_buttons[choice]
		button.text = "%s  %s" % [names[choice], Library.commas(count)]
		button.theme_type_variation = "AccentButton" if choice == filter else "OutlineButton"
		button.visible = not library.items.is_empty()
	var until := "\nA file you mark differently leaves this list a second later, or sooner when the pointer moves off it."
	_filter_buttons[Filter.ON_SERVER].tooltip_text = "Files in the source folder that are already on " + settings.server_place()
	_filter_buttons[Filter.TO_MOVE].tooltip_text = "Files that will be moved to " + settings.server_place() + until
	_filter_buttons[Filter.TO_DELETE].tooltip_text = "Files marked for deletion" + until
	_filter_buttons[Filter.TO_KEEP].tooltip_text = "Files that will be kept locally: not moved and not deleted" + until
	_subtitle.text = Library.describe_counts(period_items) + _server_note(period_items) if not period_items.is_empty() else ""


## Everything fitting without scrolling counts as well.
func _note_if_all_seen() -> void:
	if filter != Filter.ALL or _selected_month != ALL or _scanning or library.items.is_empty():
		return
	# The empty space below the last row doesn't need to be reached.
	if _scroll.scroll_vertical + _scroll.size.y >= _view.custom_minimum_size.y - MediaView.SECTION_GAP - MediaView.GAP:
		_seen_all = true


func _refresh_if_marks_outdated() -> void:
	if _marks_outdated:
		_refresh_view(true)


## Asks for confirmation if there are files that can't have been looked at yet. Returns false to stop.
func _confirm_seen_all(button_text: String, variation: String) -> bool:
	if _seen_all:
		return true
	var modal := Modal.create(self, "Not all files have been viewed")
	modal.add_text("Ensure you have checked all files under All in source > All")
	return await modal.ask([["Cancel", ""], [button_text, variation]]) == 1


## Whether the filter shows sets of files to compare, rather than months.
func _compares() -> bool:
	return filter == Filter.DUPLICATES or filter == Filter.SIMILAR


static func _belongs(item: MediaItem, choice: Filter) -> bool:
	match choice:
		Filter.ON_SERVER: return item.server_copy != ""
		Filter.TO_MOVE: return Library.will_move(item)
		Filter.TO_DELETE: return item.checked
		Filter.TO_KEEP: return item.keep_local
	return true


## A file the filter no longer covers stays until the pointer moves off it, or for a second. Otherwise the next one would slide
## under the mouse, and the second half of a double-click would mark it.
func _on_marks_changed() -> void:
	if _compares() or filter == Filter.ALL:
		_refresh_view(true)
		return
	_marks_outdated = true
	_marks_timer.start()
	_refresh_filters()
	_refresh_controls()
	_view.queue_redraw()


static func _month_title(key: String) -> String:
	return "%s %s" % [Library.MONTHS[int(key.substr(5, 2)) - 1], key.substr(0, 4)]


## What a filter shows for the year or month selected on the left.
func _sections_for(choice: Filter) -> Array[MediaView.Section]:
	var sections: Array[MediaView.Section] = []
	if choice != Filter.DUPLICATES and choice != Filter.SIMILAR:
		var months := library.months()
		for key: String in months:
			if not _is_selected(key):
				continue
			var section := MediaView.Section.new()
			section.items.assign(months[key].filter(_belongs.bind(choice)))
			if section.items.is_empty():
				continue
			section.title = _month_title(key)
			section.subtitle = Library.describe_counts(section.items)
			if choice == Filter.ALL:
				section.subtitle += _server_note(section.items)
			sections.append(section)
		return sections

	for duplicate_set in duplicate_sets:
		# A set with files in several months is shown whole in each, as part of it would leave nothing to compare with.
		if duplicate_set.identical != (choice == Filter.DUPLICATES) or not duplicate_set.items.any(func(item: MediaItem) -> bool: return _is_selected(item.month_key())):
			continue
		var section := MediaView.Section.new()
		section.title = "Identical" if duplicate_set.identical else "Similar"
		section.subtitle = Library.plural(duplicate_set.items.size(), "file")
		if duplicate_set.items.size() == 1:
			section.subtitle += " · the others have been moved or deleted"
		elif not duplicate_set.identical:
			section.subtitle += " · " + ("look the same" if duplicate_set.likeness == 100 else "at least %d%% alike" % duplicate_set.likeness)
		section.items = duplicate_set.items
		section.duplicates = duplicate_set
		sections.append(section)
	return sections


func _server_note(list: Array) -> String:
	var count := Library.on_server(list).size()
	var kept_count := Library.kept(list).size()
	return (" · %s already on %s" % [Library.commas(count), settings.server_place()] if count > 0 else "") + (" · %s kept locally" % Library.commas(kept_count) if kept_count > 0 else "")


func _on_progress(text: String, fraction: float) -> void:
	if _cancel.disabled or _quit_when_idle:
		return
	_status.text = text.replace("\n", "  ·  ")
	var time_text := SyncEstimate.describe(library.time_left)
	_time_left.text = time_text if time_text != "" else "Estimating time left…"
	_time_left.visible = not _mask.visible
	if _mask.visible:
		_mask.show_progress(text, _time_left.text, fraction)
	_progress.indeterminate = fraction < 0
	if fraction >= 0:
		_progress.value = fraction


func _on_cancel() -> void:
	_cancel_requested = true
	library.cancel()
	_status.text = "Stopping…"
	_time_left.visible = false
	_cancel.disabled = true
	_mask.show_stopping("Stopping…")


## Blocks the window until _hide_mask. The close button still works, and stops safely.
func _show_mask(title: String, text: String) -> void:
	_cancel_requested = false
	# The mask stops the mouse. This stops the keyboard from reaching what is behind it.
	_page.focus_behavior_recursive = Control.FOCUS_BEHAVIOR_DISABLED
	_menu.hide()
	_mask.open(title, text)


func _hide_mask() -> void:
	_mask.close()
	_page.focus_behavior_recursive = Control.FOCUS_BEHAVIOR_INHERITED


func _set_idle_status() -> void:
	_status.text = Library.describe_counts(library.items) + _server_note(library.items) if not library.items.is_empty() else ""


# ---------------------------------------------------------------- actions

func _pick_folder(title: String, start: String, picked: Callable) -> void:
	var dialog := FileDialog.new()
	dialog.use_native_dialog = true
	dialog.access = FileDialog.ACCESS_FILESYSTEM
	dialog.file_mode = FileDialog.FILE_MODE_OPEN_DIR
	dialog.title = title
	if start != "" and DirAccess.dir_exists_absolute(start):
		dialog.current_dir = start
	dialog.dir_selected.connect(func(folder: String) -> void:
		picked.call(folder)
		dialog.queue_free())
	dialog.canceled.connect(dialog.queue_free)
	add_child(dialog)
	dialog.popup_centered(Vector2i(900, 600))


func _on_browse() -> void:
	_pick_folder("Choose the source folder", settings.source, open_source)


func open_source(folder: String) -> void:
	settings.source = folder
	settings.save()
	library.clear()
	_selected_month = ""
	await _scan()


func _scan() -> void:
	if library.busy:
		return
	duplicate_sets = []
	duplicates_found = false
	filter = Filter.ALL
	var new_source := _selected_month == ""
	# Start first, so the empty state reads "Scanning".
	var scanning := library.scan.bind(settings.source)
	_refresh_after_start.call_deferred()
	_scanning = true
	var result: String = await scanning.call()
	_scanning = false
	_seen_all = false
	if new_source:
		_selected_month = ALL
	if Library.counts(library.items).y > 0 and OS.execute(thumbnails.ffmpeg, ["-version"]) != 0:
		library.warnings.push_front("ffmpeg: Not found, so videos have no thumbnails. Set its location in Settings.")
	_refresh_all()
	if _tree.get_selected():
		_tree.scroll_to_item(_tree.get_selected())
	_set_idle_status()
	if result == "CANCELLED":
		_status.text = "Scan cancelled"
	elif result != "DONE":
		_status.text = "Scan failed"
		await _tell("The folder couldn't be scanned", result)
	else:
		# Before the slower checks, which would be wasted if another folder is chosen.
		if library.items.size() > MANY_FILES and _suggested_for != settings.source:
			_suggested_for = settings.source
			await _tell("There are %s files in this folder" % Library.commas(library.items.size()), "Consider moving some photos into subfolders and selecting one as the source folder so you can manage a smaller number of files at a time.")
		await _check_server_then_duplicates()


func _check_server_then_duplicates() -> void:
	var finished := await _check_server()
	# With only duplicates left, the next step is the Delete duplicates button, so there is no need to look.
	if finished and settings.auto_duplicates and not duplicates_found and not library.only_duplicates_left() and not _quit_when_idle and not _cancel_requested:
		await _find_duplicates()


## Returns true if the check ran to the end, even if part of the destination couldn't be read.
func _check_server() -> bool:
	_show_mask("Checking " + settings.server_place(), "Looking for files that are already there, so they can be marked as duplicates.")
	var before := _server_files()
	var result := await library.check_server()
	_check_server_files(before)
	_hide_mask()
	_refresh_view(true)
	_set_idle_status()
	if result == "CANCELLED":
		_status.text = settings.server_name + " check cancelled. Analyse will run it again."
	elif result != "DONE":
		library.server_warnings.append("%s check: %s" % [settings.server_name, result])
		_refresh_controls()
		_status.text = settings.server_name + " check failed"
	return result == "DONE" and library.server_check != Library.ServerCheck.NOT_DONE


func _refresh_after_start() -> void:
	_refresh_all()


func _server_files() -> Dictionary[MediaItem, bool]:
	var result: Dictionary[MediaItem, bool] = {}
	for item in Library.on_server(library.items):
		result[item] = true
	return result


## Checks files newly found on the server, ready for deleting, and unchecks any no longer found there.
func _check_server_files(before: Dictionary[MediaItem, bool]) -> void:
	for item in library.items:
		if item.server_copy != "" and not before.has(item):
			item.checked = not item.keep_local
		elif item.server_copy == "" and before.has(item):
			item.checked = false


func _on_tree_selected() -> void:
	_selected_month = _tree.get_selected().get_metadata(0)
	_refresh_view()


func _on_duplicates() -> void:
	if library.only_duplicates_left():
		await _on_delete()
	else:
		await find_duplicates()


func find_duplicates() -> void:
	if not library.server_checked:
		await _check_server()
		if _cancel_requested or _quit_when_idle:
			return
	await _find_duplicates()


## Then shows the similar photos to choose between, if there are any, or else every file, as that is what it looked at.
func _find_duplicates() -> void:
	var sets: Array[Library.DuplicateSet] = []
	_show_mask("Analysing", "Looking for identical files, and photos that look alike.")
	var result := await library.find_duplicates(sets)
	var by_face := 0
	var by_size := 0
	var faces_result := ""
	if result == "DONE":
		duplicate_sets = sets
		duplicates_found = true
		faces_result = "CANCELLED"
		if not _cancel_requested and not _quit_when_idle:
			_mask.open("Choosing the best photos", "Looking for the one in each similar set where the most people look at the camera.")
			faces_result = await library.count_faces(sets)
		if faces_result == "DONE":
			by_face = Library.select_by_faces(sets)
		elif faces_result != "CANCELLED":
			library.duplicate_warnings.append("Faces: %s" % faces_result)
		# Whatever the faces didn't settle, unless it was stopped before they could.
		if faces_result != "CANCELLED":
			by_size = Library.select_largest_or_newest(sets)
	_hide_mask()
	_set_idle_status()
	if result == "DONE":
		_seen_all = false
		_selected_month = ALL
		_fill_tree()
		filter = Filter.SIMILAR if sets.any(func(duplicate_set: Library.DuplicateSet) -> bool: return not duplicate_set.identical) else Filter.ALL
		if sets.is_empty():
			_status.text += "  ·  No local duplicates or similar photos found"
		elif faces_result == "CANCELLED":
			_status.text += "  ·  Stopped looking at faces"
		else:
			if by_face > 0:
				_status.text += "  ·  Best photo chosen by faces in %s" % Library.plural(by_face, "set")
			if by_size > 0:
				_status.text += "  ·  Largest photo or newest copy kept in %s" % Library.plural(by_size, "set")
	_refresh_view()
	if result == "CANCELLED":
		_status.text = "Analysis cancelled"
	elif result != "DONE":
		await _tell("The files couldn't be analysed", result)


## Everywhere in the source folder, not only what is showing.
func _checked_items() -> Array[MediaItem]:
	return library.items.filter(func(item: MediaItem) -> bool: return item.checked)


func _on_delete() -> void:
	await _delete(_checked_items())


func _delete(doomed: Array[MediaItem]) -> void:
	if not await _confirm_seen_all("Delete anyway", "DangerButton"):
		return
	var bytes := 0
	for item in doomed:
		bytes += item.size
	var complete := duplicate_sets.filter(func(duplicate_set: Library.DuplicateSet) -> bool:
		return duplicate_set.items.all(func(item: MediaItem) -> bool: return doomed.has(item) and item.server_copy == "")).size()
	var modal := Modal.create(self, "Delete %s?" % Library.plural(doomed.size(), "file"))
	modal.add_text("%s, %s in total, will be removed from the source folder." % [Library.describe_counts(doomed).replace(" · ", " and "), String.humanize_size(bytes)])
	var showing: Dictionary[MediaItem, bool] = {}
	for section in _shown:
		for item in section.items:
			showing[item] = true
	var hidden := doomed.filter(func(item: MediaItem) -> bool: return not showing.has(item)).size()
	if hidden > 0:
		modal.add_text("None of what will be deleted is showing in the current view." if hidden == doomed.size() else "%s of them %s showing in the current view." % [Library.commas(hidden), "isn't" if hidden == 1 else "aren't"], true)
	if library.has_recycle_bin:
		modal.add_text("They will go to the Recycle Bin.", true)
	else:
		modal.add_warning("This drive has no Recycle Bin. The files will be deleted permanently.")
	var on_server := Library.on_server(doomed).size()
	if on_server > 0:
		modal.add_text("%s already on %s. Each is kept if its copy there is missing or no longer matches." % ["All are" if on_server == doomed.size() else "%s of these %s" % [Library.commas(on_server), "is" if on_server == 1 else "are"], settings.server_place()], true)
	if complete > 0:
		modal.add_warning("In %s every copy is marked, so nothing would be kept." % Library.plural(complete, "set"))
	if await modal.ask([["Cancel", ""], ["Delete", "DangerButton"]]) != 1:
		return
	var failures := await library.delete_items(doomed)
	var remaining: Dictionary[MediaItem, bool] = {}
	for item in library.items:
		remaining[item] = true
	_prune_sets()
	_refresh_all(true)
	_status.text = "Deleted %s" % Library.plural(doomed.size() - _checked_still_there(doomed, remaining), "file")
	if not failures.is_empty():
		await _tell("Some files couldn't be deleted", "%s left in place:" % Library.plural(failures.size(), "file"), failures)


func _checked_still_there(doomed: Array[MediaItem], remaining: Dictionary[MediaItem, bool]) -> int:
	return doomed.filter(func(item: MediaItem) -> bool: return remaining.has(item)).size()


func _on_sync() -> void:
	var problem := library.sync_problem()
	if problem != "":
		var blocked := Modal.create(self, "Can't sync yet")
		blocked.add_text(problem)
		if await blocked.ask([["Close", ""], ["Open Settings", "AccentButton"]]) == 1:
			_on_settings()
		return
	var moving := library.to_sync()
	if moving.is_empty():
		await _tell("Nothing to sync", "Every file is either already on %s, marked for deletion or kept locally." % settings.server_place())
		return
	if not await _confirm_seen_all("Move anyway", "AccentButton"):
		return
	var before := _server_files()
	_syncing = true
	_show_mask("Moving files to " + settings.server_place(), "Each copy is checked before the original is removed from the source folder. If you cancel, files already moved stay on %s." % settings.server_place())
	var report := await library.sync(moving)
	_syncing = false
	_hide_mask()
	_check_server_files(before)
	_refresh_all()
	_set_idle_status()
	await _show_report(report)


func _show_report(report: Library.SyncReport) -> void:
	var title := "Sync complete"
	if report.result == "CANCELLED":
		title = "Sync cancelled"
	elif report.result != "DONE":
		title = "Sync stopped early"
	elif not report.failures.is_empty():
		title = "Sync finished with problems"
	var modal := Modal.create(self, title)
	modal.add_text("Moved %s and %s." % [Library.plural(report.moved_photos, "photograph"), Library.plural(report.moved_videos, "video")])
	if report.result == "CANCELLED":
		modal.add_text("Everything else is still in the source folder.", true)
	elif report.result != "DONE":
		modal.add_warning(report.result + "\n\nScan again to check what is left in the source folder.")
	if report.identical > 0:
		modal.add_text("%s already on %s with the same name and contents, so left in the source folder." % [Library.plural(report.identical, "file"), settings.server_place()])
	if not report.failures.is_empty():
		modal.add_warning("%s couldn't be moved:" % Library.plural(report.failures.size(), "file"))
		modal.add_list(report.failures)
	if library.only_duplicates_left():
		modal.add_text("Everything left to deal with in the source folder is already on %s. Use Delete duplicates to clear it." % settings.server_place())
	var buttons := [["Close", ""]]
	if report.log_path != "":
		buttons.append(["Open log", ""])
	if await modal.ask(buttons) == 1:
		OS.shell_open(report.log_path)


func _on_problems() -> void:
	await _tell("Files and folders to know about", "", library.warnings + library.duplicate_warnings + library.server_warnings)


func _tell(title: String, text: String, list: Array[String] = []) -> void:
	var modal := Modal.create(self, title, 620 if not list.is_empty() else 500)
	if text != "":
		modal.add_text(text)
	if not list.is_empty():
		modal.add_list(list)
	await modal.ask([["Close", ""]])


func _on_statistics() -> void:
	var statistics := library.statistics
	var modal := Modal.create(self, "Statistics", 680)
	modal.add_text("Since " + MediaView.pretty_date(statistics.since + " 00:00").get_slice(",", 0), true)
	var table := GridContainer.new()
	table.columns = 4
	table.add_theme_constant_override("h_separation", 28)
	table.add_theme_constant_override("v_separation", 18)
	modal.content.add_child(table)
	for heading: String in ["", "Photos", "Videos", "Total"]:
		var label := UiKit.label(heading, "MutedLabel")
		label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		table.add_child(label)
	for line: Array in [
			[Statistics.SERVER_DUPLICATES, "Duplicate files deleted", "Already on " + settings.server_place()],
			[Statistics.LOCAL_DUPLICATES, "Other files deleted", "Similar, identical or any others you marked"],
			[Statistics.MOVED, "New files moved to " + settings.server_place(), ""]]:
		var names := UiKit.column(0)
		names.size_flags_horizontal = SIZE_EXPAND_FILL
		names.add_child(UiKit.label(line[1]))
		if line[2] != "":
			names.add_child(UiKit.label(line[2], "MutedLabel"))
		table.add_child(names)
		var photo_count := statistics.photos(line[0])
		var video_count := statistics.videos(line[0])
		for number: int in [photo_count, video_count, photo_count + video_count]:
			var label := UiKit.label(Library.commas(number), "TitleLabel")
			label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
			label.custom_minimum_size.x = 80
			table.add_child(label)
	if await modal.ask([["Close", ""], ["Clear statistics", "DangerButton"]]) != 1:
		return
	var confirm := Modal.create(self, "Clear the statistics?")
	confirm.add_text("All the totals go back to zero. This can't be undone. Your photos and videos aren't affected.")
	if await confirm.ask([["Keep", ""], ["Clear", "DangerButton"]]) == 1 and statistics.clear() != OK:
		await _tell("The statistics couldn't be saved", "They are cleared for now, but may return when the app restarts.")
	_on_statistics()


## Shown by itself the first time the app runs.
func _on_help() -> void:
	var modal := Modal.create(self, "Xceler8 Media Manager", 720)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	# Leaves room for the title and button in a short window.
	scroll.custom_minimum_size.y = minf(640, get_viewport_rect().size.y - 220)
	modal.content.add_child(scroll)
	var text := UiKit.column(14)
	text.size_flags_horizontal = SIZE_EXPAND_FILL
	scroll.add_child(text)
	var place := settings.server_place()
	var paragraph := func(words: String, variation := "") -> Label:
		var label := UiKit.label(words, variation)
		label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		label.size_flags_horizontal = SIZE_EXPAND_FILL
		label.custom_minimum_size.x = 200
		return label
	for words: String in [
			"This app makes it easy to move photos and videos from a single source folder into Year > Month folders in your destination folders while preventing duplicates. Each file goes to the right folder automatically, and folders are created when they're needed. The Overview bar shows how many files are marked for each action. If you have a NAS, map the destination folders to drive letters for easy setup.",
			"When you open a source folder, it finds similar photos. In each set it picks the best one: the photo with the most people looking at the camera, or otherwise the largest file. Local files that are already in the destination are marked for deletion.",
			"It organises all the photos and videos in the source by year and month. You can then mark files to delete, to keep locally, or to move to %s. Choose \"All in source\" to see every file and how it is marked, or choose a year or month to see just that period." % place]:
		text.add_child(paragraph.call(words))
	var heading: Label = paragraph.call("Recommended workflow")
	heading.add_theme_font_override("font", UiKit.bold)
	text.add_child(heading)
	var steps: Array[String] = [
		"After the analysis, choose Similar and go through every set of similar photos. Make sure the best one is set to move to %s, and the others are marked to delete or to keep locally." % place,
		"Choose All to see every file in the source, and mark any that you want to keep locally, move or delete.",
		"Choose To delete to check that the files marked for deletion are the right ones. You can do the same with To move and To keep locally.",
		"Press \"Delete … marked\" to delete every file marked for deletion from the source folder.",
		"Press \"Move … to %s\" to move every file marked for moving to %s." % [place, place]]
	for i in steps.size():
		var line := UiKit.row(10)
		var number := UiKit.label("%d." % (i + 1))
		number.add_theme_font_override("font", UiKit.bold)
		number.custom_minimum_size.x = 22
		number.size_flags_vertical = SIZE_SHRINK_BEGIN
		line.add_child(number)
		line.add_child(paragraph.call(steps[i]))
		text.add_child(line)
	text.add_child(paragraph.call("You can see this again at any time with the Help button.", "MutedLabel"))
	await modal.ask([["Got it", "AccentButton"]])


func _on_keep_toggled(item: MediaItem) -> void:
	Library.set_kept(item, not item.keep_local)
	# Files already on the server start out checked.
	if not item.keep_local:
		item.checked = item.server_copy != ""
	_on_marks_changed()
	_set_idle_status()


func _on_menu(item: MediaItem) -> void:
	_menu_item = item
	_menu.set_item_checked(2, item.keep_local)
	_menu.set_item_disabled(2, library.busy)
	_menu.position = DisplayServer.mouse_get_position()
	_menu.reset_size()
	_menu.popup()


func _on_settings(intro := "") -> void:
	var modal := Modal.create(self, "Settings", 760)
	if intro != "":
		modal.add_text(intro)
	# Scrolls when the window is too short for everything.
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	modal.content.add_child(scroll)
	var form := UiKit.column(16)
	form.size_flags_horizontal = SIZE_EXPAND_FILL
	scroll.add_child(form)

	var server_name := LineEdit.new()
	server_name.text = settings.server_name
	server_name.placeholder_text = AppSettings.DEFAULT_SERVER_NAME
	server_name.max_length = 30
	var server_group := UiKit.column(6)
	server_group.add_child(UiKit.label("Destination server name (for display only)"))
	server_group.add_child(server_name)
	form.add_child(server_group)
	var photos := _folder_field(form, "Photo destination", settings.photo_destination)
	var photo_names := _folder_names(form, "Photo", settings.photo_prefix, settings.photo_months)
	var videos := _folder_field(form, "Video destination", settings.video_destination)
	var video_names := _folder_names(form, "Video", settings.video_prefix, settings.video_months)

	var similarity_row := UiKit.row()
	var similarity_label := UiKit.label("Similarity needed for photos to count as similar")
	similarity_label.size_flags_horizontal = SIZE_EXPAND_FILL
	similarity_row.add_child(similarity_label)
	var similarity_value := UiKit.label("%d%%" % roundi(settings.similarity))
	similarity_row.add_child(similarity_value)
	var similarity := HSlider.new()
	similarity.min_value = AppSettings.LOWEST_SIMILARITY
	similarity.max_value = 100
	similarity.value = settings.similarity
	similarity.custom_minimum_size.y = 20
	similarity.value_changed.connect(func(value: float) -> void: similarity_value.text = "%d%%" % roundi(value))
	var similarity_group := UiKit.column(4)
	similarity_group.add_child(similarity_row)
	similarity_group.add_child(similarity)
	similarity_group.add_child(UiKit.label("Lower finds more edited or burst shots. Higher finds only near-exact copies.", "MutedLabel"))
	form.add_child(similarity_group)

	var automatic := CheckButton.new()
	automatic.text = "Analyse automatically"
	automatic.button_pressed = settings.auto_duplicates
	var automatic_group := UiKit.column(2)
	automatic_group.add_child(automatic)
	automatic_group.add_child(UiKit.label("Starts as soon as the check for files already on the destination has finished.", "MutedLabel"))
	form.add_child(automatic_group)

	var ffmpeg := _ffmpeg_field(form)

	# Saving waits for this, so that what is saved is what can be seen.
	var waiting: Dictionary[LineEdit, bool] = {}
	_match_when_changed(modal, photos, photo_names, waiting)
	_match_when_changed(modal, videos, video_names, waiting)

	scroll.custom_minimum_size.y = minf(form.get_combined_minimum_size().y, get_viewport_rect().size.y - (220.0 if intro == "" else 270.0))
	if await modal.ask([["Cancel", ""], ["Save", "AccentButton"]]) != 1:
		return
	var old_folders := _folder_settings()
	settings.server_name = AppSettings.clean_server_name(server_name.text)
	settings.photo_prefix = AppSettings.clean_prefix(photo_names.prefix.text)
	settings.photo_months = AppSettings.MONTH_FORMATS[photo_names.months.selected]
	settings.video_prefix = AppSettings.clean_prefix(video_names.prefix.text)
	settings.video_months = AppSettings.MONTH_FORMATS[video_names.months.selected]
	settings.photo_destination = photos.text.strip_edges()
	settings.video_destination = videos.text.strip_edges()
	if settings.similarity != similarity.value:
		duplicates_found = false
	settings.similarity = similarity.value
	settings.auto_duplicates = automatic.button_pressed
	settings.ffmpeg_path = ffmpeg.text.strip_edges().trim_prefix("\"").trim_suffix("\"")
	thumbnails.ffmpeg = settings.ffmpeg_path if settings.ffmpeg_path != "" else "ffmpeg"
	var new_folders := _folder_settings() != old_folders
	if settings.save() != OK:
		await _tell("Settings couldn't be saved", "They will apply until you close the app.")
	# Shows the new server name.
	_refresh_view(true)
	_set_idle_status()
	if new_folders:
		await _check_server_then_duplicates()


## Everything that decides which folder a file goes to, apart from its date.
func _folder_settings() -> Array[String]:
	return [settings.photo_destination, settings.photo_prefix, settings.photo_months,
			settings.video_destination, settings.video_prefix, settings.video_months]


## The controls for naming year and month folders, as {"prefix": LineEdit, "months": OptionButton}.
func _folder_names(parent: Control, kind: String, prefix_text: String, format: String) -> Dictionary:
	var group := UiKit.column(4)
	parent.add_child(group)
	var line := UiKit.row(20)
	group.add_child(line)
	var prefix_group := UiKit.column(6)
	prefix_group.size_flags_horizontal = SIZE_EXPAND_FILL
	prefix_group.add_child(UiKit.label(kind + " year folder prefix"))
	var prefix_line := UiKit.row(12)
	prefix_group.add_child(prefix_line)
	var prefix := LineEdit.new()
	prefix.text = prefix_text
	prefix.placeholder_text = "None"
	prefix.max_length = 60
	prefix.custom_minimum_size.x = 180
	prefix_line.add_child(prefix)
	var example := UiKit.label("", "MutedLabel")
	example.size_flags_horizontal = SIZE_EXPAND_FILL
	example.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	prefix_line.add_child(example)
	var show_example := func(text: String) -> void:
		var clean := AppSettings.clean_prefix(text)
		if clean != text:
			var caret := prefix.caret_column
			prefix.text = clean
			prefix.caret_column = caret - (text.length() - clean.length())
		example.text = "Example: %s%d" % [clean, Time.get_date_dict_from_system().year]
	prefix.text_changed.connect(show_example)
	show_example.call(prefix_text)
	line.add_child(prefix_group)
	var month_group := UiKit.column(6)
	month_group.add_child(UiKit.label(kind + " month folder format"))
	var month_choice := OptionButton.new()
	for choice in AppSettings.MONTH_FORMATS:
		month_choice.add_item(choice)
	month_choice.select(AppSettings.MONTH_FORMATS.find(format))
	month_choice.custom_minimum_size.x = 220
	month_group.add_child(month_choice)
	line.add_child(month_group)
	# Always takes up its line, so nothing moves when it fills.
	var note := UiKit.label(" ", "MutedLabel")
	note.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	group.add_child(note)
	return {"prefix": prefix, "months": month_choice, "note": note, "show_example": show_example}


## When the user sets a destination, selects the folder names that match what is already in it.
func _match_when_changed(modal: Modal, field: LineEdit, names: Dictionary, waiting: Dictionary[LineEdit, bool]) -> void:
	var pause := Timer.new()
	pause.one_shot = true
	pause.wait_time = 0.6
	field.add_child(pause)
	var looked_at := {"text": field.text.strip_edges()}
	var set_waiting := func(on: bool) -> void:
		if on:
			waiting[field] = true
		else:
			waiting.erase(field)
		modal.buttons_shown[1].disabled = not waiting.is_empty()
	field.text_changed.connect(func(text: String) -> void:
		names.note.text = " "
		set_waiting.call(text.strip_edges() != looked_at.text)
		pause.start())
	pause.timeout.connect(func() -> void:
		var folder := field.text.strip_edges()
		if folder == looked_at.text:
			return
		looked_at.text = folder
		if folder == "":
			set_waiting.call(false)
			return
		names.note.text = "Looking at the folders there…"
		var prefix: LineEdit = names.prefix
		var months: OptionButton = names.months
		var before := [prefix.text, months.selected]
		var found := {"exists": false, "names": {}}
		var look := func() -> void:
			found.exists = folder.is_absolute_path() and DirAccess.dir_exists_absolute(folder)
			if found.exists:
				found.names = FolderMatch.find(folder, before[0])
		var started := Time.get_ticks_msec()
		var task := WorkerThreadPool.add_task(look)
		# A server that is off can take a long time to say so. Don't hold up saving for that.
		while not WorkerThreadPool.is_task_completed(task):
			await get_tree().process_frame
			if is_instance_valid(field) and folder == looked_at.text and Time.get_ticks_msec() - started > 8000 and waiting.has(field):
				names.note.text = "Still waiting for that folder. You can save without it."
				set_waiting.call(false)
		WorkerThreadPool.wait_for_task_completion(task)
		# Settings may have been closed, or the folder changed again.
		if not is_instance_valid(field) or field.is_queued_for_deletion() or folder != field.text.strip_edges():
			return
		set_waiting.call(false)
		if not found.exists:
			names.note.text = "That folder can't be found."
		elif before != [prefix.text, months.selected]:
			names.note.text = " " # Chosen by hand meanwhile, which wins.
		else:
			_select_match(names, found.names))


func _select_match(names: Dictionary, found: Dictionary) -> void:
	if found.has("prefix"):
		names.prefix.text = found.prefix
		names.show_example.call(found.prefix)
	if found.has("months"):
		names.months.select(AppSettings.MONTH_FORMATS.find(found.months))
	if found.has("prefix") and found.has("months"):
		names.note.text = "Matched to the folders already there."
	elif found.has("prefix"):
		names.note.text = "Year folders matched. There was no clear match for the month folders."
	else:
		names.note.text = "No clear match with the folders there, so these are unchanged."


## Where ffmpeg is, with a line below that says whether it was found and works.
func _ffmpeg_field(parent: Control) -> LineEdit:
	var group := UiKit.column(6)
	group.add_child(UiKit.label("ffmpeg location (for video thumbnails and playing videos)"))
	var line := UiKit.row(8)
	var field := LineEdit.new()
	field.text = settings.ffmpeg_path
	field.placeholder_text = "Leave empty to use the one Windows finds"
	field.size_flags_horizontal = SIZE_EXPAND_FILL
	line.add_child(field)
	var browse := UiKit.button("Browse…", "folder")
	browse.pressed.connect(func() -> void:
		var dialog := FileDialog.new()
		dialog.use_native_dialog = true
		dialog.access = FileDialog.ACCESS_FILESYSTEM
		dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
		dialog.title = "Choose ffmpeg.exe"
		dialog.filters = ["ffmpeg.exe ; ffmpeg", "*.exe ; Programs"]
		var current := field.text.strip_edges().trim_prefix("\"").trim_suffix("\"")
		if current.get_base_dir() != "" and DirAccess.dir_exists_absolute(current.get_base_dir()):
			dialog.current_dir = current.get_base_dir()
		dialog.file_selected.connect(func(path: String) -> void:
			field.text = path.replace("/", "\\")
			field.text_changed.emit(field.text)
			dialog.queue_free())
		dialog.canceled.connect(dialog.queue_free)
		add_child(dialog)
		dialog.popup_centered(Vector2i(900, 600)))
	line.add_child(browse)
	group.add_child(line)
	var status := UiKit.label("Checking…", "MutedLabel")
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status.custom_minimum_size.x = 200
	group.add_child(status)
	var download := LinkButton.new()
	download.text = "Download ffmpeg"
	download.add_theme_color_override("font_color", UiKit.ACCENT_HOVER)
	download.add_theme_color_override("font_hover_color", UiKit.ACCENT_HOVER.lightened(0.2))
	download.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	download.pressed.connect(func() -> void: OS.shell_open("https://ffmpeg.org/download.html"))
	download.hide()
	group.add_child(download)
	parent.add_child(group)

	var pause := Timer.new()
	pause.one_shot = true
	pause.wait_time = 0.5
	field.add_child(pause)
	var check := func() -> void:
		var setting := field.text.strip_edges().trim_prefix("\"").trim_suffix("\"")
		status.text = "Checking…"
		status.remove_theme_color_override("font_color")
		download.hide()
		var found := {}
		var task := WorkerThreadPool.add_task(func() -> void: found.merge(Thumbnails.find_ffmpeg(setting)))
		while not WorkerThreadPool.is_task_completed(task):
			await get_tree().process_frame
		WorkerThreadPool.wait_for_task_completion(task)
		# Settings may have been closed, or the path changed again.
		if not is_instance_valid(field) or field.is_queued_for_deletion() or setting != field.text.strip_edges().trim_prefix("\"").trim_suffix("\""):
			return
		if found.path == "":
			status.text = "%s. Videos won't have thumbnails and can't be played. Download ffmpeg, then choose its ffmpeg.exe with Browse." % found.problem
			status.add_theme_color_override("font_color", UiKit.WARNING)
			download.show()
		elif found.problem != "":
			status.text = "Found, but %s." % found.problem
			status.add_theme_color_override("font_color", UiKit.WARNING)
		else:
			status.text = ("Found automatically: " if setting == "" else "Found: ") + found.path
			status.add_theme_color_override("font_color", UiKit.GOOD)
	field.text_changed.connect(func(_text: String) -> void: pause.start())
	pause.timeout.connect(check)
	check.call()
	return field


func _folder_field(parent: Control, title: String, value: String) -> LineEdit:
	var group := UiKit.column(6)
	group.add_child(UiKit.label(title))
	var line := UiKit.row(8)
	var field := LineEdit.new()
	field.text = value
	field.placeholder_text = "Not chosen yet"
	field.size_flags_horizontal = SIZE_EXPAND_FILL
	line.add_child(field)
	var browse := UiKit.button("Browse…", "folder")
	browse.pressed.connect(func() -> void:
		_pick_folder(title, field.text, func(folder: String) -> void:
			field.text = folder
			field.text_changed.emit(folder)))
	line.add_child(browse)
	group.add_child(line)
	parent.add_child(group)
	return field
