import Darwin
import Foundation

/// Readings of this process from the kernel. Each is one system call; none starts a thread.
enum Probe {
    /// Nanoseconds that do not advance while the Mac sleeps.
    static func awakeNanos() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    static func seconds(_ nanos: UInt64) -> Double { Double(nanos) / 1e9 }

    /// Nanoseconds that keep advancing while the Mac sleeps.
    static func wallNanos() -> UInt64 { clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) }

    /// User plus system CPU time of every thread of this process, from `getrusage(RUSAGE_SELF)`.
    /// Child processes are not included; the bench starts none.
    static func cpuSeconds() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return .nan }
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    /// The physical footprint (`task_info` with `TASK_VM_INFO`, `phys_footprint`): the number
    /// Activity Monitor shows as Memory.
    static func footprintBytes() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : nil
    }

    /// The kernel's accounting of this process (`proc_pid_rusage`, `RUSAGE_INFO_V6`).
    struct KernelUsage {
        /// Wake-ups from idle of the CPU package caused by this process: Activity Monitor's
        /// "Idle Wake Ups".
        var idleWakeups: UInt64
        /// Every interrupt-driven wake-up of one of this process's threads, idle or not.
        var interruptWakeups: UInt64
        /// The energy the kernel billed to this process, in nanojoules. Zero where unsupported.
        var energyNanojoules: UInt64
        /// The largest footprint over the process's whole life, startup included.
        var lifetimeMaxFootprint: UInt64
    }

    static func kernelUsage() -> KernelUsage? {
        var info = rusage_info_v6()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0)
            }
        }
        guard result == 0 else { return nil }
        return KernelUsage(idleWakeups: info.ri_pkg_idle_wkups, interruptWakeups: info.ri_interrupt_wkups,
                           energyNanojoules: info.ri_energy_nj,
                           lifetimeMaxFootprint: info.ri_lifetime_max_phys_footprint)
    }

    static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
