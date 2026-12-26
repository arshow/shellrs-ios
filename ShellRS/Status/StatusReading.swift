import Foundation
import ShellRSCore

/// What the pages of 状态 take from the core's readings besides what they
/// carry.
extension HostSnapshot {
    /// Time since boot.
    var uptime: TimeInterval? {
        // Not `map(TimeInterval.init)`: of a UInt64 that takes the bits.
        uptimeSeconds.map { TimeInterval($0) }
    }

    /// The interfaces worth a row: not loopback, and not one that never
    /// carried a byte.
    var busyInterfaces: [InterfaceRate] {
        interfaces.filter { !$0.idle }
    }

    /// The cores, as a count the pages put into words.
    var cores: Int {
        Int(coreCount)
    }
}
