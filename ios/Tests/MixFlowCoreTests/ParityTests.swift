import XCTest
@testable import MixFlowCore

/// Strings captured from MixFlowAssistant.py on the same inputs. The iOS builders must match.
final class ParityTests: XCTestCase {

    func testParserMatchesPython() {
        let cases: [(String, [String])] = [
            ("bájale al beat", ["MIXSEL:beat:down:0.20"]),
            ("súbele el volumen a los adlibs", ["MIXSEL:adlibs:up:0.16"]),
            ("las voces están muy bajas", ["MIXSEL:vocal:up:0.12"]),
            ("brillo a las voces y subirle poquito al beat", ["MIXSEL:presence:up:0.10", "MIXSEL:beat:up:0.10"]),
            ("subirle poquito al beat", ["MIXSEL:beat:up:0.10"]),
            ("subirle un poco al beat", ["MIXSEL:beat:up:0.15"]),
            ("bajale mucho al beat", ["MIXSEL:beat:down:0.30"]),
            ("mas punch en los graves, menos harsh en los altos", ["MIXSEL:body:up:0.14", "MIXSEL:presence:down:0.12"]),
            ("se escucha mucho noise", ["MIXSEL:noise:down:0.10"]),
            ("la voz se escucha boxed", ["MIXSEL:boxed:down:0.12"]),
            ("bájale a la voz", ["MIXSEL:vocal:down:0.12"]),
            ("más punch en los graves", ["MIXSEL:body:up:0.14"]),
            ("menos harsh en los altos", ["MIXSEL:presence:down:0.12"]),
            ("súbele un poquitito a la voz principal", ["MIXSEL:vocal:up:0.06"]),
            ("dale más presencia a los adlibs", ["MIXSEL:adlibs:up:0.16"]),
            ("todo el tema en general se escucha saturado", ["acompressor=threshold=-20dB:ratio=1.35:attack=15:release=180:makeup=1"]),
            ("la voz principal se escucha saturada", ["acompressor=threshold=-20dB:ratio=1.35:attack=15:release=180:makeup=1"]),
            ("súbele a los remarques", ["MIXSEL:backs:up:0.16"]),
            ("súbele a la main vocal", ["MIXSEL:vocal:up:0.12"]),
            ("le falta brillo a la voz principal", ["MIXSEL:presence:up:0.10"]),
            ("bájale volumen al beat un poquito", ["MIXSEL:beat:down:0.10"]),
            ("bájale el bass al beat", ["MIXSEL:beat:down:0.20"]),
            ("dale más presencia a las segundas voces", ["MIXSEL:backs:up:0.16"]),
            ("más cuerpo", ["MIXSEL:body:up:0.12"]),
            ("más aire", ["MIXSEL:presence:up:0.10"]),
            ("compresión", ["acompressor=threshold=-18dB:ratio=2.2:attack=20:release=180:makeup=1"]),
            ("menos compresión", ["acompressor=threshold=-18dB:ratio=1.15:attack=25:release=220:makeup=1"]),
            ("backs mas fuerte que la voz", ["MIXSEL:backs:down:0.16", "MIXSEL:vocal:up:0.10"]),
            ("abrir los altos", ["MIXSEL:presence:up:0.10"]),
            ("la voz se escucha opaca", ["MIXSEL:presence:up:0.10"]),
            ("poquito de brillo", ["MIXSEL:presence:up:0.05"]),
        ]
        for (phrase, expected) in cases {
            XCTAssertEqual(MixLogic.parseMezclaFeedback(phrase), expected, phrase)
        }
    }

    func testExplainSummaryAndAmbiguity() {
        let beat = MixLogic.explain("bájale al beat")
        XCTAssertFalse(beat.ambiguous)
        XCTAssertEqual(beat.summary, "• bajar beat (fuerza 0.20)")
        let unknown = MixLogic.explain("hola")
        XCTAssertTrue(unknown.ambiguous)
        XCTAssertEqual(unknown.actions, [])
        let partial = MixLogic.explain("bájale al beat y hola")
        XCTAssertEqual(partial.actions, ["MIXSEL:beat:down:0.20"])
        XCTAssertTrue(partial.ambiguous)
    }

