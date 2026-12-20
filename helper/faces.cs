// Compiled together with helper.cs, after it, so the using lines have to be inside the namespace. C# 5 syntax only.
namespace Xceler8MediaManager
{
    using System.Drawing;
    using System.Drawing.Imaging;

    // Finds faces in photos, and works out which of them are looking at the camera.
    public static class Faces
    {
        const int FindSize = 640, MeshSize = 256, MeshPoints = 478;
        // How far from the camera someone can look, in degrees, and still count. In tests this found 91% of those looking at it
        // and let in 20% of those looking 18 degrees away.
        const double LookLimit = 10.0;
        // Height of an open eye relative to its width. Closed eyes measure about 0.05 and narrowed ones 0.15.
        const double EyeOpen = 0.10;
        // People much further away than the nearest one are passers-by.
        const double SmallestShare = 0.25;

        class Face { public double Score, X, Y, W, H; public double[] Eyes; }

        class Picture
        {
            public int Width, Height, Stride;
            public byte[] Pixels;

            public Picture(string path)
            {
                using (var bitmap = new Bitmap(path))
                {
                    Width = bitmap.Width;
                    Height = bitmap.Height;
                    BitmapData data = bitmap.LockBits(new Rectangle(0, 0, Width, Height), ImageLockMode.ReadOnly, PixelFormat.Format24bppRgb);
                    Stride = data.Stride;
                    Pixels = new byte[Stride * Height];
                    Marshal.Copy(data.Scan0, Pixels, 0, Pixels.Length);
                    bitmap.UnlockBits(data);
                }
            }

            // A size x size piece as blue, green, red. Its top left corner is at (x, y) and one step across it is (dx, dy).
            public float[] Piece(double x, double y, double dx, double dy, int size)
            {
                var result = new float[size * size * 3];
                int n = Math.Max(1, (int)Math.Ceiling(Math.Sqrt(dx * dx + dy * dy) - 0.01));
                float share = 1f / (n * n);
                for (int row = 0; row < size; row++)
                    for (int column = 0; column < size; column++)
                    {
                        int o = (row * size + column) * 3;
                        for (int i = 0; i < n * n; i++)
                        {
                            double u = column + (i % n + 0.5) / n, v = row + (i / n + 0.5) / n;
                            Add(x + u * dx - v * dy - 0.5, y + u * dy + v * dx - 0.5, share, result, o);
                        }
                    }
                return result;
            }

            void Add(double x, double y, float share, float[] to, int o)
            {
                int left = (int)Math.Floor(x), top = (int)Math.Floor(y);
                if (left < 0 || top < 0 || left + 1 >= Width || top + 1 >= Height) return;
                float fx = (float)(x - left), fy = (float)(y - top);
                int a = top * Stride + left * 3, b = a + Stride;
                for (int c = 0; c < 3; c++)
                    to[o + c] += share * ((Pixels[a + c] * (1 - fx) + Pixels[a + c + 3] * fx) * (1 - fy) + (Pixels[b + c] * (1 - fx) + Pixels[b + c + 3] * fx) * fy);
            }
        }

        // Lines: faces, folder of the models, then id and path of each photo. The photos have to be upright.
        public static void Count(string[] lines)
        {
            var photos = lines.Skip(2).Where(l => l != "").Select(l => l.Split('\t')).ToList();
            var network = new Network(Path.Combine(lines[1], "onnxruntime.dll"));
            IntPtr finder = network.Load(Path.Combine(lines[1], "find_faces.onnx"));
            IntPtr mesher = network.Load(Path.Combine(lines[1], "face_points.onnx"));
            Parallel.ForEach(photos, new ParallelOptions { MaxDegreeOfParallelism = Math.Max(1, Math.Min(6, Environment.ProcessorCount / 2)) }, (photo, state) =>
            {
                if (Helper.Cancelled) { state.Stop(); return; }
                try
                {
                    var picture = new Picture(photo[1]);
                    List<Face> faces = Find(network, finder, picture);
                    double nearest = faces.Count == 0 ? 0 : faces.Max(f => f.W);
                    faces = faces.Where(f => f.W >= nearest * SmallestShare).ToList();
                    Helper.Emit("FACES", photo[0], faces.Count, faces.Count(f => Looking(network, mesher, picture, f)));
                }
                catch (Exception x) { Helper.Emit("WARN", photo[0], x.Message); }
            });
        }

