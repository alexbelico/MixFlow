import Foundation

/// libavfilter backend. Calls are synchronous and must run on `queue` (the pipeline does).
final class FFmpegBackend: MixLogic.AudioBackend {
    let queue = DispatchQueue(label: "mixflow.ffmpeg", qos: .userInitiated)
    private let box = FractionBox()

    func perform<T>(_ work: @escaping () throws -> T, completion: @escaping (Result<T, Error>) -> Void) {
        queue.async {
            let result = Result { try work() }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func probeDuration(_ url: URL) throws -> Double {
        var duration = 0.0
        var err = [CChar](repeating: 0, count: 1024)
        let rc = url.path.withCString { path in
            err.withUnsafeMutableBufferPointer { buf in
                mf_probe_duration(path, &duration, buf.baseAddress, Int32(buf.count))
            }
        }
        if rc != MF_OK { throw MixError(String(cString: err)) }
        return duration
    }

    func measureLoudnorm(_ url: URL, targetI: Double) throws -> MixLogic.LoudnessReading {
        var json: UnsafeMutablePointer<CChar>?
        var err = [CChar](repeating: 0, count: 2048)
        let rc = url.path.withCString { path in
            err.withUnsafeMutableBufferPointer { buf in
                mf_loudnorm_json(path, targetI, nil, nil, &json, buf.baseAddress, Int32(buf.count))
            }
        }
        defer { if json != nil { mf_free(json) } }
        if rc == MF_CANCELLED { throw MixError("Cancelado") }
        if rc != MF_OK || json == nil { throw MixError(String(cString: err)) }
        return try Self.parseReading(String(cString: json!))
    }

    func render(input: URL, output: URL, filter: String?, sampleRate: Int, onFraction: ((Double) -> Void)?) throws {
        box.onFraction = onFraction
        let unmanaged = Unmanaged.passUnretained(box)
        var err = [CChar](repeating: 0, count: 2048)
        let rc: Int32 = input.path.withCString { inPath in
            output.path.withCString { outPath in
                err.withUnsafeMutableBufferPointer { buf in
                    if let filter {
                        return filter.withCString { filt in
                            mf_render(inPath, outPath, filt, Int32(sampleRate), FractionBox.trampoline, unmanaged.toOpaque(), buf.baseAddress, Int32(buf.count))
                        }
                    }
                    return mf_render(inPath, outPath, nil, Int32(sampleRate), FractionBox.trampoline, unmanaged.toOpaque(), buf.baseAddress, Int32(buf.count))
                }
            }
        }
        box.onFraction = nil
        if rc == MF_CANCELLED { throw MixError("Cancelado") }
        if rc != MF_OK { throw MixError(String(cString: err)) }
    }

    func verifyTail(_ url: URL) throws -> MixLogic.TailCheck {
        var json: UnsafeMutablePointer<CChar>?
        var err = [CChar](repeating: 0, count: 1024)
        let rc = url.path.withCString { path in
            err.withUnsafeMutableBufferPointer { buf in
                mf_verify_tail(path, &json, buf.baseAddress, Int32(buf.count))
            }
        }
        defer { if json != nil { mf_free(json) } }
        if rc != MF_OK || json == nil {
            return MixLogic.TailCheck(ok: true, peakDB: nil, rmsDB: nil, bodyRMSDB: nil, burst: false, hardClip: false, spike: false)
        }
        let text = String(cString: json!)
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return MixLogic.TailCheck(ok: true, peakDB: nil, rmsDB: nil, bodyRMSDB: nil, burst: false, hardClip: false, spike: false)
        }
        return MixLogic.TailCheck(
            ok: obj["ok"] as? Bool ?? true,
            peakDB: Self.dbl(obj["peak_db"]),
            rmsDB: Self.dbl(obj["rms_db"]),
            bodyRMSDB: Self.dbl(obj["body_rms_db"]),
            burst: obj["burst"] as? Bool ?? false,
            hardClip: obj["hard_clip"] as? Bool ?? false,
            spike: obj["spike"] as? Bool ?? false)
    }

    func analyze(_ url: URL, onFraction: ((Double) -> Void)?) throws -> MixAnalysis {
        box.onFraction = onFraction
        let unmanaged = Unmanaged.passUnretained(box)
        var json: UnsafeMutablePointer<CChar>?
        var err = [CChar](repeating: 0, count: 2048)
        let rc = url.path.withCString { path in
            err.withUnsafeMutableBufferPointer { buf in
                mf_analyze(path, &json, FractionBox.trampoline, unmanaged.toOpaque(), buf.baseAddress, Int32(buf.count))
            }
        }
        box.onFraction = nil
        defer { if json != nil { mf_free(json) } }
        if rc == MF_CANCELLED { throw MixError("Cancelado") }
        if rc != MF_OK || json == nil { throw MixError(String(cString: err)) }
        return try MixAnalysis(json: String(cString: json!))
    }

    func rmsDB(_ url: URL, maxSeconds: Double) -> Double? {
        var value = 0.0
        var err = [CChar](repeating: 0, count: 256)
        let rc = url.path.withCString { path in
            err.withUnsafeMutableBufferPointer { buf in
                mf_rms_db(path, maxSeconds, &value, buf.baseAddress, Int32(buf.count))
            }
        }
        return rc == MF_OK ? value : nil
    }

    func readMono(_ url: URL, sampleRate: Int, maxSeconds: Double) throws -> [Float] {
        var samples: UnsafeMutablePointer<Float>?
        var count: Int32 = 0
        var err = [CChar](repeating: 0, count: 1024)
        let rc = url.path.withCString { path in
            err.withUnsafeMutableBufferPointer { buf in
                mf_read_mono(path, Int32(sampleRate), maxSeconds, &samples, &count, buf.baseAddress, Int32(buf.count))
            }
        }
        defer { if let samples { mf_free(samples) } }
        if rc != MF_OK { throw MixError(String(cString: err)) }
        guard let samples, count > 0 else { return [] }
        return Array(UnsafeBufferPointer(start: samples, count: Int(count)))
    }

    func amix(inputs: [URL], output: URL, sampleRate: Int) throws {
        let owned: [UnsafeMutablePointer<CChar>] = inputs.compactMap { strdup($0.path) }
        defer { owned.forEach { free($0) } }
        guard owned.count == inputs.count else { throw MixError("Sin memoria.") }
        var pointers: [UnsafePointer<CChar>?] = owned.map { UnsafePointer($0) }
        var err = [CChar](repeating: 0, count: 2048)
        let rc: Int32 = output.path.withCString { out in
            pointers.withUnsafeMutableBufferPointer { buf in
                err.withUnsafeMutableBufferPointer { ebuf in
                    mf_amix(buf.baseAddress, Int32(inputs.count), out, Int32(sampleRate), ebuf.baseAddress, Int32(ebuf.count))
                }
            }
        }
        if rc == MF_CANCELLED { throw MixError("Cancelado") }
        if rc != MF_OK { throw MixError(String(cString: err)) }
    }

    func waveform(_ url: URL, bins: Int) -> [Float] {
        var peaks = [Float](repeating: 0, count: bins)
        var err = [CChar](repeating: 0, count: 256)
        let rc = url.path.withCString { path in
            peaks.withUnsafeMutableBufferPointer { out in
                err.withUnsafeMutableBufferPointer { buf in
                    mf_waveform(path, Int32(bins), out.baseAddress, buf.baseAddress, Int32(buf.count))
                }
            }
        }
        if rc != MF_OK { return (0..<bins).map { i in Float(0.15 + 0.35 * abs(sin(Double(i) / 9))) } }
        return peaks
    }

    func cancel() { mf_set_cancel(1) }
    func resetCancel() { mf_set_cancel(0) }

    private static func parseReading(_ json: String) throws -> MixLogic.LoudnessReading {
        guard let data = json.data(using: .utf8),
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MixError("No se encontro JSON de loudnorm")
        }
        let i = dbl(obj["input_i"]) ?? .nan
        let tp = dbl(obj["input_tp"]) ?? .nan
        let lra = dbl(obj["input_lra"]) ?? .nan
        if !i.isFinite || !tp.isFinite { throw MixError("No se pudo medir LUFS/true peak de la fuente; se cancela el render.") }
        return MixLogic.LoudnessReading(inputI: i, inputTP: tp, inputLRA: lra.isFinite ? lra : .nan)
    }

