using System;
using System.Runtime.InteropServices;

namespace DingPin.Windows.Services;

// A transient drop must not oscillate the hardware encoder between 60 and 120 Hz.
internal sealed class LanVideoBudget
{
    private int _level = 1;
    private long? _improvingSince;
    private long? _fastSince;

    internal (int Fps, int Kbps) Update(uint rtt, bool congested, long now)
    {
        var next = rtt switch
        {
            <= 15 when !congested => 0,
            < 35 when !congested => 1,
            < 65 => 2,
            <= 120 => 3,
            _ => 4
        };
        _fastSince = next == 0 ? _fastSince ?? now : null;
        if (next < _level)
        {
            _improvingSince ??= now;
            if (now - _improvingSince.Value >= 3000)
            {
                // A single low RTT sample after a stall must not unlock 120 Hz.
                var holdFast = next == 0 && now - _fastSince < 3000;
                _level = holdFast ? 1 : next;
                _improvingSince = holdFast ? _fastSince : null;
            }
        }
        else
        {
            _level = next;
            _improvingSince = null;
        }
        return _level switch
        {
            0 => (120, 32000),
            1 => (60, 24000),
            2 => (60, 16000),
            3 => (45, 10000),
            _ => (30, 6000)
        };
    }
}

// Hysteresis-guarded relay RTT tiers matching macOS RelayRTTProfile (22ms hysteresis, 1080p locked).
internal sealed class RelayVideoBudget
{
    private const uint HysteresisMs = 22;
    private static readonly (uint ThresholdMs, int Fps, int Kbps)[] Tiers =
    {
        (280, 18, 1300),
        (200, 24, 1800),
        (120, 30, 2600),
        (60, 45, 4000),
    };
    private uint _thresholdMs;

    internal void Reset() => _thresholdMs = 0;

    internal (int Fps, int Kbps) Update(uint rttMs)
    {
        foreach (var (threshold, fps, kbps) in Tiers)
        {
            var wasAbove = _thresholdMs >= threshold;
            var entry = wasAbove ? threshold - HysteresisMs : threshold;
            if (rttMs >= entry)
            {
                _thresholdMs = threshold;
                return (fps, kbps);
            }
        }
        _thresholdMs = 0;
        return (60, 5500);
    }
}

// Count consecutive misses only. The cooldown avoids rebuilding a slow encoder every frame.
internal struct HighRefreshGuard
{
    private int _misses;

    internal bool ShouldBackOff(int fps, bool missedInterval)
    {
        _misses = fps > 60 && missedInterval ? _misses + 1 : 0;
        if (_misses < 5) return false;
        _misses = 0;
        return true;
    }
}

internal enum EncoderOutputAction { Continue, Rebuild, Failed }

internal struct EncoderOutputWatchdog
{
    private long? _waitingSince;
    private int _restarts;

    internal void Started(long now) => _waitingSince = now;

    internal EncoderOutputAction Observe(bool produced, bool hasPicture, long now)
    {
        if (produced)
        {
            _waitingSince = null;
            _restarts = 0;
            return EncoderOutputAction.Continue;
        }
        _waitingSince ??= now;
        if (now - _waitingSince.Value < (hasPicture ? 500 : 2000)) return EncoderOutputAction.Continue;
        _waitingSince = null;
        return ++_restarts <= 2 ? EncoderOutputAction.Rebuild : EncoderOutputAction.Failed;
    }
}

internal static class RemoteVideoPolicy
{
    // Zero and omitted fields are both automatic, independently of the other limits.
    internal static int Limit(uint? value, int automatic, int min, int max) =>
        value is null or 0 ? automatic : (int)Math.Clamp(value.Value, (uint)min, (uint)max);

    internal static (int Width, int Height) EncodeSize(int width, int height, int longEdge)
    {
        var edge = Math.Max(width, height);
        if (longEdge <= 0 || longEdge >= edge) return (width & ~1, height & ~1);
        int Scale(int size) => Math.Max(16, (int)Math.Round(size * (double)longEdge / edge) & ~1);
        return (Scale(width), Scale(height));
    }

