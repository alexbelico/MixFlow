import Foundation

struct StemTrack: Identifiable {
    let id = UUID()
    var url: URL
    var name: String
    var category: StemLogic.Category?
    var offsetSeconds = 0.0
    var alignScore = 1.0
    var needsManual = false
    var analysis: MixAnalysis?
    var edit = StemLogic.Edit()

    var measure: StemLogic.Measure {
        guard let analysis else { return StemLogic.Measure() }
        return StemLogic.Measure(snapshot: analysis.snapshot, rmsDB: analysis.rmsDB)
    }
}

struct StemDeskSnapshot: Equatable {
    var edits: [UUID: StemLogic.Edit]
    var offsets: [UUID: Double]
}

extension SessionModel {
    func beginStemsImport() {
        MixDocuments.pickMany { [weak self] urls in
            self?.importStemURLs(urls)
        }
    }

    func importStemURLs(_ urls: [URL]) {
        let allowed: Set<String> = ["wav", "flac", "mp3", "m4a", "aac", "ogg", "aiff", "aif"]
        let audio = urls.filter { allowed.contains($0.pathExtension.lowercased()) }
        guard audio.count >= 1 else {
            fail("Elige uno o más stems de audio (WAV, FLAC, MP3, M4A, OGG o AIFF).")
            return
        }
        let inbox = caches().appendingPathComponent("stems-inbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        var tracks: [StemTrack] = []
        for url in audio {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let dest = inbox.appendingPathComponent(safeFile(url.lastPathComponent))
            do {
                if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
                try FileManager.default.copyItem(at: url, to: dest)
            } catch {
                fail("No se pudo copiar \(url.lastPathComponent).")
                return
            }
            tracks.append(StemTrack(url: dest, name: url.lastPathComponent, category: StemLogic.classify(fileName: url.lastPathComponent)))
        }
        job += 1
        masteringStems = true
        stemTracks = tracks
        stemFocus = tracks.first?.id
        stemHistory = [snapshot()]
        stemProcessed = []
        stemBaseURL = nil
        stemRefID = tracks.first { $0.category == .reference }?.id
        headerMode = "stems"
        stage = "Clasifica los stems"
        step = 2
        detail = "\(tracks.count) archivos"
        screen = .stemsReview
    }

    func assignStem(_ id: UUID, _ category: StemLogic.Category) {
        guard let index = stemTracks.firstIndex(where: { $0.id == id }) else { return }
        stemTracks[index].category = category
        if category == .reference { stemRefID = id }
    }

    func continueStemsReview() {
        guard stemTracks.allSatisfy({ $0.category != nil }) else {
            fail("Elige una categoría para cada stem.")
            return
        }
        stemRefID = stemTracks.first { $0.category == .reference }?.id
        stage = "Alineación"
        step = 3
        detail = "La referencia es opcional"
        screen = .stemsReference
    }

    func chooseStemReference(_ id: UUID?) {
        if let id {
            assignStem(id, .reference)
            stemRefID = id
            runAlignment()
        } else {
            stemRefID = nil
            stemTracks.indices.forEach {
                stemTracks[$0].offsetSeconds = 0
                stemTracks[$0].needsManual = false
                stemTracks[$0].alignScore = 1
            }
            analyzeStems()
        }
    }

    func applyManualOffset() {
        let cleaned = stemOffsetText.replacingOccurrences(of: ",", with: ".")
        guard let ms = Double(cleaned) else {
            fail("Escribe el desplazamiento en milisegundos. Por ejemplo 120 o -80.")
            return
        }
        guard let id = stemFocus, let index = stemTracks.firstIndex(where: { $0.id == id }) else { return }
        stemTracks[index].offsetSeconds = ms / 1000
        stemTracks[index].needsManual = false
        stemManual.removeAll { $0 == id }
        showNextManualOrAnalyze()
    }

    func skipManualOffset() {
        guard let id = stemFocus, let index = stemTracks.firstIndex(where: { $0.id == id }) else { return }
        stemTracks[index].offsetSeconds = 0
        stemTracks[index].needsManual = false
        stemManual.removeAll { $0 == id }
        showNextManualOrAnalyze()
    }

    func chooseStemLoudness(_ value: Double?) {
        target = value
        renderStemDesk(tag: "PREVIEW_01", keepBase: true)
    }

    func submitStemFeedback() {
        let raw = feedback.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        let tracks = stemTracks.filter { $0.category != nil && $0.category != .reference }.map { ($0.name, $0.category!) }
        let last = stemTracks.first { $0.id == stemFocus }?.category
        let current = stemTracks.first { $0.id == stemFocus }?.edit ?? StemLogic.Edit()
        guard let phrase = StemLogic.interpret(raw: raw, tracks: tracks, last: last, current: current) else {
            fail("No pude ver a qué stem va:\n\"\(raw)\"\nPrueba: “bájale al beat”, “súbele a la voz”, “más brillo en los adlibs”.")
            return
        }
        guard let index = indexForPhrase(phrase) else {
            fail("No hay un stem en \(phrase.category.rawValue).")
            return
        }
        pushHistory()
        stemTracks[index].edit = phrase.edit
        stemFocus = stemTracks[index].id
        feedback = ""
        renderStemDesk(tag: "ADJ_\(safeTag(raw))", keepBase: false)
    }

    func nudgeStem(_ id: UUID, gain: Double? = nil, bright: Double? = nil, body: Double? = nil, mute: Bool? = nil, solo: Bool? = nil) {
        guard let index = stemTracks.firstIndex(where: { $0.id == id }) else { return }
        if let gain { stemTracks[index].edit.gain = gain }
        if let bright { stemTracks[index].edit.bright = bright }
        if let body { stemTracks[index].edit.body = body }
        if let mute { stemTracks[index].edit.mute = mute }
        if let solo { stemTracks[index].edit.solo = solo }
    }

    func previewStemDesk() {
        pushHistory()
        renderStemDesk(tag: "KNOB_\(stemHistory.count)", keepBase: false)
    }

    func undoStemDesk() {
        guard stemHistory.count > 1 else {
            fail("No hay ajuste anterior.")
            return
        }
        stemHistory.removeLast()
        let restored = stemHistory[stemHistory.count - 1]
        for index in stemTracks.indices {
            if let edit = restored.edits[stemTracks[index].id] { stemTracks[index].edit = edit }
            if let offset = restored.offsets[stemTracks[index].id] { stemTracks[index].offsetSeconds = offset }
        }
        renderStemDesk(tag: String(format: "UNDO_%02d", stemHistory.count), keepBase: false)
    }

    func playStemPreview() {
        let url = stemHearingA ? stemBaseURL : currentURL
        guard let url else { return }
        playback.load(url)
        playback.play(from: 0, volume: 1)
    }

    func toggleStemAB() {
        guard let base = stemBaseURL, let current = currentURL else { return }
        stemHearingA.toggle()
        playback.load(stemHearingA ? base : current)
        playback.play(from: 0, volume: 1)
    }

    func acceptStems() {
        guard let currentURL else { return }
        playback.stop()
        let docs = documents()
        try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        let dest = versioned(folder: docs, stem: "MixFlow_STEMS")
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
        notice = .exportStems
    }

    func exportProcessedStems() {
        let docs = documents()
        try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        var exported: [URL] = []
        for url in stemProcessed {
            let stem = (url.lastPathComponent as NSString).deletingPathExtension
            let dest = versioned(folder: docs, stem: safeFile(stem))
            do {
                try FileManager.default.copyItem(at: url, to: dest)
                exported.append(dest)
            } catch {
                fail("No se pudo copiar \(url.lastPathComponent).")
                return
            }
        }
        guard !exported.isEmpty else {
            fail("No hay stems procesados para exportar.")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            MixDocuments.export(urls: exported)
        }
    }

    private func runAlignment() {
        guard let refID = stemRefID, let ref = stemTracks.first(where: { $0.id == refID }) else {
            analyzeStems()
            return
        }
        let others = stemTracks.filter { $0.id != refID && $0.category != .reference }
        job += 1
        let token = job
        screen = .processing
        stage = "Alineando stems…"
        step = 3
        fraction = 0.2
        detail = ref.name
        busy = true
        backend.resetCancel()
        backend.perform { [backend] () -> [(UUID, Double, Double)] in
            let reference = try backend.readMono(ref.url, sampleRate: 2000, maxSeconds: 30)
            var reports: [(UUID, Double, Double)] = []
            for track in others {
                let source = try backend.readMono(track.url, sampleRate: 2000, maxSeconds: 30)
                let found = StemLogic.estimateAlignment(reference: reference, source: source)
                reports.append((track.id, found.offset, found.score))
            }
            return reports
        } completion: { [weak self] result in
            guard let self, self.job == token else { return }
            self.busy = false
            switch result {
            case .failure(let error):
                if error.localizedDescription == "Cancelado" { self.goHome(); return }
                self.fail(error.localizedDescription)
                self.screen = .stemsReference
            case .success(let reports):
                for report in reports {
                    guard let index = self.stemTracks.firstIndex(where: { $0.id == report.0 }) else { continue }
                    self.stemTracks[index].alignScore = report.2
                    if StemLogic.needsManual(score: report.2) {
                        self.stemTracks[index].offsetSeconds = 0
                        self.stemTracks[index].needsManual = true
                    } else {
                        self.stemTracks[index].offsetSeconds = report.1
                        self.stemTracks[index].needsManual = false
                    }
                }
                self.stemManual = self.stemTracks.filter { $0.needsManual }.map(\.id)
                self.showNextManualOrAnalyze()
            }
        }
    }

    private func showNextManualOrAnalyze() {
        guard let next = stemManual.first else {
            analyzeStems()
            return
        }
        stemFocus = next
        stemOffsetText = "0"
        let name = stemTracks.first { $0.id == next }?.name ?? ""
        let score = stemTracks.first { $0.id == next }?.alignScore ?? 0
        stage = "Alineación manual"
        step = 3
        detail = String(format: "%@ · score %.2f", name, score)
        screen = .stemsOffset
    }

    private func analyzeStems() {
        let pending = stemTracks.filter { $0.category != .reference }
        guard !pending.isEmpty else {
            fail("No quedaron stems para mezclar.")
            screen = .stemsReview
            return
        }
        job += 1
        let token = job
        screen = .processing
        stage = "Analizando stems…"
        step = 4
        fraction = 0.3
        detail = "\(pending.count) stems"
        busy = true
        backend.resetCancel()
        backend.perform { [backend] () -> [(UUID, MixAnalysis)] in
            var out: [(UUID, MixAnalysis)] = []
            for (index, track) in pending.enumerated() {
                let analysis = try backend.analyze(track.url) { _ in }
                out.append((track.id, analysis))
                _ = index
            }
            return out
        } completion: { [weak self] result in
            guard let self, self.job == token else { return }
            self.busy = false
            switch result {
            case .failure(let error):
                if error.localizedDescription == "Cancelado" { self.goHome(); return }
                self.fail(error.localizedDescription)
                self.screen = .stemsReview
            case .success(let rows):
                for row in rows {
                    if let index = self.stemTracks.firstIndex(where: { $0.id == row.0 }) {
                        self.stemTracks[index].analysis = row.1
                        if row.1.sr > 0 { self.sourceSR = row.1.sr }
                    }
                }
                self.masteringStems = true
                self.stage = "Elige loudness"
                self.step = 6
                self.detail = "Habitual -10 recomendado"
                self.screen = .stemsLoudness
            }
        }
    }

    private func renderStemDesk(tag: String, keepBase: Bool) {
        let mixable = stemTracks.filter { $0.category != nil && $0.category != .reference }
        guard !mixable.isEmpty, let dir = prepareStemWork() else { return }
        let vocal = StemLogic.median(mixable.filter { $0.category?.isVocal == true }.map { $0.measure.rmsDB })
        let anySolo = mixable.contains { $0.edit.solo }
        let plan: [(StemTrack, [String], Bool)] = mixable.map { track in
            let silent = track.edit.mute || (anySolo && !track.edit.solo)
            let filters = StemLogic.stemFilters(category: track.category!, measure: track.measure, edit: track.edit,
                                                offsetSeconds: track.offsetSeconds, vocalMedian: vocal, silent: silent)
            return (track, filters, silent)
        }
        job += 1
        let token = job
        playback.stop()
        screen = .processing
        stage = "Mezclando stems…"
        step = 7
        fraction = 0.4
        detail = tag
        busy = true
        let rate = selectedRate
        let wanted = target
        backend.resetCancel()
        backend.perform { [backend] () -> (PreviewPayload, [Float], [URL]) in
            var rendered: [URL] = []
            var kept: [URL] = []
            for (index, item) in plan.enumerated() {
                let out = dir.appendingPathComponent(String(format: "%@_%02d.wav", tag, index + 1))
                let chain = item.1.isEmpty ? "anull" : item.1.joined(separator: ",")
                try backend.render(input: item.0.url, output: out, filter: chain, sampleRate: rate, onFraction: nil)
                rendered.append(out)
                if !item.2 { kept.append(out) }
            }
            let mixed = dir.appendingPathComponent("\(tag)_mix.wav")
            try backend.amix(inputs: rendered, output: mixed, sampleRate: rate)
            let mixAnalysis = try backend.analyze(mixed, onFraction: nil)
            let master = MixLogic.adaptiveMixFilters(mixAnalysis.snapshot)
            let payload = try MixPipeline.build(source: mixed, directory: dir, filters: master, tag: tag, target: wanted,
                                                sampleRate: rate, backend: backend) { _ in }
            let peaks = backend.waveform(payload.url, bins: 160)
            return (payload, peaks, kept)
        } completion: { [weak self] result in
            guard let self, self.job == token else { return }
            self.busy = false
            switch result {
            case .failure(let error):
                if error.localizedDescription == "Cancelado" { self.goHome(); return }
                self.fail(error.localizedDescription)
                self.screen = self.currentURL == nil ? .stemsLoudness : .stemsDesk
            case .success(let packed):
                self.currentURL = packed.0.url
                self.stemProcessed = packed.2
                self.peaks = packed.1
                if keepBase || self.stemBaseURL == nil { self.stemBaseURL = packed.0.url }
                self.pending = false
                self.stage = "Mesa STEMS"
                self.step = 8
                self.fraction = 0.85
                self.detail = packed.0.url.lastPathComponent
                self.screen = .stemsDesk
                self.stemHearingA = false
            }
        }
    }

    private func prepareStemWork() -> URL? {
        if let stemWork { return stemWork }
        let dir = caches().appendingPathComponent("Stems/\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            fail("No se pudo crear la carpeta de trabajo.")
            return nil
        }
        stemWork = dir
        return dir
    }

    private func snapshot() -> StemDeskSnapshot {
        var edits: [UUID: StemLogic.Edit] = [:]
        var offsets: [UUID: Double] = [:]
        for track in stemTracks {
            edits[track.id] = track.edit
            offsets[track.id] = track.offsetSeconds
        }
        return StemDeskSnapshot(edits: edits, offsets: offsets)
    }

    private func pushHistory() {
        stemHistory.append(snapshot())
    }

    private func indexForPhrase(_ phrase: StemLogic.Phrase) -> Int? {
        if let name = phrase.fileName, let index = stemTracks.firstIndex(where: { $0.name == name }) { return index }
        return stemTracks.firstIndex { $0.category == phrase.category }
    }

    private func safeTag(_ instruction: String) -> String {
        let folded = instruction.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        var out = ""
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) { out.append(Character(scalar)) }
            else if !out.hasSuffix("_") { out.append("_") }
        }
        while out.hasPrefix("_") { out.removeFirst() }
        while out.hasSuffix("_") { out.removeLast() }
        if out.count > 24 { out = String(out.prefix(24)) }
        return out.isEmpty ? "Ajuste" : out
    }
}
