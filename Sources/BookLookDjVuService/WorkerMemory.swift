import Darwin

struct WorkerMemory {
    static let defaultBudget: UInt64 = 512 * 1024 * 1024

    enum Metric: String {
        case physicalFootprint = "physical footprint"
        case residentSize = "resident size"
    }

    let metric: Metric
    let live: UInt64
    let peak: UInt64

    static func sample(_ pid: pid_t) -> WorkerMemory? {
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        if result == 0, usage.ri_phys_footprint > 0 {
            return WorkerMemory(metric: .physicalFootprint, live: usage.ri_phys_footprint,
                                peak: max(usage.ri_phys_footprint, usage.ri_lifetime_max_phys_footprint))
        }
        var task = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.stride)
        if proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, size) == size, task.pti_resident_size > 0 {
            return WorkerMemory(metric: .residentSize, live: task.pti_resident_size, peak: task.pti_resident_size)
        }
        return nil
    }
}
