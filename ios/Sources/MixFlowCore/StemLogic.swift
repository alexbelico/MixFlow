import Foundation

/// STEMS decisions. Classification and alignment follow MixFlowAssistant.py.
/// The per-stem recipe is the measured corrective chain (not the PC stem_recipe,
/// which only highpasses vocals and ignores the analysis).
enum StemLogic {

    enum Category: String, CaseIterable, Equatable {
        case beat = "Beat"
        case leadVerse = "Voz principal — Versos"
        case leadChorus = "Voz principal — Coros"
        case backs = "Backs / Remarques"
        case adlibs = "Adlibs"
        case efectos = "Efectos"
        case reference = "Alignment / Referencia"

        var isVocal: Bool {
            switch self {
            case .leadVerse, .leadChorus, .backs, .adlibs: return true
            default: return false
            }
        }

        var shortLabel: String {
            switch self {
            case .beat: return "BEAT"
            case .leadVerse: return "VOZ VERSOS"
            case .leadChorus: return "VOZ COROS"
            case .backs: return "BACKS"
            case .adlibs: return "ADLIBS"
            case .efectos: return "EFECTOS"
            case .reference: return "REF"
            }
        }
    }

    /// User edits from the PC stem phrase parser. Corrective filters stay separate.
    struct Edit: Equatable {
        var gain: Double = 0
        var bright: Double = 0
        var body: Double = 0
        var compRatio: Double?
        var mute = false
        var solo = false
        var unique = false
    }

    struct Measure: Equatable {
        var sub: Double = 0
        var lowmid: Double = 0
        var presence: Double = 0
        var high: Double = 0
        var lra: Double = 0
        var crestDB: Double = 0
        var rmsDB: Double = -120

        init(snapshot: MixLogic.Snapshot, rmsDB: Double) {
            sub = snapshot.spectrum["sub_20_60"] ?? 0
            lowmid = snapshot.spectrum["lowmid_150_350"] ?? 0
            presence = snapshot.spectrum["presence_2k_5k"] ?? 0
            high = snapshot.spectrum["high_5k_8k"] ?? 0
            lra = snapshot.inputLRA ?? 0
            crestDB = snapshot.crestDB
            self.rmsDB = rmsDB
        }

        init(sub: Double = 0, lowmid: Double = 0, presence: Double = 0, high: Double = 0,
             lra: Double = 0, crestDB: Double = 0, rmsDB: Double = -120) {
            self.sub = sub
            self.lowmid = lowmid
            self.presence = presence
            self.high = high
            self.lra = lra
            self.crestDB = crestDB
            self.rmsDB = rmsDB
        }
    }

    struct Phrase: Equatable {
        var fileName: String?
        var category: Category
        var edit: Edit
    }

    static let alignScoreThreshold = 0.20

    /// Desk playback limiter, about -1 dBFS. Not the loudness stage.
    static let safetyLimiter = "alimiter=limit=0.8912509381:attack=5:release=80:level=false"

    static func uniqueStemFileName(token: String, original: String) -> String {
        "\(token)-\(original)"
    }

    /// Master EQ from the mix, plus a limiter. No loudnorm and no loudness gain.
    static func deskPlaybackChain(_ master: [String]) -> [String] {
        master + [safetyLimiter]
    }

    // Corrective thresholds. A band is cut only when its measured share is above the line.
    // HPF: sub_20_60 >= 0.12 → 80 Hz, >= 0.06 → 60 Hz.
    // Mud: lowmid_150_350 >= 0.26 → -1.5 dB @ 300 Hz, >= 0.20 → -0.8 dB.
    // Harsh: presence_2k_5k >= 0.25 → -1.2 dB @ 3500 Hz, >= 0.18 → -0.6 dB.
    // Sibilance: high_5k_8k >= 0.16 → deesser 0.55, >= 0.10 → 0.35.
    // Compression: LRA >= 8 or crest >= 12 dB. Ratio grows with crest and LRA, capped at 3.

