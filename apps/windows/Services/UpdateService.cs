using System;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Threading;
using System.Threading.Tasks;
using DingPin.Windows.Bridge;

namespace DingPin.Windows.Services;

public sealed record UpdateReleaseInfo(
    [property: JsonPropertyName("tag_name")] string TagName,
    [property: JsonPropertyName("version")] string Version,
    [property: JsonPropertyName("title")] string ReleaseTitle,
    [property: JsonPropertyName("notes")] string ReleaseNotes,
    [property: JsonPropertyName("html_url")] string HtmlUrl,
    [property: JsonPropertyName("asset_name")] string AssetName,
    [property: JsonPropertyName("download_url")] string DownloadUrl,
    [property: JsonPropertyName("asset_size")] long AssetSizeBytes,
    [property: JsonPropertyName("sha256")] string ExpectedSha256,
    [property: JsonPropertyName("prerelease")] bool IsPrerelease,
    [property: JsonPropertyName("minimum_version")] string? MinimumVersion
);

public sealed record UpdateCheckResult(
    bool IsSuccess,
    bool HasUpdate,
    string CurrentVersion,
    UpdateReleaseInfo? Release,
    string? ErrorMessage
);

public static class UpdateService
{
    public static string ReleasesPageUrl
    {
        get
        {
            if (Environment.GetEnvironmentVariable("TALLY_RELEASES_PAGE")?.Trim() is { Length: > 0 } env)
                return env;
            var raw = Bridge.DingPinTransportBridge.GetManagedNetworkEndpointsJson();
            if (!string.IsNullOrEmpty(raw))
            {
                try
                {
                    var managed = JsonSerializer.Deserialize<Models.ManagedNetworkEndpoints>(raw);
                    if (!string.IsNullOrWhiteSpace(managed?.ReleasesPageUrl))
                        return managed!.ReleasesPageUrl;
                }
                catch { }
            }
            return "https://github.com/daQzi/tally-agent/releases/";
        }
    }

    private static readonly HttpClient DownloadHttp = new() { Timeout = TimeSpan.FromMinutes(15) };

    private sealed record CheckPayload(
        [property: JsonPropertyName("release")] UpdateReleaseInfo? Release,
        [property: JsonPropertyName("error")] string? Error
    );

    public static string GetCurrentVersion()
    {
        var asm = Assembly.GetExecutingAssembly();
        var info = asm.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion;
        if (!string.IsNullOrWhiteSpace(info))
        {
            var plusIdx = info.IndexOf('+');
            return (plusIdx >= 0 ? info[..plusIdx] : info).Trim();
        }
        var v = asm.GetName().Version;
        return v is not null ? $"{v.Major}.{v.Minor}.{Math.Max(0, v.Build)}" : "1.0.0";
    }

    public static async Task<UpdateCheckResult> CheckForUpdatesAsync(string? channel, bool forceRefresh = false)
    {
        var current = GetCurrentVersion();
        try
        {
            var request = JsonSerializer.Serialize(new
            {
                platform = "windows",
                arch = RuntimeInformation.ProcessArchitecture == Architecture.X64 ? "x64" : "",
                channel = string.Equals(channel, "beta", StringComparison.OrdinalIgnoreCase) ? "beta" : "stable",
                version = current,
                manual = forceRefresh
            });
            var json = await Task.Run(() => DingPinTransportBridge.CheckAppUpdateJson(request)).ConfigureAwait(false);
            if (json is not null && JsonSerializer.Deserialize<CheckPayload>(json) is { Error: null } result)
            {
                return new UpdateCheckResult(true, result.Release is not null, current, result.Release, null);
            }
        }
        catch (Exception ex)
        {
            Debug.WriteLine(ex);
        }
        return new UpdateCheckResult(false, false, current, null,
            L10nService.Instance.Get("update.check_unavailable", "Could not check for updates."));
    }

    private static string RequiredUpdatePath =>
        Path.Combine(Service.ServicePathsAndConfig.ResolveSettingsDirectory(), "required-update.json");

