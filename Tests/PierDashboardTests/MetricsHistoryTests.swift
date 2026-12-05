import Foundation
import RuntimeKit
import Testing
@testable import PierDashboard

@Suite("MetricsHistory")
struct MetricsHistoryTests {
    private let start = Date(timeIntervalSince1970: 1_000)

    @Test("最初の計測ではCPU使用率は出せず、メモリだけ記録する")
    func firstSampleHasNoCPUUsage() {
        var history = MetricsHistory()

        history.record(ContainerMetrics(cpuUsageMicroseconds: 1_000_000, memoryUsageBytes: 2_048), at: start)

        #expect(history.latest?.cpuCores == nil)
        #expect(history.latest?.memoryBytes == 2_048)
    }

    @Test("CPU使用率は2回の計測のCPU時間差を経過時間で割ったコア数で表す")
    func computesCPUCoresFromDelta() throws {
        var history = MetricsHistory()

        history.record(ContainerMetrics(cpuUsageMicroseconds: 1_000_000), at: start)
        history.record(ContainerMetrics(cpuUsageMicroseconds: 4_000_000), at: start.addingTimeInterval(2))

        let cores = try #require(history.latest?.cpuCores)
        #expect(abs(cores - 1.5) < 0.0001)
    }

    @Test("容量を超えたら古い点から捨てる")
    func dropsOldestPointsBeyondCapacity() {
        var history = MetricsHistory(capacity: 3)

        for second in 0..<5 {
            history.record(ContainerMetrics(memoryUsageBytes: UInt64(second)), at: start.addingTimeInterval(Double(second)))
        }

        #expect(history.points.map(\.memoryBytes) == [2, 3, 4])
    }

    @Test("CPU時間が減った（コンテナが再起動した）ときは使用率を出さない")
    func ignoresCounterReset() {
        var history = MetricsHistory()

        history.record(ContainerMetrics(cpuUsageMicroseconds: 9_000_000), at: start)
        history.record(ContainerMetrics(cpuUsageMicroseconds: 100), at: start.addingTimeInterval(1))

        #expect(history.latest?.cpuCores == nil)
    }
}