    static func classify(fileName: String) -> Category? {
        var name = fileName
        if let dot = name.lastIndex(of: "."), name.distance(from: dot, to: name.endIndex) <= 5 {
            name = String(name[..<dot])
        }
        let n = name.lowercased().replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
        if ["alignment", "referencia", "reference", "ref "].contains(where: { n.contains($0) }) { return .reference }
        if n.contains("adlib") || n.contains("ad libs") { return .adlibs }
        if ["remarque", "remarques", "remate", "remates"].contains(where: { n.contains($0) }) && !n.contains("back") {
            return .backs
        }
        if ["back", "backs", "background"].contains(where: { n.contains($0) }) { return .backs }
        if n.contains("efecto") || n.contains("sfx") || n.contains(" fx") || n.hasPrefix("fx ") || n == "fx" || n.contains("sound effect") {
            return .efectos
        }
        if n.contains("beat") || n.contains("instrumental") || n.contains("music") { return .beat }
        let chorus = n.contains("coro") || n.contains("chorus")
        let second = ["segunda", "2da", "second"].contains { n.contains($0) }
        let lead = ["principal", "main", "lead", "voz 1", "voz1"].contains { n.contains($0) }
        if chorus && second { return .leadChorus }
        if chorus && (lead || n.contains("voz")) { return .leadChorus }
        if !chorus && second { return .leadVerse }
        if !chorus && (lead || n.contains("voz")) { return .leadVerse }
        return nil
    }

    /// Mono samples already at 2000 Hz. Positive offset delays an early stem.
    static func estimateAlignment(reference: [Float], source: [Float], maxSeconds: Int = 30) -> (offset: Double, score: Double) {
        let sr = 2000
        if reference.count < 1000 || source.count < 1000 { return (0, 0) }
        var n = min(reference.count, source.count, sr * maxSeconds)
        let frame = max(20, Int(Double(sr) * 0.02))
        n = (n / frame) * frame
        if n < frame * 30 { return (0, 0) }
        let envA = envelope(reference, frame: frame, count: n)
        let envB = envelope(source, frame: frame, count: n)
        if stdPop(envA) < max(mean(envA) * 0.02, 1e-5) || stdPop(envB) < max(mean(envB) * 0.02, 1e-5) {
            return (0, 0)
        }
        var a = demean(envA)
        var b = demean(envB)
        let na = norm(a)
        let nb = norm(b)
        if na < 1e-8 || nb < 1e-8 { return (0, 0) }
        a = a.map { $0 / na }
        b = b.map { $0 / nb }
        let envSR = Double(sr) / Double(frame)
        let lagMax = min(Int(envSR * 3), a.count / 3)
        var bestLag = 0
        var bestScore = -1.0
        if lagMax >= 0 {
            for lag in -lagMax...lagMax {
                let aa: [Double]
                let bb: [Double]
                if lag >= 0 {
                    aa = Array(a[lag...])
                    bb = Array(b.prefix(aa.count))
                } else {
                    bb = Array(b[(-lag)...])
                    aa = Array(a.prefix(bb.count))
                }
                if aa.count < 30 || bb.count < 30 { continue }
                let used = min(aa.count, bb.count)
                var dot = 0.0
                var naa = 0.0
                var nbb = 0.0
                for i in 0..<used {
                    dot += aa[i] * bb[i]
                    naa += aa[i] * aa[i]
                    nbb += bb[i] * bb[i]
                }
                let score = dot / max(sqrt(naa) * sqrt(nbb), 1e-12)
                if score > bestScore {
                    bestScore = score
                    bestLag = lag
                }
            }
        }
        if bestScore < alignScoreThreshold { return (0, bestScore) }
        return (Double(bestLag) / envSR, bestScore)
    }

    static func needsManual(score: Double) -> Bool { score < alignScoreThreshold }

    static func alignmentFilters(offsetSeconds: Double) -> [String] {
        if abs(offsetSeconds) < 0.001 { return [] }
        if offsetSeconds > 0 {
            let ms = Int((offsetSeconds * 1000).rounded())
            return ["adelay=\(ms):all=1"]
        }
        return ["atrim=start=\(MixLogic.fixed(max(0, -offsetSeconds), 4))", "asetpts=PTS-STARTPTS"]
    }