    func testAdaptiveFiltersMatchPython() {
        let heavy = MixLogic.Snapshot(
            inputLRA: 9.5, crestDB: 15, dcOffset: 0.002,
            spectrum: ["bass_60_150": 0.34, "lowmid_150_350": 0.30, "presence_2k_5k": 0.12, "air_8k_16k": 0.04])
        XCTAssertEqual(MixLogic.adaptiveMixFilters(heavy), [
            "highpass=f=28:p=2",
            "equalizer=f=95:t=q:w=1:g=-0.9",
            "equalizer=f=240:t=q:w=1:g=-0.6",
            "equalizer=f=2800:t=q:w=1:g=0.4",
            "equalizer=f=10000:t=q:w=0.9:g=0.3",
            "acompressor=threshold=-18dB:ratio=1.35:attack=20:release=180:makeup=1",
            "dcshift=shift=-0.002000",
        ])
        let balanced = MixLogic.Snapshot(
            inputLRA: 4, crestDB: 8, dcOffset: 0.0001,
            spectrum: ["bass_60_150": 0.20, "lowmid_150_350": 0.20, "presence_2k_5k": 0.20, "air_8k_16k": 0.10])
        XCTAssertEqual(MixLogic.adaptiveMixFilters(balanced), ["highpass=f=28:p=2"])
        let mid = MixLogic.Snapshot(
            inputLRA: 9, crestDB: 12, dcOffset: -0.02,
            spectrum: ["bass_60_150": 0.27, "lowmid_150_350": 0.25, "presence_2k_5k": 0.30, "air_8k_16k": 0.20])
        XCTAssertEqual(MixLogic.adaptiveMixFilters(mid), [
            "highpass=f=28:p=2",
            "equalizer=f=95:t=q:w=1:g=-0.45",
            "equalizer=f=240:t=q:w=1:g=-0.3",
            "equalizer=f=3000:t=q:w=1:g=-0.4",
            "equalizer=f=10000:t=q:w=0.9:g=-0.25",
            "acompressor=threshold=-18dB:ratio=1.2:attack=25:release=220:makeup=1",
            "dcshift=shift=0.020000",
        ])
        let empty = MixLogic.Snapshot()
        XCTAssertEqual(MixLogic.adaptiveMixFilters(empty), [
            "highpass=f=28:p=2",
            "equalizer=f=2800:t=q:w=1:g=0.4",
            "equalizer=f=10000:t=q:w=0.9:g=0.3",
        ])
    }

    func testLoudnessChainMatchesPython() {
        XCTAssertEqual(
            MixLogic.loudnessFilterChain(gainDB: 11.64, duration: 120, limitDBFS: -1.30, heavy: false),
            "volume=3.8194427084,aresample=176400,alimiter=limit=0.8609937522:attack=1:release=140:level=false,afade=t=in:st=0:d=0.003,afade=t=out:st=119.9820:d=0.018,aresample=44100")
        XCTAssertEqual(
            MixLogic.loudnessFilterChain(gainDB: 3, duration: 1, limitDBFS: -1.35, heavy: true),
            "volume=1.4125375446,aresample=176400,alimiter=limit=0.8560517117:attack=1:release=200:level=false,afade=t=in:st=0:d=0.003,afade=t=out:st=0.9650:d=0.035,aresample=44100")
        XCTAssertEqual(
            MixLogic.loudnessFilterChain(gainDB: -2.5, duration: 10.5, limitDBFS: -1.32, heavy: true),
            "volume=0.7498942093,aresample=176400,alimiter=limit=0.8590135215:attack=1:release=200:level=false,afade=t=in:st=0:d=0.003,afade=t=out:st=10.4650:d=0.035,aresample=44100")
        XCTAssertEqual(
            MixLogic.loudnessFilterChain(gainDB: 0, duration: 0, limitDBFS: -1.30, heavy: false),
            "volume=1.0000000000,aresample=176400,alimiter=limit=0.8609937522:attack=1:release=140:level=false,afade=t=in:st=0:d=0.003,aresample=44100")
        XCTAssertEqual(
            MixLogic.loudnessFilterChain(gainDB: 0.123456789, duration: 30, limitDBFS: -1.40, heavy: false),
            "volume=1.0143149800,aresample=176400,alimiter=limit=0.8511380382:attack=1:release=140:level=false,afade=t=in:st=0:d=0.003,afade=t=out:st=29.9820:d=0.018,aresample=44100")
        XCTAssertEqual(
            MixLogic.loudnessFilterChain(gainDB: 6, duration: 0.05, limitDBFS: -1.30, heavy: false),
            "volume=1.9952623150,aresample=176400,alimiter=limit=0.8609937522:attack=1:release=140:level=false,afade=t=in:st=0:d=0.003,aresample=44100")
    }