    public static UpdateReleaseInfo? LoadRequiredUpdate()
    {
        try
        {
            var path = RequiredUpdatePath;
            if (!File.Exists(path)) return null;
            var release = JsonSerializer.Deserialize<UpdateReleaseInfo>(File.ReadAllText(path));
            return release?.MinimumVersion is string minimum && CompareSemVer(GetCurrentVersion(), minimum) < 0
                ? release : null;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException)
        {
            Debug.WriteLine(ex);
            return null;
        }
    }

    public static void SaveRequiredUpdate(UpdateReleaseInfo? release)
    {
        string? temporaryFile = null;
        try
        {
            var path = RequiredUpdatePath;
            if (release is null)
            {
                File.Delete(path);
                return;
            }
            temporaryFile = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
            File.WriteAllText(temporaryFile, JsonSerializer.Serialize(release));
            File.Move(temporaryFile, path, overwrite: true);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            Debug.WriteLine(ex);
        }
        finally
        {
            if (temporaryFile is not null && File.Exists(temporaryFile))
            {
                try { File.Delete(temporaryFile); }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { Debug.WriteLine(ex); }
            }
        }
    }

    public static async Task<string> DownloadAndVerifyAsync(
        UpdateReleaseInfo info,
        IProgress<string>? progressStatus = null,
        CancellationToken ct = default,
        IProgress<double>? progressPercent = null)
    {
        if (string.IsNullOrWhiteSpace(info.DownloadUrl) || string.IsNullOrWhiteSpace(info.AssetName))
        {
            throw new InvalidOperationException("No downloadable Windows installer asset found for this release.");
        }

        if (info.ExpectedSha256.Length != 64 || !info.ExpectedSha256.All(Uri.IsHexDigit))
        {
            throw new InvalidOperationException(L10nService.Instance.Get("update.checksum_missing", "Missing or invalid SHA-256 checksum."));
        }

        var updatesDir = Path.Combine(Path.GetTempPath(), "TallyUpdates");
        Directory.CreateDirectory(updatesDir);
        var fileName = Path.GetFileName(info.AssetName);
        var destPath = Path.Combine(updatesDir, fileName);
        var tempPath = destPath + ".part";

        try
        {
            using var resp = await DownloadHttp.GetAsync(info.DownloadUrl, HttpCompletionOption.ResponseHeadersRead, ct).ConfigureAwait(false);
            resp.EnsureSuccessStatusCode();

            var totalBytes = resp.Content.Headers.ContentLength ?? info.AssetSizeBytes;
            await using (var remoteStream = await resp.Content.ReadAsStreamAsync(ct).ConfigureAwait(false))
            await using (var fileStream = new FileStream(tempPath, FileMode.Create, FileAccess.Write, FileShare.None, 81920, true))
            {
                var buffer = new byte[81920];
                long received = 0;
                int lastPct = -1;
                int read;
                while ((read = await remoteStream.ReadAsync(buffer.AsMemory(0, buffer.Length), ct).ConfigureAwait(false)) > 0)
                {
                    await fileStream.WriteAsync(buffer.AsMemory(0, read), ct).ConfigureAwait(false);
                    received += read;
                    if (totalBytes > 0)
                    {
                        var pct = (int)Math.Clamp(received * 100L / totalBytes, 0L, 100L);
                        if (pct != lastPct)
                        {
                            lastPct = pct;
                            progressPercent?.Report(pct);
                            progressStatus?.Report(L10nService.Instance.Format("update.downloading", $"{pct}%"));
                        }
                    }
                }
            }

            progressStatus?.Report(L10nService.Instance.Get("update.verifying", "Verifying SHA-256 checksum..."));
            await using (var checkStream = new FileStream(tempPath, FileMode.Open, FileAccess.Read, FileShare.Read, 81920, true))
            {
                using var hasher = SHA256.Create();
                var hashBytes = await hasher.ComputeHashAsync(checkStream, ct).ConfigureAwait(false);
                var actualHex = Convert.ToHexString(hashBytes);
                if (!string.Equals(actualHex, info.ExpectedSha256, StringComparison.OrdinalIgnoreCase))
                {
                    throw new InvalidOperationException("SHA-256 checksum verification failed.");
                }
            }

            if (File.Exists(destPath)) File.Delete(destPath);
            File.Move(tempPath, destPath);
            return destPath;
        }
        catch
        {
            try { if (File.Exists(tempPath)) File.Delete(tempPath); } catch { }
            throw;
        }
    }