    static func correctiveFilters(category: Category, measure: Measure) -> [String] {
        guard category.isVocal else { return [] }
        var filters: [String] = []
        if measure.sub >= 0.12 { filters.append("highpass=f=80") }
        else if measure.sub >= 0.06 { filters.append("highpass=f=60") }
        if measure.lowmid >= 0.26 { filters.append("equalizer=f=300:t=q:w=1.2:g=-1.5") }
        else if measure.lowmid >= 0.20 { filters.append("equalizer=f=300:t=q:w=1.2:g=-0.8") }
        if measure.presence >= 0.25 { filters.append("equalizer=f=3500:t=q:w=1.1:g=-1.2") }
        else if measure.presence >= 0.18 { filters.append("equalizer=f=3500:t=q:w=1.1:g=-0.6") }
        if measure.high >= 0.16 { filters.append("deesser=i=0.55:m=0.5:f=0.55:s=o") }
        else if measure.high >= 0.10 { filters.append("deesser=i=0.35:m=0.5:f=0.55:s=o") }
        if let ratio = compressorRatio(lra: measure.lra, crestDB: measure.crestDB) {
            filters.append("acompressor=threshold=-18dB:ratio=\(MixLogic.fixed(ratio, 2)):attack=20:release=180:makeup=1")
        }
        return filters
    }

    static func compressorRatio(lra: Double, crestDB: Double) -> Double? {
        guard lra >= 8 || crestDB >= 12 else { return nil }
        var ratio = 1.2
        if crestDB > 10 { ratio += min(1.2, max(0, (crestDB - 10) / 10)) }
        if lra > 14 { ratio += 0.3 }
        return min(3, ratio)
    }

    /// Pull a beat down toward the vocal median. Never boosts. Cap 6 dB. Only if the beat is more than 3 dB hotter.
    static func beatAttenuationDB(beatRMS: Double, vocalMedian: Double?) -> Double {
        guard let vocalMedian, beatRMS > vocalMedian + 3 else { return 0 }
        return min(6, beatRMS - vocalMedian)
    }

    static func median(_ values: [Double]) -> Double? {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return nil }
        if sorted.count % 2 == 1 { return sorted[sorted.count / 2] }
        return (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
    }

    static func userFilters(category: Category, edit: Edit, silent: Bool, autoCutDB: Double) -> [String] {
        if silent { return ["volume=0"] }
        var filters: [String] = []
        if category.isVocal {
            if edit.unique { filters.append("equalizer=f=2500:t=q:w=1:g=-0.25") }
            if edit.bright != 0 { filters.append("equalizer=f=3500:t=q:w=1:g=\(MixLogic.fixed(edit.bright, 2))") }
            if edit.body != 0 { filters.append("equalizer=f=180:t=q:w=1:g=\(MixLogic.fixed(edit.body, 2))") }
            if let ratio = edit.compRatio {
                filters.append("acompressor=threshold=-18dB:ratio=\(MixLogic.fixed(ratio, 2)):attack=18:release=160:makeup=1")
            }
        }
        let db = edit.gain - autoCutDB
        if abs(db) >= 0.05 {
            filters.append("volume=\(MixLogic.fixed(pow(10, db / 20), 8))")
        }
        return filters
    }

    static func stemFilters(category: Category, measure: Measure, edit: Edit, offsetSeconds: Double,
                            vocalMedian: Double?, silent: Bool) -> [String] {
        let cut = category == .beat ? beatAttenuationDB(beatRMS: measure.rmsDB, vocalMedian: vocalMedian) : 0
        return alignmentFilters(offsetSeconds: offsetSeconds)
            + correctiveFilters(category: category, measure: measure)
            + userFilters(category: category, edit: edit, silent: silent, autoCutDB: cut)
    }

    /// One row of the desk, before any file is touched. `reference` wins over category,
    /// so a guide classified as a vocal still stays out of the mix.
    struct StemSource: Equatable {
        var id: String
        var name: String
        var category: Category?
        var reference: Bool
        var offsetSeconds: Double = 0
        var measure = Measure()
        var edit = Edit()
    }

    struct PlannedStem: Equatable {
        var id: String
        var name: String
        var category: Category?
        var included: Bool
        var filters: [String]
        var summary: String
    }

    /// A is the first mix after the loudness choice. Later desk renders replace B only.
    struct PreviewPair: Equatable {
        var firstAccepted: String?
        var latest: String?
        var sameFile: Bool { firstAccepted != nil && firstAccepted == latest }

