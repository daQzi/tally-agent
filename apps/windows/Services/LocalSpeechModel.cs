using System.Diagnostics;
using System.IO;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using SherpaOnnx;

namespace DingPin.Windows.Services;

internal sealed record LocalSpeechModel(string Id, string Package, long Size, string Sha256, string[] Files)
{
    public static readonly LocalSpeechModel Qwen = new("qwen3", "sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25",
        878702423, "393f8a14e2f5fb96746aaab342997a40641001fbd5bf9592a080a8329178ee96",
        ["conv_frontend.onnx", "encoder.int8.onnx", "decoder.int8.onnx", "tokenizer/vocab.json", "tokenizer/merges.txt", "tokenizer/tokenizer_config.json"]);
    public static readonly LocalSpeechModel SenseVoice = new("sensevoice", "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17",
        163002883, "7d1efa2138a65b0b488df37f8b89e3d91a60676e416f515b952358d83dfd347e", ["model.int8.onnx", "tokens.txt"]);

    internal string Root { get; init; } = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "DingPin", "LocalONNX");
    public string Folder => Path.Combine(Root, Package);
    public string DownloadUrl => $"https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/{Package}.tar.bz2";
    public bool Installed => IsComplete(Folder);
    private bool IsComplete(string path) => Files.All(f => new FileInfo(Path.Combine(path, f)) is { Exists: true, Length: > 0 });

    public async Task InstallAsync(string? archive, IProgress<string> progress, CancellationToken token)
    {
        var staging = Directory.CreateDirectory(Path.Combine(Root, Guid.NewGuid().ToString("N"))).FullName;
        try
        {
            using var client = new HttpClient { Timeout = TimeSpan.FromMinutes(5) };
            await using var source = archive == null ? await client.GetStreamAsync(DownloadUrl, token) : File.OpenRead(archive);
            var file = Path.Combine(staging, "model.tar.bz2");
            using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            await using (var output = File.Create(file))
            {
                var buffer = new byte[131072];
                long percent = -1;
                int n;
                while ((n = await source.ReadAsync(buffer, token)) > 0)
                {
                    if (output.Position + n > Size) throw new InvalidDataException("模型包大小不符。");
                    hash.AppendData(buffer, 0, n);
                    await output.WriteAsync(buffer.AsMemory(0, n), token);
                    var next = output.Position * 100 / Size;
                    if (percent != next) progress.Report($"正在校验并安装模型 {next}%");
                    percent = next;
                }
            }
            if (!hash.GetHashAndReset().SequenceEqual(Convert.FromHexString(Sha256)))
                throw new InvalidDataException($"模型包校验失败，请使用 {Package}.tar.bz2。");

            // Only unpack the verified upstream archive, entirely outside the live directory.
            progress.Report("正在解压模型…");
            var tar = OperatingSystem.IsWindows() ? Path.Combine(Environment.SystemDirectory, "tar.exe") : "/usr/bin/tar";
            using var process = Process.Start(new ProcessStartInfo(tar)
            {
                UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = staging,
                ArgumentList = { "-xf", file }
            }) ?? throw new IOException("无法启动 tar 解压模型。");
            using var cancel = token.Register(() =>
            {
                try { if (!process.HasExited) process.Kill(); }
                catch (InvalidOperationException) { /* Already exited. */ }
            });
            await process.WaitForExitAsync();
            token.ThrowIfCancellationRequested();
            var unpacked = Path.Combine(staging, Package);
            if (process.ExitCode != 0 || !IsComplete(unpacked)) throw new InvalidDataException("模型解压失败，请检查磁盘剩余空间。");
            if (Installed) return;
            if (Directory.Exists(Folder)) Directory.Move(Folder, Path.Combine(staging, "incomplete"));
            Directory.Move(unpacked, Folder);
        }
        finally { Directory.Delete(staging, true); }
    }

    internal static string Hotwords(string input)
    {
        var words = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var result = "";
        foreach (var raw in Regex.Split(input, @"[,，、\p{Cc}]").Take(80))
        {
            var word = raw.Trim();
            if (word.Length == 0 || word.Contains("<|") || word.Contains("|>") || !words.Add(word)) continue;
            var candidate = result.Length == 0 ? word : result + "," + word;
            if (Encoding.UTF8.GetByteCount(candidate) <= 96) result = candidate;
        }
        return result;
    }

    public OfflineRecognizer Open(string terms)
    {
        if (!Installed) throw new FileNotFoundException("请先安装所选语音模型。");
        var config = new OfflineRecognizerConfig();
        config.ModelConfig.NumThreads = Math.Clamp(Environment.ProcessorCount / 2, 1, 4);
        if (Id == Qwen.Id)
        {
            config.ModelConfig.Qwen3Asr.ConvFrontend = Path.Combine(Folder, Files[0]);
            config.ModelConfig.Qwen3Asr.Encoder = Path.Combine(Folder, Files[1]);
            config.ModelConfig.Qwen3Asr.Decoder = Path.Combine(Folder, Files[2]);
            config.ModelConfig.Qwen3Asr.Tokenizer = Path.Combine(Folder, "tokenizer");
            // Rapid Chinese speech can exhaust the default 128 tokens before the end of a sentence.
            config.ModelConfig.Qwen3Asr.MaxNewTokens = 224;
            config.ModelConfig.Qwen3Asr.Hotwords = Hotwords(terms);
        }
        else
        {
            config.ModelConfig.SenseVoice.Model = Path.Combine(Folder, Files[0]);
            config.ModelConfig.SenseVoice.Language = "auto";
            config.ModelConfig.SenseVoice.UseInverseTextNormalization = 1;
            config.ModelConfig.Tokens = Path.Combine(Folder, Files[1]);
        }
        return new OfflineRecognizer(config);
    }

    public static string Decode(OfflineRecognizer recognizer, float[] samples)
    {
        using var stream = recognizer.CreateStream();
        stream.AcceptWaveform(16000, samples);
        recognizer.Decode(stream);
        var text = Regex.Replace(stream.Result.Text, @"<\|[^|]*\|>", "").Trim();
        var parts = text.Split("，,。.！!？?、 ".ToCharArray(), StringSplitOptions.RemoveEmptyEntries);
        return !text.Any(char.IsLetterOrDigit) || (parts.Length >= 4 && parts.All(p => p == parts[0])) ? "" : text;
    }
}
