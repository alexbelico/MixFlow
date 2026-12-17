import Foundation

struct PipelineUpdate {
    var title: String
    var detail: String
    var fraction: Double
}

enum MixPipeline {
    static func parseLoudnorm(_ json: String) throws -> [String: Double] {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MixFlowError.message("No se encontro JSON de loudnorm")
        }
        var out: [String: Double] = [:]
        for (key, value) in obj {
            if let number = loudnormNumber(value) { out[key] = number }
        }
        if out["input_i"] == nil || out["input_tp"] == nil {
            throw MixFlowError.message("No se pudo medir LUFS/true peak de la fuente; se cancela el render.")
        }
        return out
    }

    static func analyze(path: String, progress: ((Double) -> Void)?, cancel: CancelFlag?) throws -> MixAnalysis {
        let probe = try FFmpegBridge.probe(path: path)
        let sr = probe.sampleRate > 0 ? probe.sampleRate : 44100
        let ch = probe.channels > 0 ? probe.channels : 1
        let acc = SignalAccumulator(sampleRate: sr, channels: ch)
        try FFmpegBridge.decode(path: path, sampleRate: sr, channels: ch, progress: progress, cancel: cancel) { samples, frames, channels, _ in
            if cancel?.isCancelled == true { return 1 }
            acc.push(samples, frames: frames, channels: channels)
            return 0
        }
        if cancel?.isCancelled == true { throw MixFlowError.message("Cancelado.") }
        let json = try FFmpegBridge.loudnormJSON(
            path: path, filter: MixLogic.analysisLoudnormFilter(), progress: progress, cancel: cancel)
        let loud = try parseLoudnorm(json)
        return acc.finish(loudness: loud, codec: probe.codec, bits: probe.bits, duration: probe.duration)
    }

    /// Rebuilds one preview from the untouched original, then the accepted filter list.
    static func buildPreview(original: String, workDir: URL, tag: String, filters: [String],
                             sampleRate: Int, target: Double?,
                             progress: @escaping (PipelineUpdate) -> Void,
                             cancel: CancelFlag?) throws -> (url: URL, report: LoudnessReport) {
        let fm = FileManager.default
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        let base = workDir.appendingPathComponent("\(tag)_base.wav")
        progress(PipelineUpdate(title: "Aplicando EQ / dinámica…", detail: tag, fraction: 0.02))
        let regular = MixLogic.regularFilterChain(filters)
        try FFmpegBridge.renderWav(
            input: original, output: base.path, filters: regular, sampleRate: sampleRate,
            progress: { frac in
                progress(PipelineUpdate(title: "Aplicando EQ / dinámica…", detail: tag, fraction: frac * 0.35))
            }, cancel: cancel)
        var work = base
        var temps = [base]
        let selective = MixLogic.selectiveSpecs(filters)
        for (index, spec) in selective.enumerated() {
            let step = workDir.appendingPathComponent(String(format: "%@_SEL_%02d.wav", tag, index + 1))
            progress(PipelineUpdate(title: "Aplicando ajuste selectivo \(index + 1)/\(selective.count)…", detail: spec, fraction: 0.35))
            if let chain = MixLogic.selectiveFilterChain(spec) {
                try FFmpegBridge.renderWav(input: work.path, output: step.path, filters: chain, sampleRate: 44100, progress: nil, cancel: cancel)
            } else {
                try FFmpegBridge.renderWav(input: work.path, output: step.path, filters: nil, sampleRate: 0, progress: nil, cancel: cancel)
            }
            temps.append(step)
            work = step
        }
        let out = workDir.appendingPathComponent("\(tag)_PREVIEW.wav")
        let report: LoudnessReport
        if let target {
            report = try applyLoudness(source: work.path, target: target, output: out.path, progress: progress, cancel: cancel)
        } else {
            if fm.fileExists(atPath: out.path) { try? fm.removeItem(at: out) }
            try fm.copyItem(at: work, to: out)
            report = LoudnessReport(status: .unchanged, target: nil, finalLufs: 0, finalTruePeak: 0,
                                    fixedGainDb: 0, plrDb: 0, linearCeiling: 0, estimatedSacrificeDb: 0,
                                    inputLRA: 0, limitDbfs: 0, iterations: 0, lufsError: 0, heavy: false)
        }
        for temp in temps where temp.path != out.path {
            try? fm.removeItem(at: temp)
        }
        try? fm.removeItem(at: workDir.appendingPathComponent(out.deletingPathExtension().lastPathComponent + "_fixedgain_work.wav"))
        try? fm.removeItem(at: workDir.appendingPathComponent(out.deletingPathExtension().lastPathComponent + "_fixedgain_best.wav"))
        return (out, report)
    }

    static func applyLoudness(source: String, target: Double, output: String,
                              progress: @escaping (PipelineUpdate) -> Void,
                              cancel: CancelFlag?) throws -> LoudnessReport {
        progress(PipelineUpdate(title: "Normalizando loudness…",
                                detail: "Objetivo \(MixLogic.pythonDefaultFloat(target)) LUFS (ganancia fija iterativa)",
                                fraction: 0.4))
        let measuredJSON = try FFmpegBridge.loudnormJSON(
            path: source, filter: MixLogic.measureLoudnormFilter(target: target), cancel: cancel)
        let measured = try parseLoudnorm(measuredJSON)
        guard let inputI = measured["input_i"], let inputTP = measured["input_tp"],
              inputI.isFinite, inputTP.isFinite else {
            throw MixFlowError.message("Mediciones LUFS/true peak inválidas; se cancela el render.")
        }
        let inputLRA = measured["input_lra"] ?? .nan
        let duration = (try? FFmpegBridge.probe(path: source).duration) ?? 0
        let search = LoudnessSearch(target: target, inputI: inputI, inputTP: inputTP, inputLRA: inputLRA, duration: duration)
        let outURL = URL(fileURLWithPath: output)
        let tmp = outURL.deletingLastPathComponent().appendingPathComponent(outURL.deletingPathExtension().lastPathComponent + "_fixedgain_work.wav")
        let bestURL = outURL.deletingLastPathComponent().appendingPathComponent(outURL.deletingPathExtension().lastPathComponent + "_fixedgain_best.wav")
        let fm = FileManager.default
        while let attempt = search.prepareAttempt() {
            if cancel?.isCancelled == true { throw MixFlowError.message("Cancelado.") }
            if fm.fileExists(atPath: tmp.path) { try? fm.removeItem(at: tmp) }
            let gainText = String(format: "%+.2f", attempt.gainDb)
            progress(PipelineUpdate(
                title: "Normalizando loudness…",
                detail: "Intento \(attempt.iteration)/\(LoudnessSearch.maxIters) · ganancia \(gainText) dB",
                fraction: 0.4 + 0.55 * (Double(attempt.iteration - 1) / Double(LoudnessSearch.maxIters))))
            try FFmpegBridge.renderWav(
                input: source, output: tmp.path, filters: attempt.filter, sampleRate: 44100,
                progress: { frac in
                    let base = 0.4 + 0.55 * (Double(attempt.iteration - 1) / Double(LoudnessSearch.maxIters))
                    progress(PipelineUpdate(
                        title: "Normalizando loudness…",
                        detail: "Intento \(attempt.iteration)/\(LoudnessSearch.maxIters) · ganancia \(gainText) dB",
                        fraction: min(0.97, base + frac * (0.55 / Double(LoudnessSearch.maxIters)))))
                }, cancel: cancel)
            let finalJSON = try FFmpegBridge.loudnormJSON(
                path: tmp.path, filter: MixLogic.measureLoudnormFilter(target: target), cancel: cancel)
            let final = (try? parseLoudnorm(finalJSON)) ?? [:]
            let finalI = final["input_i"] ?? .nan
            let finalTP = final["input_tp"] ?? .nan
            if search.observe(finalI: finalI, finalTP: finalTP) {
                if fm.fileExists(atPath: bestURL.path) { try? fm.removeItem(at: bestURL) }
                try fm.copyItem(at: tmp, to: bestURL)
            }
        }
        try? fm.removeItem(at: tmp)
        let report: LoudnessReport
        do {
            report = try search.makeReport()
        } catch {
            try? fm.removeItem(at: bestURL)
            throw error
        }
        if fm.fileExists(atPath: output) { try? fm.removeItem(at: URL(fileURLWithPath: output)) }
        try fm.copyItem(at: bestURL, to: URL(fileURLWithPath: output))
        try? fm.removeItem(at: bestURL)
        var finished = report
        let tail = verifyTail(path: output)
        finished.tailOK = tail.ok
        finished.tailPeakDb = tail.peakDb
        finished.tailRmsDb = tail.rmsDb
        if !tail.ok {
            let repaired = outURL.deletingLastPathComponent().appendingPathComponent(outURL.deletingPathExtension().lastPathComponent + "_tailfix.wav")
            let dur = (try? FFmpegBridge.probe(path: output).duration) ?? 1
            let fade = min(0.08, max(0.04, dur * 0.02))
            let start = max(0, dur - fade)
            let chain = "afade=t=out:st=\(MixLogic.pyFormat(start, decimals: 4)):d=\(MixLogic.pyFormat(fade, decimals: 3))"
            do {
                try FFmpegBridge.renderWav(input: output, output: repaired.path, filters: chain, sampleRate: 44100, cancel: cancel)
                if fm.fileExists(atPath: output) { try? fm.removeItem(at: URL(fileURLWithPath: output)) }
                try fm.copyItem(at: repaired, to: URL(fileURLWithPath: output))
                try? fm.removeItem(at: repaired)
                let tail2 = verifyTail(path: output)
                finished.tailOK = tail2.ok
                finished.tailRepaired = true
                finished.tailPeakDb = tail2.peakDb
                finished.tailRmsDb = tail2.rmsDb
            } catch {
                finished.tailRepaired = false
            }
        }
        return finished
    }

    struct Tail {
        var ok: Bool
        var peakDb: Double?
        var rmsDb: Double?
    }

    static func verifyTail(path: String) -> Tail {
        guard let probe = try? FFmpegBridge.probe(path: path) else {
            return Tail(ok: true, peakDb: nil, rmsDb: nil)
        }
        let dur = probe.duration
        if dur < 2 { return Tail(ok: true, peakDb: nil, rmsDb: nil) }
        var take = min(10, max(3, dur * 0.15))
        take = min(take, dur - 0.5)
        let ss = max(0, dur - take)
        let sr = 8000
        var samples: [Float] = []
        samples.reserveCapacity(Int(take * Double(sr)) + 8)
        do {
            try FFmpegBridge.decode(path: path, start: ss, duration: take, sampleRate: sr, channels: 1) { ptr, frames, _, _ in
                samples.append(contentsOf: UnsafeBufferPointer(start: ptr, count: frames))
                return 0
            }
        } catch {
            return Tail(ok: true, peakDb: nil, rmsDb: nil)
        }
        if samples.count < sr { return Tail(ok: true, peakDb: nil, rmsDb: nil) }
        let nTail = max(64, Int(Double(sr) * 0.40))
        let tail = Array(samples.suffix(nTail))
        let body: ArraySlice<Float>
        if samples.count > nTail * 2 {
            body = samples.dropLast(nTail)
        } else {
            body = samples.prefix(samples.count / 2)
        }
        func db(_ v: Double) -> Double { 20 * log10(max(v, 1e-12)) }
        let peakTail = db(tail.reduce(0) { max($0, Double(abs($1))) })
        let win = max(16, Int(Double(sr) * 0.05))
        var peaks: [Double] = []
        var i = 0
        while i + win <= samples.count {
            var peak = 0.0
            for s in samples[i..<(i + win)] { peak = max(peak, Double(abs(s))) }
            peaks.append(db(peak))
            i += win
        }
        let spike: Bool
        if peaks.isEmpty {
            spike = false
        } else {
            let med = median(peaks)
            let tailPeaks = peaks.suffix(max(1, peaks.count / 4))
            spike = tailPeaks.contains { $0 > med + 9 && $0 > -6 }
        }
        let rmsBody = db(sqrt(body.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(max(body.count, 1)) + 1e-20))
        let rmsTail = db(sqrt(tail.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(tail.count) + 1e-20))
        let burst = peakTail > -18 && rmsTail > rmsBody + 6
        let hardClip = peakTail > -1.2
        return Tail(ok: !(burst || hardClip || spike), peakDb: peakTail, rmsDb: rmsTail)
    }

    private static func median(_ values: [Double]) -> Double {
        let s = values.sorted()
        let n = s.count
        if n == 0 { return 0 }
        if n % 2 == 1 { return s[n / 2] }
        return 0.5 * (s[n / 2 - 1] + s[n / 2])
    }

    private static func loudnormNumber(_ value: Any) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let text = value as? String {
            switch text {
            case "inf", "+inf": return .infinity
            case "-inf": return -.infinity
            case "nan": return .nan
            default: return Double(text)
            }
        }
        return nil
    }
}

