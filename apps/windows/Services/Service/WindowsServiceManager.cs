using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Security.AccessControl;
using System.Security.Principal;
using System.ServiceProcess;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.Win32;

namespace DingPin.Windows.Services.Service;

public enum DingPinServiceStatus
{
    NotInstalled,
    Stopped,
    Starting,
    Running,
    Stopping
}

public static class WindowsServiceManager
{
    public static bool IsElevated()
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

    public static DingPinServiceStatus QueryStatus()
    {
        try
        {
            using var sc = new ServiceController(ServicePathsAndConfig.ServiceName);
            return sc.Status switch
            {
                ServiceControllerStatus.Running => DingPinServiceStatus.Running,
                ServiceControllerStatus.StartPending => DingPinServiceStatus.Starting,
                ServiceControllerStatus.StopPending => DingPinServiceStatus.Stopping,
                _ => DingPinServiceStatus.Stopped
            };
        }
        catch
        {
            return DingPinServiceStatus.NotInstalled;
        }
    }

    public static async Task<(bool Ok, string Message)> InstallAsync(CancellationToken ct = default)
    {
        var exePath = Process.GetCurrentProcess().MainModule?.FileName;
        if (string.IsNullOrWhiteSpace(exePath) || !File.Exists(exePath))
        {
            return (false, "Unable to locate Tally executable path");
        }
        if (!IsProtectedServiceInstall(exePath))
        {
            return (false, L10nService.Instance.Get("service.protected_install_required",
                "Install Tally in a protected Program Files folder before enabling the background service."));
        }
        if (!IsElevated())
        {
            return await RunElevatedSelfAsync("--install-service", ct).ConfigureAwait(false);
        }

        ServicePathsAndConfig.MigrateUserConfigToProgramData();
        EnableSoftwareSasPolicy();

        // Notify any running interactive DingPin GUI host to release UDP 39481 cleanly before service takeover.
        try
        {
            using var takeoverEvent = EventWaitHandle.OpenExisting(ServicePathsAndConfig.TakeoverEventName);
            takeoverEvent.Set();
            await Task.Delay(600, ct).ConfigureAwait(false);
        }
        catch
        {
        }

        var existing = QueryStatus();
        if (existing != DingPinServiceStatus.NotInstalled)
        {
            await RunScAsync($"stop \"{ServicePathsAndConfig.ServiceName}\"", ct).ConfigureAwait(false);
            await WaitForServiceStateAsync(ServiceControllerStatus.Stopped, 8000, ct).ConfigureAwait(false);
            await RunScAsync($"delete \"{ServicePathsAndConfig.ServiceName}\"", ct).ConfigureAwait(false);
            await Task.Delay(500, ct).ConfigureAwait(false);
        }

        var binArg = $"\\\"{exePath}\\\" --service";
        var (createOk, createOut) = await RunScAsync(
            $"create \"{ServicePathsAndConfig.ServiceName}\" binPath= \"{binArg}\" start= auto obj= LocalSystem DisplayName= \"{ServicePathsAndConfig.ServiceDisplayName}\"",
            ct).ConfigureAwait(false);
        if (!createOk)
        {
            return (false, createOut);
        }

        await RunScAsync($"description \"{ServicePathsAndConfig.ServiceName}\" \"{ServicePathsAndConfig.ServiceDescription}\"", ct).ConfigureAwait(false);
        await RunScAsync($"failure \"{ServicePathsAndConfig.ServiceName}\" reset= 86400 actions= restart/3000/restart/5000/restart/10000", ct).ConfigureAwait(false);

        return await StartAsync(ct).ConfigureAwait(false);
    }

