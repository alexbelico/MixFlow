import Foundation

final class CancelFlag {
    let pointer: UnsafeMutablePointer<Int32>
    init() {
        pointer = .allocate(capacity: 1)
        pointer.initialize(to: 0)
    }
    func cancel() { pointer.pointee = 1 }
    var isCancelled: Bool { pointer.pointee != 0 }
    deinit {
        pointer.deinitialize(count: 1)
        pointer.deallocate()
    }
}

enum MixFlowError: Error, LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let text): return text }
    }
}

enum FFmpegBridge {
    struct Probe {
        var sampleRate: Int
        var channels: Int
        var duration: Double
        var bits: Int
        var codec: String
    }

    static func probe(path: String) throws -> Probe {
        var info = MFXProbeInfo()
        try withError { err, n in mfx_probe(path, &info, err, n) }
        let codec = withUnsafeBytes(of: &info.codec) { raw -> String in
            let chars = raw.bindMemory(to: CChar.self)
            guard let base = chars.baseAddress else { return "" }
            return String(cString: base)
        }
        return Probe(sampleRate: Int(info.sample_rate), channels: Int(info.channels),
                     duration: info.duration, bits: Int(info.bits_per_sample), codec: codec)
    }

    static func loudnormJSON(path: String, filter: String, progress: ((Double) -> Void)? = nil, cancel: CancelFlag? = nil) throws -> String {
        let box = ProgressBox(progress)
        let ptr = Unmanaged.passUnretained(box).toOpaque()
        var bytes = [CChar](repeating: 0, count: 16384)
        try withError { err, n in
            mfx_loudnorm_json(path, filter, &bytes, Int32(bytes.count),
                              progress == nil ? nil : progressTrampoline,
                              progress == nil ? nil : ptr,
                              cancel?.pointer, err, n)
        }
        return String(cString: bytes)
    }

    static func renderWav(input: String, output: String, filters: String?, sampleRate: Int,
                          progress: ((Double) -> Void)? = nil, cancel: CancelFlag? = nil) throws {
        let box = ProgressBox(progress)
        let ptr = Unmanaged.passUnretained(box).toOpaque()
        try withError { err, n in
            mfx_render_wav(input, output, filters, Int32(sampleRate),
                           progress == nil ? nil : progressTrampoline,
                           progress == nil ? nil : ptr,
                           cancel?.pointer, err, n)
        }
    }

    static func decode(path: String, start: Double = 0, duration: Double = 0,
                       sampleRate: Int = 0, channels: Int = 0,
                       progress: ((Double) -> Void)? = nil, cancel: CancelFlag? = nil,
                       onChunk: @escaping (UnsafePointer<Float>, Int, Int, Int) -> Int) throws {
        let pcm = PCMBox(onChunk)
        let prog = ProgressBox(progress)
        let pcmPtr = Unmanaged.passUnretained(pcm).toOpaque()
        let progPtr = Unmanaged.passUnretained(prog).toOpaque()
        try withError { err, n in
            mfx_decode_f32(path, start, duration, Int32(sampleRate), Int32(channels),
                           pcmTrampoline, pcmPtr,
                           progress == nil ? nil : progressTrampoline,
                           progress == nil ? nil : progPtr,
                           cancel?.pointer, err, n)
        }
    }

    static func envelope(path: String, bins: Int) throws -> [Float] {
        var env = [Float](repeating: 0, count: bins)
        try withError { err, n in mfx_waveform_envelope(path, Int32(bins), &env, err, n) }
        return env
    }

    static func rmsDb(path: String, maxSeconds: Double = 40, sampleRate: Int = 8000) throws -> Double {
        var db = 0.0
        try withError { err, n in mfx_rms_db(path, maxSeconds, Int32(sampleRate), &db, err, n) }
        return db
    }

    private static var errStorage = [CChar](repeating: 0, count: 4096)

    private static func withError(_ body: (UnsafeMutablePointer<CChar>, Int32) -> Int32) throws {
        try errStorage.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            base.pointee = 0
            let code = body(base, Int32(buf.count))
            if code != 0 {
                let text = String(cString: base)
                throw MixFlowError.message(text.isEmpty ? "FFmpeg falló." : text)
            }
        }
    }
}

private final class ProgressBox {
    let handler: ((Double) -> Void)?
    init(_ handler: ((Double) -> Void)?) { self.handler = handler }
}

private final class PCMBox {
    let handler: (UnsafePointer<Float>, Int, Int, Int) -> Int
    init(_ handler: @escaping (UnsafePointer<Float>, Int, Int, Int) -> Int) { self.handler = handler }
}

private let progressTrampoline: @convention(c) (Double, UnsafeMutableRawPointer?) -> Void = { fraction, ctx in
    guard let ctx else { return }
    Unmanaged<ProgressBox>.fromOpaque(ctx).takeUnretainedValue().handler?(fraction)
}

private let pcmTrampoline: @convention(c) (UnsafePointer<Float>?, Int32, Int32, Int32, UnsafeMutableRawPointer?) -> Int32 = { samples, frames, channels, rate, ctx in
    guard let samples, let ctx else { return 1 }
    let box = Unmanaged<PCMBox>.fromOpaque(ctx).takeUnretainedValue()
    return Int32(box.handler(samples, Int(frames), Int(channels), Int(rate)))
}