        mutating func commit(path: String, acceptingFirst: Bool) {
            if acceptingFirst || firstAccepted == nil { firstAccepted = path }
            latest = path
        }
    }

    static func plan(_ tracks: [StemSource]) -> [PlannedStem] {
        let mixable = tracks.filter { !$0.reference && $0.category != nil && $0.category != .reference }
        let anySolo = mixable.contains { $0.edit.solo }
        let vocalMedian = median(mixable.filter { $0.category?.isVocal == true }.map(\.measure.rmsDB))
        return tracks.map { track in
            let blocked = track.reference || track.category == nil || track.category == .reference
            if blocked {
                let summary = (track.reference || track.category == .reference) ? "referencia, no se mezcla" : "sin categoría"
                return PlannedStem(id: track.id, name: track.name, category: track.category,
                                   included: false, filters: [], summary: summary)
            }
            let silent = track.edit.mute || (anySolo && !track.edit.solo)
            let filters = stemFilters(category: track.category!, measure: track.measure, edit: track.edit,
                                      offsetSeconds: track.offsetSeconds, vocalMedian: vocalMedian, silent: false)
            if silent {
                return PlannedStem(id: track.id, name: track.name, category: track.category,
                                   included: false, filters: ["volume=0"], summary: "en mute")
            }
            return PlannedStem(id: track.id, name: track.name, category: track.category,
                               included: true, filters: filters,
                               summary: describe(category: track.category!, filters: filters))
        }
    }

    /// Original is alignment only, so the toggle compares tone and not a different start time.
    static func auditionFilters(_ track: StemSource, processed: Bool) -> [String] {
        guard let category = track.category, category != .reference, !track.reference else { return [] }
        if !processed { return alignmentFilters(offsetSeconds: track.offsetSeconds) }
        var edit = track.edit
        edit.mute = false
        edit.solo = false
        return stemFilters(category: category, measure: track.measure, edit: edit,
                           offsetSeconds: track.offsetSeconds, vocalMedian: nil, silent: false)
    }

    static func describe(category: Category, filters: [String]) -> String {
        if category == .beat || category == .efectos {
            if let volume = filters.first(where: { $0.hasPrefix("volume=") }) {
                return "solo volumen \(volume.replacingOccurrences(of: "volume=", with: ""))"
            }
            return "sin cambios"
        }
        var parts: [String] = []
        for filter in filters {
            if filter.hasPrefix("highpass=f=") {
                parts.append("HPF \(filter.replacingOccurrences(of: "highpass=f=", with: "")) Hz")
            } else if filter.hasPrefix("equalizer=f=300") {
                parts.append("\(gainText(filter)) en 300 Hz")
            } else if filter.hasPrefix("equalizer=f=3500") && filter.contains("w=1.1") {
                parts.append("\(gainText(filter)) en 3.5 kHz")
            } else if filter.hasPrefix("equalizer=f=3500") {
                parts.append("brillo \(gainText(filter))")
            } else if filter.hasPrefix("equalizer=f=180") {
                parts.append("graves-medios \(gainText(filter))")
            } else if filter.hasPrefix("deesser=") {
                parts.append("de-esser")
            } else if filter.hasPrefix("acompressor=") {
                parts.append("compresión \(ratioText(filter)):1")
            } else if filter.hasPrefix("volume=") {
                parts.append("volumen \(filter.replacingOccurrences(of: "volume=", with: ""))")
            } else if filter.hasPrefix("adelay=") {
                parts.append(filter)
            } else if filter.hasPrefix("atrim=") {
                parts.append(filter)
            }
        }
        return parts.isEmpty ? "sin cambios" : parts.joined(separator: ", ")
    }

    private static func gainText(_ filter: String) -> String {
        guard let range = filter.range(of: "g=") else { return filter }
        let rest = filter[range.upperBound...]
        let number = rest.prefix { $0 == "-" || $0 == "+" || $0 == "." || $0.isNumber }
        return "\(number) dB"
    }

    private static func ratioText(_ filter: String) -> String {
        guard let range = filter.range(of: "ratio=") else { return "?" }
        let rest = filter[range.upperBound...]
        return String(rest.prefix { $0 == "." || $0.isNumber })
    }