    func testSelectiveChainsMatchPython() {
        XCTAssertEqual(MixLogic.selectiveFilterChain("MIXSEL:vocal:up:0.12"),
                       "equalizer=f=1800:t=q:w=1.05:g=1.020,equalizer=f=3200:t=q:w=0.95:g=0.900,equalizer=f=95:t=q:w=0.85:g=-0.480,volume=0.96205522")
        XCTAssertEqual(MixLogic.selectiveFilterChain("MIXSEL:presence:down:0.12"),
                       "equalizer=f=2500:t=q:w=1.05:g=-1.020,equalizer=f=3800:t=q:w=0.95:g=-1.200,equalizer=f=95:t=q:w=0.85:g=0.300,volume=1.01671680")
        XCTAssertEqual(MixLogic.selectiveFilterChain("MIXSEL:beat:down:0.20"),
                       "equalizer=f=110:t=q:w=0.7:g=-2.000")
        XCTAssertEqual(MixLogic.selectiveFilterChain("MIXSEL:body:up:0.14"),
                       "equalizer=f=205:t=q:w=0.8:g=1.400")
        XCTAssertEqual(MixLogic.selectiveFilterChain("MIXSEL:adlibs:up:0.16"),
                       "equalizer=f=2500:t=q:w=1.05:g=1.360,equalizer=f=3800:t=q:w=0.95:g=1.600,equalizer=f=95:t=q:w=0.85:g=-0.640,volume=0.94972966")
        XCTAssertEqual(MixLogic.selectiveFilterChain("MIXSEL:backs:down:0.08"),
                       "equalizer=f=1800:t=q:w=1.05:g=-0.680,equalizer=f=3200:t=q:w=0.95:g=-0.600,equalizer=f=95:t=q:w=0.85:g=0.200,volume=1.01111371")
        XCTAssertEqual(MixLogic.selectiveFilterChain("MIXSEL:noise:down:0.10"),
                       "equalizer=f=10500:t=q:w=0.8:g=-1.000")
        XCTAssertEqual(MixLogic.selectiveFilterChain("MIXSEL:boxed:down:0.12"),
                       "equalizer=f=470:t=q:w=0.9:g=-1.200")
        XCTAssertEqual(MixLogic.selectiveFilterChain("MIXSEL:vocal:up:0.32"),
                       "equalizer=f=1800:t=q:w=1.05:g=2.550,equalizer=f=3200:t=q:w=0.95:g=2.250,equalizer=f=95:t=q:w=0.85:g=-1.200,volume=0.90782053")
        XCTAssertEqual(MixLogic.selectiveFilterChain("MIXSEL:vocal:down:0.12"),
                       "equalizer=f=1800:t=q:w=1.05:g=-1.020,equalizer=f=3200:t=q:w=0.95:g=-0.900,equalizer=f=95:t=q:w=0.85:g=0.300,volume=1.01671680")
        XCTAssertNil(MixLogic.selectiveFilterChain("NOTAFORM"))
    }

