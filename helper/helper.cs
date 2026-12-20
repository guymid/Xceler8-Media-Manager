// Compiled at run time by Windows PowerShell 5.1, so this must stay within C# 5 syntax.
// Protocol: tab-separated UTF-8 lines on stdout. Windows paths cannot contain tabs or newlines.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.Win32.SafeHandles;

namespace Xceler8MediaManager
{
    public static class Helper
    {
        static StreamWriter output;
        static readonly object outputLock = new object();
        static string cancelFile;

        static readonly HashSet<string> Photos = new HashSet<string>(StringComparer.OrdinalIgnoreCase) {
            ".jpg", ".jpeg", ".jpe", ".jfif", ".png", ".heic", ".heif", ".avif", ".webp", ".gif", ".bmp", ".tif", ".tiff",
            ".dng", ".cr2", ".cr3", ".crw", ".nef", ".nrw", ".arw", ".sr2", ".srf", ".orf", ".rw2", ".raf", ".pef", ".srw", ".x3f" };
        static readonly HashSet<string> Videos = new HashSet<string>(StringComparer.OrdinalIgnoreCase) {
            ".mp4", ".mov", ".m4v", ".avi", ".mkv", ".wmv", ".mpg", ".mpeg", ".mts", ".m2ts", ".3gp", ".3g2", ".webm", ".flv", ".vob", ".mod", ".asf" };
        static readonly HashSet<string> SkippedFolders = new HashSet<string>(StringComparer.OrdinalIgnoreCase) {
            "$RECYCLE.BIN", "System Volume Information", "@eaDir", "#recycle", ".thumbnails" };

        internal static void Emit(params object[] fields)
        {
            string line = string.Join("\t", fields.Select(f => Convert.ToString(f, System.Globalization.CultureInfo.InvariantCulture)
                .Replace('\t', ' ').Replace('\r', ' ').Replace('\n', ' ')));
            lock (outputLock) { output.Write(line + "\n"); output.Flush(); }
        }

        internal static bool Cancelled { get { return appGone || File.Exists(cancelFile); } }

        static volatile bool appGone;

        // Cancels the job if the app closes or crashes. Nothing else would: writing to its closed pipe gives no error.
        // The job file is named job_<process id of the app>_<number>.txt.
        static void WatchApp(string jobFile)
        {
            int id;
            string[] parts = Path.GetFileName(jobFile).Split('_');
            if (parts.Length < 3 || !int.TryParse(parts[1], out id)) return;
            System.Diagnostics.Process app;
            try { app = System.Diagnostics.Process.GetProcessById(id); }
            catch (ArgumentException) { appGone = true; return; }
            var watcher = new Thread(() =>
            {
                try { app.WaitForExit(); } catch { return; }
                appGone = true;
            });
            watcher.IsBackground = true;
            watcher.Start();
        }

        // Normally a cancelled job stops almost at once. One waiting for a network that has stopped answering can't, sometimes for
        // minutes, so it is ended after a few seconds. An original is only removed once its copy is checked and in place, so this
        // is safe at any point. The app looks for itself whether the file in progress was moved.
        static void LimitStopping()
        {
            var watcher = new Thread(() =>
            {
                while (!Cancelled) Thread.Sleep(200);
                Thread.Sleep(5000);
                // Not through Emit, in case the lock is held. The app stops reading at this line.
                try { output.Write("\nCANCELLED\n"); output.Flush(); } catch { }
                // Unlike Environment.Exit, this doesn't wait for anything to be tidied up.
                System.Diagnostics.Process.GetCurrentProcess().Kill();
            });
            watcher.IsBackground = true;
            watcher.Start();
        }

        public static void Run(string jobFile)
        {
            output = new StreamWriter(Console.OpenStandardOutput(), new UTF8Encoding(false));
            cancelFile = jobFile + ".cancel";
            WatchApp(jobFile);
            LimitStopping();
            string[] lines = File.ReadAllLines(jobFile, Encoding.UTF8);
            if (lines[0] == "scan") Scan(lines[1], lines[2]);
            else if (lines[0] == "dupes") Dupes(lines);
            else if (lines[0] == "sync") Sync(lines);
            else if (lines[0] == "existing") Existing(lines);
            else if (lines[0] == "release") Release(lines);
            else if (lines[0] == "faces") Faces.Count(lines);
            else if (lines[0] == "recycle") Recycle(lines);
            else throw new ArgumentException("Unknown job " + lines[0]);
            Emit(Cancelled ? "CANCELLED" : "DONE");
        }

        // ---------------------------------------------------------------- scan

