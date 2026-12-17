import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @EnvironmentObject private var session: MixSession
    @State private var importing = false
    @State private var dropTarget = false

    var body: some View {
        VStack(spacing: 0) {
            MixHeader(showMezcla: session.screen != .home)
            HStack {
                Button("← Inicio") { session.goHome() }
                    .font(.system(size: 14))
                    .foregroundStyle(MixTheme.muted)
                    .buttonStyle(.plain)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 6)
            StepBar(title: session.stageTitle, detail: session.stageDetail, fraction: session.stageFraction)
            ScrollView {
                content
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(maxWidth: 920)
                    .frame(maxWidth: .infinity)
            }
        }
        .background(MixTheme.bg.ignoresSafeArea())
        .onDrop(of: [.fileURL, .audio, .wav, .mp3, .mpeg4Audio], isTargeted: $dropTarget) { providers in
            session.handleProviders(providers)
            return true
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: UTType.mixAudio, allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                session.importFile(url)
            }
        }
        .alert(item: $session.alert) { alert in
            if alert.showsCancel {
                return Alert(
                    title: Text(alert.title),
                    message: Text(alert.message),
                    primaryButton: .default(Text(alert.confirmTitle)) { alert.onConfirm?() },
                    secondaryButton: .cancel(Text("Cancelar")))
            }
            return Alert(title: Text(alert.title), message: Text(alert.message),
                         dismissButton: .default(Text("OK")) { alert.onConfirm?() })
        }
        .overlay {
            if dropTarget {
                Rectangle().stroke(MixTheme.redSoft, lineWidth: 2).padding(8)
            }
        }
        .environment(\.openImporter, { importing = true })
    }
}

private struct OpenImporterKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}
extension EnvironmentValues {
    var openImporter: () -> Void {
        get { self[OpenImporterKey.self] }
        set { self[OpenImporterKey.self] = newValue }
    }
}

private extension RootView {
    @ViewBuilder var content: some View {
        switch session.screen {
        case .home: HomeScreen()
        case .analyzing: AnalyzingScreen()
        case .loudness: LoudnessScreen()
        case .processing: ProcessingScreen()
        case .preview: PreviewScreen()
        case .done: DoneScreen()
        }
    }
}

struct HomeScreen: View {
    @Environment(\.openImporter) private var openImporter
    @Environment(\.horizontalSizeClass) private var size
    var body: some View {
        MixCard {
            Text("Mezcla y mastering local")
                .font(.system(size: 20, weight: .semibold))
            Text("Analiza → procesa → preview → feedback → exporta.  Originales intactos · 100% local.")
                .font(.system(size: 14))
                .foregroundStyle(MixTheme.muted)
                .padding(.top, 6)
            Group {
                if size == .compact {
                    VStack(spacing: 16) { mezclaColumn; stemsColumn }
                } else {
                    HStack(alignment: .top, spacing: 16) { mezclaColumn; stemsColumn }
                }
            }
            .padding(.top, 16)
            Text("Arrastra archivos aquí")
                .font(.system(size: 16, weight: .semibold))
                .padding(.top, 18)
            Text("1 archivo = MEZCLA  ·  varios = STEMS  ·  WAV / FLAC / MP3 / M4A / OGG / AIFF")
                .font(.system(size: 13))
                .foregroundStyle(MixTheme.muted)
                .padding(.top, 4)
            HomeWave()
                .frame(height: 96)
                .padding(.top, 10)
        }
    }

    private var mezclaColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            PrimaryButton(title: "MEZCLA", systemImage: "play.fill", action: openImporter)
            Text("Para un archivo estéreo ya mezclado.\nLoudness, EQ/dinámica y master con feedback en lenguaje natural.")
                .font(.system(size: 13))
                .foregroundStyle(MixTheme.muted)
        }
    }

    private var stemsColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 4) {
                Text("STEMS")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(MixTheme.redSoft.opacity(0.55))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color(white: 0.04))
                    .overlay(Rectangle().stroke(MixTheme.red.opacity(0.45), lineWidth: 1))
                Text("Próximamente")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(MixTheme.muted2)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("STEMS, próximamente")
            Text("Para stems separados (voces, beat…).\nMute/Solo/Gain, afinar, alinear y exportar master + voces procesadas.")
                .font(.system(size: 13))
                .foregroundStyle(MixTheme.muted)
        }
    }
}

struct HomeWave: View {
    var body: some View {
        Canvas { context, size in
            var rng = SeededRandom(seed: 42)
            let mid = size.height / 2
            var x: CGFloat = 0
            var i = 0
            while x < size.width {
                let amp = 6 + 40 * abs(sin(Double(i) * 0.09)) * (0.4 + 0.6 * rng.next())
                var bar = Path()
                bar.move(to: CGPoint(x: x, y: mid - amp))
                bar.addLine(to: CGPoint(x: x, y: mid + amp))
                context.stroke(bar, with: .color(MixTheme.red), lineWidth: 2)
                x += 3
                i += 1
            }
        }
        .background(Color(white: 0.04))
        .overlay(alignment: .bottom) {
            Text("MIXFLOW  ·  READY")
                .font(.system(size: 10))
                .foregroundStyle(MixTheme.muted2)
                .padding(.bottom, 6)
        }
    }
}

