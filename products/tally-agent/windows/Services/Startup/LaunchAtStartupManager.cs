using System;
using System.Diagnostics;
using System.IO;
using System.Security.Principal;
using Microsoft.Win32;

namespace DingPin.Windows.Services.Startup;

public static class LaunchAtStartupManager
{
    public const string ScheduledTaskName = "DingPinAutoStart";
    private const string RunSubKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string RunValueName = "DingPin";

    public static bool IsElevatedProcess()
    {
        try
        {
            using var id = WindowsIdentity.GetCurrent();
            return new WindowsPrincipal(id).IsInRole(WindowsBuiltInRole.Administrator);
        }
        catch
        {
            return false;
        }
    }

    public static bool SetEnabled(bool enabled)
    {
        var exePath = Process.GetCurrentProcess().MainModule?.FileName;
        if (enabled)
        {
            if (string.IsNullOrWhiteSpace(exePath) || !File.Exists(exePath))
            {
                return false;
            }

            // Try Scheduled Task for elevated / instant logon start if running as Admin;
            // fall back cleanly to HKCU Run so non-admin users never hit UAC prompts.
            var taskCreated = IsElevatedProcess() && TryCreateScheduledTask(exePath);
            SetRegistryRun(enabled: !taskCreated, exePath: exePath);
            if (!taskCreated)
            {
                SetRegistryRun(enabled: true, exePath: exePath);
            }
            return true;
        }
        else
        {
            TryDeleteScheduledTask();
            SetRegistryRun(enabled: false, exePath: null);
            return true;
        }
    }

    private static bool TryCreateScheduledTask(string exePath)
    {
        try
        {
            var args = $"/Create /TN \"{ScheduledTaskName}\" /SC ONLOGON /RL HIGHEST /TR \"\\\"{exePath}\\\" --tray\" /F";
            var psi = new ProcessStartInfo("schtasks.exe", args)
            {
                CreateNoWindow = true,
                UseShellExecute = false
            };
            using var p = Process.Start(psi);
            p?.WaitForExit(5000);
            return p?.ExitCode == 0;
        }
        catch
        {
            return false;
        }
    }

    private static void TryDeleteScheduledTask()
    {
        try
        {
            var psi = new ProcessStartInfo("schtasks.exe", $"/Delete /TN \"{ScheduledTaskName}\" /F")
            {
                CreateNoWindow = true,
                UseShellExecute = false
            };
            using var p = Process.Start(psi);
            p?.WaitForExit(4000);
        }
        catch
        {
        }
    }

    private static void SetRegistryRun(bool enabled, string? exePath)
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(RunSubKey, writable: true);
            if (key == null) return;
            if (enabled && !string.IsNullOrWhiteSpace(exePath))
            {
                key.SetValue(RunValueName, $"\"{exePath}\" --tray");
            }
            else
            {
                key.DeleteValue(RunValueName, throwOnMissingValue: false);
            }
        }
        catch
        {
        }
    }
}