        static List<Face> Find(Network network, IntPtr finder, Picture picture)
        {
            var found = new List<Face>();
            double w = picture.Width, h = picture.Height;
            FindIn(network, finder, picture, 0, 0, w, h, found);
            // Closer looks at overlapping quarters, for the small faces in group photos.
            if (Math.Max(w, h) > FindSize * 1.25)
                foreach (double x in new[] { 0, w * 0.4 })
                    foreach (double y in new[] { 0, h * 0.4 })
                        FindIn(network, finder, picture, x, y, w * 0.6, h * 0.6, found);
            var kept = new List<Face>();
            foreach (Face face in found.OrderByDescending(f => f.Score))
                if (!kept.Any(k => SameFace(k, face))) kept.Add(face);
            return kept;
        }

        static bool SameFace(Face a, Face b)
        {
            double across = Math.Min(a.X + a.W, b.X + b.W) - Math.Max(a.X, b.X), down = Math.Min(a.Y + a.H, b.Y + b.H) - Math.Max(a.Y, b.Y);
            if (across <= 0 || down <= 0) return false;
            double shared = across * down, first = a.W * a.H, second = b.W * b.H;
            return shared / (first + second - shared) > 0.3 || shared / Math.Min(first, second) > 0.6;
        }

        static readonly string[] FindOutputs = { "cls_8", "cls_16", "cls_32", "obj_8", "obj_16", "obj_32", "bbox_8", "bbox_16", "bbox_32", "kps_8", "kps_16", "kps_32" };

        static void FindIn(Network network, IntPtr finder, Picture picture, double x, double y, double w, double h, List<Face> found)
        {
            double scale = Math.Max(w, h) / FindSize;
            float[] piece = picture.Piece(x, y, scale, 0, FindSize);
            var input = new float[piece.Length];
            for (int i = 0; i < FindSize * FindSize; i++)
                for (int c = 0; c < 3; c++) input[c * FindSize * FindSize + i] = piece[i * 3 + c];
            float[][] o = network.Run(finder, "input", input, new long[] { 1, 3, FindSize, FindSize }, FindOutputs,
                new[] { 6400, 1600, 400, 6400, 1600, 400, 25600, 6400, 1600, 64000, 16000, 4000 });
            for (int level = 0; level < 3; level++)
            {
                int step = 8 << level, columns = FindSize / step;
                for (int i = 0; i < columns * columns; i++)
                {
                    double score = Math.Sqrt(Math.Max(0, Math.Min(1, o[level][i])) * Math.Max(0, Math.Min(1, o[3 + level][i])));
                    if (score < 0.7) continue;
                    int column = i % columns, row = i / columns;
                    float[] box = o[6 + level], points = o[9 + level];
                    double fw = Math.Exp(box[i * 4 + 2]) * step * scale, fh = Math.Exp(box[i * 4 + 3]) * step * scale;
                    var face = new Face { Score = score, W = fw, H = fh,
                        X = x + (column + box[i * 4]) * step * scale - fw / 2, Y = y + (row + box[i * 4 + 1]) * step * scale - fh / 2, Eyes = new double[4] };
                    for (int k = 0; k < 4; k++)
                        face.Eyes[k] = (k % 2 == 0 ? x : y) + (points[i * 10 + k] + (k % 2 == 0 ? column : row)) * step * scale;
                    // Cut off by the edge of a quarter: another one, or the whole picture, shows all of it.
                    double edge = 2 * scale;
                    if ((x > 0 && face.X < x + edge) || (y > 0 && face.Y < y + edge)
                        || (x + w < picture.Width - 1 && face.X + fw > x + w - edge) || (y + h < picture.Height - 1 && face.Y + fh > y + h - edge)) continue;
                    found.Add(face);
                }
            }
        }

