import Foundation

enum RateChoice: Equatable {
    case source, khz441, khz48
}

enum AppScreen {
    case home, loudness, processing, preview, done
    case stemsReview, stemsReference, stemsOffset, stemsLoudness, stemsDesk
}

enum AppSheet: String, Identifiable {
    case custom, presets
    var id: String { rawValue }
}

enum AppNotice: Identifiable {
    case error(String)
    case warning(String)
    case interpret
    case exportStems
    var id: String {
        switch self {
        case .error: return "error"
        case .warning: return "warning"
        case .interpret: return "interpret"
        case .exportStems: return "exportStems"
        }
    }
}

struct PreviewPayload {
    var url: URL
    var report: MixLogic.LoudnessReport
    var pending: Bool
    var pendingFilters: [String]
    var instruction: String
}

@MainActor
final class SessionModel: ObservableObject {
    @Published var screen: AppScreen = .home
    @Published var stage = "Listo"
    @Published var detail = "Toca MEZCLA para elegir tu archivo"
    @Published var step: Int?
    @Published var fraction: Double = 0
    @Published var busy = false
    @Published var headerMode = "home"
    @Published var sheet: AppSheet?
    @Published var notice: AppNotice?
    @Published var customText = "-11.5"
    @Published var presetName = ""
    @Published var presets: [String: Double] = [:]
    @Published var rateChoice: RateChoice = .source
    @Published var analysis: MixAnalysis?
    @Published var previewAnalysis: MixAnalysis?
    @Published var currentURL: URL?
    @Published var masterURL: URL?
    @Published var pending = false
    @Published var pendingNote = ""
    @Published var peaks: [Float] = []
    @Published var interpretSummary = ""
    @Published var interpretAmbiguous = false
    @Published var feedback = ""
    @Published var stemTracks: [StemTrack] = []
    @Published var stemTab = 0
    @Published var stemFocus: UUID?
    @Published var stemOffsetText = "0"
    @Published var stemHearingA = false
    @Published var stemFilterLog = ""
    @Published var stemRefID: UUID?
    var masteringStems = false
    var stemRenderTicket = 0
    var stemPlayAfterRender = false
    var stemRenderAgain = false
    var stemAudition = 0
    var stemPremasterURL: URL?
    var stemFinalizing = false
    var stemAB = StemLogic.PreviewPair()
    var stemBaseURL: URL?
    var stemProcessed: [URL] = []
    var stemHistory: [StemDeskSnapshot] = []
    var stemWork: URL?
    var stemManual: [UUID] = []

    let playback = AudioPlayback()
    let backend = FFmpegBackend()
    private var sourceURL: URL?
    private var sourceName = ""
    var sourceSR = 44100
    var target: Double? = -10
    private var baseFilters: [String] = []
    private var history: [[String]] = [[]]
    private var pendingFilters: [String] = []
    private var workDir: URL?
    var job = 0

    var suggested: MixLogic.Recommendation { MixLogic.recommend(analysis?.snapshot) }
    var selectedRate: Int {
        switch rateChoice {
        case .source: return sourceSR
        case .khz441: return 44100
        case .khz48: return 48000
        }
    }
    var targetValue: Double? { target }
    var sourceForAB: URL? { sourceURL }

    func boot() {
        playback.prepareSession()
        loadPresets()
    }

    func goHome() {
        job += 1
        backend.cancel()
        playback.stop()
        busy = false
        screen = .home
        headerMode = "home"
        stage = "Listo"
        step = nil
        fraction = 0
        detail = "Toca MEZCLA para elegir tu archivo"
        pending = false
        analysis = nil
        previewAnalysis = nil
        currentURL = nil
        masteringStems = false
        stemTracks = []
        stemProcessed = []
        stemHistory = []
        stemWork = nil
        stemBaseURL = nil
        stemRefID = nil
        stemManual = []
        stemTab = 0
        stemHearingA = false
        stemFocus = nil
        stemFilterLog = ""
        stemAB = StemLogic.PreviewPair()
        stemRenderTicket += 1
        stemPlayAfterRender = false
        stemRenderAgain = false
        stemAudition += 1
        stemPremasterURL = nil
        stemFinalizing = false
    }