    public static void LaunchInstaller(string filePath)
    {
        if (filePath.EndsWith(".exe", StringComparison.OrdinalIgnoreCase) ||
            filePath.EndsWith(".msi", StringComparison.OrdinalIgnoreCase))
        {
            Process.Start(new ProcessStartInfo(filePath) { UseShellExecute = true });
        }
        else
        {
            Process.Start(new ProcessStartInfo("explorer.exe", $"/select,\"{filePath}\"") { UseShellExecute = true });
        }
    }

    public static void OpenReleasesPage(string? url = null)
    {
        Process.Start(new ProcessStartInfo(string.IsNullOrWhiteSpace(url) ? ReleasesPageUrl : url) { UseShellExecute = true });
    }

    private static string NormalizeVersionTag(string? raw)
    {
        var s = (raw ?? string.Empty).Trim();
        if (s.StartsWith("v", StringComparison.OrdinalIgnoreCase)) s = s[1..];
        var plus = s.IndexOf('+');
        if (plus >= 0) s = s[..plus];
        return s;
    }

    public static int CompareSemVer(string lhsRaw, string rhsRaw)
    {
        var lhs = ParseSemVer(lhsRaw);
        var rhs = ParseSemVer(rhsRaw);

        var c = lhs.Major.CompareTo(rhs.Major);
        if (c != 0) return c;
        c = lhs.Minor.CompareTo(rhs.Minor);
        if (c != 0) return c;
        c = lhs.Patch.CompareTo(rhs.Patch);
        if (c != 0) return c;

        var lhsStable = lhs.Pre.Length == 0;
        var rhsStable = rhs.Pre.Length == 0;
        if (lhsStable && rhsStable) return 0;
        if (lhsStable) return 1;
        if (rhsStable) return -1;

        var minLen = Math.Min(lhs.Pre.Length, rhs.Pre.Length);
        for (var i = 0; i < minLen; i++)
        {
            var a = lhs.Pre[i];
            var b = rhs.Pre[i];
            if (a == b) continue;
            var aIsNum = long.TryParse(a, NumberStyles.None, CultureInfo.InvariantCulture, out var aNum);
            var bIsNum = long.TryParse(b, NumberStyles.None, CultureInfo.InvariantCulture, out var bNum);
            if (aIsNum && bIsNum) return aNum.CompareTo(bNum);
            if (aIsNum) return -1;
            if (bIsNum) return 1;
            return string.CompareOrdinal(a, b);
        }

        return lhs.Pre.Length.CompareTo(rhs.Pre.Length);
    }

    private static (int Major, int Minor, int Patch, string[] Pre) ParseSemVer(string raw)
    {
        var clean = NormalizeVersionTag(raw);
        string[] pre = Array.Empty<string>();
        var hyphen = clean.IndexOf('-');
        if (hyphen >= 0)
        {
            pre = clean[(hyphen + 1)..].Split('.', StringSplitOptions.RemoveEmptyEntries);
            clean = clean[..hyphen];
        }
        var parts = clean.Split('.');
        var major = parts.Length > 0 && int.TryParse(parts[0], out var m0) ? m0 : 0;
        var minor = parts.Length > 1 && int.TryParse(parts[1], out var m1) ? m1 : 0;
        var patch = parts.Length > 2 && int.TryParse(parts[2], out var m2) ? m2 : 0;
        return (major, minor, patch, pre);
    }
}