struct AnalyzingScreen: View {
    @EnvironmentObject private var session: MixSession
    var body: some View {
        MixCard {
            Text("Analizando\n\(session.fileName)")
                .font(.system(size: 16))
                .foregroundStyle(MixTheme.muted)
            ProgressView()
                .tint(MixTheme.redSoft)
                .padding(.top, 16)
        }
    }
}

struct LoudnessScreen: View {
    @EnvironmentObject private var session: MixSession
    @State private var custom = ""
    @State private var showCustom = false
    @State private var showPresets = false
    @State private var presetName = ""

    var body: some View {
        let analysis = session.analysis
        let lufs = analysis?.loudness["input_i"]
        let tp = analysis?.loudness["input_tp"]
        let rec = MixLogic.recommendLoudness(analysis)
        MixCard {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.fileName.uppercased())
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(2)
                    Text(metaLine)
                        .font(.system(size: 12))
                        .foregroundStyle(MixTheme.muted)
                }
                Spacer()
            }
            Divider().overlay(MixTheme.div).padding(.vertical, 12)
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("INTEGRATED").font(.system(size: 10, weight: .medium)).foregroundStyle(MixTheme.muted)
                    Text(lufs.map { String(format: "%.1f LUFS", $0) } ?? "—")
                        .font(.system(size: 32, weight: .black))
                    Text(MixTheme.clock(analysis?.duration ?? 0))
                        .font(.system(size: 12))
                        .foregroundStyle(MixTheme.muted)
                }
                Rectangle().fill(MixTheme.div).frame(width: 1, height: 72).padding(.horizontal, 12)
                VStack(alignment: .leading, spacing: 2) {
                    Text("TRUE PEAK").font(.system(size: 10, weight: .medium)).foregroundStyle(MixTheme.muted)
                    Text(tp.map { String(format: "%.1f dBTP", $0) } ?? "—")
                        .font(.system(size: 32, weight: .black))
                    Text("MAX: -1.0 dBTP")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(MixTheme.redSoft)
                }
                Spacer()
                LUFSRing(lufs: lufs)
            }
            Text("SUGERENCIA: \(rec.label) (\(MixLogic.pythonDefaultFloat(rec.target)) LUFS)")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(MixTheme.redSoft)
                .padding(.top, 14)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(MixLogic.presets, id: \.target) { item in
                    let title = "\(item.label) \(Int(item.target))"
                    if item.target == rec.target {
                        PrimaryButton(title: title) { session.pickLoudness(item.target) }
                    } else {
                        GhostButton(title: title) { session.pickLoudness(item.target) }
                    }
                }
            }
            .padding(.top, 8)
            HStack(spacing: 8) {
                GhostButton(title: "Personalizado…") { showCustom = true }
                GhostButton(title: "Sin normalizar") { session.pickLoudness(nil) }
                GhostButton(title: "Presets…") { showPresets = true }
            }
            .padding(.top, 8)
            Text("Sample rate: \(session.analysis?.sampleRate ?? 44100) Hz (fuente)")
                .font(.system(size: 12))
                .foregroundStyle(MixTheme.muted)
                .padding(.top, 12)
            HStack(spacing: 8) {
                ForEach(SampleRateChoice.allCases) { choice in
                    GhostButton(title: choice.title, selected: session.sampleRateChoice == choice) {
                        session.sampleRateChoice = choice
                    }
                }
            }
        }
        .alert("Loudness", isPresented: $showCustom) {
            TextField("-30 a -5", text: $custom)
                .keyboardType(.numbersAndPunctuation)
            Button("OK") { session.chooseCustom(custom) }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Objetivo LUFS (-30 a -5):")
        }
        .sheet(isPresented: $showPresets) {
            PresetSheet(name: $presetName)
        }
    }

    private var metaLine: String {
        let bits = session.analysis?.bits ?? 24
        let sr = session.analysis?.sampleRate ?? 44100
        let ch = session.analysis?.channels ?? 2
        let chText = ch == 2 ? "Stereo" : "\(ch) ch"
        return "\(bits)-bit / \(MixTheme.kHz(sr)) / \(chText)"
    }
}