    func beginImport() {
        MixDocuments.pick { [weak self] url in
            self?.importURL(url)
        }
    }

    func importURL(_ url: URL) {
        let ext = url.pathExtension.lowercased()
        let allowed: Set<String> = ["wav", "flac", "mp3", "m4a", "aac", "ogg", "aiff", "aif"]
        guard allowed.contains(ext) else {
            fail("Usa WAV, FLAC, MP3, M4A, AAC, OGG o AIFF.")
            return
        }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let inbox = caches().appendingPathComponent("inbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let dest = inbox.appendingPathComponent(safeFile(url.lastPathComponent))
        do {
            if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
            try FileManager.default.copyItem(at: url, to: dest)
        } catch {
            fail("No se pudo copiar el archivo. \(error.localizedDescription)")
            return
        }
        job += 1
        sourceURL = dest
        sourceName = url.lastPathComponent
        headerMode = "mezcla"
        screen = .processing
        stage = "Analizando audio…"
        step = 2
        fraction = 0
        detail = sourceName
        busy = true
        let token = job
        backend.resetCancel()
        backend.perform { [backend] in
            try backend.analyze(dest) { frac in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.job == token else { return }
                    self.fraction = frac * 0.9
                }
            }
        } completion: { [weak self] result in
            guard let self, self.job == token else { return }
            self.busy = false
            switch result {
            case .failure(let error):
                if error.localizedDescription == "Cancelado" { self.goHome(); return }
                self.fail(error.localizedDescription)
                self.screen = .home
            case .success(let analysis):
                self.analysis = analysis
                self.sourceSR = analysis.sr > 0 ? analysis.sr : 44100
                self.rateChoice = .source
                self.stage = "Elige loudness"
                self.step = 4
                self.fraction = 4.0 / 9.0
                self.detail = self.sourceName
                self.screen = .loudness
            }
        }
    }

