import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @EnvironmentObject private var session: SessionModel

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                if session.screen == .home {
                    homeBrand(width: geo.size.width)
                } else {
                    header(width: geo.size.width)
                }
                status
                ScrollView {
                    Group {
                        switch session.screen {
                        case .home: HomeView()
                        case .loudness: LoudnessView()
                        case .processing: ProcessingView()
                        case .preview: PreviewView()
                        case .done: DoneView()
                        case .stemsReview: StemsReviewView()
                        case .stemsReference: StemsReferenceView()
                        case .stemsOffset: StemsOffsetView()
                        case .stemsLoudness: StemsLoudnessView()
                        case .stemsDesk: StemsDeskView()
                        }
                    }
                    .frame(maxWidth: min(1040, geo.size.width))
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, geo.size.width >= 700 ? 28 : 16)
                    .padding(.vertical, 12)
                }
                Text(AppVersion.label)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Theme.muted2)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 8)
                    .accessibilityLabel("Versión \(AppVersion.label)")
            }
            .environment(\.mixWidth, geo.size.width)
            .background(Theme.bg.ignoresSafeArea())
        }
        .sheet(item: $session.sheet) { item in
            switch item {
            case .custom: CustomLoudnessSheet()
            case .presets: PresetsSheet()
            }
        }
        .alert(alertTitle, isPresented: alertPresented) {
            switch session.notice {
            case .interpret:
                Button("Aplicar") { session.confirmFeedback() }
                Button("Cancelar", role: .cancel) {}
            case .exportStems:
                Button("Exportar stems") { session.exportProcessedStems() }
                Button("Solo el master", role: .cancel) {}
            default:
                Button("OK", role: .cancel) {}
            }
        } message: {
            Text(alertMessage)
        }
    }

    private var alertPresented: Binding<Bool> {
        Binding(get: { session.notice != nil }, set: { if !$0 { session.notice = nil } })
    }

    private var alertTitle: String {
        switch session.notice {
        case .warning: return "Loudness"
        case .interpret: return session.interpretAmbiguous ? "Interpretación (ambigua)" : "Interpretación"
        case .exportStems: return "Stems procesados"
        default: return "MixFlow"
        }
    }

    private var alertMessage: String {
        switch session.notice {
        case .error(let text): return text
        case .warning(let text): return text
        case .interpret: return session.interpretSummary
        case .exportStems: return "El master WAV ya está guardado. ¿También exportas los stems procesados?"
        case nil: return ""
        }
    }

    private func homeBrand(width: CGFloat) -> some View {
        let emblem: CGFloat = width >= 1000 ? 168 : (width >= 700 ? 136 : 92)
        let wordH: CGFloat = width >= 1000 ? 76 : (width >= 700 ? 62 : 40)
        return VStack(spacing: 0) {
            HStack(alignment: .center, spacing: width >= 700 ? 18 : 12) {
                Image("MFWEmblem")
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: emblem, height: emblem)
                    .accessibilityLabel("MFW")
                VStack(alignment: .leading, spacing: width >= 700 ? 6 : 3) {
                    Image("MixFlowWordmark")
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: wordH * 3, height: wordH)
                        .accessibilityLabel("MixFlow")
                    Text("CREATED BY ALEXMOET")
                        .font(.system(size: width >= 700 ? 15 : 11, weight: .semibold))
                        .tracking(width >= 700 ? 1.4 : 0.6)
                        .foregroundColor(Theme.red)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, width >= 700 ? 36 : 16)
            .padding(.bottom, width >= 700 ? 28 : 12)
            .padding(.horizontal, 16)
            Rectangle().fill(Theme.red).frame(height: 2)
        }
        .background(Color.black)
    }

    private func header(width: CGFloat) -> some View {
        // Emblem matches the old AM logo. The wordmark replaces only the white MIXFLOW line.
        let emblem: CGFloat = width >= 700 ? 78 : 52
        let wordH: CGFloat = width >= 700 ? 36 : 24
        let wordW = wordH * 3
        let pad: CGFloat = width >= 700 ? 24 : 14
        let showWave = width >= 700
        return VStack(spacing: 0) {
            HStack(alignment: .center, spacing: width >= 700 ? 14 : 10) {
                Image("MFWEmblem")
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: emblem, height: emblem)
                    .accessibilityLabel("MFW")
                VStack(alignment: .leading, spacing: width >= 700 ? 4 : 2) {
                    Image("MixFlowWordmark")
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: wordW, height: wordH)
                        .accessibilityLabel("MixFlow")
                    Text("CREATED BY ALEXMOET")
                        .font(.system(size: width >= 700 ? 12 : 9, weight: .semibold))
                        .tracking(width >= 700 ? 1.6 : 0.8)
                        .foregroundColor(Theme.red)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                Spacer(minLength: 8)
                if showWave {
                    HStack(alignment: .center, spacing: 10) {
                        if session.headerMode == "mezcla" || session.headerMode == "stems" {
                            Text(session.headerMode == "stems" ? "STEMS" : "MEZCLA")
                                .font(.system(size: width >= 1000 ? 18 : 15, weight: .black))
                                .foregroundColor(Theme.red)
                        }
                        DecorativeWave(bars: width >= 1000 ? 26 : 18)
                            .frame(width: width >= 1000 ? 140 : 96, height: 40)
                    }
                }
            }
            .padding(.horizontal, pad)
            .padding(.vertical, width >= 700 ? 10 : 8)
            Rectangle().fill(Theme.red).frame(height: 2)
        }
        .background(Color.black)
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 4) {
            if session.screen != .home {
                HStack {
                    Button(action: session.goHome) {
                        Text("← Inicio")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(Theme.muted)
                            .frame(minHeight: 36)
                    }
                    .buttonStyle(.plain)
                    Spacer(minLength: 8)
                }
            }
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
            ProgressRule(fraction: bar)
            if !session.detail.isEmpty {
                Text(session.detail)
                    .font(.system(size: 13))
                    .foregroundColor(Theme.muted)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }

    private var title: String {
        if let step = session.step { return "\(session.stage)  ·  \(step)/\(MixLogic.totalSteps)" }
        return session.stage
    }

    private var bar: Double {
        if session.screen == .processing { return session.fraction }
        if let step = session.step { return Double(step) / Double(MixLogic.totalSteps) }
        return 0
    }
}