    /// PC `feedback_instruction` / `resolve_target`, mapped onto the iOS categories.
    static func interpret(raw: String, tracks: [(name: String, category: Category)], last: Category?, current: Edit) -> Phrase? {
        let low = MixLogic.normalizeInstruction(raw)
        let targetText: String
        if let range = low.range(of: "mas fuerte que") ?? low.range(of: "mas alta que") ?? low.range(of: "mas alto que")
            ?? low.range(of: "mas bajo que") ?? low.range(of: "mas baja que") {
            targetText = String(low[..<range.lowerBound])
        } else {
            targetText = low
        }
        guard let target = resolve(targetText, tracks: tracks, last: last) else { return nil }
        var edit = current
        let comparisonDown = low.contains("mas fuerte que") || low.contains("mas alta que") || low.contains("mas alto que")
        let comparisonUp = low.contains("mas bajo que") || low.contains("mas baja que")
        let direction: String? = comparisonDown ? "down" : (comparisonUp ? "up" : nil)
        let loudDown = ["bajale", "bajalo", "bajenle", "bajala", "muy fuerte", "muy alto", "muy alta",
                        "demasiado fuerte", "demasiado alto", "demasiado alta", "muy encima",
                        "se escucha fuerte", "esta fuerte", "esta alto", "esta arriba", "se mete demasiado",
                        "se come a", "domina", "sobresale demasiado", "mas fuerte que"]
        let loudUp = ["subele", "subelo", "subanle", "subela", "muy bajo", "muy baja", "demasiado bajo",
                      "demasiado baja", "se escucha bajo", "se escucha poco", "esta bajo", "esta baja",
                      "esta escondida", "esta enterrada", "esta atras", "no se escucha", "casi no se oye",
                      "le falta presencia", "sale poco", "esta tapada"]
        let voicesLow = ["voces muy bajas", "las voces estan muy bajas", "voz muy baja", "voz enterrada", "voces enterradas", "voces escondidas"]
        if voicesLow.contains(where: { low.contains($0) }) || direction == "up" {
            edit.gain += 1.5
        } else if direction == "down" || loudDown.contains(where: { low.contains($0) }) {
            edit.gain -= 1.5
        } else if loudUp.contains(where: { low.contains($0) }) {
            edit.gain += 1.5
        }
        if ["mucho", "bastante", "demasiado"].contains(where: { low.contains($0) }) && ["sube", "subele", "bajo", "baja"].contains(where: { low.contains($0) }) {
            edit.gain += 1.0
        }
        if ["mucho", "bastante", "demasiado"].contains(where: { low.contains($0) }) && ["baja", "bajale", "fuerte", "alto"].contains(where: { low.contains($0) }) {
            edit.gain -= 1.0
        }
        if ["compres", "apretada", "apretado", "sin dinamica", "demasiado comprimida", "demasiado comprimido"].contains(where: { low.contains($0) }) {
            let base = edit.compRatio ?? 2
            if ["menos", "baja", "bajale", "quita", "afloja", "mas natural", "natural"].contains(where: { low.contains($0) }) {
                edit.compRatio = max(1, base - 0.4)
            } else {
                edit.compRatio = base + 0.4
            }
        }
        let brightDown = ["menos brillo", "menos brillante", "bajale brillo", "demasiado brillante", "muy brillante", "muy chillona", "muy filosa", "aguda de mas"]
        let brightUp = ["mas brillo", "mas brillante", "subele brillo", "falta brillo", "falta aire", "necesita aire", "esta opaca", "esta apagada", "suena opaca", "suena apagada"]
        if brightDown.contains(where: { low.contains($0) }) { edit.bright -= 0.7 }
        else if brightUp.contains(where: { low.contains($0) }) { edit.bright += 0.7 }
        let bodyDown = ["demasiado cuerpo", "muy gruesa", "muy grueso", "demasiados graves", "mucho grave", "retumbona", "bola en graves"]
        let bodyUp = ["mas cuerpo", "falta cuerpo", "esta delgada", "esta muy delgada", "suena delgada", "suena flaca", "le falta peso", "le falta pecho"]
        if bodyDown.contains(where: { low.contains($0) }) { edit.body -= 0.7 }
        else if bodyUp.contains(where: { low.contains($0) }) { edit.body += 0.7 }
        if ["nasal", "nasalona", "suena por la nariz"].contains(where: { low.contains($0) }) {
            edit.bright -= 0.35
            edit.body += 0.2
        }
        if ["sibilante", "sisea", "eses muy fuertes", "demasiadas eses"].contains(where: { low.contains($0) }) {
            edit.bright -= 0.5
        }
        if ["no uses la misma cadena", "otra cadena", "hazla diferente", "hazlo diferente", "tratala diferente", "diferente a la principal", "independiente"].contains(where: { low.contains($0) }) {
            edit.unique = true
        }
        return Phrase(fileName: target.name, category: target.category, edit: edit)
    }

