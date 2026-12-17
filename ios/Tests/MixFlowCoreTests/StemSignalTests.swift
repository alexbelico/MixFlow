import XCTest
@testable import MixFlowCore

/// Real ffmpeg renders of the filter strings StemLogic produces.
/// Skips when ffmpeg is not installed, so the iOS CI job can still run the rest.
final class StemSignalTests: XCTestCase {

    func testRecipeChangesBandsAndReferenceAddsNothing() throws {
        let ffmpeg = "/usr/bin/ffmpeg"
        guard FileManager.default.isExecutableFile(atPath: ffmpeg) else {
            throw XCTSkip("ffmpeg is not installed")
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mixflow-stem-probe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let vocal = dir.appendingPathComponent("vocal.wav")
        try run(ffmpeg, [
            "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "sine=frequency=300:sample_rate=44100:duration=12",
            "-f", "lavfi", "-i", "sine=frequency=3500:sample_rate=44100:duration=12",
            "-f", "lavfi", "-i", "sine=frequency=6800:sample_rate=44100:duration=12",
            "-f", "lavfi", "-i", "sine=frequency=180:sample_rate=44100:duration=12",
            "-filter_complex", "[0]volume=0.75[a];[1]volume=0.55[b];[2]volume=0.42[c];[3]volume=0.04[d];[a][b][c][d]amix=inputs=4:normalize=0,volume='if(lt(mod(t,4),0.7),1,0.015)':eval=frame",
            "-ac", "1", vocal.path,
        ])

        let full = try levels(ffmpeg, vocal, "anull")
        let mud = try levels(ffmpeg, vocal, "highpass=f=250,lowpass=f=380")
        let harsh = try levels(ffmpeg, vocal, "highpass=f=3000,lowpass=f=4200")
        let sib = try levels(ffmpeg, vocal, "highpass=f=6000,lowpass=f=8000")
        let sub = try levels(ffmpeg, vocal, "highpass=f=20,lowpass=f=60")
        let lraBefore = try lra(ffmpeg, vocal)
        let crest = full.peak - full.rms
        let shares = shares(sub: sub.rms, lowmid: mud.rms, presence: harsh.rms, high: sib.rms)
        let measure = StemLogic.Measure(sub: shares.sub, lowmid: shares.lowmid, presence: shares.presence,
                                        high: shares.high, lra: lraBefore, crestDB: crest, rmsDB: full.rms)
        let filters = StemLogic.correctiveFilters(category: .leadVerse, measure: measure)
        print(String(format: "PROBE before mud %.2f harsh %.2f sib %.2f fullPeak %.2f fullRMS %.2f crest %.2f LRA %.2f shares sub %.3f lowmid %.3f presence %.3f high %.3f",
                     mud.rms, harsh.rms, sib.rms, full.peak, full.rms, crest, lraBefore,
                     shares.sub, shares.lowmid, shares.presence, shares.high))
        print("PROBE filters \(filters.joined(separator: ","))")
        XCTAssertTrue(filters.contains { $0.hasPrefix("equalizer=f=300") })
        XCTAssertTrue(filters.contains { $0.hasPrefix("equalizer=f=3500") })
        XCTAssertTrue(filters.contains { $0.hasPrefix("deesser=") })
        XCTAssertTrue(filters.contains { $0.hasPrefix("acompressor=") })

        let processed = dir.appendingPathComponent("processed.wav")
        try run(ffmpeg, ["-y", "-hide_banner", "-loglevel", "error", "-i", vocal.path, "-af", filters.joined(separator: ","), processed.path])
        let mudAfter = try levels(ffmpeg, processed, "highpass=f=250,lowpass=f=380")
        let harshAfter = try levels(ffmpeg, processed, "highpass=f=3000,lowpass=f=4200")
        let sibAfter = try levels(ffmpeg, processed, "highpass=f=6000,lowpass=f=8000")
        let fullAfter = try levels(ffmpeg, processed, "anull")
        let lraAfter = try lra(ffmpeg, processed)
        let compOnly = filters.first { $0.hasPrefix("acompressor=") }!
        let loud = dir.appendingPathComponent("loud.wav")
        let loudComp = dir.appendingPathComponent("loudcomp.wav")
        try run(ffmpeg, ["-y", "-hide_banner", "-loglevel", "error", "-ss", "0.15", "-t", "0.4", "-i", vocal.path, loud.path])
        try run(ffmpeg, ["-y", "-hide_banner", "-loglevel", "error", "-ss", "0.15", "-t", "0.4", "-i", vocal.path, "-af", compOnly, loudComp.path])
        let loudBefore = try levels(ffmpeg, loud, "anull")
        let loudAfter = try levels(ffmpeg, loudComp, "anull")
        print(String(format: "PROBE after mud %.2f (%.2f dB) harsh %.2f (%.2f dB) sib %.2f (%.2f dB) peak %.2f crest %.2f LRA %.2f loudRMS %.2f compRMS %.2f (%.2f dB)",
                     mudAfter.rms, mudAfter.rms - mud.rms,
                     harshAfter.rms, harshAfter.rms - harsh.rms,
                     sibAfter.rms, sibAfter.rms - sib.rms,
                     fullAfter.peak, fullAfter.peak - fullAfter.rms, lraAfter,
                     loudBefore.rms, loudAfter.rms, loudAfter.rms - loudBefore.rms))
        XCTAssertLessThan(mudAfter.rms, mud.rms - 1.0)
        XCTAssertLessThan(harshAfter.rms, harsh.rms - 0.8)
        XCTAssertLessThan(sibAfter.rms, sib.rms - 0.5)
        XCTAssertLessThan(loudAfter.rms, loudBefore.rms - 0.4)

        let ref = dir.appendingPathComponent("ref.wav")
        let stem = dir.appendingPathComponent("stem.wav")
        let mix = dir.appendingPathComponent("mix.wav")
        let leaked = dir.appendingPathComponent("leaked.wav")
        try run(ffmpeg, ["-y", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=44100:duration=3", "-ac", "1", ref.path])
        try run(ffmpeg, ["-y", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "sine=frequency=1000:sample_rate=44100:duration=3", "-ac", "1", stem.path])
        let plan = StemLogic.plan([
            StemLogic.StemSource(id: "stem", name: "voz.wav", category: .leadVerse, reference: false),
            StemLogic.StemSource(id: "ref", name: "guia.wav", category: .reference, reference: true),
        ])
        XCTAssertEqual(plan.filter(\.included).map(\.id), ["stem"])
        try run(ffmpeg, ["-y", "-hide_banner", "-loglevel", "error", "-i", stem.path, "-ac", "1", mix.path])
        try run(ffmpeg, ["-y", "-hide_banner", "-loglevel", "error", "-i", stem.path, "-i", ref.path,
                         "-filter_complex", "[0][1]amix=inputs=2:duration=longest:normalize=0", "-ac", "1", leaked.path])
        let refInMix = try levels(ffmpeg, mix, "bandpass=f=440:width_type=h:w=40")
        let refIfIncluded = try levels(ffmpeg, leaked, "bandpass=f=440:width_type=h:w=40")
        print(String(format: "PROBE reference 440 Hz in mix %.2f dB, if it had been included %.2f dB", refInMix.rms, refIfIncluded.rms))
        XCTAssertLessThan(refInMix.rms, -45)
        XCTAssertGreaterThan(refIfIncluded.rms, refInMix.rms + 20)

        let other = dir.appendingPathComponent("other.wav")
        let both = dir.appendingPathComponent("both.wav")
        let solo = dir.appendingPathComponent("solo.wav")
        try run(ffmpeg, ["-y", "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "sine=frequency=2000:sample_rate=44100:duration=3", "-ac", "1", other.path])
        try run(ffmpeg, ["-y", "-hide_banner", "-loglevel", "error", "-i", stem.path, "-i", other.path,
                         "-filter_complex", "[0][1]amix=inputs=2:duration=longest:normalize=0", "-ac", "1", both.path])
        try run(ffmpeg, ["-y", "-hide_banner", "-loglevel", "error", "-i", stem.path, "-ac", "1", solo.path])
        let bothRMS = try levels(ffmpeg, both, "anull").rms
        let soloRMS = try levels(ffmpeg, solo, "anull").rms
        let otherInSolo = try levels(ffmpeg, solo, "bandpass=f=2000:width_type=h:w=40").rms
        let otherInBoth = try levels(ffmpeg, both, "bandpass=f=2000:width_type=h:w=40").rms
        print(String(format: "PROBE both RMS %.2f solo RMS %.2f other-in-solo %.2f other-in-both %.2f", bothRMS, soloRMS, otherInSolo, otherInBoth))
        XCTAssertLessThan(soloRMS, bothRMS - 1)
        XCTAssertLessThan(otherInSolo, -45)
        XCTAssertGreaterThan(otherInBoth, otherInSolo + 30)
    }

    private struct Levels { var peak: Double; var rms: Double }

    private func shares(sub: Double, lowmid: Double, presence: Double, high: Double) -> (sub: Double, lowmid: Double, presence: Double, high: Double) {
        let parts = [sub, lowmid, presence, high].map { pow(10, $0 / 10) }
        let total = parts.reduce(0, +)
        return (parts[0] / total, parts[1] / total, parts[2] / total, parts[3] / total)
    }

    private func levels(_ ffmpeg: String, _ url: URL, _ filter: String) throws -> Levels {
        let text = try run(ffmpeg, ["-hide_banner", "-i", url.path, "-af", "\(filter),astats=metadata=1:reset=0", "-f", "null", "-"])
        func grab(_ key: String) -> Double {
            let line = text.split(separator: "\n").last { $0.contains(key) } ?? ""
            let value = line.split(separator: ":").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            return Double(value) ?? .nan
        }
        let parsed = Levels(peak: grab("Peak level dB"), rms: grab("RMS level dB"))
        XCTAssertTrue(parsed.peak.isFinite && parsed.rms.isFinite, text)
        return parsed
    }

    private func lra(_ ffmpeg: String, _ url: URL) throws -> Double {
        let text = try run(ffmpeg, ["-hide_banner", "-i", url.path, "-af", "ebur128", "-f", "null", "-"])
        let line = text.split(separator: "\n").last { $0.contains("LRA:") && !$0.contains("TARGET") } ?? ""
        let number = line.split(separator: ":").last?.trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
        let value = Double(number) ?? .nan
        XCTAssertTrue(value.isFinite, text)
        return value
    }

    @discardableResult
    private func run(_ ffmpeg: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardError = pipe
        process.standardOutput = Pipe()
        try process.run()
        process.waitUntilExit()
        let text = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        if process.terminationStatus != 0 {
            XCTFail(text)
        }
        return text
    }
}