    internal static float InputFraction(float? coordinate, float extent, bool logical) =>
        coordinate is float value && float.IsFinite(value)
            ? Math.Clamp(logical && extent > 0 ? value / extent : value, 0f, 1f)
            : 0.5f;
}

/// Progressive post-motion P-frame refiner (up to 6 rounds, stopping early once the residual drops
/// below 512 bytes) so static text sharpens without periodic idle re-encodes.
internal struct StillFrameRefiner
{
    public const int MaxRounds = 6;
    public const int InitialDelayMs = 200;
    public const int ConvergedByteThreshold = 512;
    public const int MinRoundIntervalMs = 33;
    public const int MaxRoundIntervalMs = 80;

    private int _roundsSent;
    private long _nextDueTickMs;
    private bool _pending;

    public void OnMotionFrame(long nowMs)
    {
        _roundsSent = 0;
        _pending = true;
        _nextDueTickMs = nowMs + InitialDelayMs;
    }

    public void Reset()
    {
        _roundsSent = 0;
        _pending = false;
        _nextDueTickMs = 0;
    }

    public bool IsRoundDue(long nowMs, bool congested) =>
        _pending && !congested && _roundsSent < MaxRounds && nowMs >= _nextDueTickMs;

    public void OnRefinementEncoded(long nowMs, int payloadBytes, int fps)
    {
        _roundsSent++;
        if (payloadBytes < ConvergedByteThreshold || _roundsSent >= MaxRounds)
        {
            _pending = false;
            return;
        }
        var interval = Math.Clamp(1000 / Math.Max(1, fps), MinRoundIntervalMs, MaxRoundIntervalMs);
        _nextDueTickMs = nowMs + interval;
    }
}

// Downscale into a separate packed BGRA surface: the capture backend may reuse
// the previous unscaled frame on DP_CAPTURE_UNCHANGED. Cache the horizontal map.
internal sealed class RemoteFrameScaler
{
    private byte[] _output = Array.Empty<byte>();
    private int[] _columns = Array.Empty<int>();
    private int _sourceWidth;

    public byte[] Scale(byte[] bgra, int width, int height, int targetW, int targetH)
    {
        // Odd window dimensions only need a one-pixel crop. Preserve the GPU
        // upload's packed stride without filtering an otherwise full-size frame.
        if (width == targetW && height - targetH <= 1) return bgra;
        var length = checked(targetW * targetH * 4);
        if (_output.Length < length) _output = new byte[length];
        if (width - targetW == 1 && height - targetH <= 1)
        {
            for (var y = 0; y < targetH; y++)
                Buffer.BlockCopy(bgra, y * width * 4, _output, y * targetW * 4, targetW * 4);
            return _output;
        }
        if (_sourceWidth != width || _columns.Length != targetW)
        {
            _sourceWidth = width;
            _columns = new int[targetW];
            for (var x = 0; x < targetW; x++) _columns[x] = Position(x, width, targetW);
        }
        var src = MemoryMarshal.Cast<byte, uint>(bgra);
        var dst = MemoryMarshal.Cast<byte, uint>(_output);
        for (var y = 0; y < targetH; y++)
        {
            var sy = Position(y, height, targetH);
            var row = (sy >> 8) * width;
            var next = Math.Min(row + width, (height - 1) * width);
            for (var x = 0; x < targetW; x++)
            {
                var sx = _columns[x];
                var col = sx >> 8;
                var right = Math.Min(col + 1, width - 1);
                var top = Blend(src[row + col], src[row + right], (uint)sx & 255);
                var bottom = Blend(src[next + col], src[next + right], (uint)sx & 255);
                dst[y * targetW + x] = Blend(top, bottom, (uint)sy & 255);
            }
        }
        return _output;
    }

    private static int Position(int pixel, int source, int target) =>
        (int)(((2L * pixel + 1) * source * 128) / target) - 128;

    // Interpolate two independent pairs of 8-bit channels in fixed point.
    private static uint Blend(uint a, uint b, uint weight)
    {
        const uint mask = 0x00ff00ff;
        var rb = (a & mask) * (256 - weight) + (b & mask) * weight;
        var ga = ((a >> 8) & mask) * (256 - weight) + ((b >> 8) & mask) * weight;
        return ((rb >> 8) & mask) | (ga & (mask << 8));
    }
}
