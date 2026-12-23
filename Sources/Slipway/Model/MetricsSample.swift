import Foundation

/// One traffic-rate point for the dashboard sparklines.
struct MetricsSample: Equatable {
    /// How far back the dashboard looks.
    static let window: TimeInterval = 90
    /// Samples older than this are dropped. A little longer than `window` so the sparkline's left edge stays filled.
    static let retention: TimeInterval = 120
    /// Upper bound on stored samples (one every 5 seconds over `retention`).
    static let capacity = 25

    let date: Date
    let upload: Double
    let download: Double
    let source: Int
}
