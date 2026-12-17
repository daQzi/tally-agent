namespace DingPin.Windows.Services;

internal sealed record SpeechSegment(string Speaker, string Id, double Start, float[] Samples, bool IsFinal, bool Overlaps);

// One state machine per audio device. Previews only copy samples; they never advance the final cut.
internal sealed class SpeechSegmenter(string speaker, bool previews, Action<SpeechSegment> enqueue)
{
    public const int Rate = 16000;
    private const int Frame = Rate / 50;
    private const int PreRoll = 18 * Frame;
    private readonly float[] _buffer = new float[14 * Rate];
    private int _length, _silence, _voiced, _firstVoice, _lastVoice;
    private float _energy, _peak;
    private double _start, _lastPacket;
    private string _id = "";
    private bool _overlaps;
    public double LastVoiceTime { get; private set; }

    public void Feed(ReadOnlySpan<short> pcm, double now)
    {
        if (pcm.IsEmpty) return;
        CheckGap(now - (double)pcm.Length / Rate);
        _lastPacket = now;
        for (var i = 0; i < pcm.Length; ++i)
        {
            _buffer[_length++] = pcm[i] / 32768f;
            if (_length % Frame != 0) continue;
            var time = now - (double)(pcm.Length - i - 1) / Rate;
            float sum = 0, peak = 0;
            for (var j = _length - Frame; j < _length; ++j)
            {
                var v = _buffer[j];
                sum += v * v;
                peak = Math.Max(peak, Math.Abs(v));
            }
            if (sum >= 0.0055f * 0.0055f * Frame)
            {
                if (_voiced++ == 0)
                {
                    _firstVoice = _length;
                    _start = Math.Max(0, time - (double)_length / Rate);
                    _id = Guid.NewGuid().ToString();
                }
                LastVoiceTime = time;
                _lastVoice = _length;
                _silence = 0;
                _energy += sum;
                _peak = Math.Max(peak, _peak);
            }
            else if (_voiced == 0)
            {
                if (_length > PreRoll) KeepTail();
                continue;
            }
            else _silence++;

            if (_silence >= 38 || (_length >= 10 * Rate && _silence >= 16)) Flush();
            else if (_length == _buffer.Length) Flush(true);
            else if (previews && (_length == 4 * Rate || _length == 9 * Rate)) Emit(false);
        }
    }

    // WASAPI loopback may stop producing packets altogether when playback pauses.
    public void CheckGap(double now)
    {
        if (_length != 0 && now - _lastPacket >= 0.76) Flush();
    }

    private void KeepTail()
    {
        Array.Copy(_buffer, _length - PreRoll, _buffer, 0, PreRoll);
        _length = PreRoll;
    }

    public void Flush(bool keepOverlap = false)
    {
        if (_voiced > 0) Emit(true);
        if (keepOverlap) KeepTail();
        else _length = 0;
        _silence = _voiced = 0;
        _energy = _peak = 0;
        _overlaps = keepOverlap;
    }

    private void Emit(bool final)
    {
        // Count speech density only between voiced frames so a short “好” survives the silence padding.
        var valid = _voiced >= 6 && _peak >= .015f && _voiced >= .14 * (1 + (_lastVoice - _firstVoice) / Frame);
        if (!valid && !final) return;
        var samples = valid ? _buffer[.._length] : Array.Empty<float>();
        if (valid)
        {
            var gain = Math.Clamp(.075f / MathF.Sqrt(_energy / (_voiced * Frame)), .85f, 2.5f);
            for (var i = 0; i < samples.Length; ++i)
            {
                var v = samples[i] * gain;
                if (Math.Abs(v) > .92f) v = MathF.CopySign(.92f + .08f * MathF.Tanh((Math.Abs(v) - .92f) / .08f), v);
                samples[i] = v;
            }
        }
        enqueue(new SpeechSegment(speaker, _id, _start, samples, final, _overlaps));
    }
}