struct HomeView: View {
    @EnvironmentObject private var session: SessionModel
    @Environment(\.mixWidth) private var width
    @State private var dropTarget = false

    var body: some View {
        Card {
            Text("Mezcla y mastering local")
                .font(.system(size: width >= 700 ? 22 : 18, weight: .semibold))
                .foregroundColor(.white)
            Text("Analiza → procesa → preview → feedback → exporta.  Originales intactos · 100% local.")
                .font(.system(size: 15))
                .foregroundColor(Theme.muted)
                .padding(.top, 6)
                .fixedSize(horizontal: false, vertical: true)
            modeRow.padding(.top, 16)
            Text("Toca MEZCLA para elegir tu archivo")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.white)
                .padding(.top, 18)
            Text("WAV / FLAC / MP3 / M4A / OGG / AIFF")
                .font(.system(size: 14))
                .foregroundColor(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            ZStack {
                Theme.track
                DecorativeWave(bars: width >= 700 ? 90 : 48)
                Text("MIXFLOW  ·  READY")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(Theme.muted2)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 6)
            }
            .frame(height: width >= 700 ? 120 : 88)
            .overlay(RoundedRectangle(cornerRadius: 2).stroke(dropTarget ? Theme.red : Color.clear, lineWidth: 1))
            .padding(.top, 12)
        }
        .onDrop(of: [UTType.fileURL, UTType.audio], isTargeted: $dropTarget) { providers in
            loadDrop(providers)
        }
    }

    @ViewBuilder private var modeRow: some View {
        if width >= 760 {
            HStack(alignment: .top, spacing: 18) {
                mezclaColumn
                stemsColumn
            }
        } else {
            VStack(alignment: .leading, spacing: 16) {
                mezclaColumn
                stemsColumn
            }
        }
    }

    private var mezclaColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            TouchButton(title: "▶   MEZCLA", filled: true) { session.beginImport() }
            Text("Para un archivo estéreo ya mezclado.\nLoudness, EQ/dinámica y master con feedback en lenguaje natural.")
                .font(.system(size: 15))
                .foregroundColor(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var stemsColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            TouchButton(title: "▶   STEMS", filled: true) { session.beginStemsImport() }
            Text("Varios stems. Se corrige solo lo que el análisis mide, se mezclan y pasan por el master.")
                .font(.system(size: 15))
                .foregroundColor(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func loadDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }
        if providers.count > 1 {
            collectDrop(providers, stems: true)
            return true
        }
        guard let provider = providers.first else { return false }
        let type = UTType.fileURL.identifier
        if provider.hasItemConformingToTypeIdentifier(type) {
            provider.loadItem(forTypeIdentifier: type, options: nil) { item, _ in
                let url: URL?
                if let u = item as? URL { url = u }
                else if let ns = item as? NSURL { url = ns as URL }
                else if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
                else { url = nil }
                if let url {
                    DispatchQueue.main.async { session.importURL(url) }
                }
            }
            return true
        }
        return false
    }

    private func collectDrop(_ providers: [NSItemProvider], stems: Bool) {
        let bag = DropBag()
        let group = DispatchGroup()
        let type = UTType.fileURL.identifier
        for provider in providers where provider.hasItemConformingToTypeIdentifier(type) {
            group.enter()
            provider.loadItem(forTypeIdentifier: type, options: nil) { item, _ in
                let url: URL?
                if let u = item as? URL { url = u }
                else if let ns = item as? NSURL { url = ns as URL }
                else if let data = item as? Data { url = URL(dataRepresentation: data, relativeTo: nil) }
                else { url = nil }
                DispatchQueue.main.async {
                    if let url { bag.urls.append(url) }
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) {
            if stems || bag.urls.count > 1 { session.importStemURLs(bag.urls) }
            else if let url = bag.urls.first { session.importURL(url) }
        }
    }
}

private final class DropBag {
    var urls: [URL] = []
}

struct LoudnessView: View {
    @EnvironmentObject private var session: SessionModel
    @Environment(\.mixWidth) private var width
    @State private var showDiag = false

    var body: some View {
        let analysis = session.analysis
        Group {
            if width >= 860 {
                HStack(alignment: .top, spacing: 16) {
                    metrics(analysis).frame(maxWidth: .infinity)
                    choices(analysis).frame(maxWidth: .infinity)
                }
            } else {
                VStack(spacing: 16) {
                    metrics(analysis)
                    choices(analysis)
                }
            }
        }
    }

    private func metrics(_ analysis: MixAnalysis?) -> some View {
        Card {
            fileHeader(analysis)
            Divider().background(Theme.cardEdge).padding(.vertical, 12)
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("INTEGRATED").font(.system(size: 11)).foregroundColor(Theme.muted)
                    Text(lufsText(analysis)).font(.system(size: width >= 700 ? 40 : 32, weight: .black)).foregroundColor(.white).minimumScaleFactor(0.6).lineLimit(1)
                    Text(clock(analysis?.duration ?? 0)).font(.system(size: 13)).foregroundColor(Theme.muted)
                }
                Spacer(minLength: 12)
                VStack(alignment: .leading, spacing: 4) {
                    Text("TRUE PEAK").font(.system(size: 11)).foregroundColor(Theme.muted)
                    Text(tpText(analysis)).font(.system(size: width >= 700 ? 40 : 32, weight: .black)).foregroundColor(.white).minimumScaleFactor(0.6).lineLimit(1)
                    Text("MAX: -1.0 dBTP").font(.system(size: 12, weight: .semibold)).foregroundColor(Theme.red)
                }
                LUFSGauge(lufs: analysis?.loudnessI)
            }
            if let text = analysis?.diagnosticsText {
                Button(showDiag ? "Ocultar diagnóstico" : "Diagnóstico") { showDiag.toggle() }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Theme.red)
                    .padding(.top, 8)
                    .buttonStyle(.plain)
                if showDiag {
                    Text(text)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(Theme.muted)
                        .padding(.top, 6)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func choices(_ analysis: MixAnalysis?) -> some View {
        let rec = session.suggested
        return Card {
            Text("SUGERENCIA: \(rec.label) (\(MixLogic.pythonG(rec.target)) LUFS)")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(Theme.red)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                levelButton("Light -14", -14, rec: rec.target)
                levelButton("Básico -12", -12, rec: rec.target)
                levelButton("Habitual -10", -10, rec: rec.target)
                levelButton("Alto -8", -8, rec: rec.target)
            }
            .padding(.top, 12)
            VStack(spacing: 10) {
                TouchButton(title: "Personalizado…") { session.sheet = .custom }
                TouchButton(title: "Sin normalizar") { session.chooseLoudness(nil) }
                TouchButton(title: "Presets…") { session.sheet = .presets }
            }
            .padding(.top, 8)
            Text("Sample rate: \(session.analysis?.sr ?? 44100) Hz (fuente)")
                .font(.system(size: 13))
                .foregroundColor(Theme.muted)
                .padding(.top, 12)
            HStack(spacing: 8) {
                rateButton("Fuente", .source)
                rateButton("44.1 kHz", .khz441)
                rateButton("48 kHz", .khz48)
            }
            if let analysis {
                let ceiling = MixLogic.estimateLinearCeiling(inputI: analysis.loudnessI, inputTP: analysis.loudnessTP)
                Text(String(format: "Techo lineal ≈ %.1f LUFS", locale: Locale(identifier: "en_US_POSIX"), ceiling))
                    .font(.system(size: 12))
                    .foregroundColor(Theme.muted2)
                    .padding(.top, 8)
            }
        }
    }

    private func levelButton(_ title: String, _ value: Double, rec: Double) -> some View {
        TouchButton(title: title, filled: abs(value - rec) < 0.01) { session.chooseLoudness(value) }
    }

    private func rateButton(_ title: String, _ choice: RateChoice) -> some View {
        let on = session.rateChoice == choice
        return Button(title) { session.rateChoice = choice }
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(on ? .white : Theme.muted)
            .frame(maxWidth: .infinity, minHeight: Theme.touch(width))
            .background(on ? Theme.redDeep : Theme.btn)
            .overlay(RoundedRectangle(cornerRadius: 2).stroke(on ? Theme.red : Color(white: 0.18), lineWidth: 1))
            .buttonStyle(.plain)
    }

    private func fileHeader(_ analysis: MixAnalysis?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text((session.detail.isEmpty ? "MEZCLA" : session.detail).uppercased())
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.white)
                .lineLimit(2)
            Text(metaLine(bits: analysis?.bits ?? 24, sr: analysis?.sr ?? 44100, channels: analysis?.channels ?? 2))
                .font(.system(size: 12))
                .foregroundColor(Theme.muted)
        }
    }

    private func lufsText(_ analysis: MixAnalysis?) -> String {
        guard let v = analysis?.loudnessI, v.isFinite else { return "— LUFS" }
        return String(format: "%.1f LUFS", locale: Locale(identifier: "en_US_POSIX"), v)
    }

    private func tpText(_ analysis: MixAnalysis?) -> String {
        guard let v = analysis?.loudnessTP, v.isFinite else { return "— dBTP" }
        return String(format: "%.1f dBTP", locale: Locale(identifier: "en_US_POSIX"), v)
    }
}