        // Averages three crops of the face and their mirror images, which steadies the result.
        static bool Looking(Network network, IntPtr mesher, Picture picture, Face face)
        {
            double angle = Math.Atan2(face.Eyes[3] - face.Eyes[1], face.Eyes[2] - face.Eyes[0]);
            var sum = new double[5];
            double certainty = 0;
            foreach (double margin in new[] { 1.15, 1.3, 1.45 })
            {
                double step = Math.Max(face.W, face.H) * margin / MeshSize, dx = Math.Cos(angle) * step, dy = Math.Sin(angle) * step, half = MeshSize / 2.0;
                float[] piece = picture.Piece(face.X + face.W / 2 - half * dx + half * dy, face.Y + face.H / 2 - half * dy - half * dx, dx, dy, MeshSize);
                foreach (bool mirrored in new[] { false, true })
                {
                    var input = new float[piece.Length];
                    for (int i = 0; i < MeshSize * MeshSize; i++)
                    {
                        int from = mirrored ? i - i % MeshSize + MeshSize - 1 - i % MeshSize : i;
                        for (int c = 0; c < 3; c++) input[i * 3 + c] = piece[from * 3 + 2 - c] / 255f;
                    }
                    float[][] o = network.Run(mesher, "input_12", input, new long[] { 1, MeshSize, MeshSize, 3 }, new[] { "Identity", "Identity_1" }, new[] { MeshPoints * 3, 1 });
                    certainty += o[1][0] / 6;
                    double[] m = Measure(o[0]);
                    for (int i = 0; i < 5; i++) sum[i] += m[i] * (mirrored && (i == 0 || i == 2) ? -1 : 1) / 6;
                }
            }
            // Below zero, it is a profile, the back of a head or not a face.
            if (certainty < 0 || sum[4] / 2 < EyeOpen) return false;
            double across = -0.522 * sum[0] + 69.629 * sum[2];
            double up = 0.353 * sum[1] - 91.477 * sum[3] + 27.451 * sum[4] - 32.143;
            return Math.Sqrt(across * across + up * up) < LookLimit;
        }

        // Which way the head is turned and tilted, then for both eyes together: how far the iris is across and down, and how open they are.
        static double[] Measure(float[] p)
        {
            double[] x = Unit(Minus(p, 263, 33)), down = Minus(p, 152, 10);
            double along = Dot(down, x);
            double[] y = Unit(new[] { down[0] - x[0] * along, down[1] - x[1] * along, down[2] - x[2] * along });
            var z = new[] { x[1] * y[2] - x[2] * y[1], x[2] * y[0] - x[0] * y[2], x[0] * y[1] - x[1] * y[0] };
            var result = new double[5];
            result[0] = Math.Atan2(z[0], z[2]) * 180 / Math.PI;
            result[1] = Math.Atan2(z[1], Math.Sqrt(z[0] * z[0] + z[2] * z[2])) * 180 / Math.PI;
            // Left corner, right corner, upper lid, lower lid, iris.
            foreach (int[] eye in new[] { new[] { 33, 133, 159, 145, 468 }, new[] { 362, 263, 386, 374, 473 } })
            {
                double[] width = Minus(p, eye[1], eye[0]), lids = Minus(p, eye[2], eye[3]);
                double flat = Math.Sqrt(width[0] * width[0] + width[1] * width[1]), ex = width[0] / flat, ey = width[1] / flat;
                double ix = p[eye[4] * 3] - (p[eye[0] * 3] + p[eye[1] * 3]) / 2, iy = p[eye[4] * 3 + 1] - (p[eye[0] * 3 + 1] + p[eye[1] * 3 + 1]) / 2;
                result[2] += (ix * ex + iy * ey) / flat;
                result[3] += (iy * ex - ix * ey) / flat;
                result[4] += Math.Sqrt(Dot(lids, lids) / Dot(width, width));
            }
            return result;
        }

