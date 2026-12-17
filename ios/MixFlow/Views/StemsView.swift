import SwiftUI

struct StemsReviewView: View {
    @EnvironmentObject private var session: SessionModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Revisa la categoría. Si el nombre no se reconoció, elígela. Puedes cambiar cualquiera.")
                .font(.system(size: 15))
                .foregroundColor(Theme.muted)
            ForEach(session.stemTracks) { track in
                StemCategoryRow(track: track)
            }
            TouchButton(title: "Continuar", filled: true, disabled: session.stemTracks.contains { $0.category == nil }) {
                session.continueStemsReview()
            }
        }
    }
}

private struct StemCategoryRow: View {
    @EnvironmentObject private var session: SessionModel
    let track: StemTrack

    var body: some View {
        Card {
            Text(track.name)
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.white)
                .lineLimit(2)
            Text(track.category?.rawValue ?? "Sin categoría")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(track.category == nil ? Theme.red : Theme.muted)
                .padding(.top, 4)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(StemLogic.Category.allCases, id: \.self) { category in
                    Button(category.shortLabel) { session.assignStem(track.id, category) }
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(track.category == category ? Theme.red : Theme.btn)
                        .buttonStyle(.plain)
                }
            }
            .padding(.top, 10)
        }
    }
}

struct StemsReferenceView: View {
    @EnvironmentObject private var session: SessionModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("El archivo que elijas se usa solo para calcular el offset. No se mezcla, no se escucha y no se exporta. Sin referencia no alinea.")
                .font(.system(size: 15))
                .foregroundColor(Theme.muted)
            ForEach(session.stemTracks) { track in
                TouchButton(title: "\(track.name) · no se mezcla", filled: track.id == session.stemRefID || track.isAlignmentReference) {
                    session.chooseStemReference(track.id)
                }
            }
            TouchButton(title: "Sin referencia") { session.chooseStemReference(nil) }
        }
    }
}

struct StemsOffsetView: View {
    @EnvironmentObject private var session: SessionModel

    var body: some View {
        let track = session.stemTracks.first { $0.id == session.stemFocus }
        VStack(alignment: .leading, spacing: 12) {
            Text("La correlación de \(track?.name ?? "este stem") quedó en \(scoreText(track.flatMap(\.alignScore))). No se inventa un offset. Escribe milisegundos: positivo retrasa el stem, negativo lo recorta.")
                .font(.system(size: 15))
                .foregroundColor(Theme.muted)
            TextField("ms", text: $session.stemOffsetText)
                .textFieldStyle(.plain)
                .font(.system(size: 22, weight: .semibold))
                .foregroundColor(.white)
                .padding(12)
                .frame(minHeight: 52)
                .background(Theme.btn)
                .keyboardType(.numbersAndPunctuation)
            TouchButton(title: "Aplicar offset", filled: true) { session.applyManualOffset() }
            TouchButton(title: "Dejar en 0") { session.skipManualOffset() }
        }
    }

    private func scoreText(_ score: Double?) -> String {
        guard let score else { return "—" }
        return String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), score)
    }
}

struct StemsLoudnessView: View {
    @EnvironmentObject private var session: SessionModel
    @Environment(\.mixWidth) private var width

    var body: some View {
        Card {
            Text("SUGERENCIA: Habitual (-10 LUFS)")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(Theme.red)
            Text("La mezcla usa amix sin normalizar. Después entra la cadena de master de MEZCLA y el loudness que elijas.")
                .font(.system(size: 14))
                .foregroundColor(Theme.muted)
                .padding(.top, 8)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                level("Light -14", -14, filled: false)
                level("Básico -12", -12, filled: false)
                level("Habitual -10", -10, filled: true)
                level("Alto -8", -8, filled: false)
            }
            .padding(.top, 12)
            VStack(spacing: 10) {
                TouchButton(title: "Personalizado…") { session.sheet = .custom }
                TouchButton(title: "Sin normalizar") { session.chooseStemLoudness(nil) }
                TouchButton(title: "Presets…") { session.sheet = .presets }
            }
            .padding(.top, 8)
            HStack(spacing: 8) {
                rate("Fuente", .source)
                rate("44.1 kHz", .khz441)
                rate("48 kHz", .khz48)
            }
            .padding(.top, 12)
        }
    }

    private func level(_ title: String, _ value: Double, filled: Bool) -> some View {
        TouchButton(title: title, filled: filled) { session.chooseStemLoudness(value) }
    }

    private func rate(_ title: String, _ choice: RateChoice) -> some View {
        let on = session.rateChoice == choice
        return Button(title) { session.rateChoice = choice }
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(on ? .white : Theme.muted)
            .frame(maxWidth: .infinity, minHeight: Theme.touch(width))
            .background(on ? Theme.redDeep : Theme.btn)
            .buttonStyle(.plain)
    }
}

