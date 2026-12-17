using System.Runtime.InteropServices;
using NAudio.CoreAudioApi;
using NAudio.CoreAudioApi.Interfaces;
using NAudio.Wave;

namespace DingPin.Windows.Services;

// WASAPI process loopback, following Microsoft's ApplicationLoopback sample. Never fall back to system audio.
public static class ApplicationAudio
{
    [DllImport("user32.dll")]
    private static extern uint GetWindowThreadProcessId(nint window, out uint pid);

    [ComImport, Guid("72A22D78-CDE4-431D-B8CC-843A71199B6D"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IOperation
    {
        void GetActivateResult(out int result, [MarshalAs(UnmanagedType.IUnknown)] out object client);
    }

    [ComVisible(true), Guid("41D949AB-9862-444A-80F6-C261334DA5EB"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface ICompletion { void ActivateCompleted(IOperation operation); }

    [ComVisible(true), ClassInterface(ClassInterfaceType.None)]
    public sealed class Completion : ICompletion
    {
        internal readonly TaskCompletionSource<IAudioClient> Done = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public void ActivateCompleted(IOperation operation)
        {
            try
            {
                operation.GetActivateResult(out var hr, out var client);
                Marshal.ThrowExceptionForHR(hr);
                Done.TrySetResult((IAudioClient)client);
            }
            catch (Exception ex) { Done.TrySetException(ex); }
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Activation { public uint Type, ProcessId, Mode; }

    [StructLayout(LayoutKind.Sequential)]
    private struct BlobVariant { public ulong VariantType; public uint Size; public nint Data; }

    [DllImport("Mmdevapi.dll", ExactSpelling = true, CharSet = CharSet.Unicode)]
    private static extern int ActivateAudioInterfaceAsync(string path, in Guid iid, in BlobVariant parameters,
        ICompletion completion, out IOperation operation);

    internal static uint Process(ulong window)
    {
        GetWindowThreadProcessId((nint)window, out var pid);
        if (pid == 0 || pid == Environment.ProcessId) throw new InvalidOperationException("无法定位窗口的应用声音。");
        return pid;
    }

    internal static async Task<AudioClient> OpenAsync(uint pid, EventWaitHandle samples)
    {
        if (!OperatingSystem.IsWindowsVersionAtLeast(10, 0, 20348))
            throw new PlatformNotSupportedException("此系统不支持单独听取应用声音，请升级 Windows。");
        var activation = new Activation { Type = 1, ProcessId = pid, Mode = 0 }; // include process tree
        var blob = new BlobVariant { VariantType = 65, Size = (uint)Marshal.SizeOf<Activation>() };
        blob.Data = Marshal.AllocHGlobal((int)blob.Size);
        try
        {
            Marshal.StructureToPtr(activation, blob.Data, false);
            var callback = new Completion();
            Marshal.ThrowExceptionForHR(ActivateAudioInterfaceAsync(@"VAD\Process_Loopback", typeof(IAudioClient).GUID,
                blob, callback, out var operation));
            var client = new AudioClient(await callback.Done.Task.WaitAsync(TimeSpan.FromSeconds(10)));
            GC.KeepAlive(operation);
            try
            {
                client.Initialize(AudioClientShareMode.Shared, AudioClientStreamFlags.Loopback |
                    AudioClientStreamFlags.EventCallback | AudioClientStreamFlags.AutoConvertPcm,
                    0, 0, new WaveFormat(SpeechSegmenter.Rate, 16, 1), Guid.Empty);
                client.SetEventHandle(samples.SafeWaitHandle.DangerousGetHandle());
                return client;
            }
            catch { client.Dispose(); throw; }
        }
        finally { Marshal.FreeHGlobal(blob.Data); }
    }

    internal static unsafe void Drain(AudioCaptureClient capture, SpeechSegmenter output, double now)
    {
        while (capture.GetNextPacketSize() > 0)
        {
            var ptr = capture.GetBuffer(out var frames, out var flags);
            try
            {
                if (frames > 0 && (flags & AudioClientBufferFlags.Silent) == 0)
                    output.Feed(new ReadOnlySpan<short>((void*)ptr, frames), now);
            }
            finally { capture.ReleaseBuffer(frames); }
        }
    }
}