    func testRecommendAndCeiling() {
        XCTAssertEqual(MixLogic.recommend(nil).label, "Habitual")
        XCTAssertEqual(MixLogic.recommend(nil).target, -10)
        let hot = MixLogic.recommend(MixLogic.Snapshot(inputI: -6, inputTP: 0.2, inputLRA: 5, crestDB: 9))
        XCTAssertEqual(hot.target, -14)
        XCTAssertEqual(hot.label, "Light")
        let wide = MixLogic.recommend(MixLogic.Snapshot(inputI: -14, inputTP: -1.5, inputLRA: 13, crestDB: 12))
        XCTAssertEqual(wide.target, -12)
        XCTAssertEqual(wide.label, "Básico")
        let quiet = MixLogic.recommend(MixLogic.Snapshot(inputI: -22, inputTP: -3, inputLRA: 5, crestDB: 8))
        XCTAssertEqual(quiet.target, -10)
        XCTAssertEqual(quiet.label, "Habitual")
        let mid = MixLogic.recommend(MixLogic.Snapshot(inputI: -11, inputTP: -2, inputLRA: 6, crestDB: 11))
        XCTAssertEqual(mid.target, -12)
        XCTAssertEqual(MixLogic.estimateLinearCeiling(inputI: -17.6, inputTP: -6.9), -11.7, accuracy: 1e-9)
        XCTAssertEqual(MixLogic.suggestAttainableTarget(inputI: -17.6, inputTP: -6.9, wanted: -8).target, -12)
        XCTAssertEqual(MixLogic.suggestAttainableTarget(inputI: -12, inputTP: -2, wanted: -10).target, -10)
        XCTAssertEqual(MixLogic.suggestAttainableTarget(inputI: -5, inputTP: 0, wanted: -8).target, -8)
        XCTAssertEqual(MixLogic.pythonG(-10), "-10")
        XCTAssertEqual(MixLogic.pythonG(-11.5), "-11.5")
        XCTAssertEqual(MixLogic.signedFixed(11.64, 2), "+11.64")
        XCTAssertEqual(MixLogic.signedFixed(-0.15, 2), "-0.15")
        XCTAssertEqual(MixLogic.signedFixed(0, 2), "+0.00")
    }

    func testLoudnessSearchStopsOnTarget() throws {
        let backend = ScriptBackend(inputI: -17.6, inputTP: -6.9, inputLRA: 8, duration: 151,
                                    renders: [(-10, -1.2)])
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("mf-parity-ok.wav")
        let report = try MixLogic.applyLoudness(source: out, target: -10, output: out, backend: backend)
        XCTAssertEqual(report.status, "verified")
        XCTAssertEqual(report.iterations, 1)
        XCTAssertEqual(report.fixedGainDB, -10 - (-17.6), accuracy: 1e-9)
        XCTAssertEqual(backend.filters.count, 1)
        XCTAssertTrue(backend.filters[0]?.contains("aresample=44100") == true)
        XCTAssertTrue(backend.sampleRates == [44100])
    }

    func testLoudnessSearchBoostsWhenLimiterEatsLUFS() throws {
        let backend = ScriptBackend(inputI: -17.6, inputTP: -6.9, inputLRA: 4, duration: 120,
                                    renders: [(-10.6, -1.2), (-10.0, -1.1)])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mf-parity-boost-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = dir.appendingPathComponent("PREVIEW.wav")
        let report = try MixLogic.applyLoudness(source: out, target: -10, output: out, backend: backend)
        XCTAssertEqual(report.status, "verified")
        XCTAssertEqual(report.iterations, 2)
        let start = -10 - (-17.6)
        // abs err 0.6 > 0.4 → boost = 0.6 * 1.15, then heavy and limit floor -1.32
        XCTAssertEqual(report.fixedGainDB, start + 0.6 * 1.15, accuracy: 1e-9)
        XCTAssertEqual(report.limitDBFS, -1.32, accuracy: 1e-9)
        XCTAssertEqual(report.limiterProfile, "iterative_heavy")
        XCTAssertEqual(backend.filters.count, 2)
        let second = backend.filters[1] ?? ""
        XCTAssertTrue(second.contains("release=200"), second)
    }

