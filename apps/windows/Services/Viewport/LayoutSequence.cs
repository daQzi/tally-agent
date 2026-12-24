using System.Text.Json;

namespace DingPin.Windows.Services.Viewport;

internal sealed record LayoutRequest(int ProtocolVersion, string Action, string RequestId, uint WindowId,
    string? LayoutSessionId, long TargetEpoch, long ClientRevision, string? Mode, bool? Maximize,
    string? Scope, JsonElement? Viewport)
{
    private static readonly JsonSerializerOptions Options = new() { PropertyNamingPolicy = JsonNamingPolicy.CamelCase };
    public static LayoutRequest? Parse(string json)
    {
        try { return JsonSerializer.Deserialize<LayoutRequest>(json, Options); }
        catch (JsonException) { return null; }
    }
}

internal sealed class LayoutSequence
{
    public string Session { get; } = Guid.NewGuid().ToString("N");
    public long Epoch { get; private set; } = 1;
    public LayoutRequest? Latest { get; private set; }
    private readonly Queue<string> _recent = new();
    private long _revision;

    public void Retire() { Epoch++; Latest = null; }

    public string Accept(LayoutRequest r, uint active, bool allowed)
    {
        if (r.ProtocolVersion != 1) return "protocol_mismatch";
        if (string.IsNullOrEmpty(r.RequestId) || System.Text.Encoding.UTF8.GetByteCount(r.RequestId) > 80) return "invalid_request";
        if (active == 0 || active != r.WindowId) return "stale_target";
        var clean = r.Mode == null && r.Maximize == null && r.Viewport == null;
        if (r.Action == "query") return clean && r.Scope == null ? "replay" : "invalid_request";
        if (!allowed) return "permission_denied";
        if (r.LayoutSessionId != Session || r.TargetEpoch != Epoch) return "stale_target";
        if (r.ClientRevision <= 0) return "invalid_request";
        if (r.Action == "set")
        {
            if (r.Mode != "original") return "unsupported_mode";
            if (!r.Maximize.HasValue || r.Viewport != null || r.Scope != null) return "invalid_request";
        }
        else if (r.Action != "restore" || r.Scope != "session" || !clean) return "invalid_request";
        if (r == Latest) return "replay";
        if (r.ClientRevision <= _revision) return "superseded";
        if (_recent.Contains(r.RequestId)) return "invalid_request";
        _revision = r.ClientRevision;
        Latest = r;
        _recent.Enqueue(r.RequestId);
        if (_recent.Count > 32) _recent.Dequeue();
        return "apply";
    }
}
