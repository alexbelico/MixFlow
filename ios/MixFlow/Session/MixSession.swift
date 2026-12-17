import Foundation
import UIKit
import UniformTypeIdentifiers

enum MixScreen {
    case home
    case analyzing
    case loudness
    case processing
    case preview
    case done
}

enum SampleRateChoice: String, CaseIterable, Identifiable {
    case source, hz44100, hz48000
    var id: String { rawValue }
    var title: String {
        switch self {
        case .source: return "Fuente"
        case .hz44100: return "44.1 kHz"
        case .hz48000: return "48 kHz"
        }
    }
}

struct MixAlert: Identifiable {
    let id = UUID()
    var title: String
    var message: String
    var confirmTitle: String = "OK"
    var showsCancel = false
    var onConfirm: (() -> Void)?
}

@MainActor
final class MixSession: ObservableObject {
    @Published var screen: MixScreen = .home
    @Published var stageTitle = "Listo"
    @Published var stageDetail = "Arrastra archivos aquí · MEZCLA (1 archivo) o STEMS (varios)"
    @Published var stageFraction = 0.0
    @Published var busy = false
    @Published var alert: MixAlert?
    @Published var analysis: MixAnalysis?
    @Published var fileName = ""
    @Published var sampleRateChoice: SampleRateChoice = .source
    @Published var loudnessTarget: Double? = -10
    @Published var previewURL: URL?
    @Published var previewAnalysis: MixAnalysis?
    @Published var pending = false
    @Published var pendingNote = ""
    @Published var envelope: [Float] = []
    @Published var finalURL: URL?
    @Published var presets: [String: Double] = [:]
    @Published var gainOriginal = 0.0
    @Published var gainPreview = 0.0

    let playback = PlaybackController()
    var abOriginal: URL? { originalURL }