struct ProcessingView: View {
    @EnvironmentObject private var session: SessionModel
    var body: some View {
        Card {
            Text(session.stage)
                .font(.system(size: 22, weight: .semibold))
                .foregroundColor(.white)
            Text(session.detail)
                .font(.system(size: 16))
                .foregroundColor(Theme.muted)
                .padding(.top, 6)
            ProgressRule(fraction: session.fraction)
                .padding(.top, 14)
            Text(session.stage.hasPrefix("Normalizando") ? "Aplicando EQ / dinámica y loudness…" : "Procesando desde el archivo original…")
                .font(.system(size: 15))
                .foregroundColor(Theme.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Color(white: 0.1))
                .padding(.top, 16)
        }
    }
}

struct PreviewView: View {
    @EnvironmentObject private var session: SessionModel

    var body: some View {
        PreviewBody(playback: session.playback)
    }
}

private struct PreviewBody: View {
    @ObservedObject var playback: AudioPlayback
    @EnvironmentObject private var session: SessionModel
    @Environment(\.mixWidth) private var width
    @State private var showAB = false

    var body: some View {
        let measured = session.previewAnalysis ?? session.analysis
        Card {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text((session.currentURL?.lastPathComponent ?? "PREVIEW").uppercased())
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(2)
                    Text(metaLine(bits: measured?.bits ?? 24, sr: measured?.sr ?? 44100, channels: measured?.channels ?? 2))
                        .font(.system(size: 12))
                        .foregroundColor(Theme.muted)
                    if session.pending {
                        Text("AJUSTE PENDIENTE")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(Theme.red)
                    }
                }
                Spacer()
            }
            Divider().background(Theme.cardEdge).padding(.vertical, 10)
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("INTEGRATED").font(.system(size: 11)).foregroundColor(Theme.muted)
                    Text(num(measured?.loudnessI, "LUFS")).font(.system(size: width >= 700 ? 36 : 28, weight: .black)).foregroundColor(.white).minimumScaleFactor(0.5).lineLimit(1)
                    Text("TARGET: \(targetText)").font(.system(size: 12, weight: .semibold)).foregroundColor(Theme.red)
                    Text(clock(playback.position)).font(.system(size: 12)).foregroundColor(Theme.muted)
                }
                Spacer()
                VStack(alignment: .leading, spacing: 2) {
                    Text("TRUE PEAK").font(.system(size: 11)).foregroundColor(Theme.muted)
                    Text(num(measured?.loudnessTP, "dBTP")).font(.system(size: width >= 700 ? 36 : 28, weight: .black)).foregroundColor(.white).minimumScaleFactor(0.5).lineLimit(1)
                    Text("MAX: -1.0 dBTP").font(.system(size: 12, weight: .semibold)).foregroundColor(Theme.red)
                }
                LUFSGauge(lufs: measured?.loudnessI)
            }
            controls.padding(.top, 16)
            WaveformView(peaks: session.peaks, progress: progress, onScrub: playback.beginScrub, onSeek: { frac in
                playback.position = frac * playback.duration
            }, onEnd: { frac in
                playback.endScrub(at: frac * max(playback.duration, 0.01))
            })
            .frame(height: width >= 700 ? 96 : 70)
            .padding(.top, 12)
            HStack {
                Text(clock(playback.position)).foregroundColor(Theme.red).font(.system(size: 12, weight: .semibold))
                timeline
                Text(clock(playback.duration)).foregroundColor(.white).font(.system(size: 12))
            }
            HStack {
                Spacer()
                Text(liveText(measured?.loudnessI)).font(.system(size: 12, weight: .semibold)).foregroundColor(Theme.red)
            }
            feedbackBox.padding(.top, 14)
        }
        .alert("A/B nivelado", isPresented: $showAB) {
            Button("Pasar a B") { playB() }
            Button("Detener", role: .cancel) {
                playback.stop()
                if let url = session.currentURL { playback.load(url) }
            }
        } message: {
            Text("Escuchando A — Original (nivel igualado)\n\nOK = pasar a B (Preview)")
        }
    }

    private var controls: some View {
        let cols = width < 520 ? 1 : 3
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: cols), spacing: 10) {
            TouchButton(title: "▶  REPRODUCIR", filled: true) {
                playback.play(from: playback.position)
            }
            TouchButton(title: "⇄  A/B") { startAB() }
            TouchButton(title: "■  DETENER") { playback.stop() }
            TouchButton(title: session.pending ? "▌▌  ACEPTAR" : "▌▌  ACEPTAR MASTER", danger: true) { session.acceptPreview() }
            TouchButton(title: "↩  UNDO") { session.undo() }
            TouchButton(title: "≋  CAMBIAR LOUDNESS") { session.changeLoudness() }
        }
    }

    private var timeline: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color(white: 0.22)).frame(height: 3)
                Capsule().fill(Theme.red).frame(width: max(0, geo.size.width * progress), height: 3)
                Circle().fill(Theme.red).frame(width: 14, height: 14).offset(x: max(0, geo.size.width * progress - 7))
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                let frac = min(1, max(0, value.location.x / max(geo.size.width, 1)))
                playback.beginScrub()
                playback.position = frac * playback.duration
            }.onEnded { value in
                let frac = min(1, max(0, value.location.x / max(geo.size.width, 1)))
                playback.endScrub(at: frac * playback.duration)
            })
        }
        .frame(height: 28)
    }

    private var feedbackBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("✦").foregroundColor(.white)
                TextField("Describe el ajuste que deseas aplicar… (ej: “más punch en los graves, menos harsh en los altos”)", text: $session.feedback, axis: .vertical)
                    .lineLimit(1...3)
                    .textFieldStyle(.plain)
                    .foregroundColor(.white)
                    .submitLabel(.send)
                    .onSubmit { session.submitFeedback() }
                Button(action: session.submitFeedback) {
                    Text("➤").font(.system(size: 20, weight: .bold)).foregroundColor(.white)
                        .frame(width: Theme.touch(width), height: Theme.touch(width))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .background(Theme.input)
            .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color(white: 0.2), lineWidth: 1))
            Text("Usa lenguaje natural. MixFlow ajustará el master en consecuencia.")
                .font(.system(size: 12))
                .foregroundColor(Theme.muted)
        }
    }

    private var progress: Double {
        let d = playback.duration
        guard d > 0 else { return 0 }
        return min(1, playback.position / d)
    }

    private var targetText: String {
        guard let t = session.targetValue else { return "sin normalizar" }
        return String(format: "%.1f LUFS", locale: Locale(identifier: "en_US_POSIX"), t)
    }

    private func num(_ value: Double?, _ unit: String) -> String {
        guard let value, value.isFinite else { return "— \(unit)" }
        return String(format: "%.1f %@", locale: Locale(identifier: "en_US_POSIX"), value, unit)
    }

    private func liveText(_ base: Double?) -> String {
        guard playback.isPlaying, let base, base.isFinite, !session.peaks.isEmpty else { return "LUFS live: —" }
        let idx = min(session.peaks.count - 1, Int(progress * Double(session.peaks.count)))
        let delta = 20 * log10(max(Double(session.peaks[idx]), 1e-4) / 0.5)
        let live = base + max(-12, min(6, delta * 0.35))
        return String(format: "LUFS live ≈ %.1f", locale: Locale(identifier: "en_US_POSIX"), live)
    }

    private func startAB() {
        let vols = session.levelMatchVolumes()
        playback.stop()
        if let original = session.sourceForAB {
            playback.load(original)
            playback.play(from: 0, volume: vols.0)
            showAB = true
        }
    }

    private func playB() {
        guard let current = session.currentURL else { return }
        let vols = session.levelMatchVolumes()
        playback.load(current)
        playback.play(from: 0, volume: vols.1)
    }
}

