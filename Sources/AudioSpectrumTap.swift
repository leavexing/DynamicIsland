import AppKit
import CoreAudio
import AudioToolbox
import Accelerate

/// 仅分析指定播放器的单声道输出，样本保留在固定长度的内存缓冲中。
final class AudioSpectrumTap {
    private let analysisQueue = DispatchQueue(label: "com.local.dynamicisland.spectrum", qos: .utility)
    private var onBands: (([CGFloat]) -> Void)?
    private var tapUUID: UUID?
    private var tappedObjects = [AudioObjectID]()

    private static let fftSize = 2048
    private static let fftLog2: vDSP_Length = 11
    private let lock = NSLock()
    private var pending = [Float](repeating: 0, count: fftSize)
    private var writeIndex = 0
    private var pendingCount = 0
    private var hasNewSamples = false

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private let fftSetup = vDSP_create_fftsetup(fftLog2, FFTRadix(kFFTRadix2))
    private let hannWindow: [Float] = (0..<fftSize).map { index in
        Float(0.5 - 0.5 * cos(2 * Double.pi * Double(index) / Double(fftSize)))
    }
    private var bandBins: [ClosedRange<Int>] = []
    private var timer: DispatchSourceTimer?
    private var smoothed: [CGFloat] = [0, 0, 0, 0, 0, 0, 0]
    private var bandPeaks = [Double](repeating: -80, count: 7)
    private var bandDecibels = [Double](repeating: -180, count: 7)

    // 预分配的工作缓冲，避免每次分析都申请内存
    private var frameBuffer = [Float](repeating: 0, count: fftSize)
    private var windowedBuffer = [Float](repeating: 0, count: fftSize)
    private var realBuffer = [Float](repeating: 0, count: fftSize / 2)
    private var imagBuffer = [Float](repeating: 0, count: fftSize / 2)
    private var magnitudeBuffer = [Float](repeating: 0, count: fftSize / 2)
    private let bandEdges: [Double] = [30, 100, 200, 400, 800, 1600, 3200, 12000]
    private let bandFloors: [Double] = [-65, -68, -70, -73, -76, -80, -83]

    enum StartResult {
        case started, playerUnavailable, failed
    }

    deinit {
        stop()
        // 分析任务持有 self 直至完成，销毁 FFT 前无需等待分析队列。
        if let setup = fftSetup { vDSP_destroy_fftsetup(setup) }
    }

    @available(macOS 14.2, *)
    func start(for player: PlayerSpectrum.Target, onBands: @escaping ([CGFloat]) -> Void) -> StartResult {
        guard fftSetup != nil else { return .failed }
        let processes = Self.processObjects(for: player)
        guard !processes.isEmpty else { return .playerUnavailable }

        let description = CATapDescription(monoMixdownOfProcesses: processes)
        description.name = "DynamicIsland Player Spectrum"
        description.isPrivate = true
        description.muteBehavior = .unmuted

        if let uuid = tapUUID {
            // 同一播放器在主进程与辅助进程间交接时，直接更新原 Tap，保留聚合设备和 IO。
            if processes != tappedObjects {
                description.uuid = uuid
                var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyDescription,
                                                         mScope: kAudioObjectPropertyScopeGlobal,
                                                         mElement: kAudioObjectPropertyElementMain)
                var ref = Unmanaged.passUnretained(description)
                let size = UInt32(MemoryLayout.size(ofValue: ref))
                let result = withExtendedLifetime(description) {
                    AudioObjectSetPropertyData(tapID, &address, 0, nil, size, &ref)
                }
                guard result == noErr else { return .failed }
                tappedObjects = processes
            }
            return resume(onBands: onBands)
        }

        var tap = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateProcessTap(description, &tap) == noErr,
              tap != AudioObjectID(kAudioObjectUnknown) else {
            return .failed
        }
        tapID = tap
        tapUUID = description.uuid
        tappedObjects = processes