        // Lines: scan, source folder, destination folders. Destination folders inside the source are not scanned.
        static void Scan(string root, string destinations)
        {
            root = Path.GetFullPath(root);
            if (!Directory.Exists(root)) throw new DirectoryNotFoundException("Folder not found: " + root);
            // A source that is itself inside a destination can still be viewed, though nothing in it can be moved or deleted.
            var skipped = Guard.Split(destinations).Where(d => !Guard.Inside(root, d)).ToList();
            bool recycles = false;
            try { recycles = !root.StartsWith(@"\\") && new DriveInfo(Path.GetPathRoot(root)).DriveType == DriveType.Fixed; } catch { }
            Emit("ROOT", recycles ? 1 : 0);

            var files = new List<FileInfo>();
            var pending = new Stack<DirectoryInfo>();
            pending.Push(new DirectoryInfo(root));
            while (pending.Count > 0 && !Cancelled)
            {
                DirectoryInfo dir = pending.Pop();
                try
                {
                    foreach (FileSystemInfo entry in dir.EnumerateFileSystemInfos())
                    {
                        var sub = entry as DirectoryInfo;
                        if (sub != null)
                        {
                            if (SkippedFolders.Contains(sub.Name)) continue;
                            if (skipped.Any(d => Guard.Inside(sub.FullName, d))) { Emit("WARN", sub.FullName, "This is a destination folder, so it isn't part of the source"); continue; }
                            // Junctions can loop or lead outside the chosen folder.
                            if ((sub.Attributes & FileAttributes.ReparsePoint) != 0) { Emit("WARN", sub.FullName, "Linked folder not followed"); continue; }
                            pending.Push(sub);
                        }
                        else if ((Photos.Contains(entry.Extension) || Videos.Contains(entry.Extension)) && !entry.Name.StartsWith("._"))
                            files.Add((FileInfo)entry);
                    }
                }
                catch (Exception e) { Emit("WARN", dir.FullName, e.Message); }
                Emit("FOUND", files.Count);
            }
            Emit("TOTAL", files.Count);

            Parallel.ForEach(files, new ParallelOptions { MaxDegreeOfParallelism = 8 }, (file, state) =>
            {
                if (Cancelled) { state.Stop(); return; }
                try
                {
                    bool video = Videos.Contains(file.Extension);
                    var meta = new Meta();
                    try { meta = MetaReader.Read(file.FullName, video); }
                    catch (Exception e) { Emit("WARN", file.FullName, "Could not read details: " + e.Message); }
                    Emit("F", video ? "v" : "p", file.Length, Stamp(file.CreationTime), Stamp(file.LastWriteTime),
                        meta.Taken.HasValue ? Stamp(meta.Taken.Value) : "", meta.Width, meta.Height, meta.Orientation, meta.Duration, file.FullName);
                }
                catch (Exception e) { Emit("WARN", file.FullName, e.Message); }
            });
        }

        static string Stamp(DateTime t) { return t.ToString("yyyy-MM-dd HH:mm:ss", System.Globalization.CultureInfo.InvariantCulture); }

        // ---------------------------------------------------------------- duplicates

        class Entry
        {
            public int Id; public bool Video; public long Size; public double Duration; public byte[] Print; public string Path; public string Hash;
            public List<int> Near = new List<int>();
        }

        const int FrameBytes = 64; // 16 bytes of gradient bits, then a 4x4 RGB colour grid

        // Lines: dupes, similarity percent, then id, kind, size, duration, fingerprint hex, path
        static void Dupes(string[] lines)
        {
            double similarity = double.Parse(lines[1], System.Globalization.CultureInfo.InvariantCulture);
            var all = new List<Entry>();
            foreach (string line in lines.Skip(2))
            {
                if (line.Length == 0) continue;
                string[] f = line.Split('\t');
                all.Add(new Entry { Id = int.Parse(f[0]), Video = f[1] == "v", Size = long.Parse(f[2]),
                    Duration = double.Parse(f[3], System.Globalization.CultureInfo.InvariantCulture), Print = FromHex(f[4]), Path = f[5] });
            }

            // Only files of equal size can be identical, so only those need reading in full.
            var sameSize = all.GroupBy(e => e.Size).Where(g => g.Count() > 1).SelectMany(g => g).ToList();
            int hashed = 0;
            Parallel.ForEach(sameSize, new ParallelOptions { MaxDegreeOfParallelism = 4 }, (e, state) =>
            {
                if (Cancelled) { state.Stop(); return; }
                try { e.Hash = HashFile(e.Path); }
                catch (OperationCanceledException) { return; }
                catch (Exception x) { Emit("WARN", e.Path, x.Message); }
                Emit("HASHED", Interlocked.Increment(ref hashed), sameSize.Count);
            });
            if (Cancelled) return;

            Emit("COMPARING", 0, all.Count);
            int compared = 0, every = Math.Max(1, all.Count / 200);
            Parallel.For(0, all.Count, (i, state) =>
            {
                if ((i & 255) == 0 && Cancelled) { state.Stop(); return; }
                Entry a = all[i];
                for (int j = 0; j < all.Count; j++)
                    if (j != i && (Same(a, all[j]) || Likeness(a, all[j], similarity) > 0)) a.Near.Add(j);
                int n = Interlocked.Increment(ref compared);
                if (n % every == 0) Emit("COMPARING", n, all.Count);
            });
            if (Cancelled) return;

            // Every member must match the set's centre directly. Chaining A~B~C would merge unrelated photos.
            var used = new bool[all.Count];
            foreach (int i in Enumerable.Range(0, all.Count).OrderByDescending(n => all[n].Near.Count).ThenBy(n => n))
            {
                if (used[i]) continue;
                var members = all[i].Near.Where(n => !used[n]).ToList();
                if (members.Count == 0) continue;
                members.Insert(0, i);
                double lowest = 100;
                bool identical = true;
                foreach (int m in members)
                {
                    used[m] = true;
                    if (m == i || Same(all[i], all[m])) continue;
                    identical = false;
                    lowest = Math.Min(lowest, Likeness(all[i], all[m], similarity));
                }
                Emit("SET", identical ? 1 : 0, Math.Floor(lowest), string.Join(",", members.Select(m => all[m].Id)));
            }
        }

        static bool Same(Entry a, Entry b) { return a.Hash != null && a.Size == b.Size && a.Hash == b.Hash; }

