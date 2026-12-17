using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace DingPin.Windows.Models;

internal sealed record StudioCommand(string Op, long Serial, string Id = "", string Pin = "", string Run = "", string Name = "",
    string Preset = "", string Text = "", string Model = "", string Skill = "", string Target = "", string Action = "",
    string Bundle = "", string Window = "", string Pid = "", string Keyword = "");
internal sealed record StudioRecipe(string Id, string Name, string Preset, string Text, string Model = "", string Skill = "");
internal sealed record StudioNote(string Id, string Name, string Text);
internal sealed record StudioWindow(string Id, string Name, string Run, bool Active, string Model, string Skill);
internal sealed record StudioTurn(string Pin, string Run, string Question, string Answer);
internal sealed record StudioPlan(string Id, string Source, string Target, string Text, string Action, string Approval = "", string Evidence = "");
internal sealed record StudioLibrary(List<StudioRecipe> Recipes, List<StudioNote> Notes);

internal sealed class StudioSession
{
    private record Envelope(string Key, string Body, string Signature);
    internal static readonly JsonSerializerOptions Web = new(JsonSerializerDefaults.Web);
    internal string Nonce { get; } = Guid.NewGuid().ToString();
    internal long Serial { get; private set; }
    internal string Identity { get; private set; } = "";

    internal StudioCommand? Verify(string json)
    {
        if (Encoding.UTF8.GetByteCount(json) >= 24000) return null;
        try
        {
            var envelope = JsonSerializer.Deserialize<Envelope>(json, Web);
            if (envelope == null) return null;
            var point = Convert.FromBase64String(envelope.Key);
            if (point.Length != 65 || point[0] != 4) return null;
            var identity = Convert.ToHexString(SHA256.HashData(point)).ToLowerInvariant();
            if (Identity != "" && Identity != identity) return null;
            using var key = ECDsa.Create(new ECParameters { Curve = ECCurve.NamedCurves.nistP256, Q = new ECPoint { X = point[1..33], Y = point[33..] } });
            if (!key.VerifyData(Encoding.UTF8.GetBytes($"Tally/Studio/1\n{Nonce}\n{envelope.Body}"), Convert.FromBase64String(envelope.Signature),
                HashAlgorithmName.SHA256, DSASignatureFormat.Rfc3279DerSequence)) return null;
            var command = JsonSerializer.Deserialize<StudioCommand>(envelope.Body, Web);
            if (command == null || command.Serial <= Serial || command.Serial == long.MaxValue) return null;
            Identity = identity; Serial = command.Serial;
            return command;
        }
        catch (Exception e) when (e is JsonException or ArgumentException or FormatException or CryptographicException) { return null; }
    }
}

internal sealed class StudioFlow(StudioPlan plan, string sourceKey, string targetKey, DateTime started)
{
    internal StudioPlan Plan { get; private set; } = plan;
    private DateTime _deadline = DateTime.MaxValue;
    internal bool Valid(string? source, string? target, DateTime now) => source == sourceKey && target == targetKey && now < _deadline;
    internal void Observe(ObservationEvent item, DateTime now)
    {
        if (_deadline != DateTime.MaxValue || item.Handled != false || item.At.ToUniversalTime() <= started || item.PinId != Plan.Source ||
            !item.Text.Contains(Plan.Text, StringComparison.OrdinalIgnoreCase)) return;
        Plan = Plan with { Approval = Guid.NewGuid().ToString(), Evidence = item.Text[..Math.Min(360, item.Text.Length)] };
        _deadline = now.AddSeconds(90);
    }
    internal bool Consume(string approval, string? source, string? target, DateTime now)
    {
        if (string.IsNullOrEmpty(approval) || Plan.Approval != approval || !Valid(source, target, now)) return false;
        _deadline = DateTime.MinValue;
        return true;
    }
}
