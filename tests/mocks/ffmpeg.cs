public class M {
    public static int Main(string[] a) {
        string dump = System.Environment.GetEnvironmentVariable("MOCK_FFMPEG_DUMP");
        if (dump != null && a.Length == 3 && a[1] == "-i") {
            System.Console.Error.Write(System.IO.File.ReadAllText(dump));
            return 1;
        }
        // Metadata deliberately precedes the real audio stream.
        System.Console.Error.WriteLine("    title: Audio: not_a_stream");
        System.Console.Error.WriteLine("  Duration: 00:00:10.00, start: 0.000000, bitrate: 1000 kb/s");
        string log = System.Environment.GetEnvironmentVariable("MOCK_FFMPEG_LOG");
        if (log != null) System.IO.File.AppendAllText(log, string.Join(" ", a) + System.Environment.NewLine);
        if (System.Array.IndexOf(a,"-encoders") >= 0)
            System.Console.WriteLine(" V..... libx264 H.264\n A..... aac AAC");
        string ac = System.Environment.GetEnvironmentVariable("MOCK_FFMPEG_AUDIO_CODEC");
        if (ac != null) System.Console.Error.WriteLine("    Stream #0:1(und): Audio: " + ac + ", 48000 Hz, stereo, fltp, 128 kb/s");
        int ns = 0; int.TryParse(System.Environment.GetEnvironmentVariable("MOCK_FFMPEG_SUBS") ?? "0", out ns);
        for (int i = 0; i < ns; i++) System.Console.Error.WriteLine("    Stream #0:" + (i + 2) + "(eng): Subtitle: subrip");
        if (System.Environment.GetEnvironmentVariable("MOCK_FFMPEG_BROKEN") != null && System.Array.IndexOf(a, "null") >= 0) return 1;
        bool encode = a.Length > 1 && (a[a.Length - 1] == "-y" || a[a.Length - 1] == "-n");
        if (System.Environment.GetEnvironmentVariable("MOCK_FFMPEG_FAIL") != null && encode) return 1;
        if (encode) {
            int target = a.Length - 2;
            if (target > 1 && a[target-1] == "-progress") target -= 2;
            System.IO.File.WriteAllText(a[target], "MOCK");
        }
        if (!encode && a.Length>1 && System.Array.IndexOf(a,"-y")>=0 && a[a.Length-1].EndsWith(".mp4"))
            System.IO.File.WriteAllText(a[a.Length-1],"MOCK");
        if (a.Length > 1 && a[a.Length - 1].EndsWith(".png")) System.IO.File.WriteAllText(a[a.Length - 1].Replace("%05d", "00001").Replace("%%", "%"), "MOCK");
        return 0;
    }
}