    static func dbl(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String { return Double(s) }
        return nil
    }
}

private final class FractionBox {
    var onFraction: ((Double) -> Void)?
    static let trampoline: mf_progress_fn = { fraction, user in
        guard let user else { return }
        Unmanaged<FractionBox>.fromOpaque(user).takeUnretainedValue().onFraction?(fraction)
    }
}

struct MixAnalysis {
    var sr: Int
    var channels: Int
    var bits: Int
    var duration: Double
    var codec: String
    var peakDB: Double
    var rmsDB: Double
    var crestDB: Double
    var dc: Double
    var spectrum: [String: Double]
    var loudnessI: Double
    var loudnessTP: Double
    var loudnessLRA: Double
    var diagnosticsText: String
    var snapshot: MixLogic.Snapshot

    init(json: String) throws {
        guard let data = json.data(using: .utf8),
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MixError("No se pudo leer el análisis.")
        }
        sr = (obj["sr"] as? NSNumber)?.intValue ?? 44100
        channels = (obj["channels"] as? NSNumber)?.intValue ?? 2
        bits = (obj["bits"] as? NSNumber)?.intValue ?? 0
        duration = FFmpegBackend.dbl(obj["duration"]) ?? 0
        codec = obj["codec"] as? String ?? ""
        peakDB = FFmpegBackend.dbl(obj["peak_dbfs"]) ?? -120
        rmsDB = FFmpegBackend.dbl(obj["rms_dbfs"]) ?? -120
        crestDB = FFmpegBackend.dbl(obj["crest_factor_db"]) ?? 0
        dc = FFmpegBackend.dbl(obj["dc_offset"]) ?? 0
        let spec = obj["spectrum"] as? [String: Any] ?? [:]
        spectrum = spec.compactMapValues { FFmpegBackend.dbl($0) }
        let loud = obj["loudness"] as? [String: Any] ?? [:]
        loudnessI = FFmpegBackend.dbl(loud["input_i"]) ?? .nan
        loudnessTP = FFmpegBackend.dbl(loud["input_tp"]) ?? .nan
        loudnessLRA = FFmpegBackend.dbl(loud["input_lra"]) ?? .nan
        let diag = obj["diagnostics"] as? [String: Any] ?? [:]
        diagnosticsText = MixAnalysis.detail(selfFile: "", sr: sr, channels: channels, duration: duration,
                                              peak: peakDB, rms: rmsDB, crest: crestDB, dc: dc,
                                              spectrum: spectrum, loud: loud, diag: diag)
        snapshot = MixLogic.Snapshot(inputI: loudnessI.isFinite ? loudnessI : nil,
                                     inputTP: loudnessTP.isFinite ? loudnessTP : nil,
                                     inputLRA: loudnessLRA.isFinite ? loudnessLRA : nil,
                                     crestDB: crestDB, dcOffset: dc, spectrum: spectrum)
    }

    static func detail(selfFile: String, sr: Int, channels: Int, duration: Double, peak: Double, rms: Double,
                       crest: Double, dc: Double, spectrum: [String: Double], loud: [String: Any], diag: [String: Any]) -> String {
        let sp = spectrum
        let stereo = diag["stereo"] as? [String: Any] ?? [:]
        let quiet = (diag["quiet_count"] as? NSNumber)?.intValue ?? 0
        let trans = (diag["dyn_transitions"] as? NSNumber)?.intValue ?? 0
        let clips = (diag["near_full_scale_sample_count"] as? NSNumber)?.intValue ?? 0
        let ratio = FFmpegBackend.dbl(diag["near_full_scale_sample_ratio"]) ?? 0
        func n(_ key: String, _ dict: [String: Any]) -> String {
            guard let v = FFmpegBackend.dbl(dict[key]) else { return "N/D" }
            return String(format: "%.6g", locale: Locale(identifier: "en_US_POSIX"), v)
        }
        let dmin = n("dyn_minimum", diag)
        let dmed = n("dyn_median", diag)
        let dmax = n("dyn_maximum", diag)
        let lufs = loud["input_i"].map { "\($0)" } ?? "N/D"
        let lra = loud["input_lra"].map { "\($0)" } ?? "N/D"
        let tp = loud["input_tp"].map { "\($0)" } ?? "N/D"
        return """
        Duración: \(String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), duration)) s | \(sr) Hz | \(channels) ch
        LUFS-I: \(lufs) | LRA: \(lra) LU
        True Peak: \(tp) dBTP
        RMS: \(String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), rms)) dBFS | Peak: \(String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), peak)) dBFS
        Crest: \(String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), crest)) dB | DC: \(String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), dc))
        Espectro: sub=\(fmt(sp["sub_20_60"])), graves=\(fmt(sp["bass_60_150"])), graves-medios=\(fmt(sp["lowmid_150_350"])), medios=\(fmt(sp["mid_350_2k"])), presencia=\(fmt(sp["presence_2k_5k"])), agudos=\(fmt(sp["high_5k_8k"])), aire=\(fmt(sp["air_8k_16k"]))
        Muestras cercanas a escala completa (>= 0.999): \(clips) (\(String(format: "%.5f", locale: Locale(identifier: "en_US_POSIX"), ratio * 100))%)
        Estéreo: correlación L/R=\(n("lr_correlation", stereo)) | diferencia RMS L-R=\(n("left_right_rms_difference_db", stereo)) dB | Side/Mid=\(n("side_to_mid_db", stereo)) dB
        Regiones por debajo de -55 dBFS (>=0.5 s): \(quiet) | RMS 3 s min/mediana/max=\(dmin)/\(dmed)/\(dmax) dBFS | cambios bruscos (>=6 dB/3 s): \(trans)
        """
    }

    private static func fmt(_ v: Double?) -> String {
        String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), v ?? 0)
    }
}
