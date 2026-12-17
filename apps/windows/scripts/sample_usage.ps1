# .\scripts\sample_usage.ps1 -ProcessId 1234 -Seconds 120 -Interval 5 | Export-Csv usage.csv -NoTypeInformation
param(
    [Parameter(Mandatory)][int]$ProcessId,
    [ValidateRange(1, 2147483647)][int]$Seconds = 120,
    [ValidateRange(1, 2147483647)][int]$Interval = 5
)
$ErrorActionPreference = 'Stop'
$process = Get-Process -Id $ProcessId
try {
    $lastCpu = $process.TotalProcessorTime.TotalSeconds
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $last = 0.0
    while ($last -lt $Seconds) {
        $wait = [Math]::Min([double]$Interval, $Seconds - $last)
        Start-Sleep -Milliseconds ([Math]::Ceiling(1000 * $wait))
        $process.Refresh()
        if ($process.HasExited) { throw 'Sampled process exited.' }
        $cpu = $process.TotalProcessorTime.TotalSeconds
        $now = $clock.Elapsed.TotalSeconds
        [PSCustomObject]@{
            elapsed_s = [Math]::Round($now, 3)
            cpu_one_core_pct = [Math]::Round(100 * ($cpu - $lastCpu) / ($now - $last), 4)
            resident_mib = [Math]::Round($process.WorkingSet64 / 1MB, 2)
            private_mib = [Math]::Round($process.PrivateMemorySize64 / 1MB, 2)
            handles = $process.HandleCount
        }
        $last = $now
        $lastCpu = $cpu
    }
} finally {
    $process.Dispose()
}
