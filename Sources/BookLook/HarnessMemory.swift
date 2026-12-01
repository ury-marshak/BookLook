import Darwin
import Foundation

enum HarnessMemory {
    enum Mode: String {
        case open, snapshot, thumbnail

        var budgetBytes: UInt64 {
            #if DEBUG
            if let raw = ProcessInfo.processInfo.environment["BOOKLOOK_TEST_BUDGET_BYTES"],
               let budget = UInt64(raw), budget > 0 {
                return budget
            }
            #endif
            return (self == .thumbnail ? 48 : 100) * 1024 * 1024
        }
    }

    // This is the process high-water mark, including transient allocations between samples.
    static func report(_ mode: Mode) -> Bool {
        let budget = mode.budgetBytes
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        let peak = usage.ri_lifetime_max_phys_footprint
        guard result == 0, peak > 0 else {
            log("mode=\(mode.rawValue) peak=unavailable budget=\(budget) B result=unavailable")
            return false
        }
        let passed = peak <= budget
        log("mode=\(mode.rawValue) peak=\(peak) B budget=\(budget) B result=\(passed ? "within budget" : "over budget")")
        return passed
    }

    private static func log(_ message: String) {
        FileHandle.standardError.write(Data("BookLook memory: \(message)\n".utf8))
    }
}
