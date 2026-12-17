import XCTest
@testable import MixFlowCore

final class StemLogicTests: XCTestCase {

    func testClassifyPCWords() {
        XCTAssertEqual(StemLogic.classify(fileName: "Main_Vocal.wav"), .leadVerse)
        XCTAssertEqual(StemLogic.classify(fileName: "voz-principal.wav"), .leadVerse)
        XCTAssertEqual(StemLogic.classify(fileName: "Voz principal Coros.wav"), .leadChorus)
        XCTAssertEqual(StemLogic.classify(fileName: "segunda voz.wav"), .leadVerse)
        XCTAssertEqual(StemLogic.classify(fileName: "segunda_voz_coros.wav"), .leadChorus)
        XCTAssertEqual(StemLogic.classify(fileName: "backs.wav"), .backs)
        XCTAssertEqual(StemLogic.classify(fileName: "remarques.wav"), .backs)
        XCTAssertEqual(StemLogic.classify(fileName: "adlibs.wav"), .adlibs)
        XCTAssertEqual(StemLogic.classify(fileName: "Beat Instrumental.wav"), .beat)
        XCTAssertEqual(StemLogic.classify(fileName: "efectos_sfx.wav"), .efectos)
        XCTAssertEqual(StemLogic.classify(fileName: "alignment_ref.wav"), .reference)
        XCTAssertNil(StemLogic.classify(fileName: "take07.wav"))
    }

    func testCleanVocalGetsNoCorrectiveFilters() {
        let filters = StemLogic.correctiveFilters(category: .leadVerse, measure: StemLogic.Measure(
            sub: 0.02, lowmid: 0.10, presence: 0.12, high: 0.04, lra: 4, crestDB: 8, rmsDB: -18))
        XCTAssertEqual(filters, [])
    }

    func testMeasuredExcessPicksTheFilterThatCutsIt() {
        let heavy = StemLogic.correctiveFilters(category: .leadVerse, measure: StemLogic.Measure(
            sub: 0.13, lowmid: 0.27, presence: 0.26, high: 0.17, lra: 15, crestDB: 20, rmsDB: -16))
        XCTAssertEqual(heavy, [
            "highpass=f=80",
            "equalizer=f=300:t=q:w=1.2:g=-1.5",
            "equalizer=f=3500:t=q:w=1.1:g=-1.2",
            "deesser=i=0.55:m=0.5:f=0.55:s=o",
            "acompressor=threshold=-18dB:ratio=2.50:attack=20:release=180:makeup=1",
        ])
        let mild = StemLogic.correctiveFilters(category: .adlibs, measure: StemLogic.Measure(
            sub: 0.07, lowmid: 0.21, presence: 0.19, high: 0.11, lra: 9, crestDB: 11, rmsDB: -20))
        XCTAssertEqual(mild, [
            "highpass=f=60",
            "equalizer=f=300:t=q:w=1.2:g=-0.8",
            "equalizer=f=3500:t=q:w=1.1:g=-0.6",
            "deesser=i=0.35:m=0.5:f=0.55:s=o",
            "acompressor=threshold=-18dB:ratio=1.30:attack=20:release=180:makeup=1",
        ])
        XCTAssertEqual(StemLogic.compressorRatio(lra: 15, crestDB: 20) ?? -1, 2.5, accuracy: 0.0001)
        XCTAssertEqual(StemLogic.compressorRatio(lra: 9, crestDB: 11) ?? -1, 1.3, accuracy: 0.0001)
        XCTAssertNil(StemLogic.compressorRatio(lra: 4, crestDB: 8))
    }

    func testBeatAndEfectosSkipEQAndCompression() {
        let hot = StemLogic.Measure(sub: 0.40, lowmid: 0.40, presence: 0.40, high: 0.40, lra: 18, crestDB: 20, rmsDB: -12)
        XCTAssertEqual(StemLogic.correctiveFilters(category: .beat, measure: hot), [])
        XCTAssertEqual(StemLogic.correctiveFilters(category: .efectos, measure: hot), [])
        XCTAssertEqual(StemLogic.beatAttenuationDB(beatRMS: -12, vocalMedian: -18), 6, accuracy: 0.0001)
        XCTAssertEqual(StemLogic.beatAttenuationDB(beatRMS: -20, vocalMedian: -18), 0, accuracy: 0.0001)
        let chain = StemLogic.stemFilters(category: .beat, measure: hot, edit: StemLogic.Edit(), offsetSeconds: 0,
                                          vocalMedian: -18, silent: false)
        XCTAssertEqual(chain, ["volume=0.50118723"])
        XCTAssertFalse(chain.contains { $0.contains("equalizer") || $0.contains("acompressor") || $0.contains("highpass") || $0.contains("deesser") })
        XCTAssertEqual(StemLogic.stemFilters(category: .efectos, measure: hot, edit: StemLogic.Edit(gain: -3),
                                             offsetSeconds: 0, vocalMedian: nil, silent: false),
                       ["volume=0.70794578"])
    }

