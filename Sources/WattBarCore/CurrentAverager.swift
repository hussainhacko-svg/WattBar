import Foundation

/// Rolling mean of recent live current samples, used by the "Average" reading mode.
///
/// Computed here because hardware "average" values can simply mirror the instantaneous ones.
struct CurrentAverager {
    let windowSeconds: TimeInterval
    private var samples: [(time: TimeInterval, milliAmps: Int64)] = []
    private var lastExternalConnected: Bool?

    init(windowSeconds: TimeInterval = 60) {
        self.windowSeconds = windowSeconds
    }

    /// Records a sample and returns the mean over the window. Restarts when the adapter is
    /// attached or detached so charging and discharging samples are never blended.
    mutating func add(_ milliAmps: Int64, externalConnected: Bool, now: TimeInterval) -> Int64 {
        if externalConnected != lastExternalConnected {
            samples.removeAll(keepingCapacity: true)
            lastExternalConnected = externalConnected
        }
        samples.removeAll { now - $0.time > windowSeconds }
        samples.append((now, milliAmps))
        let sum = samples.reduce(0.0) { $0 + Double($1.milliAmps) }
        return Int64((sum / Double(samples.count)).rounded())
    }
}