final class SignalAccumulator {
    let sampleRate: Int
    let channels: Int
    private var frames = 0
    private var monoSum = 0.0
    private var monoSumSq = 0.0
    private var monoPeak = 0.0
    private var clipCount = 0
    private var sampleCount = 0
    private var sumL = 0.0, sumR = 0.0, sumLL = 0.0, sumRR = 0.0, sumLR = 0.0
    private var sumMid2 = 0.0, sumSide2 = 0.0
    private let quietWin: Int
    private let dynWin: Int
    private var quietSumSq = 0.0
    private var quietSamples = 0
    private var quietFrames = 0
    private var quietFlags: [Bool] = []
    private var dynSumSq = 0.0
    private var dynSamples = 0
    private var dynFrames = 0
    private var dynDb: [Double] = []
    private let welch: OpaquePointer?

    init(sampleRate: Int, channels: Int) {
        self.sampleRate = sampleRate
        self.channels = max(1, channels)
        quietWin = max(1, Int(Double(sampleRate) * 0.25))
        dynWin = max(1, Int(Double(sampleRate) * 3.0))
        welch = mfx_welch_new(Int32(sampleRate))
    }

    deinit { mfx_welch_free(welch) }

    func push(_ samples: UnsafePointer<Float>, frames count: Int, channels ch: Int) {
        let channels = ch > 0 ? ch : self.channels
        if let welch {
            mfx_welch_push_interleaved(welch, samples, Int32(count), Int32(channels))
        }
        for i in 0..<count {
            var sum = 0.0
            for c in 0..<channels {
                let s = Double(samples[i * channels + c])
                sum += s
                sampleCount += 1
                if abs(s) >= 0.999 { clipCount += 1 }
                quietSumSq += s * s
                quietSamples += 1
                dynSumSq += s * s
                dynSamples += 1
            }
            let mono = sum / Double(channels)
            monoSum += mono
            monoSumSq += mono * mono
            monoPeak = max(monoPeak, abs(mono))
            if channels >= 2 {
                let l = Double(samples[i * channels])
                let r = Double(samples[i * channels + 1])
                sumL += l
                sumR += r
                sumLL += l * l
                sumRR += r * r
                sumLR += l * r
                let mid = (l + r) * 0.5
                let side = (l - r) * 0.5
                sumMid2 += mid * mid
                sumSide2 += side * side
            }
            quietFrames += 1
            if quietFrames == quietWin { flushQuiet() }
            dynFrames += 1
            if dynFrames == dynWin { flushDyn() }
            frames += 1
        }
    }