    func chooseLoudness(_ value: Double?) {
        if masteringStems {
            chooseStemLoudness(value)
            return
        }
        guard let analysis, let sourceURL else { return }
        target = value
        baseFilters = MixLogic.adaptiveMixFilters(analysis.snapshot)
        history = [[]]
        pending = false
        pendingFilters = []
        let dir = caches().appendingPathComponent("Mezcla/\(safeFile(sourceName))", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        workDir = dir
        render(filters: baseFilters, tag: "PREVIEW_01", source: sourceURL, pending: false, note: "")
    }

    func submitFeedback() {
        let raw = feedback.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        let explained = MixLogic.explain(raw)
        if explained.actions.isEmpty {
            fail("No pude interpretar:\n\"\(raw)\"\nPrueba: “súbele a la voz”, “más punch en graves, menos harsh en altos”.")
            return
        }
        interpretSummary = "Frase: \"\(MixLogic.normalizeInstruction(raw))\"\n\nInterpreté:\n\(explained.summary)"
        interpretAmbiguous = explained.ambiguous
        pendingFilters = explained.actions
        notice = .interpret
    }

    func confirmFeedback() {
        guard let sourceURL else { return }
        let instruction = MixLogic.normalizeInstruction(feedback)
        feedback = ""
        let pendingChain = history[history.count - 1] + pendingFilters
        let slug = safeTag(instruction)
        render(filters: baseFilters + pendingChain, tag: "Preview_\(slug)", source: sourceURL, pending: true, note: instruction)
    }

    func acceptPreview() {
        if pending {
            history.append(history[history.count - 1] + pendingFilters)
            pending = false
            pendingNote = ""
            pendingFilters = []
            stage = "Preview"
            step = 7
            return
        }
        acceptMaster()
    }

    func undo() {
        guard let sourceURL else { return }
        if pending {
            pending = false
            pendingNote = ""
            render(filters: baseFilters + history[history.count - 1], tag: String(format: "REJECT_%02d", history.count), source: sourceURL, pending: false, note: "")
            return
        }
        guard history.count > 1 else {
            fail("No hay ajuste anterior.")
            return
        }
        history.removeLast()
        render(filters: baseFilters + history[history.count - 1], tag: String(format: "UNDO_%02d", history.count), source: sourceURL, pending: false, note: "")
    }

    func changeLoudness() {
        playback.stop()
        pending = false
        stage = "Elige loudness"
        step = 4
        fraction = 4.0 / 9.0
        detail = sourceName
        screen = .loudness
    }

    func acceptMaster() {
        guard let currentURL, let workDir else { return }
        playback.stop()
        let stem = (sourceName as NSString).deletingPathExtension
        let docs = documents()
        try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        let dest = versioned(folder: docs, stem: safeFile(stem))
        do {
            try FileManager.default.copyItem(at: currentURL, to: dest)
        } catch {
            fail("No se pudo guardar el master. \(error.localizedDescription)")
            return
        }
        masterURL = dest
        stage = "Master listo"
        step = 9
        fraction = 1
        detail = dest.lastPathComponent
        screen = .done
    }

    func savePreset() {
        let name = presetName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if let existing = presets[name] {
            chooseLoudness(existing)
            sheet = nil
            return
        }
        presets[name] = target ?? suggested.target
        storePresets()
        presetName = ""
    }

    func loadPreset(_ name: String) {
        guard let value = presets[name] else { return }
        sheet = nil
        chooseLoudness(value)
    }

    func applyCustom() {
        let cleaned = customText.replacingOccurrences(of: ",", with: ".")
        guard let value = Double(cleaned), (-30...(-5)).contains(value) else {
            fail("Fuera de rango. Usa un objetivo entre -30 y -5 LUFS.")
            return
        }
        sheet = nil
        chooseLoudness(value)
    }

    func levelMatchVolumes() -> (Float, Float) {
        guard let currentURL, let sourceURL else { return (1, 1) }
        let ra = backend.rmsDB(sourceURL, maxSeconds: 40)
        let rb = backend.rmsDB(currentURL, maxSeconds: 40)
        guard let ra, let rb else { return (1, 1) }
        let mid = (ra + rb) * 0.5
        var a = min(8, max(-8, mid - ra))
        var b = min(8, max(-8, mid - rb))
        let ampA = pow(10, a / 20)
        let ampB = pow(10, b / 20)
        let peak = max(ampA, ampB, 0.0001)
        return (Float(ampA / peak), Float(ampB / peak))
    }

    private func render(filters: [String], tag: String, source: URL, pending: Bool, note: String) {
        job += 1
        playback.stop()
        screen = .processing
        stage = "Aplicando EQ / dinámica…"
        step = 5
        fraction = 0
        detail = tag
        busy = true
        let token = job
        let rate = selectedRate
        let wanted = target
        let dir = workDir ?? caches()
        backend.resetCancel()
        backend.perform { [backend] () -> PreviewPayload in
            try MixPipeline.build(source: source, directory: dir, filters: filters, tag: tag, target: wanted, sampleRate: rate, backend: backend) { progress in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.job == token else { return }
                    self.stage = progress.stage
                    self.detail = progress.detail
                    self.fraction = progress.fraction
                    if progress.stage.hasPrefix("Normalizando") { self.step = 6 }
                }
            }
        } completion: { [weak self] result in
            guard let self, self.job == token else { return }
            self.busy = false
            switch result {
            case .failure(let error):
                if error.localizedDescription == "Cancelado" { return }
                self.fail(error.localizedDescription)
                self.stage = "Elige loudness"
                self.step = 4
                self.screen = .loudness
            case .success(let payload):
                self.currentURL = payload.url
                self.pending = pending
                self.pendingNote = note
                self.stage = pending ? "Ajuste pendiente" : "Preview"
                self.step = 7
                self.fraction = 7.0 / 9.0
                self.detail = payload.url.lastPathComponent
                self.screen = .preview
                self.playback.load(payload.url)
                let bins = 220
                self.peaks = self.backend.waveform(payload.url, bins: bins)
                self.measurePreview(payload.url, report: payload.report)
            }
        }
    }

    private func measurePreview(_ url: URL, report: MixLogic.LoudnessReport) {
        let token = job
        backend.perform { [backend] in
            try backend.analyze(url, onFraction: nil)
        } completion: { [weak self] result in
            guard let self, self.job == token else { return }
            if case .success(let measured) = result { self.previewAnalysis = measured }
            self.warnIfNeeded(report)
        }
    }