    func testAlignmentOffsetAndLowScore() {
        let (lateOffset, lateScore) = StemLogic.estimateAlignment(reference: coded(shiftFrames: 0), source: coded(shiftFrames: 2))
        XCTAssertEqual(lateOffset, -0.04, accuracy: 0.0001)
        XCTAssertGreaterThan(lateScore, 0.90)
        let (earlyOffset, earlyScore) = StemLogic.estimateAlignment(reference: coded(shiftFrames: 0), source: coded(shiftFrames: -2))
        XCTAssertEqual(earlyOffset, 0.04, accuracy: 0.0001)
        XCTAssertGreaterThan(earlyScore, 0.90)
        XCTAssertEqual(StemLogic.alignmentFilters(offsetSeconds: earlyOffset), ["adelay=40:all=1"])
        XCTAssertEqual(StemLogic.alignmentFilters(offsetSeconds: lateOffset), ["atrim=start=0.0400", "asetpts=PTS-STARTPTS"])
        XCTAssertFalse(StemLogic.needsManual(score: lateScore))
        XCTAssertTrue(StemLogic.needsManual(score: 0.199))
        XCTAssertFalse(StemLogic.needsManual(score: 0.20))
        let silent = StemLogic.estimateAlignment(reference: [Float](repeating: 0, count: 2000), source: coded(shiftFrames: 0))
        XCTAssertEqual(silent.offset, 0, accuracy: 0.0001)
        XCTAssertEqual(silent.score, 0, accuracy: 0.0001)
        XCTAssertTrue(StemLogic.needsManual(score: silent.score))
        XCTAssertEqual(StemLogic.estimateAlignment(reference: [Float](repeating: 0.2, count: 400), source: [Float](repeating: 0.2, count: 400)).offset, 0)
    }

    func testStemPhrases() {
        let tracks: [(name: String, category: StemLogic.Category)] = [
            ("beat.wav", .beat),
            ("voz principal.wav", .leadVerse),
            ("coros.wav", .leadChorus),
            ("adlibs.wav", .adlibs),
        ]
        let beat = StemLogic.interpret(raw: "bajale al beat", tracks: tracks, last: nil, current: StemLogic.Edit())
        XCTAssertEqual(beat?.category, .beat)
        XCTAssertEqual(beat?.edit.gain ?? 99, -1.5, accuracy: 0.0001)
        let voice = StemLogic.interpret(raw: "súbele a la voz", tracks: tracks, last: nil, current: StemLogic.Edit())
        XCTAssertEqual(voice?.category, .leadVerse)
        XCTAssertEqual(voice?.edit.gain ?? 99, 1.5, accuracy: 0.0001)
        let bright = StemLogic.interpret(raw: "más brillo en los adlibs", tracks: tracks, last: nil, current: StemLogic.Edit())
        XCTAssertEqual(bright?.category, .adlibs)
        XCTAssertEqual(bright?.edit.bright ?? 99, 0.7, accuracy: 0.0001)
        XCTAssertEqual(bright?.edit.gain ?? 99, 0, accuracy: 0.0001)
        let body = StemLogic.interpret(raw: "más cuerpo en los coros", tracks: tracks, last: nil, current: StemLogic.Edit())
        XCTAssertEqual(body?.category, .leadChorus)
        XCTAssertEqual(body?.edit.body ?? 99, 0.7, accuracy: 0.0001)
        let strong = StemLogic.interpret(raw: "súbele mucho a la voz", tracks: tracks, last: nil, current: StemLogic.Edit())
        XCTAssertEqual(strong?.edit.gain ?? 99, 2.5, accuracy: 0.0001)
        let filters = StemLogic.userFilters(category: .adlibs, edit: bright!.edit, silent: false, autoCutDB: 0)
        XCTAssertEqual(filters, ["equalizer=f=3500:t=q:w=1:g=0.70"])
    }

    /// Irregular 20 ms amplitudes. `shiftFrames` > 0 makes the source late.
    private func coded(shiftFrames: Int) -> [Float] {
        let code: [Float] = [0.1, 0.9, 0.2, 0.8, 0.15, 0.95, 0.3, 0.7, 0.05, 0.85,
                             0.4, 0.6, 0.25, 0.75, 0.12, 0.92, 0.35, 0.65, 0.18, 0.88,
                             0.45, 0.55, 0.22, 0.78, 0.08, 0.98, 0.33, 0.67, 0.14, 0.86,
                             0.41, 0.59, 0.27, 0.73, 0.11, 0.91, 0.38, 0.62, 0.19, 0.81,
                             0.48, 0.52, 0.21, 0.79, 0.16, 0.84, 0.36, 0.64, 0.13, 0.87]
        var samples = [Float](repeating: 0.05, count: 2000)
        for frame in 0..<50 {
            let src = frame - shiftFrames
            let amp: Float = (src >= 0 && src < 50) ? code[src] : 0.05
            for k in 0..<40 { samples[frame * 40 + k] = amp }
        }
        return samples
    }

}
