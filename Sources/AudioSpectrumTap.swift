import AppKit
import CoreAudio
import AudioToolbox
import Accelerate

/// 用 Core Audio 的进程音频 Tap 捕获系统声音，做实时频谱分析。
@available(macOS 14.2, *)
final class AudioSpectrumTap {
    var onBands: (([CGFloat]) -> Void)?

    private let lock = NSLock()
    private var pending: [Float] = []

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var tapDescription: CATapDescription?
    private var fftSetup: FFTSetup?
    private var hannWindow: [Float] = []
    private var timer: DispatchSourceTimer?
    private var smoothed: [CGFloat] = [0, 0, 0, 0, 0, 0, 0]
    private var peakDB: Double = -40.0

    // 预分配的工作缓冲，避免每次分析都申请内存
    private var monoScratch = [Float](repeating: 0, count: 8192)
    private var frameBuffer = [Float](repeating: 0, count: 1024)
    private var windowedBuffer = [Float](repeating: 0, count: 1024)
    private var realBuffer = [Float](repeating: 0, count: 512)
    private var imagBuffer = [Float](repeating: 0, count: 512)
    private var magnitudeBuffer = [Float](repeating: 0, count: 512)
    private var decibelScratch = [Double](repeating: -80, count: 7)
    private var valuesScratch = [CGFloat](repeating: 0, count: 7)

    private let fftSize = 1024
    private let bandEdges: [(Double, Double)] = [
        (36, 90), (90, 180), (180, 360), (360, 720), (720, 1400), (1400, 3000), (3000, 9000)
    ]

    /// 高频天然比低频弱，这里按下标给每个频段补偿，让高处的柱子也能顶起来。
    private let bandTiltDB: [Double] = [0, 0.8, 2.0, 3.6, 5.4, 7.2, 9.0]

    deinit {
        stop()
    }

    func start() -> Bool {
        if fftSetup != nil { return true }

        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.name = "DynamicIsland"

        var tap = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateProcessTap(description, &tap) == noErr,
              tap != AudioObjectID(kAudioObjectUnknown) else {
            return false
        }
        tapID = tap
        tapDescription = description

        guard let outputUID = Self.defaultOutputDeviceUID() else {
            shutdown()
            return false
        }

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey as String: "DynamicIsland Tap",
            kAudioAggregateDeviceUIDKey as String: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey as String: outputUID,
            kAudioAggregateDeviceIsPrivateKey as String: true,
            kAudioAggregateDeviceIsStackedKey as String: false,
            kAudioAggregateDeviceTapAutoStartKey as String: true,
            kAudioAggregateDeviceSubDeviceListKey as String: [
                [kAudioSubDeviceUIDKey as String: outputUID]
            ],
            kAudioAggregateDeviceTapListKey as String: [
                [
                    kAudioSubTapUIDKey as String: description.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey as String: true
                ]
            ]
        ]

