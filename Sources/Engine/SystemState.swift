import Darwin
import Foundation
import IOKit.ps
import IOKit.pwr_mgt
import SystemConfiguration

/// What long work needs to know about the Mac it runs on.
enum SystemState {
    /// Whether there is a way to the internet at all. A service that is down is not this.
    @Sendable static func online() -> Bool {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        let target = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { SCNetworkReachabilityCreateWithAddress(nil, $0) }
        }
        var flags = SCNetworkReachabilityFlags()
        // When the Mac does not say, work goes on and shows for itself.
        guard let target, SCNetworkReachabilityGetFlags(target, &flags) else { return true }
        return flags.contains(.reachable) && !flags.contains(.connectionRequired)
    }

    static var pluggedIn: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return true }
        return source as String == kIOPSACPowerValue
    }

    /// Whether the program this process was started from was replaced since, as an update does.
    static func replacementCheck(_ program: URL?) -> @Sendable () -> Bool {
        let path = program?.path, first = path.flatMap(identity)
        return { path.flatMap(identity) != first }
    }

    private static func identity(_ path: String) -> [Int64]? {
        var info = stat()
        return stat(path, &info) == 0 ? [Int64(info.st_dev), Int64(info.st_ino)] : nil
    }
}

/// Keeps a plugged-in Mac from falling asleep in the middle of long work. The screen may
/// still turn off, and on battery the Mac sleeps as it always does.
final class SleepGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var assertion: IOPMAssertionID?

    func keepAwake(_ wanted: Bool) {
        lock.withLock {
            let wanted = wanted && SystemState.pluggedIn
            if wanted, assertion == nil {
                var id = IOPMAssertionID(0)
                if IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                               "Fawaly is doing long work" as CFString, &id) == kIOReturnSuccess { assertion = id }
            } else if !wanted, let id = assertion {
                IOPMAssertionRelease(id)
                assertion = nil
            }
        }
    }
}