struct PresetSheet: View {
    @EnvironmentObject private var session: MixSession
    @Environment(\.dismiss) private var dismiss
    @Binding var name: String
    var body: some View {
        NavigationView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Disponibles: \(session.presets.keys.sorted().joined(separator: ", ").nilIfEmpty ?? "(ninguno)")")
                    .font(.system(size: 13))
                    .foregroundStyle(MixTheme.muted)
                TextField("Nombre del preset", text: $name)
                    .textFieldStyle(.roundedBorder)
                Button("Guardar o cargar") {
                    session.savePreset(name: name)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(MixTheme.red)
                ForEach(session.presets.keys.sorted(), id: \.self) { key in
                    Button("\(key)  ·  \(session.presets[key].map { String(format: "%.1f LUFS", $0) } ?? "sin norm.")") {
                        session.loadPreset(key)
                        dismiss()
                    }
                    .foregroundStyle(MixTheme.fg)
                }
                Spacer()
            }
            .padding()
            .background(MixTheme.bg.ignoresSafeArea())
            .navigationTitle("Presets")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cerrar") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }
}

struct ProcessingScreen: View {
    @EnvironmentObject private var session: MixSession
    var body: some View {
        MixCard {
            Text("Aplicando EQ / dinámica y loudness…")
                .font(.system(size: 16))
                .foregroundStyle(MixTheme.muted)
            ProgressView(value: min(1, max(0.02, session.stageFraction)))
                .tint(MixTheme.redSoft)
                .padding(.top, 16)
        }
    }
}

struct PreviewScreen: View {
    @EnvironmentObject private var session: MixSession
    @State private var note = ""
    @State private var playingPreview = true

    var body: some View {
        let shown = session.previewAnalysis ?? session.analysis
        let lufs = shown?.loudness["input_i"]
        let tp = shown?.loudness["input_tp"]
        let target = session.loudnessTarget
        MixCard {
            VStack(alignment: .leading, spacing: 2) {
                Text((session.previewURL?.lastPathComponent ?? session.fileName).uppercased())
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(2)
                Text(metaLine(shown))
                    .font(.system(size: 12))
                    .foregroundStyle(MixTheme.muted)
                if session.pending {
                    Text("AJUSTE PENDIENTE")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(MixTheme.redSoft)
                    if !session.pendingNote.isEmpty {
                        Text("“\(session.pendingNote)”")
                            .font(.system(size: 12))
                            .foregroundStyle(MixTheme.muted)
                    }
                }
            }
            Divider().overlay(MixTheme.div).padding(.vertical, 10)
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("INTEGRATED").font(.system(size: 10)).foregroundStyle(MixTheme.muted)
                    Text(lufs.map { String(format: "%.1f LUFS", $0) } ?? "— LUFS")
                        .font(.system(size: 30, weight: .black))
                    Text("TARGET: \(target.map { String(format: "%.1f LUFS", $0) } ?? "sin normalizar")")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(MixTheme.redSoft)
                    Text(MixTheme.clock(shown?.duration ?? session.playback.duration))
                        .font(.system(size: 12))
                        .foregroundStyle(MixTheme.muted)
                }
                Rectangle().fill(MixTheme.div).frame(width: 1, height: 78).padding(.horizontal, 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text("TRUE PEAK").font(.system(size: 10)).foregroundStyle(MixTheme.muted)
                    Text(tp.map { String(format: "%.1f dBTP", $0) } ?? "— dBTP")
                        .font(.system(size: 30, weight: .black))
                    Text("MAX: -1.0 dBTP")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(MixTheme.redSoft)
                }
                Spacer(minLength: 4)
                LUFSRing(lufs: lufs)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                PrimaryButton(title: "REPRODUCIR", systemImage: "play.fill") { playPreview() }
                GhostButton(title: session.playback.abSide.isEmpty ? "A/B" : session.playback.abSide, systemImage: "arrow.left.arrow.right") { toggleAB() }
                GhostButton(title: "DETENER", systemImage: "stop.fill") { session.playback.stop() }
                GhostButton(title: "ACEPTAR MASTER", systemImage: "pause.fill", danger: true) { session.acceptMaster() }
                GhostButton(title: "UNDO", systemImage: "arrow.uturn.backward") { session.undo() }
                GhostButton(title: "CAMBIAR LOUDNESS", systemImage: "slider.horizontal.3") {
                    session.playback.stop()
                    session.changeLoudness()
                }
            }
            .padding(.top, 14)
            WaveformView(envelope: session.envelope, position: session.playback.position, duration: session.playback.duration) { time in
                let resume = session.playback.isPlaying
                session.playback.seek(to: time, resume: resume)
            }
            .padding(.top, 12)
            HStack {
                Spacer()
                Text(liveText(lufs))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(MixTheme.redSoft)
            }
            TimelineView(position: session.playback.position, duration: session.playback.duration) { time in
                let resume = session.playback.isPlaying
                session.playback.seek(to: time, resume: resume)
            }
            HStack(spacing: 8) {
                Image(systemName: "sparkle")
                    .foregroundStyle(MixTheme.fg)
                TextField("Describe el ajuste que deseas aplicar… (ej: “más punch en los graves, menos harsh en los altos”)", text: $note)
                    .textFieldStyle(.plain)
                    .foregroundStyle(MixTheme.fg)
                    .submitLabel(.send)
                    .onSubmit { send() }
                Button { send() } label: {
                    Image(systemName: "arrow.right")
                        .foregroundStyle(MixTheme.fg)
                }
                .buttonStyle(.plain)
            }
            .padding(10)
            .background(MixTheme.input)
            .overlay(Rectangle().stroke(Color(white: 0.2), lineWidth: 1))
            .padding(.top, 12)
            HStack(spacing: 6) {
                Image(systemName: "bolt.fill").foregroundStyle(MixTheme.redSoft)
                Text("Usa lenguaje natural. MixFlow ajustará el master en consecuencia.")
                    .font(.system(size: 12))
                    .foregroundStyle(MixTheme.muted)
            }
            .padding(.top, 8)
        }
        .onAppear {
            session.playback.duration = shown?.duration ?? 0
        }
    }

    private func metaLine(_ analysis: MixAnalysis?) -> String {
        let bits = analysis?.bits ?? 24
        let sr = analysis?.sampleRate ?? 44100
        let ch = analysis?.channels ?? 2
        return "\(bits)-bit / \(MixTheme.kHz(sr)) / \(ch == 2 ? "Stereo" : "\(ch) ch")"
    }

    private func liveText(_ base: Double?) -> String {
        guard session.playback.isPlaying, let base, !session.envelope.isEmpty else { return "LUFS live: —" }
        let n = session.envelope.count
        let frac = session.playback.duration > 0 ? session.playback.position / session.playback.duration : 0
        let idx = min(n - 1, max(0, Int(frac * Double(n))))
        let delta = 20 * log10(max(Double(session.envelope[idx]), 1e-4) / 0.5)
        let live = base + max(-12, min(6, delta * 0.35))
        return String(format: "LUFS live ≈ %.1f", live)
    }

    private func playPreview() {
        guard let url = session.previewURL else { return }
        playingPreview = true
        session.playback.abSide = ""
        session.playback.toggle(url: url, gainDb: 0, from: session.playback.position)
    }

    private func toggleAB() {
        guard let preview = session.previewURL, let original = session.abOriginal else { return }
        playingPreview.toggle()
        if playingPreview {
            session.playback.abSide = "B"
            session.playback.play(url: preview, gainDb: session.gainPreview, from: session.playback.position)
        } else {
            session.playback.abSide = "A"
            session.playback.play(url: original, gainDb: session.gainOriginal, from: session.playback.position)
        }
    }

    private func send() {
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        session.submitFeedback(text)
        note = ""
    }
}

