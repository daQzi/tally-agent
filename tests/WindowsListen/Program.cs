using DingPin.Windows.Services;

// dotnet run --project tests/WindowsListen — no audio device, models or AI account required.
static void Check(bool ok, string failure)
{
    if (!ok) throw new InvalidOperationException(failure);
}

static short[] Speech(int count) => Enumerable.Range(0, count).Select(i => (short)(3000 * Math.Sin(i * .125))).ToArray();

static List<SpeechSegment> Record(short[] samples, bool preview)
{
    var jobs = new List<SpeechSegment>();
    var track = new SpeechSegmenter("Remote", preview, jobs.Add);
    for (var i = 0; i < samples.Length; i += 811)
    {
        var count = Math.Min(811, samples.Length - i);
        track.Feed(samples.AsSpan(i, count), (i + count) / 16000d);
    }
    track.Flush();
    return jobs;
}

var audio = Speech(16000 * 23 + 73);
var meeting = Record(audio, true);
var lesson = Record(audio, false);
var finals = meeting.Where(j => j.IsFinal).ToArray();
Check(meeting.Any(j => !j.IsFinal) && lesson.All(j => j.IsFinal), "Preview policy");
Check(meeting.All(j => finals.Count(f => f.Id == j.Id) == 1), "Each preview must be replaced by one final");
Check(finals.Length == lesson.Count && finals.Zip(lesson).All(p => p.First.Samples.SequenceEqual(p.Second.Samples)), "Draft changed final audio");
Check(finals.Length > 1 && finals[1].Overlaps && Math.Abs(finals[^1].Start + finals[^1].Samples.Length / 16000d - audio.Length / 16000d) < 1e-5, "Cut lost the last packet");

var output = new List<SpeechSegment>();
var system = new SpeechSegmenter("Remote", true, output.Add);
var mic = new SpeechSegmenter("Me", true, output.Add);
system.Feed(new short[32000], 2);
Check(output.Count == 0, "Silent input reached the recognizer");
system.Feed(Speech(3200), 2.2);
mic.Feed(Speech(4000), 2.25);
system.CheckGap(3.1);
mic.Flush();
Check(output.Count == 2 && output.All(j => j.IsFinal && j.Samples.Length > 0) && output[0].Speaker != output[1].Speaker, "Lost a short reply or loopback stopped without a final packet");

var source = string.Join("\n", Enumerable.Range(0, 100).Select(i => $"{i:D3}:" + new string('课', 510)));
var firstPass = new List<string>();
var result = await ListenSessionSummary.CreateAsync(source, true, (prompt, chunk) =>
{
    Check(prompt.Contains("课程") && chunk.Length <= 6000, "Incorrect summary scope");
    if (chunk.Contains('课')) firstPass.Add(chunk);
    var markers = chunk.Split('\n').Where(l => l.Contains(':')).Select(l => l[..4]);
    return Task.FromResult(string.Join("\n", markers) + "\n" + new string('摘', 900));
});
Check(string.Concat(firstPass) == source && result.Contains("000:") && result.Contains("099:"), "Recursive summary dropped part of the class");
var calls = 0;
try
{
    await ListenSessionSummary.CreateAsync(source, false, (prompt, _) =>
    {
        Check(prompt.Contains("负责人"), "Meeting prompt");
        return Task.FromResult(++calls == 2 ? "" : "first");
    });
    throw new Exception("Missing part passed as a complete summary");
}
catch (InvalidDataException) { Check(calls == 2, "Failed chunk was silently skipped"); }
Console.WriteLine("Windows Listen: speech, previews, two-source drain and long summaries passed.");
