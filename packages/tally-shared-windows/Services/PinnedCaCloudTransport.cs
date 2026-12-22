using System;
using System.Collections.Generic;
using System.IO;
using System.Net.Http;
using System.Net.Security;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using DingPin.Windows.Models;

namespace DingPin.Windows.Services;

public delegate Task<(int Status, string Body, string Error)> CloudHttpRequestHandler(
    string method,
    string url,
    Dictionary<string, string> headers,
    string? bodyJson,
    int timeoutMs,
    CancellationToken ct);

/// <summary>
/// Pure .NET strict-TLS HTTPS transport that loads public Tally Cloud defaults from
/// <c>network/default_endpoints.json</c> and validates server certificates strictly against
/// system trust roots plus the public bundled <c>network/tally-origin.crt</c> CA.
/// Enables standalone products (such as <c>Tally Meeting</c>) to talk to Tally Cloud without linking <c>dingpin_transport.dll</c>.
/// </summary>
public static class PinnedCaCloudTransport
{
    private static readonly Lazy<X509Certificate2Collection> BundledRoots = new(LoadBundledRoots);
    private static readonly Lazy<HttpClient> SharedClient = new(CreatePinnedHttpClient);

    public static HttpClient Client => SharedClient.Value;

    public static CloudConfig LoadDefaultCloudConfig()
    {
        var envUrl = (Environment.GetEnvironmentVariable("TALLY_CLOUD_URL") ?? string.Empty).Trim();
        var envPub = (Environment.GetEnvironmentVariable("TALLY_CLOUD_ENTITLEMENT_PUBKEY") ?? string.Empty).Trim();
        if (!string.IsNullOrEmpty(envUrl))
            return new CloudConfig(envUrl, envPub);

        var endpointsPath = FindBundledFile("default_endpoints.json");
        if (endpointsPath is not null)
        {
            try
            {
                using var doc = JsonDocument.Parse(File.ReadAllText(endpointsPath));
                var root = doc.RootElement;
                var cloudUrl = root.TryGetProperty("cloud_url", out var c) ? (c.GetString() ?? string.Empty).Trim() : string.Empty;
                var pubkey = root.TryGetProperty("cloud_entitlement_pubkey", out var p) ? (p.GetString() ?? string.Empty).Trim() : string.Empty;
                if (!string.IsNullOrEmpty(cloudUrl))
                    return new CloudConfig(cloudUrl, pubkey);
            }
            catch
            {
                // Ignore malformed optional defaults; fall through to empty config.
            }
        }
        return new CloudConfig(string.Empty, string.Empty);
    }

    public static async Task<(int Status, string Body, string Error)> SendAsync(
        string method,
        string url,
        Dictionary<string, string> headers,
        string? bodyJson,
        int timeoutMs,
        CancellationToken ct)
    {
        using var req = new HttpRequestMessage(new HttpMethod(method), url);
        if (bodyJson is not null)
        {
            req.Content = new StringContent(bodyJson, Encoding.UTF8, "application/json");
        }
        foreach (var kv in headers)
        {
            if (string.Equals(kv.Key, "Content-Type", StringComparison.OrdinalIgnoreCase)) continue;
            req.Headers.TryAddWithoutValidation(kv.Key, kv.Value);
        }

        using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeoutCts.CancelAfter(TimeSpan.FromMilliseconds(Math.Max(1000, timeoutMs)));
        try
        {
            using var resp = await SharedClient.Value.SendAsync(req, timeoutCts.Token).ConfigureAwait(false);
            var body = await resp.Content.ReadAsStringAsync(timeoutCts.Token).ConfigureAwait(false);
            return ((int)resp.StatusCode, body, string.Empty);
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            return (0, string.Empty, "request_timeout");
        }
        catch (Exception ex)
        {
            return (0, string.Empty, ex.Message);
        }
    }

    private static HttpClient CreatePinnedHttpClient()
    {
        var handler = new HttpClientHandler
        {
            ServerCertificateCustomValidationCallback = ValidateCertificate
        };
        return new HttpClient(handler)
        {
            Timeout = TimeSpan.FromMinutes(3)
        };
    }

    private static bool ValidateCertificate(
        HttpRequestMessage _,
        X509Certificate2? cert,
        X509Chain? chain,
        SslPolicyErrors errors)
    {
        if (errors == SslPolicyErrors.None) return true;
        if (cert is null) return false;
        // Never bypass hostname mismatch or missing cert; only verify custom root CA trust.
        if ((errors & SslPolicyErrors.RemoteCertificateNameMismatch) != 0) return false;
        if ((errors & SslPolicyErrors.RemoteCertificateNotAvailable) != 0) return false;

        var roots = BundledRoots.Value;
        if (roots.Count == 0) return false;

        using var customChain = new X509Chain();
        customChain.ChainPolicy.RevocationMode = X509RevocationMode.NoCheck;
        customChain.ChainPolicy.TrustMode = X509ChainTrustMode.CustomRootTrust;
        foreach (var root in roots) customChain.ChainPolicy.CustomTrustStore.Add(root);
        if (chain is not null)
        {
            foreach (var elem in chain.ChainElements)
            {
                if (!elem.Certificate.Equals(cert))
                    customChain.ChainPolicy.ExtraStore.Add(elem.Certificate);
            }
        }
        return customChain.Build(cert);
    }

    private static X509Certificate2Collection LoadBundledRoots()
    {
        var roots = new X509Certificate2Collection();
        var pemPath = FindBundledFile("tally-origin.crt");
        if (pemPath is not null)
        {
            try
            {
                roots.ImportFromPemFile(pemPath);
            }
            catch
            {
                // Keep empty if file is unreadable; strict verification rejects untrusted peers.
            }
        }
        return roots;
    }

    private static string? FindBundledFile(string fileName)
    {
        var baseDir = AppContext.BaseDirectory;
        string[] candidates =
        [
            Path.Combine(baseDir, "network", fileName),
            Path.Combine(baseDir, fileName),
            Path.GetFullPath(Path.Combine(baseDir, "..", "..", "..", "..", "shared", "network", fileName)),
            Path.GetFullPath(Path.Combine(baseDir, "..", "..", "..", "..", "..", "shared", "network", fileName)),
            Path.GetFullPath(Path.Combine(baseDir, "..", "..", "..", "..", "..", "..", "shared", "network", fileName))
        ];
        foreach (var path in candidates)
        {
            if (File.Exists(path)) return path;
        }
        return null;
    }
}
