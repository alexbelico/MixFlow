import XCTest

final class MixLogicTests: XCTestCase {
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
            ("más cuerpo", ["MIXSEL:body:up:0.12"]),
            ("súbele brillo a la voz", ["MIXSEL:presence:up:0.10"]),
            ("la voz está opaca", ["MIXSEL:presence:up:0.10"]),
            ("menos harsh en los altos", ["MIXSEL:presence:down:0.12"]),
            ("compresión", ["acompressor=threshold=-18dB:ratio=2.2:attack=20:release=180:makeup=1"]),
            ("menos compresión", ["acompressor=threshold=-18dB:ratio=1.15:attack=25:release=220:makeup=1"]),
            ("está saturado", ["acompressor=threshold=-20dB:ratio=1.35:attack=15:release=180:makeup=1"]),
            ("backs mas fuerte que la voz", ["MIXSEL:backs:down:0.16", "MIXSEL:vocal:up:0.10"]),
            ("un poquito de aire", ["MIXSEL:presence:up:0.05"]),
            ("bájale poquito a los graves", ["MIXSEL:beat:down:0.10"]),
            ("dale aire", ["MIXSEL:presence:up:0.10"]),
            ("abrir los altos", ["MIXSEL:presence:up:0.10"]),
            ("la mezcla se escucha boxed y con ruido", ["MIXSEL:boxed:down:0.12", "MIXSEL:noise:down:0.10"]),
            ("más punch en graves y más brillo", ["MIXSEL:body:up:0.14", "MIXSEL:presence:up:0.10"]),
            ("voces muy bajas, beat muy fuerte", ["MIXSEL:vocal:up:0.12", "MIXSEL:beat:down:0.20"]),
            ("poquito brillo", ["MIXSEL:presence:up:0.05"]),
            ("demasiado brillante", ["MIXSEL:presence:down:0.15"]),
            ("falta cuerpo", ["MIXSEL:body:up:0.12"]),
            ("muy bajo el volumen de la voz", ["MIXSEL:vocal:up:0.12"]),
            ("", []),
            ("hola que tal", []),
        ]
        for item in cases {
            XCTAssertEqual(MixParser.parse(item.0), item.1, item.0)
        }
        XCTAssertEqual(MixParser.normalizeInstruction("  Súbele   MÁS   brillo  a  la   Voz  "), "subele mas brillo a la voz")
        let explained = MixParser.explain("hola que tal")
        XCTAssertTrue(explained.ambiguous)
        XCTAssertEqual(explained.summary, "(sin acciones)")
        let clear = MixParser.explain("bájale al beat")
        XCTAssertFalse(clear.ambiguous)
        XCTAssertEqual(clear.summary, "• bajar beat (fuerza 0.20)")
    }

    func testAdaptiveFiltersMatchPython() {
        let heavy = analysis(bass: 0.34, lowmid: 0.30, presence: 0.12, air: 0.04, lra: 9.5, crest: 15, dc: 0.002)
        XCTAssertEqual(MixLogic.adaptiveMixFilters(heavy), [
            "highpass=f=28:p=2",
            "equalizer=f=95:t=q:w=1:g=-0.9",
            "equalizer=f=240:t=q:w=1:g=-0.6",
            "equalizer=f=2800:t=q:w=1:g=0.4",
            "equalizer=f=10000:t=q:w=0.9:g=0.3",
            "acompressor=threshold=-18dB:ratio=1.35:attack=20:release=180:makeup=1",
            "dcshift=shift=-0.002000",
        ])
        let calm = analysis(bass: 0.20, lowmid: 0.20, presence: 0.20, air: 0.10, lra: 4, crest: 8, dc: 0.0001)
        XCTAssertEqual(MixLogic.adaptiveMixFilters(calm), ["highpass=f=28:p=2"])
        let edge = analysis(bass: 0.25, lowmid: 0.24, presence: 0.16, air: 0.07, lra: 8, crest: 14, dc: 0.001)
        XCTAssertEqual(MixLogic.adaptiveMixFilters(edge), ["highpass=f=28:p=2"])
        let mild = analysis(bass: 0.26, lowmid: 0.25, presence: 0.15, air: 0.06, lra: 8.1, crest: 14.1, dc: 0.0011)
        XCTAssertEqual(MixLogic.adaptiveMixFilters(mild), [
            "highpass=f=28:p=2",
            "equalizer=f=95:t=q:w=1:g=-0.45",
            "equalizer=f=240:t=q:w=1:g=-0.3",
            "equalizer=f=2800:t=q:w=1:g=0.4",
            "equalizer=f=10000:t=q:w=0.9:g=0.3",
            "acompressor=threshold=-18dB:ratio=1.35:attack=20:release=180:makeup=1",
            "dcshift=shift=-0.001100",
        ])
        let bright = analysis(bass: 0.31, lowmid: 0.29, presence: 0.28, air: 0.19, lra: 7.9, crest: 10.1, dc: -0.002)
        XCTAssertEqual(MixLogic.adaptiveMixFilters(bright).contains("equalizer=f=3000:t=q:w=1:g=-0.4"), true)
        XCTAssertEqual(MixLogic.adaptiveMixFilters(bright).contains("dcshift=shift=0.002000"), true)
        let clamped = analysis(bass: 0, lowmid: 0, presence: 0, air: 0, lra: 0, crest: 0, dc: 0.5)
        XCTAssertEqual(MixLogic.adaptiveMixFilters(clamped).last, "dcshift=shift=-0.100000")
    }

    func testLoudnessChainAndSelectiveMatchPython() {
        XCTAssertEqual(
            MixLogic.loudnessFilterChain(gainDb: 11.64, duration: 151, limitDbfs: -1.30, heavy: false),
            "volume=3.8194427084,aresample=176400,alimiter=limit=0.8609937522:attack=1:release=140:level=false,afade=t=in:st=0:d=0.003,afade=t=out:st=150.9820:d=0.018,aresample=44100")
        XCTAssertEqual(
            MixLogic.loudnessFilterChain(gainDb: -2.5, duration: 1, limitDbfs: -1.35, heavy: true),
            "volume=0.7498942093,aresample=176400,alimiter=limit=0.8560517117:attack=1:release=200:level=false,afade=t=in:st=0:d=0.003,afade=t=out:st=0.9650:d=0.035,aresample=44100")
        XCTAssertEqual(
            MixLogic.loudnessFilterChain(gainDb: 3.25, duration: 0.05, limitDbfs: -1.30, heavy: false),
            "volume=1.4537843856,aresample=176400,alimiter=limit=0.8609937522:attack=1:release=140:level=false,afade=t=in:st=0:d=0.003,aresample=44100")
        XCTAssertEqual(MixLogic.selectiveFilterChain("MIXSEL:beat:down:0.20"), "equalizer=f=110:t=q:w=0.7:g=-2.000")
        XCTAssertEqual(
            MixLogic.selectiveFilterChain("MIXSEL:vocal:up:0.12"),
            "equalizer=f=1800:t=q:w=1.05:g=1.020,equalizer=f=3200:t=q:w=0.95:g=0.900,equalizer=f=95:t=q:w=0.85:g=-0.480,volume=0.96205522")
        XCTAssertEqual(
            MixLogic.selectiveFilterChain("MIXSEL:presence:down:0.12"),
            "equalizer=f=2500:t=q:w=1.05:g=-1.020,equalizer=f=3800:t=q:w=0.95:g=-1.200,equalizer=f=95:t=q:w=0.85:g=0.300,volume=1.01671680")
        XCTAssertEqual(
            MixLogic.selectiveFilterChain("MIXSEL:adlibs:up:0.16"),
            "equalizer=f=2500:t=q:w=1.05:g=1.360,equalizer=f=3800:t=q:w=0.95:g=1.600,equalizer=f=95:t=q:w=0.85:g=-0.640,volume=0.94972966")
        XCTAssertEqual(MixLogic.selectiveFilterChain("MIXSEL:body:up:0.14"), "equalizer=f=205:t=q:w=0.8:g=1.400")
        XCTAssertEqual(MixLogic.selectiveFilterChain("MIXSEL:boxed:down:0.12"), "equalizer=f=470:t=q:w=0.9:g=-1.200")
        XCTAssertEqual(MixLogic.selectiveFilterChain("MIXSEL:noise:down:0.10"), "equalizer=f=10500:t=q:w=0.8:g=-1.000")
        XCTAssertNil(MixLogic.selectiveFilterChain("BOGUS"))
        XCTAssertEqual(MixLogic.analysisLoudnormFilter(), "loudnorm=I=-10:TP=-1:LRA=11:print_format=json")
        XCTAssertEqual(MixLogic.measureLoudnormFilter(target: -10), "loudnorm=I=-10.0:TP=-1:LRA=11:print_format=json")
        XCTAssertEqual(MixLogic.measureLoudnormFilter(target: -11.5), "loudnorm=I=-11.5:TP=-1:LRA=11:print_format=json")
    }

    func testRecommendationAndCeiling() {
        XCTAssertEqual(MixLogic.recommendLoudness(nil).label, "Habitual")
        let hot = analysis(bass: 0, lowmid: 0, presence: 0, air: 0, lra: 5, crest: 9, dc: 0, lufs: -6, tp: 0.2)
        XCTAssertEqual(MixLogic.recommendLoudness(hot).target, -14)
        let wide = analysis(bass: 0, lowmid: 0, presence: 0, air: 0, lra: 13, crest: 12, dc: 0, lufs: -14, tp: -1.5)
        XCTAssertEqual(MixLogic.recommendLoudness(wide).target, -12)
        let quiet = analysis(bass: 0, lowmid: 0, presence: 0, air: 0, lra: 5, crest: 8, dc: 0, lufs: -22, tp: -3)
        XCTAssertEqual(MixLogic.recommendLoudness(quiet).label, "Habitual")
        XCTAssertEqual(MixLogic.estimateLinearCeiling(inputI: -17.6, inputTP: -6.9), -11.7, accuracy: 1e-9)
        let suggested = MixLogic.suggestAttainableTarget(inputI: -17.6, inputTP: -6.9, wanted: -8)
        XCTAssertEqual(suggested.target, -12)
    }

    func testLoudnessSearchStopsInsideTolerance() {
        let search = LoudnessSearch(target: -10, inputI: -17.6, inputTP: -6.9, inputLRA: 8, duration: 151)
        let first = search.prepareAttempt()
        XCTAssertEqual(first?.gainDb ?? -999, 7.6, accuracy: 1e-9)
        XCTAssertTrue(first?.filter.contains("release=140") == true)
        XCTAssertTrue(search.observe(finalI: -10.2, finalTP: -1.2))
        XCTAssertTrue(search.finished)
        let report = try? search.makeReport()
        XCTAssertEqual(report?.status, Optional(LoudnessStatus.verified))
        XCTAssertEqual(report?.iterations ?? -1, 1)
    }

    func testWelchBandsMatchScipy() {
        let n = 50000
        var samples = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / 44100.0
            let x = 0.2 * sin(2 * .pi * 90 * t)
                + 0.15 * sin(2 * .pi * 250 * t)
                + 0.1 * sin(2 * .pi * 1000 * t)
                + 0.05 * sin(2 * .pi * 4000 * t)
                + 0.02 * sin(2 * .pi * 11000 * t)
            samples[i] = Float(x)
        }
        guard let welch = mfx_welch_new(44100) else {
            XCTFail("welch")
            return
        }
        defer { mfx_welch_free(welch) }
        samples.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            var offset = 0
            while offset < n {
                let chunk = min(4096, n - offset)
                mfx_welch_push_interleaved(welch, base.advanced(by: offset), Int32(chunk), 1)
                offset += chunk
            }
        }
        var bands = [Double](repeating: 0, count: 7)
        mfx_welch_finish(welch, &bands)
        let expected = [0.0, 0.5305039789, 0.2984084883, 0.1326259945, 0.0331564985, 0.0, 0.0053050398]
        for (got, want) in zip(bands, expected) {
            XCTAssertEqual(got, want, accuracy: 1e-6)
        }
    }

    private func analysis(bass: Double, lowmid: Double, presence: Double, air: Double, lra: Double, crest: Double, dc: Double, lufs: Double = -14, tp: Double = -1) -> MixAnalysis {
        MixAnalysis(
            sampleRate: 44100, channels: 2, duration: 10, codec: "pcm_s24le", bits: 24,
            loudness: ["input_i": lufs, "input_tp": tp, "input_lra": lra],
            rmsDbfs: -20, peakDbfs: -6, crestFactorDb: crest, dcOffset: dc,
            spectrum: ["bass_60_150": bass, "lowmid_150_350": lowmid, "presence_2k_5k": presence, "air_8k_16k": air],
            nearFullScaleCount: 0, nearFullScaleRatio: 0, stereo: nil, quietRegions: [], windowed: nil)
    }
}