        // 输入只来自进程 Tap。空的硬件设备列表确保耳机等设备的麦克风不会成为输入。
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey as String: "DynamicIsland Player Spectrum",
            kAudioAggregateDeviceUIDKey as String: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey as String: true,
            kAudioAggregateDeviceSubDeviceListKey as String: [Any](),
            kAudioAggregateDeviceTapListKey as String: [
                [kAudioSubTapUIDKey as String: description.uuid.uuidString]
            ]
        ]

        var aggregateID = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID) == noErr,
              aggregateID != AudioObjectID(kAudioObjectUnknown) else {
            shutdown()
            return .failed
        }
        self.aggregateID = aggregateID

        var procID: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, nil) { [weak self] _, input, _, _, _ in
            self?.consume(input)
        }
        guard status == noErr, let procID = procID else {
            shutdown()
            return .failed
        }
        ioProcID = procID

        return resume(onBands: onBands)
    }

    @available(macOS 14.2, *)
    private func resume(onBands: @escaping ([CGFloat]) -> Void) -> StartResult {
        guard let procID = ioProcID, let format = Self.tapFormat(of: tapID) else { return .failed }
        analysisQueue.sync {
            self.onBands = onBands
            prepareBands(sampleRate: format.mSampleRate)
            lock.lock()
            pendingCount = 0
            writeIndex = 0
            hasNewSamples = false
            lock.unlock()
            smoothed = [CGFloat](repeating: 0, count: 7)
            bandPeaks = [Double](repeating: -80, count: 7)
        }
        if timer != nil { return .started }
        guard AudioDeviceStart(aggregateID, procID) == noErr else { return .failed }

        let analysisTimer = DispatchSource.makeTimerSource(queue: analysisQueue)
        analysisTimer.schedule(deadline: .now() + .milliseconds(100),
                               repeating: .milliseconds(42), leeway: .milliseconds(4))
        analysisTimer.setEventHandler { [weak self] in self?.analyse() }
        analysisTimer.resume()
        timer = analysisTimer

        return .started
    }

    func pause() {
        guard let timer = timer else { return }
        timer.cancel()
        self.timer = nil
        if let procID = ioProcID, AudioDeviceStop(aggregateID, procID) != noErr {
            shutdown()
        }
    }

    func stop() {
        pause()
        shutdown()
    }

    private func shutdown() {
        if aggregateID != AudioObjectID(kAudioObjectUnknown), let procID = ioProcID {
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        ioProcID = nil

        if aggregateID != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }

        if #available(macOS 14.2, *), tapID != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
        tapUUID = nil
        tappedObjects.removeAll()
    }

    private func prepareBands(sampleRate: Double) {
        let binWidth = sampleRate / Double(Self.fftSize)
        let lastBin = Self.fftSize / 2 - 1
        bandBins = zip(bandEdges, bandEdges.dropFirst()).map { lower, upper in
            let first = min(max(1, Int(ceil(lower / binWidth))), lastBin)
            let last = min(max(first, Int(ceil(upper / binWidth)) - 1), lastBin)
            return first...last
        }
    }

    private func consume(_ input: UnsafePointer<AudioBufferList>) {
        let buffer = input.pointee.mBuffers
        guard input.pointee.mNumberBuffers == 1, buffer.mNumberChannels == 1,
              let data = buffer.mData else { return }
        let frames = Int(buffer.mDataByteSize) / MemoryLayout<Float>.stride
        guard frames > 0, lock.try() else { return }

        // 滑动窗口只保留最近 2048 个样本。实时回调跳过锁竞争，且不申请内存。
        let count = min(frames, Self.fftSize)
        let source = data.assumingMemoryBound(to: Float.self).advanced(by: frames - count)
        pending.withUnsafeMutableBufferPointer { output in
            let base = output.baseAddress!
            let tail = min(count, Self.fftSize - writeIndex)
            base.advanced(by: writeIndex).update(from: source, count: tail)
            if tail < count {
                base.update(from: source.advanced(by: tail), count: count - tail)
            }
        }
        writeIndex = (writeIndex + count) % Self.fftSize
        pendingCount = min(pendingCount + count, Self.fftSize)
        hasNewSamples = true
        lock.unlock()
    }

    private func copyLatestFrame() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let size = Self.fftSize
        guard pendingCount == size, hasNewSamples else { return false }
        pending.withUnsafeBufferPointer { source in
            frameBuffer.withUnsafeMutableBufferPointer { output in
                let base = source.baseAddress!
                let target = output.baseAddress!
                let tail = size - writeIndex
                target.update(from: base.advanced(by: writeIndex), count: tail)
                target.advanced(by: tail).update(from: base, count: writeIndex)
            }
        }
        hasNewSamples = false
        return true
    }

    private func analyse() {
        guard let setup = fftSetup else { return }
        guard copyLatestFrame() else {
            publishSilence()
            return
        }
        let fftSize = Self.fftSize
        var rms: Float = 0
        vDSP_rmsqv(frameBuffer, 1, &rms, vDSP_Length(fftSize))
        if !rms.isFinite || rms < 0.00004 {
            publishSilence()
            return
        }

        vDSP_vmul(frameBuffer, 1, hannWindow, 1, &windowedBuffer, 1, vDSP_Length(fftSize))

        let half = fftSize / 2
        let log2n = Self.fftLog2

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

        for (index, bins) in bandBins.enumerated() {
            // 捕捉频段内的峰值，避免较宽的高频段被大量低能量频点平均掉。
            let power = magnitudeBuffer[bins].max() ?? 0
            let amplitude = sqrt(Double(power)) / Double(fftSize)
            bandDecibels[index] = 20 * log10(max(amplitude, 1e-9))
        }

        // 各段有独立增益，柱子高并不代表音乐响。用原始 RMS 判断响度，
        // 约 -20 dBFS 以下保留 5.26 的响应，至 -11 dBFS 渐进减弱。
        let peakReduction = 0.235 * Self.smoothStep(CGFloat(rms), from: 0.10, to: 0.28)
        // 只在较响的段落逐渐拉开柱高，轻声及普通音量沿用原有曲线。
        let contrast = Self.smoothStep(CGFloat(rms), from: 0.14, to: 0.28)
        let strongest = bandDecibels.max() ?? -180
        for index in bandDecibels.indices {
            let decibels = bandDecibels[index]
            let floor = bandFloors[index]
            // 每段独立调整显示范围。弱高频不会被强低频压到零。
            let reference = max(decibels + 5, floor + 34)
            bandPeaks[index] = max(reference, bandPeaks[index] - 0.45)
            let normalized = min(max((decibels - floor) / (bandPeaks[index] - floor), 0), 1)
            // 保留频段之间的强弱差，高频仍用自己的增益响应。
            let relative = max(0, 1 - (strongest - decibels) / 36)
            let level = CGFloat(0.72 * pow(normalized, 0.85) + 0.28 * min(relative, normalized))
            // 三种布局的静止圆点都接近 0.10，只按比例缩短高柱超出圆点的行程。
            let travel = max(0, level - 0.10)
            let limited = level - travel * peakReduction * Self.smoothStep(level, from: 0.50, to: 0.74)
            // 保留最强频段的峰高。其余频段随当前强弱差和自身回落幅度降低，
            // 差距较大时逐渐饱和，保留弱高频的活动空间。
            let localDrop = bandPeaks[index] - reference
            let gap = CGFloat(strongest - decibels + localDrop)
            let separation = gap / (gap + 12)
            let target = limited - max(0, limited - 0.10) * 0.38 * contrast * separation
            let rate: CGFloat = target > smoothed[index] ? 0.42 : 0.28 + 0.08 * contrast
            smoothed[index] += (target - smoothed[index]) * rate
        }

        publish(smoothed)
    }

    private static func smoothStep(_ value: CGFloat, from lower: CGFloat, to upper: CGFloat) -> CGFloat {
        let t = clamp01((value - lower) / (upper - lower))
        return t * t * (3 - 2 * t)
    }

    private func publishSilence() {
        guard smoothed.contains(where: { $0 > 0 }) else { return }
        for index in smoothed.indices {
            smoothed[index] = smoothed[index] < 0.004 ? 0 : smoothed[index] * 0.68
        }
        publish(smoothed)
    }

    private func publish(_ values: [CGFloat]) {
        // 固定本帧所属的请求，切源或暂停后不把迟到的一帧送给新请求。
        guard let handler = onBands else { return }
        DispatchQueue.main.async { handler(values) }
    }

    @available(macOS 14.2, *)
    private static func tapFormat(of tap: AudioObjectID) -> AudioStreamBasicDescription? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format) == noErr,
              (8_000...384_000).contains(format.mSampleRate),
              format.mChannelsPerFrame == 1,
              format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
              format.mBytesPerFrame == MemoryLayout<Float>.stride else { return nil }
        return format
    }

    @available(macOS 14.2, *)
    private static func processObjects(for player: PlayerSpectrum.Target) -> [AudioObjectID] {
        guard let app = NSRunningApplication(processIdentifier: player.pid), !app.isTerminated,
              app.bundleIdentifier == player.bundleID, app.launchDate == player.launchDate else { return [] }
        let owner = MusicApplication(bundleID: player.bundleID, pid: player.pid, name: "")
        let objects = verifiedObjects(for: player, status: CoreAudioOutputStatus()) { pid, _ in
           