        // Percentage alike, or 0 when below the wanted similarity.
        static double Likeness(Entry a, Entry b, double wanted)
        {
            if (a.Video != b.Video || a.Print.Length == 0 || a.Print.Length != b.Print.Length) return 0;
            if (a.Video && Math.Abs(a.Duration - b.Duration) > Math.Max(1.0, a.Duration * 0.02)) return 0;
            int frames = a.Print.Length / FrameBytes, bits = 0, colour = 0;
            for (int f = 0; f < frames; f++)
            {
                int o = f * FrameBytes;
                for (int k = 0; k < 16; k += 8) bits += PopCount(BitConverter.ToUInt64(a.Print, o + k) ^ BitConverter.ToUInt64(b.Print, o + k));
                if (100.0 - bits * 100.0 / (128 * frames) < wanted) return 0;
                for (int k = 16; k < FrameBytes; k++) colour += Math.Abs(a.Print[o + k] - b.Print[o + k]);
            }
            // Plain images (sky, black frames) have almost no gradient bits, so colour has to agree as well.
            if (colour / (48.0 * frames) > 8 + (100 - wanted) * 1.2) return 0;
            return 100.0 - bits * 100.0 / (128 * frames);
        }

        static int PopCount(ulong x)
        {
            x = x - ((x >> 1) & 0x5555555555555555UL);
            x = (x & 0x3333333333333333UL) + ((x >> 2) & 0x3333333333333333UL);
            return (int)((((x + (x >> 4)) & 0x0F0F0F0F0F0F0F0FUL) * 0x0101010101010101UL) >> 56);
        }

        static byte[] FromHex(string s)
        {
            var bytes = new byte[s.Length / 2];
            for (int i = 0; i < bytes.Length; i++) bytes[i] = Convert.ToByte(s.Substring(i * 2, 2), 16);
            return bytes;
        }

        // progress is told how many bytes have been read so far.
        static string HashFile(string path, Action<long> progress = null)
        {
            long read = 0;
            using (var sha = SHA256.Create())
            using (var input = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 20, FileOptions.SequentialScan))
            {
                var buffer = new byte[1 << 20];
                int n;
                while ((n = input.Read(buffer, 0, buffer.Length)) > 0)
                {
                    if (Cancelled) throw new OperationCanceledException();
                    sha.TransformBlock(buffer, 0, n, null, 0);
                    read += n;
                    if (progress != null) progress(read);
                }
                sha.TransformFinalBlock(buffer, 0, 0);
                return BitConverter.ToString(sha.Hash);
            }
        }

        // ---------------------------------------------------------------- already on the server

        class Incoming { public string Id; public DateTime Modified; }

        static string MatchKey(string name, long size) { return name.ToLowerInvariant() + "|" + size; }

        // Some drives only store times to the nearest two seconds.
        static bool SameTime(DateTime a, DateTime b) { return Math.Abs((a - b).TotalSeconds) <= 2; }

        // Finds files with the same name, size and modified date. Folder listings include all three, so nothing is opened.
        // Lines: existing, source folder, destination folders, month folders to look in (both tab separated),
        // then id, size, modified date, path
        static void Existing(string[] lines)
        {
            string source = Path.GetFullPath(lines[1]).TrimEnd('\\') + "\\";
            var wanted = new Dictionary<string, List<Incoming>>();
            var parents = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (string line in lines.Skip(4))
            {
                if (line.Length == 0) continue;
                string[] f = line.Split('\t');
                string key = MatchKey(Path.GetFileName(f[3]), long.Parse(f[1]));
                if (!wanted.ContainsKey(key)) wanted[key] = new List<Incoming>();
                wanted[key].Add(new Incoming { Id = f[0], Modified = DateTime.ParseExact(f[2], "yyyy-MM-dd HH:mm:ss", System.Globalization.CultureInfo.InvariantCulture) });
                parents.Add(Path.GetDirectoryName(Path.GetFullPath(f[3])));
            }
            // A source folder reached through another drive letter does not hold second copies.
            var sourceFolders = new HashSet<string>(parents.Select(p => Guard.FolderIdentity(p)).Where(i => i != null));

            var visited = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var pending = new Stack<DirectoryInfo>();
            foreach (string root in lines[2].Split('\t'))
                if (!Directory.Exists(root)) Emit("UNREACHABLE", root);
            // A month folder that doesn't exist yet simply has nothing in it.
            foreach (string month in lines[3].Split('\t'))
                if (Directory.Exists(month)) pending.Push(new DirectoryInfo(Path.GetFullPath(month)));
            int seen = 0, searched = 0;
            while (pending.Count > 0)
            {
                if (Cancelled) return;
                DirectoryInfo dir = pending.Pop();
                searched++;
                string name = dir.FullName.TrimEnd('\\') + "\\";
                if (name.StartsWith(source, StringComparison.OrdinalIgnoreCase) || !visited.Add(name)) continue;
                string identity = Guard.FolderIdentity(dir.FullName);
                if (identity != null && sourceFolders.Contains(identity)) continue;
                try
                {
                    foreach (FileSystemInfo entry in dir.EnumerateFileSystemInfos())
                    {
                        var sub = entry as DirectoryInfo;
                        if (sub != null)
                        {
                            if (!SkippedFolders.Contains(sub.Name) && (sub.Attributes & FileAttributes.ReparsePoint) == 0) pending.Push(sub);
                            continue;
                        }
                        if (!Photos.Contains(entry.Extension) && !Videos.Contains(entry.Extension)) continue;
                        seen++;
                        List<Incoming> matches;
                        if (!wanted.TryGetValue(MatchKey(entry.Name, ((FileInfo)entry).Length), out matches)) continue;
                        foreach (Incoming item in matches.Where(i => SameTime(i.Modified, entry.LastWriteTime)).ToList())
                        {
                            Emit("HAVE", item.Id, entry.FullName);
                            matches.Remove(item);
                        }
                    }
                }
                catch (Exception e) { Emit("WARN", dir.FullName, e.Message); }
                Emit("INDEXED", seen, searched, searched + pending.Count);
            }
        }