        var aggregateID = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID) == noErr,
              aggregateID != AudioObjectID(kAudioObjectUnknown) else {
            shutdown()
            return false
        }
        self.aggregateID = aggregateID

        var procID: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, nil) { [weak self] _, input, _, _, _ in
            self?.consume(input)
        }
        guard status == noErr, let procID = procID else {
            shutdown()
            return false
        }
        ioProcID = procID

        guard AudioDeviceStart(aggregateID, procID) == noErr else {
            shutdown()
            return false
        }

        guard let setup = vDSP_create_fftsetup(vDSP_Length(log2(Double(fftSize))), FFTRadix(kFFTRadix2)) else {
            shutdown()
            return false
        }
        fftSetup = setup

        hannWindow = [Float](repeating: 0, count: fftSize)
        for index in 0..<fftSize {
            let angle: Double = 2.0 * Double.pi * Double(index) / Double(fftSize)
            hannWindow[index] = Float(0.5 - 0.5 * cos(angle))
        }

        let analysisTimer = DispatchSource.makeTimerSource(
            queue: DispatchQueue(label: "com.local.dynamicisland.spectrum", qos: .userInitiated)
        )
        analysisTimer.schedule(deadline: .now() + 0.25, repeating: .milliseconds(33))
        analysisTimer.setEventHandler { [weak self] in self?.analyse() }
        analysisTimer.resume()
        timer = analysisTimer

        return true
    }

    func stop() {
        timer?.cancel()
        timer = nil
        shutdown()
    }

    private func shutdown() {
        if aggregateID != AudioObjectID(kAudioObjectUnknown), let procID = ioProcID {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        ioProcID = nil

        if aggregateID != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }

        if tapID != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }

        if let setup = fftSetup {
            vDSP_destroy_fftsetup(setup)
            fftSetup = nil
        }
        tapDescription = nil
    }

    private func consume(_ input: UnsafePointer<AudioBufferList>) {
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let buffer = list.first, let data = buffer.mData else { return }

        let channelCount = max(1, Int(buffer.mNumberChannels))
        let totalSamples = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
        guard totalSamples > 0 else { return }

        let frames = totalSamples / channelCount
        let samples = data.bindMemory(to: Float.self, capacity: totalSamples)

        lock.lock()
        if monoScratch.count < frames {
            monoScratch = [Float](repeating: 0, count: frames)
        }
        if channelCount == 1 {
            for index in 0..<frames { monoScratch[index] = samples[index] }
        } else {
            for index in 0..<frames { monoScratch[index] = samples[index * channelCount] }
        }
        monoScratch.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress {
                pending.append(contentsOf: UnsafeBufferPointer(start: base, count: frames))
            }
        }
        if pending.count > 8_192 {
            pending.removeFirst(pending.count - 8_192)
        }
        lock.unlock()
    }

    private func analyse() {
        guard let setup = fftSetup else { return }

        var enough = false

        lock.lock()
        if pending.count >= fftSize {
            let start = pending.count - fftSize
            for index in 0..<fftSize {
                frameBuffer[index] = pending[start + index]
            }
            pending.removeAll(keepingCapacity: true)
            enough = true
        }
        lock.unlock()

        guard enough else {
            publishSilence()
            return
        }

        var rms: Float = 0
        vDSP_rmsqv(frameBuffer, 1, &rms, vDSP_Length(fftSize))
        if rms < 0.0008 {
            publishSilence()
            return
        }

        vDSP_vmul(frameBuffer, 1, hannWindow, 1, &windowedBuffer, 1, vDSP_Length(fftSize))

        let half = fftSize / 2
        let log2n = vDSP_Length(log2(Double(fftSize)))

        realBuffer.withUnsafeMutableBufferPointer { realPtr in
            imagBuffer.withUnsafeMutableBufferPointer { imagPtr in
                var split = DSPSplitComplex(realp: realPtr.baseAddress!, imagp: imagPtr.baseAddress!)
                windowedBuffer.withUnsafeBytes { raw in
                    let complex = raw.bindMemory(to: DSPComplex.self)
                    vDSP_ctoz(complex.baseAddress!, 2, &split, 1, vDSP_Length(half))
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                magnitudeBuffer.withUnsafeMutableBufferPointer { magPtr in
                    vDSP_zvmags(&split, 1, magPtr.baseAddress!, 1, vDSP_Length(half))
                }
            }
        }

        let binWidth = 48_000.0 / Double(fftSize)
        let magnitudes = magnitudeBuffer

        for (index, edges) in bandEdges.enumerated() {
            let start = max(1, Int(edges.0 / binWidth))
            let end = min(half - 1, Int(edges.1 / binWidth))
            guard end > start else { continue }

            var sum: Float = 0
            for bin in start...end { sum += magnitudes[bin] }
            let amplitude = sqrt(Double(sum) / Double(end - start + 1)) / Double(fftSize)
            decibelScratch[index] = 20.0 * log10(max(amplitude, 1e-7)) + bandTiltDB[index]
        }

        let decibelsPerBand = decibelScratch

        // 自动增益：最响的频段往下 12dB 映射成 0，动态范围拉满。
        let loudest = decibelsPerBand.max() ?? -80.0
        peakDB = max(loudest, max(peakDB - 0.5, -46.0))
        let floor = max(peakDB - 10.0, -72.0)

        for index in 0..<decibelsPerBand.count {
            var level = (decibelsPerBand[index] - floor) / 10.0
            level = min(max(level, 0.0), 1.0)
            // 提升对比：低处压得更低，高处保留原样
            level = pow(level, 1.35)
            valuesScratch[index] = CGFloat(level)
        }

        for index in 0..<smoothed.count {
            let target = valuesScratch[index]
            let rate: CGFloat = target > smoothed[index] ? 0.45 : 0.22
            smoothed[index] += (target - smoothed[index]) * rate
        }

        publish(smoothed)
    }

    private func publishSilence() {
        for index in 0..<smoothed.count {
            smoothed[index] *= 0.90
        }
        publish(smoothed)
    }

    private func publish(_ values: [CGFloat]) {
        let snapshot = values
        DispatchQueue.main.async { [weak self] in
            self?.onBands?(snapshot)
        }
    }

    private static func defaultOutputDeviceUID() -> String? {
        var deviceAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var deviceSize = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &deviceAddress,
            0,
            nil,
            &deviceSize,
            &deviceID
        ) == noErr else { return nil }

        var uidAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var uid: CFString = "" as CFString
        var uidSize = UInt32(MemoryLayout<CFString>.size)
        let status = withUnsafeMutablePointer(to: &uid) { pointer -> OSStatus in
            AudioObjectGetPropertyData(deviceID, &uidAddress, 0, nil, &uidSize, UnsafeMutableRawPointer(pointer))
        }
        guard status == noErr else { return nil }
        return uid as String
    }
}