    func testLoudnessPullsGainWhenTruePeakIsHot() throws {
        let backend = ScriptBackend(inputI: -17.6, inputTP: -6.9, inputLRA: 4, duration: 90,
                                    renders: [(-10.0, -0.5), (-10.0, -1.2)])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mf-parity-tp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = dir.appendingPathComponent("PREVIEW.wav")
        let report = try MixLogic.applyLoudness(source: out, target: -10, output: out, backend: backend)
        XCTAssertEqual(report.status, "verified")
        XCTAssertEqual(report.iterations, 2)
        XCTAssertEqual(report.fixedGainDB, (-10 - (-17.6)) - 0.15, accuracy: 1e-9)
        XCTAssertEqual(report.limitDBFS, -1.38, accuracy: 1e-9)
    }

    func testLoudnessRejectsWhenMeasurementNeverArrives() {
        let backend = ScriptBackend(inputI: -17.6, inputTP: -6.9, inputLRA: 4, duration: 10,
                                    renders: Array(repeating: (Double.nan, Double.nan), count: 8))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mf-parity-bad-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = dir.appendingPathComponent("PREVIEW.wav")
        XCTAssertThrowsError(try MixLogic.applyLoudness(source: out, target: -10, output: out, backend: backend)) { error in
            XCTAssertTrue(error.localizedDescription.hasPrefix("Loudness rechazado:"), error.localizedDescription)
        }
    }

    func testSinNormalizarCopies() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mf-parity-copy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let src = dir.appendingPathComponent("in.wav")
        let out = dir.appendingPathComponent("out.wav")
        try Data("wav".utf8).write(to: src)
        let backend = ScriptBackend(inputI: 0, inputTP: 0, inputLRA: 0, duration: 1, renders: [])
        let report = try MixLogic.applyLoudness(source: src, target: nil, output: out, backend: backend)
        XCTAssertEqual(report.status, "unchanged")
        XCTAssertEqual(try Data(contentsOf: out), Data("wav".utf8))
        XCTAssertTrue(backend.filters.isEmpty)
    }
}

private final class ScriptBackend: MixLogic.AudioBackend {
    let inputI: Double
    let inputTP: Double
    let inputLRA: Double
    let duration: Double
    let renders: [(Double, Double)]
    var filters: [String?] = []
    var sampleRates: [Int] = []
    private var measures = 0

    init(inputI: Double, inputTP: Double, inputLRA: Double, duration: Double, renders: [(Double, Double)]) {
        self.inputI = inputI
        self.inputTP = inputTP
        self.inputLRA = inputLRA
        self.duration = duration
        self.renders = renders
    }

    func probeDuration(_ url: URL) throws -> Double { duration }

    func measureLoudnorm(_ url: URL, targetI: Double) throws -> MixLogic.LoudnessReading {
        if measures == 0 {
            measures += 1
            return MixLogic.LoudnessReading(inputI: inputI, inputTP: inputTP, inputLRA: inputLRA)
        }
        let index = measures - 1
        measures += 1
        let pair = index < renders.count ? renders[index] : (Double.nan, Double.nan)
        return MixLogic.LoudnessReading(inputI: pair.0, inputTP: pair.1, inputLRA: inputLRA)
    }

    func render(input: URL, output: URL, filter: String?, sampleRate: Int, onFraction: ((Double) -> Void)?) throws {
        filters.append(filter)
        sampleRates.append(sampleRate)
        onFraction?(1)
        if FileManager.default.fileExists(atPath: output.path) {
            try FileManager.default.removeItem(at: output)
        }
        try Data([0]).write(to: output)
    }

    func verifyTail(_ url: URL) throws -> MixLogic.TailCheck {
        MixLogic.TailCheck(ok: true, peakDB: -20, rmsDB: -24, bodyRMSDB: -24, burst: false, hardClip: false, spike: false)
    }
}
