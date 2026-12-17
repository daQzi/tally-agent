// swift Scripts/sample_usage.swift <pid> [seconds=120] [interval=5] > usage.csv
import Darwin
import Foundation

let args = CommandLine.arguments
let duration = Int(args.dropFirst(2).first ?? "120") ?? 0
let interval = Int(args.dropFirst(3).first ?? "5") ?? 0
guard let pid = Int32(args.dropFirst().first ?? ""), pid > 0, duration > 0, interval > 0 else {
    fputs("Usage: swift sample_usage.swift <pid> [seconds] [interval]\n", stderr)
    exit(2)
}

func sample() -> rusage_info_v2 {
    var info = rusage_info_v2()
    let rc = withUnsafeMutablePointer(to: &info) { ptr in
        ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
        }
    }
    guard rc == 0 else { perror("proc_pid_rusage"); exit(1) }
    return info
}

var timebase = mach_timebase_info_data_t()
guard mach_timebase_info(&timebase) == KERN_SUCCESS else { exit(1) }
let secondsPerTick = Double(timebase.numer) / Double(timebase.denom) / 1e9
var previous = sample()
let start = ProcessInfo.processInfo.systemUptime
var last = start
print("elapsed_s,cpu_one_core_pct,resident_mib,footprint_mib,idle_wakeups,written_bytes")
while last - start < Double(duration) {
    Thread.sleep(forTimeInterval: min(Double(interval), Double(duration) - (last - start)))
    let current = sample()
    guard previous.ri_proc_start_abstime == current.ri_proc_start_abstime else { exit(1) }
    let now = ProcessInfo.processInfo.systemUptime
    let cpu = (current.ri_user_time - previous.ri_user_time) + (current.ri_system_time - previous.ri_system_time)
    let mib = 1024.0 * 1024.0
    print(String(format: "%.3f,%.4f,%.2f,%.2f,%llu,%llu", now - start,
                 100 * Double(cpu) * secondsPerTick / (now - last), Double(current.ri_resident_size) / mib,
                 Double(current.ri_phys_footprint) / mib, current.ri_pkg_idle_wkups - previous.ri_pkg_idle_wkups,
                 current.ri_diskio_byteswritten - previous.ri_diskio_byteswritten))
    fflush(stdout)
    last = now
    previous = current
}