    private func warnIfNeeded(_ report: MixLogic.LoudnessReport) {
        guard report.status != "unchanged" else { return }
        if report.estimatedSacrificeDB > 3 || report.status != "verified" {
            let text = String(format: "Sacrificio ≈ %.1f dB\n%.2f LUFS / %.2f dBTP",
                              locale: Locale(identifier: "en_US_POSIX"),
                              report.estimatedSacrificeDB, report.finalLUFS, report.finalTruePeakDBTP)
            notice = .warning(text)
        }
    }

    func fail(_ text: String) {
        notice = .error(text)
    }

    func caches() -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("MixFlow", isDirectory: true)
    }

    func documents() -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private func presetsURL() -> URL { documents().appendingPathComponent("presets.json") }

    private func loadPresets() {
        guard let data = try? Data(contentsOf: presetsURL()),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Double] else { return }
        presets = obj
    }

    private func storePresets() {
        if let data = try? JSONSerialization.data(withJSONObject: presets, options: [.prettyPrinted]) {
            try? data.write(to: presetsURL())
        }
    }

    func versioned(folder: URL, stem: String) -> URL {
        let suffix = "_MASTER_FINAL.wav"
        var url = folder.appendingPathComponent(stem + suffix)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(stem)_MASTER_FINAL_v\(n).wav")
            n += 1
        }
        return url
    }

    func safeFile(_ name: String) -> String {
        let bad = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        return name.components(separatedBy: bad).joined(separator: "_")
    }

    private func safeTag(_ instruction: String) -> String {
        var out = ""
        for scalar in instruction.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) { out.unicodeScalars.append(scalar) }
            else if !out.hasSuffix("_") { out.append("_") }
        }
        while out.hasPrefix("_") { out.removeFirst() }
        while out.hasSuffix("_") { out.removeLast() }
        if out.count > 40 { out = String(out.prefix(40)) }
        return out.isEmpty ? "Ajuste" : out
    }
}

enum MixPipeline {
    static func build(source: URL, directory: URL, filters: [String], tag: String, target: Double?, sampleRate: Int,
                      backend: FFmpegBackend, progress: @escaping (MixLogic.MixProgress) -> Void) throws -> PreviewPayload {
        let regular = filters.filter { !$0.hasPrefix("MIXSEL:") }
        let selective = filters.filter { $0.hasPrefix("MIXSEL:") }
        let base = directory.appendingPathComponent("\(tag)_base.wav")
        progress(MixLogic.MixProgress(stage: "Aplicando EQ / dinámica…", detail: tag, fraction: 0.05))
        let chain = regular.isEmpty ? "anull" : regular.joined(separator: ",")
        try backend.render(input: source, output: base, filter: chain, sampleRate: sampleRate) { frac in
            progress(MixLogic.MixProgress(stage: "Aplicando EQ / dinámica…", detail: tag, fraction: 0.05 + frac * 0.25))
        }
        var work = base
        var temps = [base]
        defer {
            for temp in temps {
                try? FileManager.default.removeItem(at: temp)
            }
        }
        for (index, spec) in selective.enumerated() {
            let step = directory.appendingPathComponent(String(format: "%@_SEL_%02d.wav", tag, index + 1))
            progress(MixLogic.MixProgress(stage: "Aplicando ajuste selectivo \(index + 1)/\(selective.count)…", detail: spec, fraction: 0.3))
            if let af = MixLogic.selectiveFilterChain(spec) {
                try backend.render(input: work, output: step, filter: af, sampleRate: 44100, onFraction: nil)
            } else {
                try backend.render(input: work, output: step, filter: nil, sampleRate: 0, onFraction: nil)
            }
            temps.append(step)
            work = step
        }
        let preview = directory.appendingPathComponent("\(tag)_PREVIEW.wav")
        let report = try MixLogic.applyLoudness(source: work, target: target, output: preview, backend: backend, onProgress: progress)
        let stem = preview.deletingPathExtension().lastPathComponent
        for name in ["\(stem)_fixedgain_work.wav", "\(stem)_fixedgain_best.wav", "\(stem)_tailfix.wav"] {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
        return PreviewPayload(url: preview, report: report, pending: false, pendingFilters: [], instruction: "")
    }
}
