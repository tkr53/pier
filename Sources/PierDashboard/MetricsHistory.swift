import Foundation
import RuntimeKit

public struct MetricsPoint: Sendable, Equatable, Identifiable {
    public var timestamp: Date
    /// 1.0 でコア1つを使い切った状態（apple/container の CLI と同じ表し方）。
    public var cpuCores: Double?
    public var memoryBytes: UInt64?
    public var memoryLimitBytes: UInt64?

    public var id: Date { timestamp }
}

/// ランタイムが返すCPU時間は累積値なので、直前の計測との差分から使用率を求めて時系列に積む。
public struct MetricsHistory: Sendable {
    private static let microsecondsPerSecond = 1_000_000.0

    public private(set) var points: [MetricsPoint] = []
    private let capacity: Int
    private var previousCPU: (timestamp: Date, microseconds: UInt64)?

    public init(capacity: Int = 60) {
        self.capacity = capacity
    }

    public var latest: MetricsPoint? { points.last }

    public mutating func record(_ metrics: ContainerMetrics, at timestamp: Date) {
        points.append(MetricsPoint(
            timestamp: timestamp,
            cpuCores: cpuCores(current: metrics.cpuUsageMicroseconds, at: timestamp),
            memoryBytes: metrics.memoryUsageBytes,
            memoryLimitBytes: metrics.memoryLimitBytes
        ))
        if points.count > capacity {
            points.removeFirst(points.count - capacity)
        }
        previousCPU = metrics.cpuUsageMicroseconds.map { (timestamp, $0) }
    }

    private func cpuCores(current: UInt64?, at timestamp: Date) -> Double? {
        guard let current, let previousCPU else { return nil }
        let elapsedSeconds = timestamp.timeIntervalSince(previousCPU.timestamp)
        let isCounterReset = current < previousCPU.microseconds
        guard elapsedSeconds > 0, !isCounterReset else { return nil }
        return Double(current - previousCPU.microseconds) / Self.microsecondsPerSecond / elapsedSeconds
    }
}
