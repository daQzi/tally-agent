using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading.Channels;
using NAudio.CoreAudioApi;
using NAudio.Wave;

namespace DingPin.Windows.Services;

// Each source has its own WASAPI client; the remote host's playback stream stays independent.
internal sealed class LocalSpeechCapture
{
    private readonly TaskCompletionSource _stop = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private readonly Channel<SpeechSegment> _queue = Channel.CreateBounded<SpeechSegment>(64);
    private readonly Stopwatch _clock = new();
    private int _pending;
    private Exception? _error;

    public void Stop() => _stop.TrySetResult();

    private void Fail(Exception error)
    {
        Interlocked.CompareExchange(ref _error, error, null);
        Stop();
    }

    private void Enqueue(SpeechSegment segment)
    {
        // Never spend extra inference time on a draft while a previous utterance is in flight.
        if (!segment.IsFinal && Volatile.Read(ref _pending) != 0) return;
        Interlocked.Increment(ref _pending);
        if (_queue.Writer.TryWrite(segment)) return;
        Interlocked.Decrement(ref _pending);
        if (segment.IsFinal) Fail(new InvalidOperationException("识别积压，已停止录音，末尾可能不完整。请改用轻量模型。"));
    }

    private void Start(WasapiCapture source, SpeechSegmenter segmenter)
    {
        // Shared-mode WASAPI does channel mixing and rate conversion with AutoConvertPcm.
        source.WaveFormat = new WaveFormat(SpeechSegmenter.Rate, 16, 1);
        source.DataAvailable += (_, e) =>
        {
            if (e.BytesRecorded == 0) return;
            lock (segmenter)
                segmenter.Feed(MemoryMarshal.Cast<byte, short>(e.Buffer.AsSpan(0, e.BytesRecorded)), _clock.Elapsed.TotalSeconds);
        };
        source.RecordingStopped += (_, e) =>
        {
            if (!_stop.Task.IsCompleted) Fail(e.Exception ?? new InvalidOperationException("音频设备已断开。"));
        };
        source.StartRecording();
    }

    public async Task<bool> RunAsync(LocalSpeechModel model, string terms, bool microphone, bool meeting, bool autoFinish,
        Action started, Action stopping, Action<SpeechSegment, string> publish, ulong? window = null)
    {
        using var recognizer = model.Open(terms);
        if (_stop.Task.IsCompleted) return false;
        var output = new SpeechSegmenter("Remote", meeting, Enqueue);
        var mic = new SpeechSegmenter("Me", meeting, Enqueue);
        var idle = false;
        var decode = Task.Run(async () =>
        {
            try
            {
                await foreach (var job in _queue.Reader.ReadAllAsync())
                {
                    if (job.IsFinal || Volatile.Read(ref _pending) == 1)
                    {
                        var text = job.Samples.Length == 0 ? "" : LocalSpeechModel.Decode(recognizer, job.Samples);
                        publish(job, text);
                    }
                    Interlocked.Decrement(ref _pending);
                }
            }
            catch (Exception e) { Fail(e); }
        });
        try
        {
            using var samples = new AutoResetEvent(false);
            var pid = window.HasValue ? ApplicationAudio.Process(window.Value) : 0;
            using var app = window.HasValue ? await ApplicationAudio.OpenAsync(pid, samples) : null;
            using var systemAudio = window.HasValue ? null : new WasapiLoopbackCapture();
            using var microphoneAudio = microphone ? new WasapiCapture() : null;
            _clock.Start();
            if (_stop.Task.IsCompleted) return false;
            if (systemAudio != null) Start(systemAudio, output);
            else app!.Start();
            if (microphoneAudio != null) Start(microphoneAudio, mic);
            started();
            while (!_stop.Task.IsCompleted)
            {
                if (app != null)
                {
                    if (samples.WaitOne(100)) ApplicationAudio.Drain(app.AudioCaptureClient, output, _clock.Elapsed.TotalSeconds);
                    if (ApplicationAudio.Process(window!.Value) != pid) throw new InvalidOperationException("音源窗口已关闭。");
                }
                else await Task.WhenAny(_stop.Task, Task.Delay(200));
                var now = _clock.Elapsed.TotalSeconds;
                double last;
                lock (output) { output.CheckGap(now); last = output.LastVoiceTime; }
                lock (mic) { mic.CheckGap(now); last = Math.Max(last, mic.LastVoiceTime); }
                if (autoFinish && now - last >= 15 * 60) { idle = true; Stop(); }
            }
            app?.Stop();
            // Let the final shared-mode packet reach DataAvailable before Dispose joins the capture threads.
            await Task.Delay(60);
        }
        finally
        {
            stopping();
            output.Flush();
            mic.Flush();
            _queue.Writer.Complete();
            await decode;
        }
        if (_error != null) throw _error;
        return idle;
    }
}
