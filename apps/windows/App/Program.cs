using System;
using System.Linq;
using System.ServiceProcess;
using DingPin.Windows.Services.Service;

namespace DingPin.Windows;

public static class Program
{
    [STAThread]
    public static int Main(string[] args)
    {
        if (args.Any(a => string.Equals(a, "--service", StringComparison.OrdinalIgnoreCase)))
        {
            ServicePathsAndConfig.IsRunningAsServiceProcess = true;
            ServiceBase.Run(new DingPinWindowsService());
            return 0;
        }

        if (args.Any(a => string.Equals(a, "--install-service", StringComparison.OrdinalIgnoreCase)))
        {
            var (ok, _) = WindowsServiceManager.InstallAsync().GetAwaiter().GetResult();
            return ok ? 0 : 1;
        }

        if (args.Any(a => string.Equals(a, "--start-service", StringComparison.OrdinalIgnoreCase)))
        {
            var (ok, _) = WindowsServiceManager.StartAsync().GetAwaiter().GetResult();
            return ok ? 0 : 1;
        }

        if (args.Any(a => string.Equals(a, "--restart-service", StringComparison.OrdinalIgnoreCase)))
        {
            var (ok, _) = WindowsServiceManager.RestartAsync().GetAwaiter().GetResult();
            return ok ? 0 : 1;
        }

        if (args.Any(a => string.Equals(a, "--uninstall-service", StringComparison.OrdinalIgnoreCase)))
        {
            var (ok, _) = WindowsServiceManager.UninstallAsync().GetAwaiter().GetResult();
            return ok ? 0 : 1;
        }

        var app = new App();
        app.InitializeComponent();
        return app.Run();
    }
}
