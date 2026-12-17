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

    func testCategoryPickerReferenceIsNotAPlaybackInput() {
        var tracks = [
            StemLogic.StemSource(id: "v1", name: "voz versos.wav", category: .leadVerse, reference: false),
            StemLogic.StemSource(id: "v2", name: "voz versos 2.wav", category: .leadVerse, reference: false),
            StemLogic.StemSource(id: "b1", name: "backs.wav", category: .backs, reference: false),
            StemLogic.StemSource(id: "b2", name: "backs 2.wav", category: .backs, reference: false),
            StemLogic.StemSource(id: "beat", name: "beat.wav", category: .beat, reference: false),
            StemLogic.StemSource(id: "ref", name: "guia.wav", category: .leadVerse, reference: false),
        ]
        tracks[5].category = .reference
        tracks[5].reference = true
        let planned = StemLogic.plan(tracks)
        XCTAssertEqual(planned.first { $0.id == "ref" }?.included, false)
        XCTAssertEqual(planned.filter(\.included).map(\.id), ["v1", "v2", "b1", "b2", "beat"])
        XCTAssertNotEqual(StemLogic.uniqueStemFileName(token: "a", original: "voz.wav"),
                          StemLogic.uniqueStemFileName(token: "b", original: "voz.wav"))
        let desk = StemLogic.deskPlaybackChain(["highpass=f=28:p=2"])
        XCTAssertEqual(desk.last, StemLogic.safetyLimiter)
        XCTAssertFalse(desk.contains { $0.contains("loudnorm") || $0.contains("aresample=176400") })
    }

    func testRenderPlanExcludesReferenceAndAppliesEdits() {
        let heavy = StemLogic.Measure(sub: 0.13, lowmid: 0.27, presence: 0.26, high: 0.17, lra: 15, crestDB: 20, rmsDB: -20)
        let vocal = StemLogic.StemSource(id: "v", name: "voz principal.wav", category: .leadVerse, reference: false,
                                         offsetSeconds: 0.04, measure: heavy)
        let backs = StemLogic.StemSource(id: "b", name: "backs.wav", category: .backs, reference: false, measure: heavy)
        var beat = StemLogic.StemSource(id: "beat", name: "beat.wav", category: .beat, reference: false,
                                        measure: StemLogic.Measure(rmsDB: -12))
        let guide = StemLogic.StemSource(id: "ref", name: "guia mezcla.wav", category: .leadVerse, reference: true,
                                         measure: StemLogic.Measure(sub: 0.4, lowmid: 0.4, presence: 0.4, high: 0.4, lra: 18, crestDB: 20, rmsDB: -6))
        let planned = StemLogic.plan([vocal, backs, beat, guide])
        XCTAssertEqual(planned.filter(\.included).map(\.name), ["voz principal.wav", "backs.wav", "beat.wav"])
        XCTAssertEqual(planned.first { $0.id == "ref" }?.included, false)
        XCTAssertEqual(planned.first { $0.id == "ref" }?.summary, "referencia, no se mezcla")
        XCTAssertFalse(planned.first { $0.id == "ref" }?.filters.contains { $0.contains("highpass") || $0.contains("acompressor") } ?? true)
        let vocalFilters = planned.first { $0.id == "v" }?.filters ?? []
        XCTAssertTrue(vocalFilters.contains("adelay=40:all=1"))
        XCTAssertTrue(vocalFilters.contains("highpass=f=80"))
        XCTAssertTrue(vocalFilters.contains("equalizer=f=300:t=q:w=1.2:g=-1.5"))
        XCTAssertTrue(vocalFilters.contains("deesser=i=0.55:m=0.5:f=0.55:s=o"))
        XCTAssertTrue(vocalFilters.contains("acompressor=threshold=-18dB:ratio=2.50:attack=20:release=180:makeup=1"))
        XCTAssertEqual(planned.first { $0.id == "v" }?.summary,
                       "adelay=40:all=1, HPF 80 Hz, -1.5 dB en 300 Hz, -1.2 dB en 3.5 kHz, de-esser, compresión 2.50:1")
        XCTAssertEqual(planned.first { $0.id == "beat" }?.filters, ["volume=0.50118723"])
        XCTAssertEqual(planned.first { $0.id == "beat" }?.summary, "solo volumen 0.50118723")

        beat.edit.mute = true
        var mutedVocal = vocal
        mutedVocal.edit.mute = true
        let allMuted = StemLogic.plan([mutedVocal, StemLogic.StemSource(id: "b", name: "backs.wav", category: .backs, reference: false, edit: StemLogic.Edit(mute: true)), beat, guide])
        XCTAssertTrue(allMuted.allSatisfy { !$0.included })
        XCTAssertEqual(allMuted.filter { $0.id != "ref" }.map(\.filters), [["volume=0"], ["volume=0"], ["volume=0"]])

        var soloBeat = beat
        soloBeat.edit.mute = false
        soloBeat.edit.solo = true
        let isolated = StemLogic.plan([vocal, backs, soloBeat, guide])
        XCTAssertEqual(isolated.filter(\.included).map(\.id), ["beat"])
        XCTAssertEqual(isolated.first { $0.id == "v" }?.filters, ["volume=0"])

        let phrase = StemLogic.interpret(raw: "bajale al beat", tracks: [("beat.wav", .beat), ("voz principal.wav", .leadVerse)],
                                         last: nil, current: StemLogic.Edit())
        XCTAssertEqual(phrase?.edit.gain ?? 99, -1.5, accuracy: 0.0001)
        var phrased = StemLogic.StemSource(id: "beat", name: "beat.wav", category: .beat, reference: false,
                                           measure: StemLogic.Measure(rmsDB: -20))
        phrased.edit = phrase!.edit
        let afterPhrase = StemLogic.plan([phrased, vocal])
        let expectedVolume = "volume=\(MixLogic.fixed(pow(10, -1.5 / 20), 8))"
        XCTAssertTrue(afterPhrase.first { $0.id == "beat" }?.filters.contains(expectedVolume) ?? false)
        let bright = StemLogic.interpret(raw: "más brillo en los adlibs", tracks: [("adlibs.wav", .adlibs)], last: nil, current: StemLogic.Edit())
        var adlib = StemLogic.StemSource(id: "a", name: "adlibs.wav", category: .adlibs, reference: false)
        adlib.edit = bright!.edit
        let brightPlan = StemLogic.plan([adlib])
        XCTAssertEqual(brightPlan.first?.filters, ["equalizer=f=3500:t=q:w=1:g=0.70"])
        XCTAssertEqual(brightPlan.first?.summary, "brillo 0.70 dB")
        let processed = StemLogic.auditionFilters(vocal, processed: true)
        let original = StemLogic.auditionFilters(vocal, processed: false)
        XCTAssertEqual(original, ["adelay=40:all=1"])
        XCTAssertTrue(processed.contains("highpass=f=80"))
        XCTAssertTrue(processed.contains("acompressor=threshold=-18dB:ratio=2.50:attack=20:release=180:makeup=1"))
        XCTAssertEqual(StemLogic.auditionFilters(guide, processed: true), [])

        var preview = StemLogic.PreviewPair()
        preview.commit(path: "PREVIEW_01.wav", acceptingFirst: true)
        XCTAssertEqual(preview.firstAccepted, "PREVIEW_01.wav")
        XCTAssertEqual(preview.latest, "PREVIEW_01.wav")
        XCTAssertTrue(preview.sameFile)
        preview.commit(path: "ADJ_bajale.wav", acceptingFirst: false)
        XCTAssertEqual(preview.firstAccepted, "PREVIEW_01.wav")
        XCTAssertEqual(preview.latest, "ADJ_bajale.wav")
        XCTAssertFalse(preview.sameFile)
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
