using System;
using System.Collections.Generic;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace DingPin.Windows.Services;

/// <summary>
/// Zero-prompt Windows DPAPI encrypted secret vault stored under <c>%LocalAppData%\DingPin\secrets.bin</c>.
/// </summary>
public sealed class DpapiSecretStore
{
    private readonly string _secretsPath;
    private Dictionary<string, string> _cache = new();

    public DpapiSecretStore(string appFolderName = "DingPin")
    {
        var dir = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            string.IsNullOrWhiteSpace(appFolderName) ? "DingPin" : appFolderName.Trim());
        Directory.CreateDirectory(dir);
        _secretsPath = Path.Combine(dir, "secrets.bin");
        Load();
    }

    public string GetSecret(string key) =>
        _cache.TryGetValue(key, out var val) ? val : string.Empty;

    public void SetSecret(string key, string value)
    {
        if (string.IsNullOrEmpty(value))
        {
            _cache.Remove(key);
        }
        else
        {
            _cache[key] = value;
        }
        Save();
    }

    private void Load()
    {
        if (!File.Exists(_secretsPath)) return;
        try
        {
            var protectedBytes = File.ReadAllBytes(_secretsPath);
            var raw = ProtectedData.Unprotect(protectedBytes, null, DataProtectionScope.CurrentUser);
            var json = Encoding.UTF8.GetString(raw);
            var map = JsonSerializer.Deserialize<Dictionary<string, string>>(json);
            if (map != null) _cache = map;
        }
        catch
        {
            _cache = new();
        }
    }

    private void Save()
    {
        try
        {
            var json = JsonSerializer.Serialize(_cache);
            var raw = Encoding.UTF8.GetBytes(json);
            var protectedBytes = ProtectedData.Protect(raw, null, DataProtectionScope.CurrentUser);
            File.WriteAllBytes(_secretsPath, protectedBytes);
        }
        catch
        {
            // Ignore write errors in sandboxed test runs.
        }
    }
}