struct WaveformView: View {
    var peaks: [Float]
    var progress: Double
    var onScrub: () -> Void
    var onSeek: (Double) -> Void
    var onEnd: (Double) -> Void

    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, size in
                let mid = size.height / 2
                let n = max(peaks.count, 1)
                for i in 0..<n {
                    let amp = CGFloat(peaks.isEmpty ? 0.2 : peaks[i]) * size.height * 0.46
                    let x = CGFloat(i) / CGFloat(n) * size.width
                    var bar = Path()
                    bar.move(to: CGPoint(x: x, y: mid - max(1, amp)))
                    bar.addLine(to: CGPoint(x: x, y: mid + max(1, amp)))
                    ctx.stroke(bar, with: .color(Theme.red), lineWidth: max(1.5, size.width / CGFloat(n) * 0.7))
                }
                let px = size.width * progress
                var head = Path()
                head.move(to: CGPoint(x: px, y: 0))
                head.addLine(to: CGPoint(x: px, y: size.height))
                ctx.stroke(head, with: .color(.white), lineWidth: 1)
            }
            .background(Theme.track)
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                onScrub()
                onSeek(min(1, max(0, value.location.x / max(geo.size.width, 1))))
            }.onEnded { value in
                onEnd(min(1, max(0, value.location.x / max(geo.size.width, 1))))
            })
        }
    }
}

