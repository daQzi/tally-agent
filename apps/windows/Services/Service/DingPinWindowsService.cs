using System.ServiceProcess;

namespace DingPin.Windows.Services.Service;

public sealed class DingPinWindowsService : ServiceBase
{
    private ServiceHostWorker? _worker;

    public DingPinWindowsService()
    {
        ServiceName = ServicePathsAndConfig.ServiceName;
        CanShutdown = true;
        CanStop = true;
        AutoLog = true;
    }

    protected override void OnStart(string[] args)
    {
        _worker = new ServiceHostWorker();
        _worker.Start();
    }

    protected override void OnStop()
    {
        _worker?.Dispose();
        _worker = null;
    }

    protected override void OnShutdown()
    {
        OnStop();
    }
}