struct DoneScreen: View {
    @EnvironmentObject private var session: MixSession
    var body: some View {
        MixCard {
            Text("MASTER GUARDADO")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(MixTheme.redSoft)
            if let url = session.finalURL {
                Text(url.lastPathComponent)
                    .font(.system(size: 16, weight: .semibold))
                    .padding(.top, 8)
                Text("El WAV está en Archivos, dentro de MixFlow. También puedes compartirlo o copiarlo a otra carpeta.")
                    .font(.system(size: 13))
                    .foregroundStyle(MixTheme.muted)
                    .padding(.top, 6)
                PrimaryButton(title: "REPRODUCIR", systemImage: "play.fill") {
                    session.playback.play(url: url, gainDb: 0, from: 0)
                }
                .padding(.top, 12)
                ShareLink(item: url) {
                    Text("Compartir")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .foregroundStyle(MixTheme.fg)
                        .overlay(Rectangle().stroke(MixTheme.red, lineWidth: 1))
                }
                .padding(.top, 8)
                ExportButton(url: url)
                    .padding(.top, 8)
            }
            GhostButton(title: "Volver al inicio") { session.goHome() }
                .padding(.top, 12)
        }
    }
}

struct ExportButton: View {
    var url: URL
    @State private var show = false
    var body: some View {
        Button("Exportar a Archivos") { show = true }
            .font(.system(size: 14, weight: .semibold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .foregroundStyle(MixTheme.fg)
            .overlay(Rectangle().stroke(MixTheme.red, lineWidth: 1))
            .buttonStyle(.plain)
            .fileExporter(isPresented: $show, document: WavExport(url: url), contentType: .wav, defaultFilename: url.deletingPathExtension().lastPathComponent) { _ in }
    }
}

struct WavExport: FileDocument {
    static var readableContentTypes: [UTType] { [.wav] }
    var url: URL
    init(url: URL) { self.url = url }
    init(configuration: ReadConfiguration) throws { url = URL(fileURLWithPath: "") }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        try FileWrapper(url: url, options: .immediate)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
