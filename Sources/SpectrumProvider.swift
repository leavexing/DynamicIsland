import AppKit

/// 频谱数据源：优先系统音频 Tap，不可用时退回柔和动效。
final class SpectrumProvider {
    var onBands: (([CGFloat]) -> Void)?

    private var tap: AnyObject?
    private var fallbackTimer: Timer?
    private var fallbackPhase: CGFloat = 0
    private var running = false
    private var receivedSignal = false

    private(set) var isLive = false
    /// 最近一次频谱的响度（0…1），用于判断系统是否真的在出声。
    private(set) var activity: CGFloat = 0

    func start() {
        guard !running else { return }
        running = true

        if #available(macOS 14.2, *) {
            let audioTap = AudioSpectrumTap()
            if audioTap.start() {
                audioTap.onBands = { [weak self] bands in
                    guard let self = self else { return }
                    if bands.contains(where: { $0 > 0.02 }) {
                        self.receivedSignal = true
                    }
                    self.activity = bands.max() ?? 0
                    self.onBands?(bands)
                }
                tap = audioTap
                isLive = true
                watchForDeadTap()
                return
            }
        }
        startFallback()
    }

    func stop() {
        running = false
        if #available(macOS 14.2, *) {
            (tap as? AudioSpectrumTap)?.stop()
        }
        tap = nil
        fallbackTimer?.invalidate()
        fallbackTimer = nil
        isLive = false
    }

    func restart() {
        stop()
        receivedSignal = false
        fallbackPhase = 0
        start()
    }

    private func watchForDeadTap() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 6.0) { [weak self] in
            guard let self = self, self.isLive, !self.receivedSignal else { return }
            if #available(macOS 14.2, *) {
                (self.tap as? AudioSpectrumTap)?.stop()
            }
            self.tap = nil
            self.isLive = false
            self.startFallback()
        }
    }

    private func startFallback() {
        guard fallbackTimer == nil else { return }
        let interval: TimeInterval = 1.0 / 30.0
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.tickFallback()
        }
        RunLoop.main.add(timer, forMode: .common)
        fallbackTimer = timer
    }

    private func tickFallback() {
        fallbackPhase += 1.0 / 30.0
        let phase: Double = Double(fallbackPhase)
        var bands: [CGFloat] = [CGFloat](repeating: 0, count: 7)

        for index in 0..<7 {
            let i: Double = Double(index)
            let fastPhase: Double = phase * 2.0 * Double.pi * (1.9 + i * 0.11) + i * 1.3
            let slowPhase: Double = phase * 2.0 * Double.pi * (3.1 + i * 0.06) + i * 0.7
            let fast: Double = sin(fastPhase)
            let slow: Double = sin(slowPhase)
            let raw: Double = 0.44 + 0.20 * fast + 0.12 * slow
            let clamped: Double = min(max(raw, 0.18), 1.0)
            bands[index] = CGFloat(clamped)
        }

        activity = bands.max() ?? 0
        onBands?(bands)
    }
}