    func finish(loudness: [String: Double], codec: String, bits: Int, duration: Double) -> MixAnalysis {
        if quietFrames > 0 { flushQuiet() }
        if dynFrames > 0 { flushDyn() }
        let n = max(frames, 1)
        let rms = frames > 0 ? sqrt(monoSumSq / Double(frames)) : 0
        let peak = frames > 0 ? monoPeak : 0
        let crest = rms > 0 ? peak / rms : 0
        let dc = frames > 0 ? monoSum / Double(frames) : 0
        var bands = [Double](repeating: 0, count: 7)
        if let welch { mfx_welch_finish(welch, &bands) }
        let names = ["sub_20_60", "bass_60_150", "lowmid_150_350", "mid_350_2k", "presence_2k_5k", "high_5k_8k", "air_8k_16k"]
        var spectrum: [String: Double] = [:]
        for (name, value) in zip(names, bands) { spectrum[name] = value }
        let stereo: StereoDiag? = channels >= 2 && frames > 0 ? {
            let nf = Double(frames)
            let meanL = sumL / nf
            let meanR = sumR / nf
            let varL = sumLL / nf - meanL * meanL
            let varR = sumRR / nf - meanR * meanR
            let cov = sumLR / nf - meanL * meanR
            let stdL = sqrt(max(varL, 0))
            let stdR = sqrt(max(varR, 0))
            let corr = (stdL > 1e-12 && stdR > 1e-12) ? cov / (stdL * stdR) : 0
            let lr = sqrt(sumLL / nf)
            let rr = sqrt(sumRR / nf)
            let mid = sqrt(sumMid2 / nf)
            let side = sqrt(sumSide2 / nf)
            return StereoDiag(
                lrCorrelation: corr,
                leftRmsDbfs: MixAnalysisMath.db(lr),
                rightRmsDbfs: MixAnalysisMath.db(rr),
                leftRightRmsDifferenceDb: MixAnalysisMath.db(lr) - MixAnalysisMath.db(rr),
                sideToMidDb: MixAnalysisMath.db(side) - MixAnalysisMath.db(max(mid, 1e-12)))
        }() : nil
        let quiet = quietRegions()
        let windowed = windowedRms()
        _ = n
        return MixAnalysis(
            sampleRate: sampleRate, channels: channels, duration: duration, codec: codec,
            bits: bits > 0 ? bits : 24, loudness: loudness,
            rmsDbfs: MixAnalysisMath.db(rms), peakDbfs: MixAnalysisMath.db(peak),
            crestFactorDb: MixAnalysisMath.db(crest), dcOffset: dc, spectrum: spectrum,
            nearFullScaleCount: clipCount,
            nearFullScaleRatio: sampleCount > 0 ? Double(clipCount) / Double(sampleCount) : 0,
            stereo: stereo, quietRegions: quiet, windowed: windowed)
    }

