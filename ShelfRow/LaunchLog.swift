import Darwin
import Foundation
import OSLog

/// How long after the process started each stage of launching was reached.
///
/// Measured from the kernel's record of the start rather than from the first
/// line of `main`, because that is when the person clicked the icon. At info
/// level, so that a slow launch on someone's own library can be read back from
/// the system log afterwards.
nonisolated enum LaunchLog {
    private static let logger = Logger(subsystem: "com.eureka.ShelfRow", category: "Launch")

    static func mark(_ stage: String) {
        logger.info("\(stage, privacy: .public): \(millisecondsSinceStart(), privacy: .public)ms after launch")
    }

    private static let processStart: Date = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, UInt32(name.count), &info, &size, nil, 0) == 0 else { return Date() }
        let started = info.kp_proc.p_starttime
        return Date(timeIntervalSince1970: Double(started.tv_sec) + Double(started.tv_usec) / 1_000_000)
    }()

    private static func millisecondsSinceStart() -> Int {
        Int(Date().timeIntervalSince(processStart) * 1000)
    }
}