    private static bool IsProtectedServiceInstall(string exePath)
    {
        try
        {
            var rootPath = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
            if (string.IsNullOrWhiteSpace(rootPath)) return false;
            var root = new DirectoryInfo(rootPath);
            var installDir = new FileInfo(exePath).Directory;
            if (installDir is null) return false;

            var relative = Path.GetRelativePath(root.FullName, installDir.FullName);
            if (relative == "." || relative == ".." ||
                Path.IsPathRooted(relative) || relative.StartsWith(".." + Path.DirectorySeparatorChar, StringComparison.Ordinal))
            {
                return false;
            }

            var trustedOwners = new HashSet<SecurityIdentifier>
            {
                new(WellKnownSidType.LocalSystemSid, null),
                new(WellKnownSidType.BuiltinAdministratorsSid, null),
                // Windows Modules Installer (TrustedInstaller).
                new("S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464")
            };

            // Ancestors can replace or redirect the install even when its own files are protected.
            for (var dir = installDir; dir != null &&
                 !string.Equals(dir.FullName, root.FullName, StringComparison.OrdinalIgnoreCase); dir = dir.Parent)
            {
                if (!HasProtectedAccess(dir, trustedOwners)) return false;
            }
            if ((root.Attributes & FileAttributes.ReparsePoint) != 0) return false;

            // Check the EXE and its sibling native libraries and helpers. Do not follow junctions.
            var pending = new Stack<DirectoryInfo>();
            pending.Push(installDir);
            while (pending.Count > 0)
            {
                foreach (var entry in pending.Pop().EnumerateFileSystemInfos())
                {
                    if (!HasProtectedAccess(entry, trustedOwners)) return false;
                    if (entry is DirectoryInfo child) pending.Push(child);
                }
            }
            return true;
        }
        catch
        {
            return false;
        }
    }

    private static bool HasProtectedAccess(FileSystemInfo entry, HashSet<SecurityIdentifier> trustedOwners)
    {
        if ((entry.Attributes & FileAttributes.ReparsePoint) != 0) return false;
        const AccessControlSections sections = AccessControlSections.Owner | AccessControlSections.Access;
        var security = entry is DirectoryInfo directory
            ? (FileSystemSecurity)directory.GetAccessControl(sections)
            : ((FileInfo)entry).GetAccessControl(sections);

        if (security.GetOwner(typeof(SecurityIdentifier)) is not SecurityIdentifier owner ||
            !trustedOwners.Contains(owner))
        {
            return false;
        }

        var descriptor = new RawSecurityDescriptor(security.GetSecurityDescriptorBinaryForm(), 0);
        if (descriptor.DiscretionaryAcl is null) return false;

        const FileSystemRights modification = FileSystemRights.Write | FileSystemRights.Delete |
            FileSystemRights.DeleteSubdirectoriesAndFiles | FileSystemRights.ChangePermissions |
            FileSystemRights.TakeOwnership;
        const uint genericWriteOrAll = 0x40000000u | 0x10000000u;
        foreach (FileSystemAccessRule rule in security.GetAccessRules(true, true, typeof(SecurityIdentifier)))
        {
            if (rule.AccessControlType == AccessControlType.Allow &&
                (rule.PropagationFlags & PropagationFlags.InheritOnly) == 0 &&
                ((rule.FileSystemRights & modification) != 0 ||
                    ((uint)rule.FileSystemRights & genericWriteOrAll) != 0) &&
                !trustedOwners.Contains((SecurityIdentifier)rule.IdentityReference))
            {
                return false;
            }
        }
        return true;
    }

    public static async Task<(bool Ok, string Message)> StartAsync(CancellationToken ct = default)
    {
        if (!IsElevated())
        {
            return await RunElevatedSelfAsync("--start-service", ct).ConfigureAwait(false);
        }

        var (ok, outMsg) = await RunScAsync($"start \"{ServicePathsAndConfig.ServiceName}\"", ct).ConfigureAwait(false);
        if (!ok && QueryStatus() == DingPinServiceStatus.Running)
        {
            return (true, "Running");
        }
        if (ok)
        {
            await WaitForServiceStateAsync(ServiceControllerStatus.Running, 10_000, ct).ConfigureAwait(false);
        }
        return (ok || QueryStatus() == DingPinServiceStatus.Running, outMsg);
    }

    public static async Task<(bool Ok, string Message)> RestartAsync(CancellationToken ct = default)
    {
        if (!IsElevated())
        {
            return await RunElevatedSelfAsync("--restart-service", ct).ConfigureAwait(false);
        }

        await RunScAsync($"stop \"{ServicePathsAndConfig.ServiceName}\"", ct).ConfigureAwait(false);
        await WaitForServiceStateAsync(ServiceControllerStatus.Stopped, 8000, ct).ConfigureAwait(false);
        return await StartAsync(ct).ConfigureAwait(false);
    }