    private var originalURL: URL?
    private var workDir: URL?
    private var baseFilters: [String] = []
    private var history: [[String]] = [[]]
    private var pendingFilters: [String] = []
    private var cancelFlag = CancelFlag()
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    private var presetsURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("MixFlow/_presets.json")
    }

    init() { loadPresets() }

    func goHome() {
        cancelFlag.cancel()
        playback.stop()
        busy = false
        screen = .home
        stageTitle = "Listo"
        stageDetail = "Arrastra archivos aquí · MEZCLA (1 archivo) o STEMS (varios)"
        stageFraction = 0
        pending = false
    }

    func importFile(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let inbox = docs.appendingPathComponent("MixFlow/Inbox/\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
            let dest = inbox.appendingPathComponent(url.lastPathComponent)
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: url, to: dest)
            beginMix(with: dest)
        } catch {
            alert = MixAlert(title: "Importar", message: error.localizedDescription)
        }
    }

    func handleProviders(_ providers: [NSItemProvider]) {
        if providers.count > 1 {
            alert = MixAlert(title: "STEMS", message: "Próximamente. En esta versión usa un solo archivo estéreo (MEZCLA).")
            return
        }
        guard let provider = providers.first else { return }
        let type = UTType.fileURL.identifier
        if provider.hasItemConformingToTypeIdentifier(type) {
            provider.loadItem(forTypeIdentifier: type, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else {
                    url = item as? URL
                }
                guard let url else { return }
                Task { @MainActor in self.importFile(url) }
            }
        }
    }

    private func beginMix(with url: URL) {
        cancelFlag.cancel()
        cancelFlag = CancelFlag()
        playback.stop()
        originalURL = url
        fileName = url.lastPathComponent
        analysis = nil
        previewURL = nil
        previewAnalysis = nil
        history = [[]]
        pending = false
        pendingFilters = []
        baseFilters = []
        loudnessTarget = -10
        sampleRateChoice = .source
        let stem = url.deletingPathExtension().lastPathComponent
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        workDir = docs.appendingPathComponent("MixFlow/Mezcla/\(stem)", isDirectory: true)
        screen = .analyzing
        setStage("Analizando audio…", detail: url.lastPathComponent, step: 2, total: 9)
        let path = url.path
        let flag = cancelFlag
        run {
            try MixPipeline.analyze(path: path, progress: { fraction in
                Task { @MainActor in
                    self.stageFraction = 2.0 / 9.0 * max(fraction, 0.05)
                }
            }, cancel: flag)
        } onOk: { analysis in
            self.analysis = analysis
            self.screen = .loudness
            self.setStage("Elige loudness", detail: self.fileName, step: 4, total: 9)
        }
    }

    var outputSampleRate: Int {
        let source = analysis?.sampleRate ?? 44100
        switch sampleRateChoice {
        case .source: return source > 0 ? source : 44100
        case .hz44100: return 44100
        case .hz48000: return 48000
        }
    }

    func pickLoudness(_ target: Double?) {
        if previewURL == nil {
            chooseLoudness(target)
        } else {
            applyChosenLoudnessAgain(target)
        }
    }

    func chooseLoudness(_ target: Double?) {
        guard originalURL != nil, analysis != nil else { return }
        loudnessTarget = target
        pending = false
        pendingFilters = []
        history = [[]]
        render(filters: nil, tag: "PREVIEW_01", resetBase: true)
    }

    func chooseCustom(_ text: String) {
        guard let value = Double(text.replacingOccurrences(of: ",", with: ".")) else {
            alert = MixAlert(title: "Loudness", message: "Valor no válido. Escribe un número, por ejemplo -11.5.")
            return
        }
        guard (-30...(-5)).contains(value) else {
            alert = MixAlert(title: "Loudness", message: "Fuera de rango. Usa un objetivo entre -30 y -5 LUFS.")
            return
        }
        pickLoudness(value)
    }

    func changeLoudness() {
        playback.stop()
        pending = false
        screen = .loudness
        setStage("Elige loudness", detail: fileName, step: 4, total: 9)
    }

    func applyChosenLoudnessAgain(_ target: Double?) {
        loudnessTarget = target
        let tag = loudnessTag(target)
        render(filters: baseFilters + (history.last ?? []), tag: tag, resetBase: false)
    }

    func submitFeedback(_ text: String) {
        let parsed = MixParser.explain(text)
        guard !parsed.actions.isEmpty else {
            alert = MixAlert(title: "Ajuste", message: "No pude interpretar:\n\"\(MixParser.normalizeInstruction(text))\"\n\nPrueba: “súbele a la voz”, “más punch en graves, menos harsh en los altos”.")
            return
        }
        let title = parsed.ambiguous ? "Interpretación (ambigua)" : "Interpretación"
        alert = MixAlert(
            title: title,
            message: "Frase: \"\(MixParser.normalizeInstruction(text))\"\n\nInterpreté:\n\(parsed.summary)\n\n¿Aplicar?",
            confirmTitle: "Aplicar",
            showsCancel: true,
            onConfirm: { [weak self] in self?.renderFeedback(parsed.actions, instruction: text) })
    }

    func acceptMaster() {
        playback.stop()
        if pending {
            history.append((history.last ?? []) + pendingFilters)
            pending = false
            pendingFilters = []
            pendingNote = ""
            return
        }
        guard let previewURL, let workDir, let originalURL else { return }
        let stem = originalURL.deletingPathExtension().lastPathComponent
        let final = versionedMaster(folder: workDir, stem: stem)
        do {
            if FileManager.default.fileExists(atPath: final.path) {
                try FileManager.default.removeItem(at: final)
            }
            try FileManager.default.copyItem(at: previewURL, to: final)
            finalURL = final
            screen = .done
            setStage("Master listo", detail: final.lastPathComponent, step: 9, total: 9)
        } catch {
            alert = MixAlert(title: "Exportar", message: error.localizedDescription)
        }
    }

    func undo() {
        playback.stop()
        if pending {
            pending = false
            pendingFilters = []
            pendingNote = ""
            render(filters: baseFilters + (history.last ?? []), tag: String(format: "REJECT_%02d", history.count), resetBase: false)
            return
        }
        guard history.count > 1 else {
            alert = MixAlert(title: "Undo", message: "No hay ajuste anterior.")
            return
        }
        history.removeLast()
        render(filters: baseFilters + (history.last ?? []), tag: String(format: "UNDO_%02d", history.count), resetBase: false)
    }

    func savePreset(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let existing = presets[trimmed] {
            pickLoudness(existing)
            return
        }
        presets[trimmed] = loudnessTarget ?? -10
        persistPresets()
        alert = MixAlert(title: "Preset", message: "Guardado: \(trimmed)")
    }

    func loadPreset(_ name: String) {
        guard let value = presets[name] else { return }
        pickLoudness(value)
    }

    private func renderFeedback(_ actions: [String], instruction: String) {
        let normalized = MixParser.normalizeInstruction(instruction)
        let slug = normalized.replacingOccurrences(of: "[^A-Za-z0-9]+", with: "_", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        let short = String(slug.prefix(40))
        let tag = short.isEmpty ? "Preview_\(Self.stamp())" : "Preview_\(short)"
        pendingNote = normalized
        render(filters: baseFilters + (history.last ?? []) + actions, tag: tag, resetBase: false, markPending: true, pendingActions: actions)
    }

    private func render(filters explicit: [String]?, tag: String, resetBase: Bool, markPending: Bool = false, pendingActions: [String] = []) {
        guard let originalURL, let analysis, let workDir else { return }
        let flag = CancelFlag()
        cancelFlag.cancel()
        cancelFlag = flag
        playback.stop()
        screen = .processing
        let label = loudnessTarget.map { "\($0) LUFS" } ?? "sin norm."
        setStage("Procesando…", detail: label, step: 5, total: 9)
        let path = originalURL.path
        let sr = outputSampleRate
        let target = loudnessTarget
        let originalFilters = explicit
        run {
            let filters: [String]
            if let originalFilters {
                filters = originalFilters
            } else {
                filters = MixLogic.adaptiveMixFilters(analysis)
            }
            let built = try MixPipeline.buildPreview(
                original: path, workDir: workDir, tag: tag, filters: filters,
                sampleRate: sr, target: target,
                progress: { update in
                    Task { @MainActor in
                        self.stageTitle = update.title
                        self.stageDetail = update.detail
                        self.stageFraction = max(self.stageFraction, update.fraction)
                    }
                }, cancel: flag)
            let preview = try MixPipeline.analyze(path: built.url.path, progress: nil, cancel: flag)
            let env = (try? FFmpegBridge.envelope(path: built.url.path, bins: 180)) ?? []
            let gA = (try? FFmpegBridge.rmsDb(path: path)) ?? 0
            let gB = (try? FFmpegBridge.rmsDb(path: built.url.path)) ?? 0
            let mid = (gA + gB) / 2
            return Built(filters: filters, url: built.url, report: built.report, analysis: preview, envelope: env,
                         gainA: min(8, max(-8, mid - gA)), gainB: min(8, max(-8, mid - gB)))
        } onOk: { built in
            if resetBase { self.baseFilters = built.filters }
            self.previewURL = built.url
            self.previewAnalysis = built.analysis
            self.envelope = built.envelope
            self.gainOriginal = built.gainA
            self.gainPreview = built.gainB
            self.pendingFilters = markPending ? pendingActions : []
            self.pending = markPending
            self.playback.duration = built.analysis.duration
            self.playback.position = 0
            self.screen = .preview
            self.setStage(markPending ? "Ajuste pendiente" : "Preview", detail: built.url.lastPathComponent, step: 7, total: 9)
            if built.report.status != .unchanged &&
                (built.report.estimatedSacrificeDb > 3 || built.report.status != .verified) {
                self.alert = MixAlert(
                    title: "Loudness",
                    message: String(format: "Sacrificio ≈ %.1f dB\n%.2f LUFS / %.2f dBTP",
                                    built.report.estimatedSacrificeDb, built.report.finalLufs, built.report.finalTruePeak))
            }
        }
    }

    private struct Built {
        var filters: [String]
        var url: URL
        var report: LoudnessReport
        var analysis: MixAnalysis
        var envelope: [Float]
        var gainA: Double
        var gainB: Double
    }

    private func loudnessTag(_ target: Double?) -> String {
        switch target {
        case nil: return "LOUDNESS_SIN_NORMALIZACION"
        case -14: return "LOUDNESS_LIGHT"
        case -12: return "LOUDNESS_BASICO"
        case -10: return "LOUDNESS_HABITUAL"
        case -8: return "LOUDNESS_ALTO"
        case let value?: return "LOUDNESS_PERSONALIZADO_\(MixLogic.pythonDefaultFloat(value))LUFS"
        }
    }

    private func versionedMaster(folder: URL, stem: String) -> URL {
        let base = folder.appendingPathComponent("\(stem)_MASTER_FINAL.wav")
        if !FileManager.default.fileExists(atPath: base.path) { return base }
        var n = 2
        while true {
            let next = folder.appendingPathComponent("\(stem)_MASTER_FINAL_v\(n).wav")
            if !FileManager.default.fileExists(atPath: next.path) { return next }
            n += 1
        }
    }

    private func setStage(_ title: String, detail: String, step: Int?, total: Int?) {
        if let step, let total {
            stageTitle = "\(title)  ·  \(step)/\(total)"
            stageFraction = Double(step) / Double(max(total, 1))
        } else {
            stageTitle = title
        }
        stageDetail = detail
    }

    private func run<T>(_ work: @escaping () throws -> T, onOk: @escaping (T) -> Void) {
        busy = true
        let task = UIApplication.shared.beginBackgroundTask(withName: "MixFlow") { }
        backgroundTask = task
        Task.detached(priority: .userInitiated) {
            do {
                let value = try work()
                await MainActor.run {
                    self.busy = false
                    onOk(value)
                    if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
                }
            } catch {
                await MainActor.run {
                    self.busy = false
                    if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
                    let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    if text == "Cancelado." { return }
                    self.alert = MixAlert(title: "MixFlow", message: text)
                    if self.screen == .analyzing { self.screen = .home }
                    else if self.screen == .processing { self.screen = self.analysis == nil ? .home : .loudness }
                }
            }
        }
    }

    private func loadPresets() {
        guard let data = try? Data(contentsOf: presetsURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        var map: [String: Double] = [:]
        for (key, value) in obj {
            if let number = value as? NSNumber { map[key] = number.doubleValue }
        }
        presets = map
    }

    private func persistPresets() {
        try? FileManager.default.createDirectory(at: presetsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let payload = presets.mapValues { NSNumber(value: $0) }
        let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
        try? data?.write(to: presetsURL)
    }

    private static func stamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "HHmmss"
        return f.string(from: Date())
    }
}

extension UTType {
    static let mixFLAC = UTType(filenameExtension: "flac") ?? .audio
    static let mixOGG = UTType(filenameExtension: "ogg") ?? .audio
    static let mixAIFF = UTType(filenameExtension: "aiff") ?? .aiff
    static let mixAIF = UTType(filenameExtension: "aif") ?? .aiff
    static var mixAudio: [UTType] {
        [.wav, .mp3, .mpeg4Audio, .audio, .aiff, mixFLAC, mixOGG, mixAIFF, mixAIF]
    }
}