struct StemsDeskView: View {
    @EnvironmentObject private var session: SessionModel
    @Environment(\.mixWidth) private var width

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Mesa", selection: $session.stemTab) {
                Text("Stems").tag(0)
                Text("Mezclador").tag(1)
                Text("Efectos").tag(2)
            }
            .pickerStyle(.segmented)
            if session.stemTab == 0 { stemList }
            if session.stemTab == 1 { mixer }
            if session.stemTab == 2 { effects }
            phrase
            controls
        }
    }

    private var mixable: [StemTrack] {
        session.stemTracks.filter { $0.category != nil && $0.category != .reference && !$0.isAlignmentReference }
    }

    private var stemList: some View {
        VStack(spacing: 8) {
            ForEach(mixable) { track in
                VStack(alignment: .leading, spacing: 8) {
                    Button(action: { session.stemFocus = track.id }) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.name).font(.system(size: 15, weight: .semibold)).foregroundColor(.white).lineLimit(1)
                            Text(line(track)).font(.system(size: 12)).foregroundColor(Theme.muted).lineLimit(3)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    listenButtons(track)
                }
                .padding(12)
                .frame(minHeight: 52)
                .background(session.stemFocus == track.id ? Theme.redDeep : Theme.card)
            }
        }
    }

    private var mixer: some View {
        VStack(spacing: 10) {
            ForEach(mixable) { track in
                mixerRow(track)
            }
        }
    }

    private func mixerRow(_ track: StemTrack) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(track.name)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.white)
                .lineLimit(1)
            Text("\(track.category?.shortLabel ?? "") · \(line(track))")
                .font(.system(size: 12))
                .foregroundColor(Theme.muted)
                .lineLimit(3)
            Slider(value: gainBinding(track), in: -12...12, step: 0.5)
            HStack(spacing: 8) {
                Button(track.edit.mute ? "MUTE" : "Mute") { session.stemFocus = track.id; session.nudgeStem(track.id, mute: !track.edit.mute) }
                    .modifier(DeskChip(on: track.edit.mute))
                Button(track.edit.solo ? "SOLO" : "Solo") { session.stemFocus = track.id; session.nudgeStem(track.id, solo: !track.edit.solo) }
                    .modifier(DeskChip(on: track.edit.solo))
                Text(String(format: "%+.1f dB", locale: Locale(identifier: "en_US_POSIX"), track.edit.gain))
                    .font(.system(size: 13))
                    .foregroundColor(Theme.muted)
            }
            listenButtons(track)
        }
        .padding(12)
        .background(Theme.card)
    }

    private var effects: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let track = mixable.first(where: { $0.id == session.stemFocus }) ?? mixable.first {
                Text(track.name).font(.system(size: 16, weight: .semibold)).foregroundColor(.white)
                Text(line(track))
                    .font(.system(size: 12))
                    .foregroundColor(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if track.category?.isVocal == true {
                    Text("Brillo (agudos)").font(.system(size: 13)).foregroundColor(Theme.muted).padding(.top, 8)
                    Slider(value: brightBinding(track), in: -3...3, step: 0.1)
                    Text("Cuerpo (graves-medios)").font(.system(size: 13)).foregroundColor(Theme.muted)
                    Slider(value: bodyBinding(track), in: -3...3, step: 0.1)
                } else {
                    Text("Beat y efectos solo llevan volumen. El brillo y los graves-medios están en las voces.")
                        .font(.system(size: 14))
                        .foregroundColor(Theme.muted)
                        .padding(.top, 8)
                }
                listenButtons(track).padding(.top, 8)
            }
        }
        .padding(12)
        .background(Theme.card)
    }

    private var phrase: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("bájale al beat, súbele a la voz, más brillo en los adlibs…", text: $session.feedback)
                .textFieldStyle(.plain)
                .font(.system(size: 16))
                .foregroundColor(.white)
                .padding(12)
                .frame(minHeight: 48)
                .background(Theme.btn)
            TouchButton(title: "Aplicar frase") { session.submitStemFeedback() }
        }
    }

    private var controls: some View {
        VStack(spacing: 8) {
            if width >= 760 {
                HStack(spacing: 8) {
                    TouchButton(title: "Renderizar y oír", filled: true) { session.previewStemDesk() }
                    TouchButton(title: "A · primera") { session.playStemAB(first: true) }
                    TouchButton(title: "B · última") { session.playStemAB(first: false) }
                }
                HStack(spacing: 8) {
                    TouchButton(title: "Reproducir") { session.playStemPreview() }
                    TouchButton(title: "Detener") { session.playback.stop() }
                    TouchButton(title: "Undo") { session.undoStemDesk() }
                    TouchButton(title: "Aceptar", filled: true) { session.acceptStems() }
                }
            } else {
                TouchButton(title: "Renderizar y oír", filled: true) { session.previewStemDesk() }
                TouchButton(title: "A · primera") { session.playStemAB(first: true) }
                TouchButton(title: "B · última") { session.playStemAB(first: false) }
                TouchButton(title: "Reproducir") { session.playStemPreview() }
                TouchButton(title: "Detener") { session.playback.stop() }
                TouchButton(title: "Undo") { session.undoStemDesk() }
                TouchButton(title: "Aceptar", filled: true) { session.acceptStems() }
            }
            Text("A es la primera mezcla. B y Reproducir tocan la última. Un fader, mute o una frase vuelven a renderizar y suenan solos.")
                .font(.system(size: 12))
                .foregroundColor(Theme.muted2)
            if !session.stemFilterLog.isEmpty {
                Text(session.stemFilterLog)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func listenButtons(_ track: StemTrack) -> some View {
        HStack(spacing: 8) {
            Button("Original") { session.auditionStem(track.id, processed: false) }
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Theme.btn)
                .buttonStyle(.plain)
            Button("Procesado") { session.auditionStem(track.id, processed: true) }
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Theme.redDeep)
                .buttonStyle(.plain)
        }
    }

    private func line(_ track: StemTrack) -> String {
        let planned = StemLogic.plan(session.stemTracks.map {
            StemLogic.StemSource(id: $0.id.uuidString, name: $0.name, category: $0.category,
                                 reference: $0.isAlignmentReference || $0.category == .reference,
                                 offsetSeconds: $0.offsetSeconds, measure: $0.measure, edit: $0.edit)
        })
        let summary = planned.first { $0.id == track.id.uuidString }?.summary ?? "sin cambios"
        guard track.alignMeasured, let score = track.alignScore else {
            return "\(summary) · sin alinear"
        }
        let ms = Int((track.offsetSeconds * 1000).rounded())
        return String(format: "%@ · %+d ms · score %.2f", summary, ms, score)
    }

    private func gainBinding(_ track: StemTrack) -> Binding<Double> {
        Binding(get: { session.stemTracks.first { $0.id == track.id }?.edit.gain ?? 0 },
                set: { session.stemFocus = track.id; session.nudgeStem(track.id, gain: $0) })
    }

    private func brightBinding(_ track: StemTrack) -> Binding<Double> {
        Binding(get: { session.stemTracks.first { $0.id == track.id }?.edit.bright ?? 0 },
                set: { session.stemFocus = track.id; session.nudgeStem(track.id, bright: $0) })
    }

    private func bodyBinding(_ track: StemTrack) -> Binding<Double> {
        Binding(get: { session.stemTracks.first { $0.id == track.id }?.edit.body ?? 0 },
                set: { session.stemFocus = track.id; session.nudgeStem(track.id, body: $0) })
    }
}

private struct DeskChip: ViewModifier {
    var on: Bool
    func body(content: Content) -> some View {
        content
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(.white)
            .frame(minWidth: 72, minHeight: 44)
            .background(on ? Theme.red : Theme.btn)
            .buttonStyle(.plain)
    }
}