struct DoneView: View {
    @EnvironmentObject private var session: SessionModel

    var body: some View {
        Card {
            Text("MASTER GUARDADO")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(Theme.red)
            Text(session.masterURL?.lastPathComponent ?? "")
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(.white)
                .padding(.top, 8)
            Text("El WAV de 24 bit está en Archivos de MixFlow. El original no se tocó.")
                .font(.system(size: 14))
                .foregroundColor(Theme.muted)
                .padding(.top, 6)
            VStack(spacing: 10) {
                TouchButton(title: "▶  REPRODUCIR", filled: true) {
                    if let url = session.masterURL {
                        session.playback.load(url)
                        session.playback.play(from: 0)
                    }
                }
                if let url = session.masterURL {
                    TouchButton(title: "Compartir") { MixDocuments.share(url: url) }
                    TouchButton(title: "Guardar en Archivos") { MixDocuments.export(url: url) }
                }
                TouchButton(title: "Volver al inicio") { session.goHome() }
            }
            .padding(.top, 16)
        }
    }
}

struct CustomLoudnessSheet: View {
    @EnvironmentObject private var session: SessionModel
    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text("Objetivo LUFS (-30 a -5)")
                    .foregroundColor(.white)
                TextField("-11.5", text: $session.customText)
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.numbersAndPunctuation)
                TouchButton(title: "Usar este nivel", filled: true) { session.applyCustom() }
                Spacer()
            }
            .padding(24)
            .background(Theme.bg.ignoresSafeArea())
            .navigationTitle("Personalizado")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cerrar") { session.sheet = nil } } }
        }
        .presentationDetents([.medium])
    }
}

struct PresetsSheet: View {
    @EnvironmentObject private var session: SessionModel
    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("Escribe un nombre para guardar el loudness, o toca uno para cargarlo.")
                    .foregroundColor(Theme.muted)
                TextField("Nombre del preset", text: $session.presetName)
                    .textFieldStyle(.roundedBorder)
                TouchButton(title: "Guardar o cargar", filled: true) { session.savePreset() }
                ForEach(session.presets.keys.sorted(), id: \.self) { name in
                    Button(action: { session.loadPreset(name) }) {
                        HStack {
                            Text(name).foregroundColor(.white)
                            Spacer()
                            Text(MixLogic.pythonG(session.presets[name] ?? -10) + " LUFS").foregroundColor(Theme.red)
                        }
                        .frame(minHeight: 48)
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .padding(24)
            .background(Theme.bg.ignoresSafeArea())
            .navigationTitle("Presets")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cerrar") { session.sheet = nil } } }
        }
    }
}
