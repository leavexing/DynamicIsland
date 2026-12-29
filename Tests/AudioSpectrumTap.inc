
extension AudioSpectrumTap {
    static func testFrequencyResponse() {
        let centers: [Double] = [65, 145, 285, 560, 1100, 2350, 5000]
        for sampleRate in [44_100.0, 48_000.0, 96_000.0] {
            for (band, tone) in centers.enumerated() {
                let tap = AudioSpectrumTap()
                tap.prepareBands(sampleRate: sampleRate)
                let signal = (0..<fftSize).map { Float(0.30 * sin(2 * .pi * tone * Double($0) / sampleRate)) }
                for _ in 0..<9 {
                    tap.testFeed(signal)
                    tap.analyse()
                }
                let raw = (tap.bandDecibels[band] - tap.bandFloors[band]) / (tap.bandPeaks[band] - tap.bandFloors[band])
                let peak = 0.72 * pow(raw, 0.85) + 0.28 * raw
                let original = peak * (1 - pow(0.58,9))
                let rms = sqrt(signal.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(signal.count))
                let x = min(1, max(0, (rms - 0.10) / 0.18))
                let weight = x * x * (3 - 2*x)
                let expected = (peak - (peak - 0.10) * (1 - 0.85 * 0.90) * weight) * (1 - pow(0.58,9))
                precondition(original > 0.83 && abs(tap.smoothed[band] - expected) < 0.001,
                             "band \(band) at \(sampleRate) expected \(expected), saw \(tap.smoothed[band])")
                if band > 1 {
                    precondition(tap.smoothed[0] < 0.18, "high tone leaked into low bar")
                }
            }

            testLoudContrast(rate: sampleRate, frequencies: centers)
            let tap = AudioSpectrumTap()
            tap.prepareBands(sampleRate: sampleRate)
            let quietBands = [0.20, 0.07, 0.04, 0.012, 0.007, 0.004, 0.002]
            let hz = 2 * Double.pi / sampleRate
            let samples = (0..<fftSize).map { index in
                Float(zip(centers, quietBands).reduce(0.0) { sum, band in
                    sum + band.1 * sin(hz * Double(index) * band.0)
                })
            }
            for _ in 0..<12 {
                tap.testFeed(samples)
                tap.analyse()
            }
            print("PASS mixed levels at \(sampleRate)", tap.smoothed.map { String(format:"%.2f", Double($0)) })
            precondition(tap.smoothed.suffix(3).allSatisfy { $0 > 0.25 })
            let strongMix = tap.smoothed
            precondition(strongMix[0] - strongMix[6] > 0.27)
            let softerHigh = quietBands.enumerated().map { index, level in index >= 4 ? level / 8 : level }
            let softerSamples = (0..<fftSize).map { index in
                Float(zip(centers, softerHigh).reduce(0.0) { sum, band in
                    sum + band.1 * sin(hz * Double(index) * band.0)
                })
            }
            for _ in 0..<10 {
                tap.testFeed(softerSamples)
                tap.analyse()
            }
            for band in 4..<7 {
                precondition(strongMix[band] - tap.smoothed[band] > 0.18)
            }
            let zeros = [Float](repeating: 0, count: fftSize)
            for _ in 0..<30 {
                tap.testFeed(zeros)
                tap.analyse()
            }
            precondition(tap.smoothed.allSatisfy { $0 == 0 })
        }

        let rolling = AudioSpectrumTap()
        let size = fftSize
        let samples = (0..<(size + 480)).map { Float($0) }
        for i in stride(from: 0, to: samples.count, by: 160) {
            rolling.testFeed(Array(samples[i..<min(samples.count, i+160)]))
        }
        precondition(rolling.copyLatestFrame())
        precondition(rolling.frameBuffer == Array(samples.suffix(size)))
        precondition(!rolling.copyLatestFrame())
        let tail: [Float] = [7000, 7010]
        rolling.testFeed(tail)
        precondition(rolling.copyLatestFrame())
        precondition(rolling.frameBuffer == Array((samples + tail).suffix(size)))
        rolling.testFeed(tail, channels: 2)
        precondition(!rolling.copyLatestFrame())
        print("PASS bounded rolling buffers, silence and wrong audio channel count")
    }

    // 七路测试信号每四帧交换强弱，静态柱高差和每根柱子的动态起伏分别检查。
    private static func testLoudContrast(rate: Double, frequencies: [Double]) {
        let amplitudes = [0.274, 0.09, 0.20, 0.054, 0.162, 0.065, 0.126]
        for gain in [0.42, 1.0] {
            let tap = AudioSpectrumTap()
            tap.prepareBands(sampleRate: rate)
            var history = [[CGFloat]]()
            var input = [Float](repeating: 0, count: fftSize)
            for frame in 0..<48 {
                let offset = frame < 16 ? 0 : ((frame - 16) / 4 + 1) % 7
                for i in input.indices {
                    let t = Double(i + frame * fftSize) * 2 * Double.pi / rate
                    var value: Double = 0
                    for b in frequencies.indices {
                        value += amplitudes[(b + offset) % 7] * sin(frequencies[b] * t)
                    }
                    input[i] = Float(value * gain)
                }
                tap.testFeed(input)
                tap.analyse()
                history.append(tap.smoothed)
            }
            func span(_ values: [CGFloat]) -> CGFloat { values.max()! - values.min()! }
            let steady = history[15]
            let varying = history.suffix(32)
            let average = varying.map(span).reduce(0, +) / CGFloat(varying.count)
            if gain == 1 {
                // 5.46 同一组大声样本的平均柱高差约为 0.08。增加落差时仍限制最高柱。
                precondition(average > 0.14 && span(steady) > 0.15)
                precondition(history.joined().allSatisfy { (0...0.75).contains($0) })
                precondition(steady.min()! > 0.35)
                for b in frequencies.indices {
                    precondition(span(varying.map { $0[b] }) > 0.11)
                }
            } else {
                // 普通音量的 5.46 基准，不因高音量调整而改变。
                precondition((0.109...0.13).contains(average) && (0.08...0.1).contains(span(steady)))
            }
        }
        print("PASS loud-band separation, bounded peaks, seven moving bands and normal levels at \(rate)")
    }

    private func testFeed(_ input: [Float], channels: UInt32 = 1) {
        var samples = input
        samples.withUnsafeMutableBytes { bytes in
            var buffers = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: channels, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress
            ))
            consume(&buffers)
        }
    }
}
