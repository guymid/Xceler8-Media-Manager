class_name HelperJob
extends RefCounted
## Runs one job in the PowerShell helper and reports its output lines on the main thread.

signal line_received(fields: PackedStringArray)
## result is "DONE", "CANCELLED" or an error message.
signal finished(result: String)

static var _counter := 0

var _thread: Thread
var _job_path := ""
var _cancelled := false
## Lines read but not yet reported. Shared with the reading thread.
var _waiting: Array[PackedStringArray] = []
var _mutex := Mutex.new()


## The face models and what runs them, about 17 MB. Only copied out when first needed.
const FACE_FILES: Array[String] = ["onnxruntime.dll", "find_faces.onnx", "face_points.onnx"]


## Returns the folder they are in, or "" if they couldn't be copied out.
static func prepare_face_files() -> String:
	var dir := AppSettings.data_dir.path_join("helper/faces")
	DirAccess.make_dir_recursive_absolute(dir)
	for file_name in FACE_FILES:
		var bytes := FileAccess.get_file_as_bytes("res://helper/faces/" + file_name)
		var path := dir.path_join(file_name)
		if bytes.is_empty():
			return ""
		# Another window may have the file in use, so it is only written when it differs.
		if FileAccess.file_exists(path) and FileAccess.get_file_as_bytes(path) == bytes:
			continue
		var out := FileAccess.open(path, FileAccess.WRITE)
		if out == null or not out.store_buffer(bytes):
			return ""
		out.close()
	return ProjectSettings.globalize_path(dir)


## lines[0] is the job name: scan, dupes, existing, release, faces or sync.
func start(lines: PackedStringArray) -> void:
	var dir := AppSettings.data_dir.path_join("helper")
	DirAccess.make_dir_recursive_absolute(dir)
	# PowerShell cannot read files packed inside the exported app, so copy them out.
	for file_name: String in ["helper.ps1", "helper.cs", "faces.cs"]:
		var text := FileAccess.get_file_as_string("res://helper/" + file_name)
		var out := FileAccess.open(dir.path_join(file_name), FileAccess.WRITE)
		if text == "" or out == null:
			finished.emit.call_deferred("The helper files could not be prepared in " + ProjectSettings.globalize_path(dir))
			return
		out.store_string(text)
		out.close()
	_counter += 1
	_job_path = ProjectSettings.globalize_path(dir.path_join("job_%d_%d.txt" % [OS.get_process_id(), _counter]))
	var job := FileAccess.open(_job_path, FileAccess.WRITE)
	if job == null:
		finished.emit.call_deferred("The job file could not be written")
		return
	job.store_string("\n".join(lines) + "\n")
	job.close()
	_thread = Thread.new()
	_thread.start(_run.bind(ProjectSettings.globalize_path(dir.path_join("helper.ps1"))))


func cancel() -> void:
	if _job_path == "" or _cancelled:
		return
	_cancelled = true
	var flag := FileAccess.open(_job_path + ".cancel", FileAccess.WRITE)
	if flag:
		flag.close()


func _run(script: String) -> void:
	var result := "The Windows helper stopped unexpectedly"
	var powershell := OS.get_environment("SystemRoot").path_join("System32/WindowsPowerShell/v1.0/powershell.exe")
	var process := OS.execute_with_pipe(powershell,
			["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", script, _job_path])
	if process.is_empty():
		result = "Windows PowerShell could not be started"
	else:
		var pipe: FileAccess = process["stdio"]
		while true:
			var line := pipe.get_line()
			if line == "":
				if pipe.get_error() != OK or pipe.eof_reached():
					break
				continue
			var fields := line.split("\t")
			if fields[0] == "DONE" or fields[0] == "CANCELLED":
				result = fields[0]
				break
			if fields[0] == "FATAL":
				result = fields[1]
				break
			# Reported at the next frame. Lines that arrive before then go along with it.
			_mutex.lock()
			_waiting.append(fields)
			var first := _waiting.size() == 1
			_mutex.unlock()
			if first:
				_deliver.call_deferred()
		pipe.close()
	_finish.call_deferred(result)


func _deliver() -> void:
	_mutex.lock()
	var batch := _waiting
	_waiting = []
	_mutex.unlock()
	for fields in batch:
		line_received.emit(fields)


func _finish(result: String) -> void:
	_thread.wait_to_finish()
	DirAccess.remove_absolute(_job_path)
	if _cancelled:
		DirAccess.remove_absolute(_job_path + ".cancel")
	finished.emit(result)