    private static func resolve(_ low: String, tracks: [(name: String, category: Category)], last: Category?) -> (name: String?, category: Category)? {
        for track in tracks {
            let stem = (track.name as NSString).deletingPathExtension.lowercased()
            if !stem.isEmpty && low.contains(stem) { return (track.name, track.category) }
            if low.contains(track.category.rawValue.lowercased()) { return (track.name, track.category) }
        }
        let aliases: [(Category, [String])] = [
            (.leadChorus, ["voz principal coro", "voz principal de coros", "principal coro", "principal de coros", "principal en coros", "main vocal coro", "lead vocal coro", "lead en coros"]),
            (.leadVerse, ["voz principal", "principal de versos", "principal en versos", "main vocal", "lead vocal", "voz lead", "voz de versos"]),
            (.leadChorus, ["segunda voz coro", "segunda coro", "segunda de coros", "segunda en coros"]),
            (.leadVerse, ["segunda voz", "segunda", "2da voz", "second vocal"]),
            (.backs, ["remarques", "remarque", "remates", "remate", "terminaciones", "backs / remarques", "backs", "back vocals", "back vocal", "background vocals", "back"]),
            (.adlibs, ["adlibs", "adlib", "ad libs"]),
            (.beat, ["beat", "instrumental", "pista", "base"]),
            (.efectos, ["efectos", "efecto", "sfx"]),
            (.leadChorus, ["chorus", "coros", "coro", "main chorus"]),
            (.leadVerse, ["main vocal", "lead vocal", "principal", "main", "lead"]),
        ]
        for (category, words) in aliases {
            if words.contains(where: { low.contains($0) }) {
                if tracks.contains(where: { $0.category == category }) || tracks.isEmpty {
                    return (nil, category)
                }
            }
        }
        if ["este", "esta", "eso", "esa", "ese", "el de aqui", "la de aqui", "el anterior", "la anterior"].contains(low.trimmingCharacters(in: .whitespaces)) {
            if let last { return (nil, last) }
        }
        let generic = ["voz", "voces", "vocal", "opaca", "brillo", "brillante", "cuerpo", "delgada", "nasal", "sibil", "aire", "compres", "enterrada", "escondida"]
        if generic.contains(where: { low.contains($0) }) {
            if let last { return (nil, last) }
            if tracks.contains(where: { $0.category == .leadVerse }) || tracks.isEmpty { return (nil, .leadVerse) }
        }
        return nil
    }

    private static func envelope(_ samples: [Float], frame: Int, count: Int) -> [Double] {
        var out: [Double] = []
        out.reserveCapacity(count / frame)
        var i = 0
        while i + frame <= count {
            var sum = 0.0
            for k in 0..<frame {
                let v = Double(samples[i + k])
                sum += v * v
            }
            out.append(sqrt(sum / Double(frame)))
            i += frame
        }
        return out
    }

    private static func mean(_ x: [Double]) -> Double {
        guard !x.isEmpty else { return 0 }
        return x.reduce(0, +) / Double(x.count)
    }

    private static func stdPop(_ x: [Double]) -> Double {
        let m = mean(x)
        guard !x.isEmpty else { return 0 }
        let v = x.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(x.count)
        return sqrt(v)
    }

    private static func norm(_ x: [Double]) -> Double {
        sqrt(x.reduce(0) { $0 + $1 * $1 })
    }

    private static func demean(_ x: [Double]) -> [Double] {
        let m = mean(x)
        return x.map { $0 - m }
    }
}
