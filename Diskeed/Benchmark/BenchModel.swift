import DiskeedCore
import Foundation
import Observation

@MainActor @Observable
final class BenchModel {
    var volumeID: String?
    var sizeGB = 1
    var sustainedGB = 0
    /// Always current. Views hear of it only while a window is on screen. `Screen` has the reason.
    private(set) var progress: BenchmarkProgress? {
        get { liveProgress.value }
        set { liveProgress.set(newValue) }
    }
    private let liveProgress = OnScreenValue<BenchmarkProgress?>(nil)
    private(set) var error: String?
    private(set) var isRunning = false
    @ObservationIgnored private var job: Benchmark?

    func start(_ v: VolumeInfo) {
        guard !isRunning else { return }
        isRunning = true; error = nil; progress = nil
        let b = Benchmark(volume: v, size: Int64(sizeGB) << 30, sustainedBytes: Int64(sustainedGB) * 1_000_000_000) { p in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard self.isRunning else { return }
                    self.progress = p
                }
            }
        }
        job = b
        Thread.detachNewThread {
            let r = Result { try b.run() }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.isRunning = false; self.job = nil; self.progress = nil
                    switch r {
                    case .success(let x): AppModel.shared.benchmarks.add(x)
                    case .failure(BenchmarkError.cancelled): break
                    case .failure(let e): self.error = e.localizedDescription
                    }
                }
            }
        }
    }
    func cancel() { job?.cancel() }
}