    public static async Task<(bool Ok, string Message)> UninstallAsync(CancellationToken ct = default)
    {
        if (!IsElevated())
        {
            return await RunElevatedSelfAsync("--uninstall-service", ct).ConfigureAwait(false);
        }

        await RunScAsync($"stop \"{ServicePathsAndConfig.ServiceName}\"", ct).ConfigureAwait(false);
        await WaitForServiceStateAsync(ServiceControllerStatus.Stopped, 8000, ct).ConfigureAwait(false);
        return await RunScAsync($"delete \"{ServicePathsAndConfig.ServiceName}\"", ct).ConfigureAwait(false);
    }

    public static async Task<string?> SendPipeCommandAsync(string commandJson, int timeoutMs = 2500, CancellationToken ct = default)
    {
        try
        {
            using var client = new NamedPipeClientStream(".", ServicePathsAndConfig.PipeName, PipeDirection.InOut, PipeOptions.Asynchronous);
            await client.ConnectAsync(timeoutMs, ct).ConfigureAwait(false);
            var reqBytes = Encoding.UTF8.GetBytes(commandJson + "\n");
            await client.WriteAsync(reqBytes, ct).ConfigureAwait(false);
            await client.FlushAsync(ct).ConfigureAwait(false);

            using var reader = new StreamReader(client, Encoding.UTF8, detectEncodingFromByteOrderMarks: false, leaveOpen: true);
            return await reader.ReadLineAsync(ct).ConfigureAwait(false);
        }
        catch
        {
            return null;
        }
    }

    private static void EnableSoftwareSasPolicy()
    {
        try
        {
            using var key = Registry.LocalMachine.CreateSubKey(@"SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System", writable: true);
            key?.SetValue("SoftwareSASGeneration", 3, RegistryValueKind.DWord);
        }
        catch
        {
        }
    }

    private static async Task<(bool Ok, string Message)> RunElevatedSelfAsync(string verbArg, CancellationToken ct)
    {
        var exePath = Process.GetCurrentProcess().MainModule?.FileName;
        if (string.IsNullOrWhiteSpace(exePath))
        {
            return (false, "Executable path unavailable");
        }
        try
        {
            var psi = new ProcessStartInfo(exePath, verbArg)
            {
                UseShellExecute = true,
                Verb = "runas",
                CreateNoWindow = true,
                WindowStyle = ProcessWindowStyle.Hidden
            };
            using var proc = Process.Start(psi);
            if (proc == null) return (false, "UAC prompt cancelled");
            await proc.WaitForExitAsync(ct).ConfigureAwait(false);
            return (proc.ExitCode == 0, proc.ExitCode == 0 ? "OK" : $"ExitCode={proc.ExitCode}");
        }
        catch (Exception ex)
        {
            return (false, ex.Message);
        }
    }

    private static async Task<(bool Ok, string Message)> RunScAsync(string args, CancellationToken ct)
    {
        try
        {
            var psi = new ProcessStartInfo("sc.exe", args)
            {
                CreateNoWindow = true,
                UseShellExecute = false,
                RedirectStandardOutput = true,
                RedirectStandardError = true
            };
            using var proc = Process.Start(psi);
            if (proc == null) return (false, "Failed to launch sc.exe");
            var stdout = await proc.StandardOutput.ReadToEndAsync(ct).ConfigureAwait(false);
            var stderr = await proc.StandardError.ReadToEndAsync(ct).ConfigureAwait(false);
            await proc.WaitForExitAsync(ct).ConfigureAwait(false);
            var combined = string.IsNullOrWhiteSpace(stderr) ? stdout.Trim() : $"{stdout.Trim()} {stderr.Trim()}".Trim();
            return (proc.ExitCode == 0, combined);
        }
        catch (Exception ex)
        {
            return (false, ex.Message);
        }
    }

    private static async Task WaitForServiceStateAsync(ServiceControllerStatus target, int timeoutMs, CancellationToken ct)
    {
        var deadline = Environment.TickCount64 + timeoutMs;
        while (Environment.TickCount64 < deadline && !ct.IsCancellationRequested)
        {
            try
            {
                using var sc = new ServiceController(ServicePathsAndConfig.ServiceName);
                if (sc.Status == target) return;
            }
            catch
            {
                if (target == ServiceControllerStatus.Stopped) return;
            }
            await Task.Delay(250, ct).ConfigureAwait(false);
        }
    }
}
