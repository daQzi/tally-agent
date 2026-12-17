using System;
using System.IO;
using System.ServiceProcess;

namespace DingPin.Windows.Services.Service;

public static class ServicePathsAndConfig
{
    public const string ServiceName = "TallyService";
    public const string ServiceDisplayName = "Tally Background Remote Service";
    public const string ServiceDescription = "Keeps Tally mobile remote host online across Windows lock screen, UAC prompts, and Session 0 switches.";
    public const string PipeName = "Tally.HostService.v1";
    public const string TakeoverEventName = @"Local\Tally.TakeoverExit.v1";

    public static bool IsRunningAsServiceProcess { get; internal set; }

    public static string UserLocalConfigDir => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "Tally");

    public static string SharedProgramDataDir => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
        "Tally");

    public static string ResolveSettingsDirectory()
    {
        if (IsRunningAsServiceProcess || IsServiceInstalled())
        {
            try
            {
                Directory.CreateDirectory(SharedProgramDataDir);
                return SharedProgramDataDir;
            }
            catch
            {
            }
        }
        Directory.CreateDirectory(UserLocalConfigDir);
        return UserLocalConfigDir;
    }

    public static string ResolveTransportDataDir()
    {
        var baseDir = IsRunningAsServiceProcess || IsServiceInstalled()
            ? SharedProgramDataDir
            : UserLocalConfigDir;
        return Path.Combine(baseDir, "transport");
    }

    public static void MigrateUserConfigToProgramData()
    {
        Directory.CreateDirectory(SharedProgramDataDir);
        var srcSettings = Path.Combine(UserLocalConfigDir, "settings.json");
        var dstSettings = Path.Combine(SharedProgramDataDir, "settings.json");
        if (File.Exists(srcSettings) && !File.Exists(dstSettings))
        {
            File.Copy(srcSettings, dstSettings, overwrite: false);
        }

        var srcTransport = Path.Combine(UserLocalConfigDir, "transport");
        var dstTransport = Path.Combine(SharedProgramDataDir, "transport");
        if (Directory.Exists(srcTransport))
        {
            CopyDirectoryIfMissing(srcTransport, dstTransport);
        }
    }

    private static void CopyDirectoryIfMissing(string srcDir, string dstDir)
    {
        Directory.CreateDirectory(dstDir);
        foreach (var file in Directory.EnumerateFiles(srcDir))
        {
            var target = Path.Combine(dstDir, Path.GetFileName(file));
            if (!File.Exists(target))
            {
                File.Copy(file, target, overwrite: false);
            }
        }
        foreach (var sub in Directory.EnumerateDirectories(srcDir))
        {
            CopyDirectoryIfMissing(sub, Path.Combine(dstDir, Path.GetFileName(sub)));
        }
    }

    public static bool IsServiceInstalled()
    {
        try
        {
            using var sc = new ServiceController(ServiceName);
            _ = sc.Status;
            return true;
        }
        catch
        {
            return false;
        }
    }
}