    private func flushQuiet() {
        let rms = quietSamples > 0 ? sqrt(quietSumSq / Double(quietSamples)) : 0
        quietFlags.append(rms < pow(10, -55.0 / 20.0))
        quietSumSq = 0
        quietSamples = 0
        quietFrames = 0
    }

    private func flushDyn() {
        let rms = dynSamples > 0 ? sqrt(dynSumSq / Double(dynSamples)) : 0
        dynDb.append(MixAnalysisMath.db(rms))
        dynSumSq = 0
        dynSamples = 0
        dynFrames = 0
    }

    private func quietRegions() -> [QuietRegion] {
        var regions: [QuietRegion] = []
        var start: Int?
        for (i, isQuiet) in (quietFlags + [false]).enumerated() {
            if isQuiet && start == nil {
                start = i
            } else if !isQuiet, let s = start {
                let end = i
                if Double(end - s) * 0.25 >= 0.5 {
                    let endS = min(Double(end) * 0.25, Double(frames) / Double(sampleRate))
                    regions.append(QuietRegion(
                        start: (Double(s) * 0.25 * 100).rounded() / 100,
                        end: (endS * 100).rounded() / 100,
                        duration: (Double(end - s) * 0.25 * 100).rounded() / 100))
                }
                start = nil
            }
        }
        return Array(regions.prefix(100))
    }

    private func windowedRms() -> WindowedRms? {
        guard !dynDb.isEmpty else { return nil }
        var transitions: [EnergyTransition] = []
        for i in 1..<dynDb.count {
            let delta = dynDb[i] - dynDb[i - 1]
            if abs(delta) >= 6 {
                transitions.append(EnergyTransition(
                    time: (Double(i) * 3 * 100).rounded() / 100,
                    fromDbfs: (dynDb[i - 1] * 100).rounded() / 100,
                    toDbfs: (dynDb[i] * 100).rounded() / 100,
                    changeDb: (delta * 100).rounded() / 100))
            }
        }
        return WindowedRms(
            minimum: (dynDb.min()! * 100).rounded() / 100,
            p10: (MixAnalysisMath.percentile(dynDb, 10) * 100).rounded() / 100,
            median: (MixAnalysisMath.percentile(dynDb, 50) * 100).rounded() / 100,
            p90: (MixAnalysisMath.percentile(dynDb, 90) * 100).rounded() / 100,
            maximum: (dynDb.max()! * 100).rounded() / 100,
            windows: dynDb.count,
            transitions: Array(transitions.prefix(100)))
    }
}
