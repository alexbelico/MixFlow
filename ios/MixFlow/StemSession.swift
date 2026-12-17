import Foundation

struct StemTrack: Identifiable {
    let id = UUID()
    var url: URL
    var name: String
    var category: StemLogic.Category?
    var isAlignmentReference = false
    var offsetSeconds = 0.0
    var alignScore: Double?
    var alignMeasured = false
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
            let dest = inbox.appendingPathComponent(StemLogic.uniqueStemFileName(token: UUID().uuidString, original: safeFile(url.lastPathComponent)))
            do {
                if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
                try FileManager.default.copyItem(at: url, to: dest)
            } catch {
                fail("No se pudo copiar \(url.lastPathComponent).")
                return
            }
            let category = StemLogic.classify(fileName: url.lastPathComponent)
            tracks.append(StemTrack(url: dest, name: url.lastPathComponent, category: category,
                                    isAlignmentReference: category == .reference))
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
        stemTracks[index].isAlignmentReference = category == .reference
        if category == .reference { stemRefID = id }
        else if stemRefID == id { stemRefID = stemTracks.first { $0.isAlignmentReference }?.id }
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
            for index in stemTracks.indices {
                stemTracks[index].isAlignmentReference = stemTracks[index].id == id || stemTracks[index].category == .reference
            }
            assignStem(id, .reference)
            stemRefID = id
            runAlignment()
        } else {
            stemRefID = nil
            stemTracks.indices.forEach {
                stemTracks[$0].offsetSeconds = 0
                stemTracks[$0].needsManual = false
                stemTracks[$0].alignMeasured = false
                stemTracks[$0].alignScore = nil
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
        guard stemFinalizing else { return }
        renderFinalMaster()
    }

    func submitStemFeedback() {
        let raw = feedback.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        let tracks = stemTracks.filter { $0.category != nil && $0.category != .reference && !$0.isAlignmentReference }.map { ($0.name, $0.category!) }
        let last = stemTracks.first { $0.id == stemFocus }?.category
        guard let located = StemLogic.interpret(raw: raw, tracks: tracks, last: last, current: StemLogic.Edit()) else {
            fail("No pude ver a qué stem va:\n\"\(raw)\"\nPrueba: “bájale al beat”, “súbele a la voz”, “más brillo en los adlibs”.")
            return
        }
        guard let index = indexForPhrase(located) else {
            fail("No hay un stem en \(located.category.rawValue).")
            return
        }
        guard let phrase = StemLogic.interpret(raw: raw, tracks: tracks, last: last, current: stemTracks[index].edit) else { return }
        pushHistory()
        stemTracks[index].edit = phrase.edit
        stemFocus = stemTracks[index].id
        feedback = ""
        stemRenderTicket += 1
        stemPlayAfterRender = true
        renderStemDesk(tag: "ADJ_\(safeTag(raw))", keepBase: false)
    }

    func nudgeStem(_ id: UUID, gain: Double? = nil, bright: Double? = nil, body: Double? = nil, mute: Bool? = nil, solo: Bool? = nil) {
        guard let index = stemTracks.firstIndex(where: { $0.id == id }) else { return }
        if let gain { stemTracks[index].edit.gain = gain }
        if let bright { stemTracks[index].edit.bright = bright }
        if let body { stemTracks[index].edit.body = body }
        if let mute { stemTracks[index].edit.mute = mute }
        if let solo { stemTracks[index].edit.solo = solo }
        scheduleStemRender()
    }

    func previewStemDesk() {
        stemRenderTicket += 1
        stemPlayAfterRender = true
        pushHistory()
        renderStemDesk(tag: "KNOB_\(stemHistory.count)", keepBase: false)
    }

    func scheduleStemRender() {
        stemPlayAfterRender = true
        stemRenderTicket += 1
        let ticket = stemRenderTicket
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self, ticket == self.stemRenderTicket else { return }
            if self.busy {
                self.stemRenderAgain = true
                return
            }
            self.pushHistory()
            self.renderStemDesk(tag: "KNOB_\(self.stemHistory.count)", keepBase: false)
        }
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
        stemPlayAfterRender = true
        renderStemDesk(tag: String(format: "UNDO_%02d", stemHistory.count), keepBase: false)
    }

    func playStemPreview() {
        stemHearingA = false
        guard let currentURL else { return }
        playback.load(currentURL)
        playback.play(from: 0, volume: 1)
    }

    func playStemAB(first: Bool) {
        if first && stemAB.sameFile {
            fail("A y B todavía son el mismo audio. Mueve un fader o escribe una frase para generar B.")
            return
        }
        let path = first ? stemAB.firstAccepted : stemAB.latest
        guard let path else { return }
        stemHearingA = first
        playback.load(URL(fileURLWithPath: path))
        playback.play(from: 0, volume: 1)
    }

    func auditionStem(_ id: UUID, processed: Bool) {
        guard let source = stemSources().first(where: { $0.id == id.uuidString }),
              let track = stemTracks.first(where: { $0.id == id }),
              !source.reference else { return }
        stemPlayAfterRender = false
        stemAudition += 1
        let token = stemAudition
        let filters = StemLogic.auditionFilters(source, processed: processed)
        if filters.isEmpty {
            playback.load(track.url)
            playback.play(from: 0, volume: 1)
            return
        }
        let dir = prepareStemWork()
        guard let dir else { return }
        let out = dir.appendingPathComponent("audition-\(token).wav")
        let chain = filters.joined(separator: ",")
        let rate = selectedRate
        backend.resetCancel()
        backend.perform { [backend] in
            try backend.render(input: track.url, output: out, filter: chain, sampleRate: rate, onFraction: nil)
            return out
        } completion: { [weak self] result in
            guard let self, self.stemAudition == token else { return }
            if case .success(let url) = result {
                self.playback.load(url)
                self.playback.play(from: 0, volume: 1)
            } else if case .failure(let error) = result {
                self.fail(error.localizedDescription)
            }
        }
    }

    func acceptStems() {
        guard stemPremasterURL != nil || currentURL != nil else { return }
        playback.stop()
        stemFinalizing = true
        stage = "Elige loudness"
        step = 8
        fraction = 0.9
        detail = "Habitual -10 recomendado. La mesa no estaba normalizada."
        screen = .stemsLoudness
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
        let others = stemTracks.filter { $0.id != refID && !$0.isAlignmentReference && $0.category != .reference }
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
                    self.stemTracks[index].alignMeasured = true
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
        let pending = stemTracks.filter { $0.category != .reference && !$0.isAlignmentReference }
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
                self.stemFinalizing = false
                self.stemPlayAfterRender = true
                self.stage = "Mesa STEMS"
                self.step = 7
                self.detail = "Sin loudness todavía"
                self.renderStemDesk(tag: "PREVIEW_01", keepBase: true)
            }
        }
    }

    private func stemSources() -> [StemLogic.StemSource] {
        stemTracks.map {
            StemLogic.StemSource(id: $0.id.uuidString, name: $0.name, category: $0.category,
                                 reference: $0.isAlignmentReference || $0.category == .reference,
                                 offsetSeconds: $0.offsetSeconds, measure: $0.measure, edit: $0.edit)
        }
    }

    private func renderStemDesk(tag: String, keepBase: Bool) {
        let planned = StemLogic.plan(stemSources())
        let audible = planned.filter(\.included)
        guard planned.contains(where: { $0.category != nil }) else { return }
        guard let dir = prepareStemWork() else { return }
        let lines = planned.map { item in
            "\(item.name): \(item.included ? item.summary : item.summary) [\(item.filters.joined(separator: " | "))]"
        }
        stemFilterLog = lines.joined(separator: "\n")
        print("STEMS plan\n\(stemFilterLog)")
        let byID = Dictionary(uniqueKeysWithValues: stemTracks.map { ($0.id.uuidString, $0) })
        job += 1
        let token = job
        playback.stop()
        screen = .processing
        stage = audible.isEmpty ? "Todo en mute…" : "Mezclando stems…"
        step = 7
        fraction = 0.4
        detail = tag
        busy = true
        let rate = selectedRate
        let playAfter = stemPlayAfterRender
        backend.resetCancel()
        backend.perform { [backend] () -> (URL, URL, [Float], [URL]) in
            if audible.isEmpty {
                let seed = planned.compactMap { byID[$0.id] }.first { $0.category != .reference && !$0.isAlignmentReference }
                guard let seed else { throw MixError("No hay stems para mezclar.") }
                let silent = dir.appendingPathComponent("\(tag)_silence.wav")
                try backend.render(input: seed.url, output: silent, filter: "volume=0", sampleRate: rate, onFraction: nil)
                let heard = dir.appendingPathComponent("heard-\(UUID().uuidString).wav")
                try FileManager.default.copyItem(at: silent, to: heard)
                return (heard, heard, [], [])
            }
            var rendered: [URL] = []
            var kept: [URL] = []
            for (index, item) in audible.enumerated() {
                guard let track = byID[item.id] else { continue }
                let out = dir.appendingPathComponent(String(format: "%@_%02d.wav", tag, index + 1))
                let chain = item.filters.isEmpty ? "anull" : item.filters.joined(separator: ",")
                print("STEMS render \(track.name) \(chain)")
                try backend.render(input: track.url, output: out, filter: chain, sampleRate: rate, onFraction: nil)
                rendered.append(out)
                kept.append(out)
            }
            guard !rendered.isEmpty else { throw MixError("No hay stems para mezclar.") }
            let mixed = dir.appendingPathComponent("\(tag)_mix.wav")
            try backend.amix(inputs: rendered, output: mixed, sampleRate: rate)
            let mixAnalysis = try backend.analyze(mixed, onFraction: nil)
            let master = MixLogic.adaptiveMixFilters(mixAnalysis.snapshot)
            let premaster = dir.appendingPathComponent("\(tag)_premaster.wav")
            let masterChain = master.joined(separator: ",")
            try backend.render(input: mixed, output: premaster, filter: masterChain, sampleRate: rate, onFraction: nil)
            let desk = dir.appendingPathComponent("\(tag)_desk.wav")
            try backend.render(input: premaster, output: desk, filter: StemLogic.safetyLimiter, sampleRate: rate, onFraction: nil)
            let heard = dir.appendingPathComponent("heard-\(UUID().uuidString).wav")
            try FileManager.default.copyItem(at: desk, to: heard)
            let peaks = backend.waveform(heard, bins: 160)
            print("STEMS desk chain \(StemLogic.deskPlaybackChain(master).joined(separator: ","))")
            return (heard, premaster, peaks, kept)
        } completion: { [weak self] result in
            guard let self, self.job == token else { return }
            self.busy = false
            switch result {
            case .failure(let error):
                if error.localizedDescription == "Cancelado" { self.goHome(); return }
                self.fail(error.localizedDescription)
                self.screen = .stemsDesk
            case .success(let packed):
                self.stemPremasterURL = packed.1
                self.stemAB.commit(path: packed.0.path, acceptingFirst: keepBase)
                self.stemBaseURL = self.stemAB.firstAccepted.map { URL(fileURLWithPath: $0) }
                self.currentURL = URL(fileURLWithPath: self.stemAB.latest ?? packed.0.path)
                self.stemProcessed = packed.3
                self.peaks = packed.2
                self.pending = false
                self.stage = "Mesa STEMS"
                self.step = 8
                self.fraction = 0.85
                self.detail = self.currentURL?.lastPathComponent ?? tag
                self.screen = .stemsDesk
                self.stemHearingA = false
                if playAfter, let latest = self.currentURL {
                    self.stemPlayAfterRender = false
                    self.playback.load(latest)
                    self.playback.play(from: 0, volume: 1)
                }
            }
            if self.stemRenderAgain {
                self.stemRenderAgain = false
                self.stemPlayAfterRender = true
                self.renderStemDesk(tag: "KNOB_\(self.stemHistory.count)", keepBase: false)
            }
        }
    }

    private func renderFinalMaster() {
        guard let premaster = stemPremasterURL, let dir = stemWork else {
            fail("No hay mezcla para masterizar.")
            return
        }
        job += 1
        let token = job
        playback.stop()
        screen = .processing
        stage = target == nil ? "Exportando sin normalizar…" : "Normalizando loudness…"
        step = 9
        fraction = 0.92
        detail = target.map { "\($0) LUFS" } ?? "Sin normalizar"
        busy = true
        let wanted = target
        let rate = selectedRate
        backend.resetCancel()
        backend.perform { [backend] () -> URL in
            let out = dir.appendingPathComponent("FINAL_MASTER.wav")
            if wanted == nil {
                try backend.render(input: premaster, output: out, filter: StemLogic.safetyLimiter, sampleRate: rate, onFraction: nil)
                return out
            }
            let payload = try MixPipeline.build(source: premaster, directory: dir, filters: [], tag: "FINAL", target: wanted,
                                                sampleRate: rate, backend: backend) { _ in }
            return payload.url
        } completion: { [weak self] result in
            guard let self, self.job == token else { return }
            self.busy = false
            switch result {
            case .failure(let error):
                if error.localizedDescription == "Cancelado" { self.goHome(); return }
                self.fail(error.localizedDescription)
                self.screen = .stemsLoudness
            case .success(let url):
                let docs = self.documents()
                try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
                let dest = self.versioned(folder: docs, stem: "MixFlow_STEMS")
                do {
                    if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
                    try FileManager.default.copyItem(at: url, to: dest)
                } catch {
                    self.fail("No se pudo guardar el master. \(error.localizedDescription)")
                    self.screen = .stemsLoudness
                    return
                }
                self.masterURL = dest
                self.currentURL = dest
                self.stage = "Master listo"
                self.step = 9
                self.fraction = 1
                self.detail = dest.lastPathComponent
                self.screen = .done
                self.notice = .exportStems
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
        if let name = phrase.fileName, let index = stemTracks.firstIndex(where: { $0.name == name && !$0.isAlignmentReference && $0.category != .reference }) { return index }
        return stemTracks.firstIndex { $0.category == phrase.category && !$0.isAlignmentReference }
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