        // Lines: release, then id, source file, server copy
        // For files being deleted because they are already on the server: confirms the copy is still there and still matches.
        static void Release(string[] lines)
        {
            // Every source is held locked while the copies are opened. If a "copy" is really one of these files
            // reached through another drive letter, opening it fails, so it can't be mistaken for a spare.
            var held = new Dictionary<string, FileStream>();
            var jobs = lines.Skip(1).Where(l => l.Length > 0).Select(l => l.Split('\t')).ToList();
            try
            {
                foreach (string[] f in jobs)
                {
                    if (Cancelled) return;
                    try { held[f[0]] = OpenLocked(f[1]); }
                    catch (Exception e) { Emit("DIFFERENT", f[0], "The file is in use or can't be read: " + e.Message); }
                }
                int done = 0;
                foreach (string[] f in jobs.Where(j => held.ContainsKey(j[0])))
                {
                    if (Cancelled) return;
                    Emit("VERIFYING", ++done, held.Count);
                    try
                    {
                        using (var copy = new FileStream(f[2], FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 20, FileOptions.SequentialScan))
                        {
                            if (SameFile(f[1], held[f[0]], f[2], copy)) Emit("CONFIRMED", f[0]);
                            else Emit("DIFFERENT", f[0], "The copy at " + f[2] + " no longer matches");
                        }
                    }
                    catch (OperationCanceledException) { return; }
                    catch (Exception e) { Emit("DIFFERENT", f[0], "The copy at " + f[2] + " couldn't be checked: " + e.Message); }
                }
            }
            finally { foreach (FileStream file in held.Values) file.Dispose(); }
        }

        // Lines: recycle, destination folders, then id and source file
        // Moves files to the Recycle Bin. Done here rather than in the app because Windows opens a hidden window for each file,
        // which took the focus back to the app whenever someone switched away from it. This process can't take the focus.
        static void Recycle(string[] lines)
        {
            List<string> destinations = Guard.Split(lines[1]);
            foreach (string line in lines.Skip(2))
            {
                if (line.Length == 0) continue;
                if (Cancelled) return;
                string[] f = line.Split('\t');
                string path = Path.GetFullPath(f[1]), problem = "";
                if (destinations.Any(d => Guard.Inside(path, d))) problem = "Inside a destination folder";
                else if (!File.Exists(path)) problem = "The file is no longer there";
                else
                {
                    var operation = new ShellOperation { Action = 3, From = path + "\0\0", Flags = 0x0454 }; // delete: silent, no questions, to the bin, no error boxes
                    int error = SHFileOperation(ref operation);
                    if (File.Exists(path)) problem = error == 0 ? "The file is still there" : "Windows couldn't delete it (error " + error + ")";
                }
                if (problem == "") Emit("RECYCLED", f[0]);
                else Emit("FAILED", f[0], problem);
            }
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct ShellOperation
        {
            public IntPtr Window;
            public uint Action;
            public string From, To;
            public ushort Flags;
            [MarshalAs(UnmanagedType.Bool)] public bool Aborted;
            public IntPtr Names;
            public string Title;
        }

        [DllImport("shell32.dll", CharSet = CharSet.Unicode)] static extern int SHFileOperation(ref ShellOperation operation);

        static FileStream OpenLocked(string path)
        {
            for (int attempt = 0; ; attempt++)
            {
                try { return new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.None, 4096, FileOptions.SequentialScan); }
                catch (FileNotFoundException) { throw; }
                // A thumbnail may be loading from it just now.
                catch (IOException) { if (attempt >= 20) throw; Thread.Sleep(100); }
            }
        }

        // Name, size and modified date are enough. Contents are only read when the name or date differs, which happens
        // when a sync found an identical file already in place.
        static bool SameFile(string source, Stream a, string target, Stream b)
        {
            if (a.Length != b.Length) return false;
            if (string.Equals(Path.GetFileName(source), Path.GetFileName(target), StringComparison.OrdinalIgnoreCase)
                && SameTime(File.GetLastWriteTimeUtc(source), File.GetLastWriteTimeUtc(target))) return true;
            return SameContents(a, b);
        }

        static bool SameContents(Stream a, Stream b)
        {
            if (a.Length != b.Length) return false;
            byte[] x = new byte[1 << 20], y = new byte[1 << 20];
            while (true)
            {
                if (Cancelled) throw new OperationCanceledException();
                int n = Fill(a, x), m = Fill(b, y);
                if (n != m) return false;
                if (n == 0) return true;
                for (int i = 0; i < n; i++) if (x[i] != y[i]) return false;
            }
        }

        static int Fill(Stream s, byte[] buffer)
        {
            int got = 0, n;
            while (got < buffer.Length && (n = s.Read(buffer, got, buffer.Length - got)) > 0) got += n;
            return got;
        }

        // ---------------------------------------------------------------- sync

