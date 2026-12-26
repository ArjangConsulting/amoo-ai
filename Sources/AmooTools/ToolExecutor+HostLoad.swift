import Foundation

extension DriverToolExecutor {
    /// The one-minute load average of the machine amoo runs on, or nil where it cannot be read.
    static func hostLoadAverage() -> Double? {
        var load = [Double](repeating: 0, count: 1)
        return getloadavg(&load, 1) == 1 ? load.first : nil
    }

    /// Names an overloaded host as a possible cause of a missed deadline, so that it is not read as a
    /// fault in the app or in the companion. Empty at twice the core count or below.
    static func hostLoadHint(load: Double?, cores: Int) -> String {
        guard let load, cores > 0, load > Double(cores * 2) else { return "" }
        return "\nThis host's 1-minute load average is \(Int(load.rounded())) on \(cores) cores. That alone can"
            + " make a device miss a deadline: retry when the host is less busy."
    }
}