        static double[] Minus(float[] p, int a, int b) { return new double[] { p[a * 3] - p[b * 3], p[a * 3 + 1] - p[b * 3 + 1], p[a * 3 + 2] - p[b * 3 + 2] }; }
        static double Dot(double[] a, double[] b) { return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]; }
        static double[] Unit(double[] v) { double n = Math.Sqrt(Dot(v, v)); return new[] { v[0] / n, v[1] / n, v[2] / n }; }
    }

    // The few ONNX Runtime calls needed, through its C interface. The numbers are positions in its OrtApi table, which never change.
    class Network
    {
        [DllImport("kernel32", SetLastError = true, CharSet = CharSet.Unicode)] static extern IntPtr LoadLibraryEx(string path, IntPtr reserved, uint flags);
        [DllImport("kernel32", CharSet = CharSet.Ansi)] static extern IntPtr GetProcAddress(IntPtr module, string name);

        delegate IntPtr GetBase();
        delegate IntPtr GetApi(uint version);
        delegate IntPtr GetMessage(IntPtr status);
        delegate void Release(IntPtr thing);
        delegate IntPtr CreateEnv(int level, IntPtr name, out IntPtr env);
        delegate IntPtr Make(out IntPtr thing);
        delegate IntPtr Change(IntPtr thing);
        delegate IntPtr SetNumber(IntPtr options, int number);
        delegate IntPtr CreateSession(IntPtr env, [MarshalAs(UnmanagedType.LPWStr)] string path, IntPtr options, out IntPtr session);
        delegate IntPtr CreateMemory(int allocator, int kind, out IntPtr memory);
        delegate IntPtr CreateTensor(IntPtr memory, IntPtr data, UIntPtr bytes, long[] shape, UIntPtr dimensions, int type, out IntPtr value);
        delegate IntPtr GetData(IntPtr value, out IntPtr data);
        delegate IntPtr RunSession(IntPtr session, IntPtr options, IntPtr[] inputNames, IntPtr[] inputs, UIntPtr inputCount, IntPtr[] outputNames, UIntPtr outputCount, [In, Out] IntPtr[] outputs);

        readonly IntPtr api, env, options, memory;
        readonly GetMessage message;
        readonly Release releaseStatus, releaseValue;
        readonly CreateTensor createTensor;
        readonly GetData getData;
        readonly RunSession run;

        T Call<T>(int position) { return (T)(object)Marshal.GetDelegateForFunctionPointer(Marshal.ReadIntPtr(api, position * IntPtr.Size), typeof(T)); }

        void Check(IntPtr status)
        {
            if (status == IntPtr.Zero) return;
            string text = Marshal.PtrToStringAnsi(message(status));
            releaseStatus(status);
            throw new InvalidOperationException(text);
        }

        public Network(string library)
        {
            // By full path, as Windows has an older one of its own. 8: also look for what it needs in its own folder.
            IntPtr module = LoadLibraryEx(library, IntPtr.Zero, 8);
            if (module == IntPtr.Zero) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
            IntPtr start = ((GetBase)Marshal.GetDelegateForFunctionPointer(GetProcAddress(module, "OrtGetApiBase"), typeof(GetBase)))();
            api = ((GetApi)Marshal.GetDelegateForFunctionPointer(Marshal.ReadIntPtr(start), typeof(GetApi)))(17);
            message = Call<GetMessage>(2);
            releaseStatus = Call<Release>(93);
            releaseValue = Call<Release>(96);
            createTensor = Call<CreateTensor>(49);
            getData = Call<GetData>(51);
            run = Call<RunSession>(9);
            Check(Call<CreateEnv>(3)(3, Marshal.StringToHGlobalAnsi("faces"), out env));
            Check(Call<Change>(6)(env)); // DisableTelemetryEvents
            Check(Call<Make>(10)(out options));
            // One thread each, because several photos are done at once.
            Check(Call<SetNumber>(24)(options, 1));
            Check(Call<CreateMemory>(69)(1, 0, out memory));
        }

        public IntPtr Load(string model)
        {
            IntPtr session;
            Check(Call<CreateSession>(7)(env, model, options, out session));
            return session;
        }

        public float[][] Run(IntPtr session, string inputName, float[] input, long[] shape, string[] outputNames, int[] lengths)
        {
            IntPtr value = IntPtr.Zero, name = Marshal.StringToHGlobalAnsi(inputName);
            IntPtr[] names = outputNames.Select(n => Marshal.StringToHGlobalAnsi(n)).ToArray();
            var outputs = new IntPtr[names.Length];
            GCHandle pin = GCHandle.Alloc(input, GCHandleType.Pinned);
            try
            {
                Check(createTensor(memory, pin.AddrOfPinnedObject(), (UIntPtr)(uint)(input.Length * 4), shape, (UIntPtr)(uint)shape.Length, 1, out value));
                Check(run(session, IntPtr.Zero, new[] { name }, new[] { value }, (UIntPtr)1u, names, (UIntPtr)(uint)names.Length, outputs));
                var result = new float[names.Length][];
                for (int i = 0; i < result.Length; i++)
                {
                    IntPtr data;
                    Check(getData(outputs[i], out data));
                    result[i] = new float[lengths[i]];
                    Marshal.Copy(data, result[i], 0, lengths[i]);
                }
                return result;
            }
            finally
            {
                foreach (IntPtr output in outputs.Concat(new[] { value })) if (output != IntPtr.Zero) releaseValue(output);
                foreach (IntPtr text in names.Concat(new[] { name })) Marshal.FreeHGlobal(text);
                pin.Free();
            }
        }
    }
}