        // Lines: sync, destination folders, then id, source file, destination folder
        static void Sync(string[] lines)
        {
            bool first;
            using (var only = new Mutex(true, "Xceler8MediaManager.Sync", out first))
            {
                if (!first) throw new InvalidOperationException("Another sync is already running on this PC");
                var guard = new Guard(lines[1]);
                foreach (string line in lines.Skip(2))
                {
                    if (line.Length == 0) continue;
                    if (Cancelled) return;
                    string[] f = line.Split('\t');
                    Emit("START", f[0]);
                    try
                    {
                        string target;
                        long size;
                        double seconds;
                        if (SafeMove(f[0], f[1], f[2], guard, out target, out size, out seconds)) Emit("MOVED", f[0], target, size, seconds);
                        else Emit("IDENTICAL", f[0], target);
                    }
                    catch (OperationCanceledException) { return; }
                    catch (Exception e) { Emit("FAILED", f[0], e.Message); }
                }
            }
        }

        // Copy to a working file, read it back, put the dates on it, give it its real name, and only then delete the original.
        // Nothing in the destination is ever deleted. After a failure the working file stays behind, emptied, and the next
        // sync into that folder uses it again.
        static bool SafeMove(string id, string source, string folder, Guard guard, out string target, out long size, out double seconds)
        {
            seconds = 0; // spent copying, without the checks before and after
            string refusal = guard.Refusal(source);
            if (refusal != null) throw new IOException(refusal);
            var info = new FileInfo(source);
            if (!info.Exists) throw new FileNotFoundException("The file is no longer in the source folder");
            DateTime created = info.CreationTimeUtc, modified = info.LastWriteTimeUtc;
            size = info.Length;
            Directory.CreateDirectory(folder); // makes the year folder as well, and does nothing if they exist

            string sourceHash = null;
            target = FreeName(source, folder, size, ref sourceHash);
            if (target.StartsWith("=")) { target = target.Substring(1); return false; }

            string working = Path.Combine(folder, ".xceler8-" + Environment.MachineName + ".partial");
            try
            {
                var clock = System.Diagnostics.Stopwatch.StartNew();
                long reported = 0, whole = size;
                // Bytes copied, bytes read back, and seconds spent copying, at most four times a second.
                Action<long, long, double> report = (copied, read, spent) =>
                {
                    if (clock.ElapsedMilliseconds - reported < 250) return;
                    reported = clock.ElapsedMilliseconds;
                    Emit("COPIED", id, copied, read, spent);
                };
                string copiedHash = CopyHashing(source, working, n => report(n, 0, clock.Elapsed.TotalSeconds));
                double copying = clock.Elapsed.TotalSeconds;
                seconds = copying;
                if (HashFile(working, n => report(whole, n, copying)) != copiedHash) throw new IOException("The copy did not match the original, so the original was kept");
                File.SetCreationTimeUtc(working, created);
                File.SetLastWriteTimeUtc(working, modified);

                info.Refresh();
                if (!info.Exists || info.Length != size || info.LastWriteTimeUtc != modified)
                    throw new IOException("The file changed while it was being copied, so it was left in place");
                while (true)
                {
                    // File.Move never overwrites; if the name was taken meanwhile, pick another.
                    try { File.Move(working, target); break; }
                    catch (IOException)
                    {
                        if (!File.Exists(target)) throw;
                        target = FreeName(source, folder, size, ref sourceHash);
                        if (target.StartsWith("=")) { target = target.Substring(1); Empty(working); return false; }
                    }
                }
            }
            catch { Empty(working); throw; }

            // Windows gives a file the creation date of one with the same name that was removed moments earlier, so set it again.
            try { File.SetCreationTimeUtc(target, created); } catch { }

            try { DeleteSource(source, guard); }
            catch (Exception e) { throw new IOException("Copied to " + target + ", but the original could not be removed: " + e.Message); }
            return true;
        }

        static void Empty(string working)
        {
            try { if (File.Exists(working)) new FileStream(working, FileMode.Truncate, FileAccess.Write, FileShare.None).Dispose(); } catch { }
        }

        // The only place this helper deletes anything.
        static void DeleteSource(string path, Guard guard)
        {
            string refusal = guard.Refusal(path);
            if (refusal != null) throw new IOException(refusal);
            FileAttributes attributes = File.GetAttributes(path);
            if ((attributes & FileAttributes.ReadOnly) != 0) File.SetAttributes(path, attributes & ~FileAttributes.ReadOnly);
            for (int attempt = 0; ; attempt++)
            {
                try { File.Delete(path); return; }
                // Its thumbnail may be loading just now.
                catch (IOException) { if (attempt >= 50) throw; Thread.Sleep(100); }
            }
        }

        // A name not in use in the folder, or "=path" if an identical file is already there under this name.
        static string FreeName(string source, string folder, long size, ref string sourceHash)
        {
            string stem = Path.GetFileNameWithoutExtension(source), ext = Path.GetExtension(source);
            for (int n = 1; ; n++)
            {
                string candidate = Path.Combine(folder, n == 1 ? stem + ext : stem + " (" + n + ")" + ext);
                if (Directory.Exists(candidate)) continue;
                if (!File.Exists(candidate)) return candidate;
                if (new FileInfo(candidate).Length != size) continue;
                if (sourceHash == null) sourceHash = HashFile(source);
                if (HashFile(candidate) == sourceHash) return "=" + candidate;
            }
        }

