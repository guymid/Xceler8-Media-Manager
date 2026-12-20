class_name FolderMatch
extends RefCounted
## Works out how the year and month folders already in a destination are named. Only lists folders.

## The newest year folders to look inside, so a big archive on a slow network doesn't take long.
const YEARS_TO_OPEN := 12
## How much of what was found has to agree.
const CLEAR := 0.75


## Has "prefix" and "months" (one of AppSettings.MONTH_FORMATS) for whichever are clear. current_prefix settles it when photos
## and videos share a folder, so that there are two kinds of year folder.
static func find(root: String, current_prefix: String) -> Dictionary[String, String]:
	var result: Dictionary[String, String] = {}
	var pattern := RegEx.create_from_string("^(|.*[^0-9])((?:18|19|20)[0-9]{2})$")
	# Prefix to the year folders that have it.
	var found: Dictionary[String, PackedStringArray] = {}
	for folder in DirAccess.get_directories_at(root):
		var parts := pattern.search(folder)
		if parts and AppSettings.clean_prefix(parts.get_string(1)) == parts.get_string(1):
			var list: PackedStringArray = found.get(parts.get_string(1), PackedStringArray())
			list.append(parts.get_string(2))
			found[parts.get_string(1)] = list
	var prefix := ""
	var most := 0
	for candidate in found:
		if found[candidate].size() > most:
			prefix = candidate
			most = found[candidate].size()
	if found.is_empty():
		return result
	# One-off folders such as "Holiday 2019" don't count against a name used for several years.
	var total := 0
	for candidate in found:
		if most == 1 or found[candidate].size() > 1:
			total += found[candidate].size()
	if most < total * CLEAR:
		if not found.has(current_prefix):
			return result
		prefix = current_prefix
	var years := found[prefix]
	years.sort()
	years.reverse()
	var names: PackedStringArray = []
	for year in years.slice(0, YEARS_TO_OPEN):
		names.append_array(DirAccess.get_directories_at(root.path_join(prefix + year)))
	# A single folder called "1" is enough inside folders that are clearly years: several of them, ones named only by the year,
	# or ones with the prefix already chosen.
	var clear_years := years.size() > 1 or prefix == "" or prefix == current_prefix
	var months := month_format(names, 1 if clear_years else 2)
	# One folder that happens to end in a year, such as "Holiday 2019", proves nothing unless it has month folders.
	if years.size() > 1 or months != "":
		result["prefix"] = prefix
	if months != "":
		result["months"] = months
	return result


## The format most of these folders use, or "" if that isn't clear. Other folders among them don't matter.
## numbered_needed is how many folders it takes to be sure of a number format, since one called "1" or "01" could be anything.
static func month_format(names: PackedStringArray, numbered_needed := 2) -> String:
	var counts: Dictionary[String, int] = {}
	var total := 0
	for folder in names:
		# These look the same in both number formats.
		if folder in ["10", "11", "12"]:
			continue
		for format in AppSettings.MONTH_FORMATS:
			for month in range(1, 13):
				if folder.nocasecmp_to(AppSettings.month_folder(month, format)) == 0:
					counts[format] = counts.get(format, 0) + 1
					total += 1
	for format in counts:
		if counts[format] >= total * CLEAR and counts[format] >= (numbered_needed if format.is_valid_int() else 1):
			return format
	return ""
