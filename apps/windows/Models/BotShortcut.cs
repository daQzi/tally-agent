namespace DingPin.Windows.Models;

// A window title is a label, never an identity. New HWNDs, a restarted app, or an ambiguous
// window set require a new selection, even when the title and executable name are unchanged.
internal sealed record BotWindowKey(string Bundle, ulong Handle, uint Pid, long ProcessStart);
internal sealed record BotShortcut(string App, string Bundle, BotProfile Recipe, BotWindowKey[] Available,
    BotWindowKey[] Selected, string ModelStamp)
{
    internal bool Matches(IEnumerable<BotWindowKey> current, string modelStamp)
    {
        if (!Recipe.Ready || Recipe.Mic || Recipe.Share || Recipe.Documents.Length > 0 ||
            Recipe.Apps.Length != 1 || Recipe.Apps[0] != Bundle || Selected.Length == 0 ||
            !Recipe.Local && ModelStamp != modelStamp) return false;
        var observed = current.ToHashSet();
        return observed.Count == Available.Length && observed.SetEquals(Available) &&
            observed.All(k => k.Bundle == Bundle && k.Handle != 0 && k.Pid != 0 && k.ProcessStart > 0) &&
            Selected.Distinct().Count() == Selected.Length && Selected.All(observed.Contains);
    }

    internal static string? Recommend(string bundle) => bundle.ToLowerInvariant() switch
    {
        "chatgpt.exe" or "workbuddy.exe" or "trae.exe" or "codex.exe" or "cursor.exe" or "claude.exe" or "code.exe" or "windsurf.exe" => "coding",
        "wechat.exe" or "weixin.exe" or "slack.exe" or "wxwork.exe" or "dingtalk.exe" or "feishu.exe" or "lark.exe" or "wecom.exe" => "messages",
        "wemeetapp.exe" or "wemeet.exe" or "zoom.exe" or "ms-teams.exe" or "teams.exe" => "meeting",
        "windowsterminal.exe" or "wezterm-gui.exe" or "idea64.exe" or "devenv.exe" => "build",
        "msedge.exe" or "chrome.exe" or "firefox.exe" or "brave.exe" or "opera.exe" or "vivaldi.exe" => "page",
        "vlc.exe" or "bilibili.exe" or "potplayermini64.exe" or "mpv.exe" => "course",
        _ => null
    };
}