        static string CopyHashing(string source, string target, Action<long> progress) // target is always a .partial working file
        {
            using (var sha = SHA256.Create())
            using (var input = new FileStream(source, FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 20, FileOptions.SequentialScan))
            using (var copy = new FileStream(target, FileMode.Create, FileAccess.Write, FileShare.None, 1 << 20, FileOptions.WriteThrough))
            {
                var buffer = new byte[1 << 20];
                int n;
                long done = 0;
                while ((n = input.Read(buffer, 0, buffer.Length)) > 0)
                {
                    if (Cancelled) throw new OperationCanceledException();
                    sha.TransformBlock(buffer, 0, n, null, 0);
                    copy.Write(buffer, 0, n);
                    done += n;
                    progress(done);
                }
                sha.TransformFinalBlock(buffer, 0, 0);
                copy.Flush(true);
                return BitConverter.ToString(sha.Hash);
            }
        }
    }

    // -------------------------------------------------------------------- protection

    // Decides whether a file may be deleted. Anything inside a destination folder may not, including when it is
    // reached through another drive letter, another share or a linked folder.
    public class Guard
    {
        readonly List<string> roots;
        readonly List<string> realRoots;
        readonly bool sharedFromThisPc;
        readonly HashSet<string> folders = new HashSet<string>();
        readonly Dictionary<string, string> known = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        bool examined, incomplete;

        public static List<string> Split(string roots) { return roots.Split('\t').Where(r => r != "").Select(r => Path.GetFullPath(r)).ToList(); }

        public static bool Inside(string path, string root)
        {
            return (Path.GetFullPath(path).TrimEnd('\\') + "\\").StartsWith(root.TrimEnd('\\') + "\\", StringComparison.OrdinalIgnoreCase);
        }

        public Guard(string destinations)
        {
            roots = Split(destinations);
            realRoots = roots.Select(r => RealPath(r)).Where(r => r != null).ToList();
            sharedFromThisPc = roots.Any(r => OnThisPc(RealPath(r) ?? r));
        }

        // null if the file may be removed, otherwise why not.
        public string Refusal(string path)
        {
            string parent = Path.GetDirectoryName(Path.GetFullPath(path)), refusal;
            if (!known.TryGetValue(parent, out refusal)) known[parent] = refusal = FolderRefusal(parent);
            return refusal;
        }

        string FolderRefusal(string folder)
        {
            const string Why = "This file is inside a destination folder, where nothing may be deleted";
            if (roots.Any(r => Inside(folder, r))) return Why;
            string real = RealPath(folder);
            if (real != null && realRoots.Any(r => Inside(real, r))) return Why;

            // A folder on this PC or a card can't also be on the server, so its real path settles it. One on the network may be
            // a destination folder under another share name, which only comparing folder identities can show.
            if (real != null && !real.StartsWith(@"\\") && !sharedFromThisPc) return null;
            Examine();
            string identity = FolderIdentity(folder);
            if (identity != null && folders.Contains(identity)) return Why;
            if (roots.Count > 0 && (identity == null || incomplete)) return "It couldn't be confirmed that this file is outside the destination folders";
            return null;
        }

        // Collects the identity of every destination folder. Slow over a network.
        void Examine()
        {
            if (examined) return;
            List<string> level = roots;
            int count = 0;
            while (level.Count > 0)
            {
                var next = new List<string>();
                Parallel.ForEach(level, new ParallelOptions { MaxDegreeOfParallelism = 8 }, (folder, state) =>
                {
                    if (Helper.Cancelled) { state.Stop(); return; }
                    string identity = FolderIdentity(folder);
                    var inside = new List<string>();
                    bool failed = identity == null;
                    try
                    {
                        foreach (DirectoryInfo sub in new DirectoryInfo(folder).EnumerateDirectories())
                        {
                            if ((sub.Attributes & FileAttributes.ReparsePoint) == 0) inside.Add(sub.FullName);
                            else { string linked = FolderIdentity(sub.FullName); lock (folders) if (linked != null) folders.Add(linked); }
                        }
                    }
                    catch { failed = true; }
                    lock (folders)
                    {
                        if (failed) incomplete = true;
                        if (identity != null) folders.Add(identity);
                        next.AddRange(inside);
                        Helper.Emit("EXAMINED", ++count);
                    }
                });
                if (Helper.Cancelled) throw new OperationCanceledException();
                level = next;
            }
            examined = true;
        }

        // Whether a network path leads back to this computer. Unsure counts as yes, which only costs time.
        static bool OnThisPc(string path)
        {
            if (!path.StartsWith(@"\\")) return false;
            string host = path.TrimStart('\\').Split('\\')[0];
            if (host.Equals("localhost", StringComparison.OrdinalIgnoreCase) || host.Split('.')[0].Equals(Environment.MachineName, StringComparison.OrdinalIgnoreCase)) return true;
            try
            {
                var own = System.Net.Dns.GetHostAddresses(Environment.MachineName);
                return System.Net.Dns.GetHostAddresses(host).Any(a => System.Net.IPAddress.IsLoopback(a) || own.Contains(a));
            }
            catch { return true; }
        }

        // Where a folder really is, with linked folders, substituted drives and mapped drives followed. null if unknown.
        static string RealPath(string folder)
        {
            using (SafeFileHandle handle = CreateFile(folder, 0, 7, IntPtr.Zero, 3, 0x02000000, IntPtr.Zero))
            {
                if (handle.IsInvalid) return null;
                var text = new StringBuilder(32768);
                uint length = GetFinalPathNameByHandle(handle, text, (uint)text.Capacity, 0);
                if (length == 0 || length >= text.Capacity) return null;
                string path = text.ToString();
                if (path.StartsWith(@"\\?\UNC\")) return @"\\" + path.Substring(8);
                return path.StartsWith(@"\\?\") && path.Length > 6 && path[5] == ':' ? path.Substring(4) : null;
            }
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern uint GetFinalPathNameByHandle(SafeFileHandle file, StringBuilder path, uint length, uint flags);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern SafeFileHandle CreateFile(string name, uint access, uint share, IntPtr security, uint creation, uint flags, IntPtr template);
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool GetFileInformationByHandle(SafeFileHandle file, byte[] info);

        // The folder's number on its drive plus its creation time. The volume is left out because one server disk
        // reports a different volume for each share. null if unknown.
        public static string FolderIdentity(string folder)
        {
            using (SafeFileHandle handle = CreateFile(folder, 0, 7, IntPtr.Zero, 3, 0x02000000, IntPtr.Zero))
            {
                var info = new byte[52];
                if (handle.IsInvalid || !GetFileInformationByHandle(handle, info)) return null;
                return BitConverter.ToUInt64(info, 44) == 0 ? null : BitConverter.ToString(info, 44, 8) + "@" + BitConverter.ToString(info, 4, 8);
            }
        }
    }

    // -------------------------------------------------------------------- metadata

    public class Meta
    {
        public DateTime? Taken; public int Width; public int Height; public int Orientation = 1; public double Duration;
    }

    public static class MetaReader
    {
        const int HeadBytes = 1 << 18;

        public static Meta Read(string path, bool video)
        {
            var meta = new Meta();
            using (var s = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite, 1 << 16))
            {
                if (video) { ReadMovie(s, meta); return meta; }
                var head = new byte[(int)Math.Min(HeadBytes, s.Length)];
                int got = 0, n;
                while (got < head.Length && (n = s.Read(head, got, head.Length - got)) > 0) got += n;
                if (got < 12) return meta;

                if (head[0] == 0xFF && head[1] == 0xD8) ReadJpeg(head, meta);
                else if (head[0] == 0x89 && head[1] == 'P') { meta.Width = (int)U32(head, 16, true); meta.Height = (int)U32(head, 20, true); FindExif(head, meta); }
                else if (head[0] == 'G' && head[1] == 'I' && head[2] == 'F') { meta.Width = (int)U16(head, 6, false); meta.Height = (int)U16(head, 8, false); }
                else if (IsTiff(head, 0)) ReadTiff(head, 0, meta, true);
                else
                {
                    if (Encoding.ASCII.GetString(head, 4, 4) == "ftyp") ReadHeifSize(head, meta);
                    FindExif(head, meta);
                    meta.Orientation = 1; // decoders for these formats already apply the rotation
                }
            }
            return meta;
        }

        static uint U16(byte[] b, int o, bool big) { return o < 0 || o + 2 > b.Length ? 0 : big ? (uint)(b[o] << 8 | b[o + 1]) : (uint)(b[o + 1] << 8 | b[o]); }
        static uint U32(byte[] b, int o, bool big) { return o < 0 || o + 4 > b.Length ? 0 : big ? U16(b, o, true) << 16 | U16(b, o + 2, true) : U16(b, o + 2, false) << 16 | U16(b, o, false); }
        static bool IsTiff(byte[] b, int o)
        {
            if (o + 8 > b.Length) return false;
            return (b[o] == 'M' && b[o + 1] == 'M' && b[o + 2] == 0 && b[o + 3] == 42) || (b[o] == 'I' && b[o + 1] == 'I' && b[o + 2] == 42 && b[o + 3] == 0);
        }

        static void ReadJpeg(byte[] b, Meta meta)
        {
            int p = 2;
            while (p + 9 < b.Length && b[p] == 0xFF)
            {
                int marker = b[p + 1];
                if (marker == 0xFF) { p++; continue; }
                int length = (int)U16(b, p + 2, true);
                if (marker == 0xE1 && b[p + 4] == 'E' && b[p + 5] == 'x' && IsTiff(b, p + 10)) ReadTiff(b, p + 10, meta, false);
                else if (marker >= 0xC0 && marker <= 0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC)
                {
                    meta.Height = (int)U16(b, p + 5, true); meta.Width = (int)U16(b, p + 7, true); return;
                }
                else if (marker == 0xDA || length < 2) return;
                p += 2 + length;
            }
        }

        // HEIC, CR3, RAF and PNG wrap a TIFF block behind one of these labels.
        static void FindExif(byte[] b, Meta meta)
        {
            for (int i = 0; i + 14 < b.Length && !meta.Taken.HasValue; i++)
            {
                int at = -1;
                if (b[i] == 'E' && b[i + 1] == 'x' && b[i + 2] == 'i' && b[i + 3] == 'f' && b[i + 4] == 0 && b[i + 5] == 0) at = i + 6;
                else if (b[i] == 'C' && b[i + 1] == 'M' && b[i + 2] == 'T' && (b[i + 3] == '1' || b[i + 3] == '2')) at = i + 4;
                else if (b[i] == 'e' && b[i + 1] == 'X' && b[i + 2] == 'I' && b[i + 3] == 'f') at = i + 4;
                if (at > 0 && IsTiff(b, at)) ReadTiff(b, at, meta, false);
            }
        }

        static void ReadHeifSize(byte[] b, Meta meta)
        {
            for (int i = 0; i + 16 < b.Length; i++)
                if (b[i] == 'i' && b[i + 1] == 's' && b[i + 2] == 'p' && b[i + 3] == 'e')
                {
                    int w = (int)U32(b, i + 8, true), h = (int)U32(b, i + 12, true);
                    if ((long)w * h > (long)meta.Width * meta.Height && w < 100000 && h < 100000) { meta.Width = w; meta.Height = h; }
                }
        }

        static void ReadTiff(byte[] b, int start, Meta meta, bool wantSize)
        {
            bool big = b[start] == 'M';
            DateTime? taken = null;
            var offsets = new Queue<long>();
            offsets.Enqueue(U32(b, start + 4, big));
            for (int guard = 0; offsets.Count > 0 && guard < 8; guard++)
            {
                long ifd = start + offsets.Dequeue();
                if (ifd + 2 > b.Length) continue;
                int count = (int)U16(b, (int)ifd, big), w = 0, h = 0;
                for (int i = 0; i < count; i++)
                {
                    int e = (int)ifd + 2 + i * 12;
                    if (e + 12 > b.Length) break;
                    uint tag = U16(b, e, big), type = U16(b, e + 2, big);
                    int value = (int)(type == 3 ? U16(b, e + 8, big) : U32(b, e + 8, big));
                    if (tag == 0x0112 && guard == 0 && value >= 1 && value <= 8) meta.Orientation = value;
                    else if (tag == 0x8769 || (wantSize && tag == 0x014A && U32(b, e + 4, big) == 1)) offsets.Enqueue((uint)value);
                    else if (tag == 0x0100) w = value;
                    else if (tag == 0x0101) h = value;
                    else if (tag == 0x9003) taken = ParseDate(b, (long)start + (uint)value);
                    else if (tag == 0x9004 && !taken.HasValue) taken = ParseDate(b, (long)start + (uint)value);
                }
                if (wantSize && (long)w * h > (long)meta.Width * meta.Height) { meta.Width = w; meta.Height = h; }
            }
            if (taken.HasValue) meta.Taken = taken;
        }

        static DateTime? ParseDate(byte[] b, long at)
        {
            if (at < 0 || at + 19 > b.Length) return null;
            DateTime t;
            if (!DateTime.TryParseExact(Encoding.ASCII.GetString(b, (int)at, 19), "yyyy:MM:dd HH:mm:ss",
                System.Globalization.CultureInfo.InvariantCulture, System.Globalization.DateTimeStyles.None, out t)) return null;
            return Plausible(t);
        }

        static DateTime? Plausible(DateTime t) { return t.Year >= 1980 && t < DateTime.Now.AddDays(2) ? (DateTime?)t : null; }

        // MP4 and MOV: walk the top-level boxes to 'moov'. Other containers simply have no details here.
        static void ReadMovie(Stream s, Meta meta)
        {
            var h = new byte[16];
            long at = 0;
            for (int guard = 0; guard < 4096 && at + 8 <= s.Length; guard++)
            {
                s.Position = at;
                int got = s.Read(h, 0, 16);
                if (got < 8) return;
                long size = U32(h, 0, true);
                string type = Encoding.ASCII.GetString(h, 4, 4);
                if (size == 1) size = (long)U32(h, 8, true) << 32 | U32(h, 12, true);
                else if (size == 0) size = s.Length - at;
                if (size < 8) return;
                if (guard == 0 && type != "ftyp" && type != "moov" && type != "mdat" && type != "wide" && type != "free" && type != "skip") return;
                if (type == "moov")
                {
                    if (size > 64 << 20) return;
                    var moov = new byte[(int)Math.Min(size, s.Length - at)];
                    s.Position = at;
                    int n, read = 0;
                    while (read < moov.Length && (n = s.Read(moov, read, moov.Length - read)) > 0) read += n;
                    ReadMoov(moov, 8, moov.Length, meta);
                    return;
                }
                at += size;
            }
        }

        static void ReadMoov(byte[] b, int from, int to, Meta meta)
        {
            for (int p = from; p + 8 <= to; )
            {
                long size = U32(b, p, true);
                if (size < 8 || p + size > to) return;
                string type = Encoding.ASCII.GetString(b, p + 4, 4);
                bool wide = b[Math.Min(p + 8, b.Length - 1)] == 1;
                if (type == "trak") ReadMoov(b, p + 8, p + (int)size, meta);
                else if (type == "mvhd")
                {
                    ulong created = wide ? (ulong)U32(b, p + 12, true) << 32 | U32(b, p + 16, true) : U32(b, p + 12, true);
                    uint scale = U32(b, p + (wide ? 28 : 20), true);
                    ulong duration = wide ? (ulong)U32(b, p + 32, true) << 32 | U32(b, p + 36, true) : U32(b, p + 24, true);
                    if (scale > 0) meta.Duration = Math.Round((double)duration / scale, 3);
                    if (created > 0 && created < 10000000000UL)
                        meta.Taken = Plausible(new DateTime(1904, 1, 1, 0, 0, 0, DateTimeKind.Utc).AddSeconds(created).ToLocalTime());
                }
                else if (type == "tkhd")
                {
                    int o = p + (wide ? 96 : 84), w = (int)(U32(b, o, true) >> 16), h = (int)(U32(b, o + 4, true) >> 16);
                    if ((long)w * h > (long)meta.Width * meta.Height) { meta.Width = w; meta.Height = h; }
                }
                p += (int)size;
            }
        }
    }
}
