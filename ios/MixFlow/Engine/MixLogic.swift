import Foundation

// MARK: - Numbers shared with MixFlowAssistant / MixFlowAnalyzer

enum MixLogic {
    static let presets: [(key: String, label: String, target: Double)] = [
        ("1", "Light", -14),
        ("2", "Básico", -12),
        ("3", "Habitual", -10),
        ("4", "Alto", -8),
    ]

    static func pythonDefaultFloat(_ value: Double) -> String {
        if value.isNaN { return "nan" }
        if value == .infinity { return "inf" }
        if value == -.infinity { return "-inf" }
        let body = String(format: "%.12g", value)
        if body.contains("e") || body.contains("E") || body.contains(".") {
            return body
        }
        return body + ".0"
    }

    static func pyFormat(_ value: Double, decimals: Int) -> String {
        String(format: "%.*f", decimals, value)
    }

    /// Analyzer measurement. The source hardcodes I=-10 (not -10.0).
    static func analysisLoudnormFilter() -> String {
        "loudnorm=I=-10:TP=-1:LRA=11:print_format=json"
    }

    /// Assistant measurement during apply_loudness: f"loudnorm=I={target}".
    static func measureLoudnormFilter(target: Double) -> String {
        "loudnorm=I=\(pythonDefaultFloat(target)):TP=-1:LRA=11:print_format=json"
    }

    static func estimateLinearCeiling(inputI: Double, inputTP: Double, tpLimit: Double = -1) -> Double {
        tpLimit - (inputTP - inputI)
    }

    static func suggestAttainableTarget(inputI: Double, inputTP: Double, wanted: Double?, tpLimit: Double = -1) -> (target: Double, ceiling: Double) {
        let ceiling = estimateLinearCeiling(inputI: inputI, inputTP: inputTP, tpLimit: tpLimit) + 1.5
        let presets = [-14.0, -12.0, -10.0, -8.0]
        let reachable = presets.filter { $0 <= ceiling + 0.05 }
        if let wanted, wanted <= ceiling + 0.05 {
            return (wanted, ceiling)
        }
        if !reachable.isEmpty {
            let below = reachable.filter { wanted == nil || $0 <= (wanted ?? 0) + 0.05 }
            return (below.max() ?? reachable.max() ?? -14, ceiling)
        }
        return (-14, ceiling)
    }

    static func recommendLoudness(_ analysis: MixAnalysis?) -> (key: String, target: Double, label: String) {
        guard let analysis else { return ("3", -10, "Habitual") }
        let lufs = analysis.loudness["input_i"] ?? -14
        let tp = analysis.loudness["input_tp"] ?? -1
        let lra = analysis.loudness["input_lra"] ?? 0
        let crest = analysis.crestFactorDb
        if tp > -0.3 || lufs > -8.5 { return ("1", -14, "Light") }
        if lra > 12 || crest > 16 { return ("2", -12, "Básico") }
        if lufs < -16 { return ("3", -10, "Habitual") }
        return ("2", -12, "Básico")
    }

    static func adaptiveMixFilters(_ analysis: MixAnalysis) -> [String] {
        var filters = ["highpass=f=28:p=2"]
        let bass = analysis.spectrum["bass_60_150"] ?? 0
        let lowmid = analysis.spectrum["lowmid_150_350"] ?? 0
        let presence = analysis.spectrum["presence_2k_5k"] ?? 0
        let air = analysis.spectrum["air_8k_16k"] ?? 0
        if bass > 0.30 { filters.append("equalizer=f=95:t=q:w=1:g=-0.9") }
        else if bass > 0.25 { filters.append("equalizer=f=95:t=q:w=1:g=-0.45") }
        if lowmid > 0.28 { filters.append("equalizer=f=240:t=q:w=1:g=-0.6") }
        else if lowmid > 0.24 { filters.append("equalizer=f=240:t=q:w=1:g=-0.3") }
        if presence < 0.16 { filters.append("equalizer=f=2800:t=q:w=1:g=0.4") }
        else if presence > 0.27 { filters.append("equalizer=f=3000:t=q:w=1:g=-0.4") }
        if air < 0.07 { filters.append("equalizer=f=10000:t=q:w=0.9:g=0.3") }
        else if air > 0.18 { filters.append("equalizer=f=10000:t=q:w=0.9:g=-0.25") }
        let lra = analysis.loudness["input_lra"] ?? 0
        let crest = analysis.crestFactorDb
        if lra > 8 && crest > 14 {
            filters.append("acompressor=threshold=-18dB:ratio=1.35:attack=20:release=180:makeup=1")
        } else if lra > 8 && crest > 10 {
            filters.append("acompressor=threshold=-18dB:ratio=1.2:attack=25:release=220:makeup=1")
        }
        let dc = analysis.dcOffset
        if abs(dc) > 0.001 {
            let shift = min(0.1, max(-0.1, -dc))
            filters.append("dcshift=shift=\(pyFormat(shift, decimals: 6))")
        }
        return filters
    }

    static func loudnessFilterChain(gainDb: Double, duration: Double, limitDbfs: Double = -1.30, heavy: Bool = false) -> String {
        let gainAmp = pow(10.0, gainDb / 20.0)
        let limitAmp = pow(10.0, limitDbfs / 20.0)
        let fadeIn = 0.003
        let fadeOut = heavy ? 0.035 : 0.018
        let release = heavy ? 200 : 140
        var parts = [
            "volume=\(pyFormat(gainAmp, decimals: 10))",
            "aresample=176400",
            "alimiter=limit=\(pyFormat(limitAmp, decimals: 10)):attack=1:release=\(release):level=false",
            "afade=t=in:st=0:d=\(pyFormat(fadeIn, decimals: 3))",
        ]
        if duration > 0 && duration > fadeOut * 3 {
            let start = max(0, duration - fadeOut)
            parts.append("afade=t=out:st=\(pyFormat(start, decimals: 4)):d=\(pyFormat(fadeOut, decimals: 3))")
        }
        parts.append("aresample=44100")
        return parts.joined(separator: ",")
    }

    /// -af string for one MIXSEL spec. nil means "reencode pcm_s24le, no -af",
    /// which is what apply_mix_selective does when the spec has no usable bands.
    static func selectiveFilterChain(_ spec: String) -> String? {
        let simple: [String: (freq: Int, q: String)] = [
            "beat": (110, "0.7"),
            "body": (205, "0.8"),
            "boxed": (470, "0.9"),
            "noise": (10500, "0.8"),
        ]
        let voiceLike: Set<String> = ["vocal", "presence", "adlibs", "backs"]
        var filters: [String] = []
        for raw in spec.split(separator: ";") {
            let bits = raw.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            if bits.count < 3 || bits[0] != "MIXSEL" { continue }
            let target = bits[1]
            let direction = bits[2]
            let strength = bits.count > 3 ? Double(bits[3]) ?? -1 : 0.15
            if strength < 0 { continue }
            var gainDb = min(3.0, max(0.4, abs(strength) * 10.0))
            if direction != "up" { gainDb = -gainDb }
            if voiceLike.contains(target) {
                let g1 = gainDb * 0.85
                let g2 = gainDb * (target == "presence" || target == "adlibs" ? 1.0 : 0.75)
                let freqs = (target == "presence" || target == "adlibs") ? (2500, 3800) : (1800, 3200)
                filters.append("equalizer=f=\(freqs.0):t=q:w=1.05:g=\(pyFormat(g1, decimals: 3))")
                filters.append("equalizer=f=\(freqs.1):t=q:w=0.95:g=\(pyFormat(g2, decimals: 3))")
                let bassComp = gainDb > 0 ? -abs(gainDb) * 0.40 : abs(gainDb) * 0.25
                filters.append("equalizer=f=95:t=q:w=0.85:g=\(pyFormat(bassComp, decimals: 3))")
                let levelComp = gainDb > 0 ? -abs(gainDb) * 0.28 : abs(gainDb) * 0.12
                let amp = pow(10.0, levelComp / 20.0)
                filters.append("volume=\(pyFormat(amp, decimals: 8))")
            } else if let band = simple[target] {
                filters.append("equalizer=f=\(band.freq):t=q:w=\(band.q):g=\(pyFormat(gainDb, decimals: 3))")
            }
        }
        if filters.isEmpty { return nil }
        return filters.joined(separator: ",")
    }

    static func regularFilterChain(_ filters: [String]) -> String {
        let regular = filters.filter { !$0.hasPrefix("MIXSEL:") }
        if regular.isEmpty { return "anull" }
        return regular.joined(separator: ",")
    }

    static func selectiveSpecs(_ filters: [String]) -> [String] {
        filters.filter { $0.hasPrefix("MIXSEL:") }
    }
}

// MARK: - Loudness search (apply_loudness)

struct LoudnessAttempt {
    var iteration: Int
    var gainDb: Double
    var limitDbfs: Double
    var heavyChain: Bool
    var filter: String
}

struct LoudnessBest {
    var finalI: Double
    var finalTP: Double
    var gainDb: Double
    var iteration: Int
    var absErr: Double
}

enum LoudnessStatus: String {
    case verified
    case verifiedSoft = "verified_soft"
    case deliveredLimited = "delivered_limited"
    case unchanged
}

struct LoudnessReport {
    var status: LoudnessStatus
    var target: Double?
    var finalLufs: Double
    var finalTruePeak: Double
    var fixedGainDb: Double
    var plrDb: Double
    var linearCeiling: Double
    var estimatedSacrificeDb: Double
    var inputLRA: Double
    var limitDbfs: Double
    var iterations: Int
    var lufsError: Double
    var heavy: Bool
    var tailOK: Bool = true
    var tailPeakDb: Double?
    var tailRmsDb: Double?
    var tailRepaired: Bool = false
}

enum LoudnessFailure: Error, LocalizedError {
    case rejected(String)
    var errorDescription: String? {
        switch self {
        case .rejected(let message): return message
        }
    }
}

final class LoudnessSearch {
    let target: Double
    let inputI: Double
    let inputTP: Double
    let inputLRA: Double
    let duration: Double
    let requestedGain: Double
    let plr: Double
    let linearCeiling: Double
    let estimatedReduction: Double
    let maxGain: Double
    let minGain: Double
    private(set) var heavy: Bool
    private(set) var limitDbfs: Double
    private var gain: Double
    private var iteration = 0
    private var stopped = false
    private var pendingGain = 0.0
    private(set) var best: LoudnessBest?

    static let maxIters = 8
    static let tolerance = 0.5
    static let softTolerance = 0.85
    static let extreme = 1.55
    static let tpLimit = -1.0
    static let tpAccept = -0.95

    init(target: Double, inputI: Double, inputTP: Double, inputLRA: Double, duration: Double) {
        self.target = target
        self.inputI = inputI
        self.inputTP = inputTP
        self.inputLRA = inputLRA
        self.duration = duration
        requestedGain = target - inputI
        plr = inputTP - inputI
        linearCeiling = MixLogic.estimateLinearCeiling(inputI: inputI, inputTP: inputTP, tpLimit: Self.tpLimit)
        estimatedReduction = max(0, target - linearCeiling)
        heavy = estimatedReduction > 3
        limitDbfs = heavy ? -1.35 : -1.30
        gain = requestedGain
        if estimatedReduction > 2 {
            gain = requestedGain + min(estimatedReduction * 0.55, 6)
        }
        maxGain = requestedGain + 18
        minGain = requestedGain - 3
    }

    var finished: Bool { stopped || iteration >= Self.maxIters }

    func prepareAttempt() -> LoudnessAttempt? {
        if finished { return nil }
        iteration += 1
        gain = min(maxGain, max(minGain, gain))
        pendingGain = gain
        let heavyChain = heavy || iteration > 2
        let filter = MixLogic.loudnessFilterChain(
            gainDb: pendingGain, duration: duration, limitDbfs: limitDbfs, heavy: heavyChain)
        return LoudnessAttempt(iteration: iteration, gainDb: pendingGain, limitDbfs: limitDbfs, heavyChain: heavyChain, filter: filter)
    }

    /// Returns true when this measurement replaces the kept render.
    @discardableResult
    func observe(finalI: Double, finalTP: Double) -> Bool {
        guard finalI.isFinite, finalTP.isFinite else { return false }
        let err = target - finalI
        let absErr = abs(err)
        let tpOK = finalTP <= Self.tpAccept
        if tpOK {
            var isBest = false
            if best == nil || absErr < best!.absErr {
                best = LoudnessBest(finalI: finalI, finalTP: finalTP, gainDb: pendingGain, iteration: iteration, absErr: absErr)
                isBest = true
            }
            if absErr <= Self.tolerance {
                stopped = true
                return isBest
            }
            let boost = err * ((heavy || absErr > 0.4) ? 1.15 : 1.05)
            if abs(boost) < 0.05 {
                stopped = true
                return isBest
            }
            gain += boost
            heavy = true
            limitDbfs = min(limitDbfs, -1.32)
            return isBest
        }
        limitDbfs = max(limitDbfs - 0.08, -1.55)
        heavy = true
        if let best, best.absErr <= Self.softTolerance {
            stopped = true
        } else {
            gain -= 0.15
        }
        return false
    }

    func makeReport() throws -> LoudnessReport {
        guard let best else {
            throw LoudnessFailure.rejected(
                "Loudness rechazado: no se pudo obtener una medición válida tras \(Self.maxIters) intentos. Objetivo=\(MixLogic.pythonDefaultFloat(target)) LUFS.")
        }
        let sacrifice = max(estimatedReduction, max(0, best.gainDb - (Self.tpLimit - inputTP)))
        let status: LoudnessStatus
        if best.absErr <= Self.tolerance {
            status = .verified
        } else if best.absErr <= Self.softTolerance {
            status = .verifiedSoft
        } else if best.absErr <= Self.extreme && best.finalTP <= Self.tpAccept {
            status = .deliveredLimited
        } else {
            let suggested = MixLogic.suggestAttainableTarget(inputI: inputI, inputTP: inputTP, wanted: target, tpLimit: Self.tpLimit)
            throw LoudnessFailure.rejected(
                "Loudness rechazado: fuera de rango extremo tras \(best.iteration) intentos. " +
                "Objetivo=\(MixLogic.pythonDefaultFloat(target)) LUFS; final=\(MixLogic.pyFormat(best.finalI, decimals: 2)) LUFS; " +
                "true peak=\(MixLogic.pyFormat(best.finalTP, decimals: 2)) dBTP; " +
                "techo lineal≈\(MixLogic.pyFormat(linearCeiling, decimals: 1)) LUFS; " +
                "sugerido≈\(MixLogic.pythonDefaultFloat(suggested.target)) LUFS.")
        }
        return LoudnessReport(
            status: status, target: target, finalLufs: best.finalI, finalTruePeak: best.finalTP,
            fixedGainDb: best.gainDb, plrDb: plr, linearCeiling: linearCeiling,
            estimatedSacrificeDb: sacrifice, inputLRA: inputLRA, limitDbfs: limitDbfs,
            iterations: best.iteration, lufsError: best.absErr, heavy: heavy)
    }
}

// MARK: - Spanish MIX feedback parser

struct MixFeedback {
    var actions: [String]
    var summary: String
    var ambiguous: Bool
    var clauses: [String]
}

enum MixParser {
    private static let replacements: [(String, String)] = [
        ("súbele", "subele"), ("súbelo", "subelo"), ("súbanle", "subanle"), ("súbela", "subela"),
        ("subirle", "subele"), ("subíle", "subele"),
        ("bájale", "bajale"), ("bájalo", "bajalo"), ("bájenle", "bajenle"), ("bájala", "bajala"),
        ("más", "mas"), ("está", "esta"), ("están", "estan"), ("aquí", "aqui"),
        ("escuha", "escucha"), ("escuhan", "escuchan"), ("escuchar", "escuchar"), ("escucha", "escucha"),
        ("escuchan", "escuchan"), ("se escucha", "se escucha"),
        ("main vocal", "voz principal"), ("lead vocal", "voz principal"),
        ("back vocals", "backs"), ("back vocal", "backs"), ("background vocals", "backs"),
        ("ad libs", "adlibs"), ("ad-libs", "adlibs"), ("remarque", "remarques"),
        ("terminaciones", "backs / remarques"), ("poquitito", "poquito"), ("un poquitito", "un poquito"),
    ]

    static func normalizeInstruction(_ raw: String) -> String {
        var s = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        for (a, b) in replacements {
            s = s.replacingOccurrences(of: a, with: b)
        }
        return s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    }

    static func splitClauses(_ instruction: String) -> [String] {
        let pattern = "\\s*(?:\\by\\b|\\bademas\\b|\\bademás\\b|\\btambien\\b|\\btambién\\b|,|;|\\+)\\s*"
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return [instruction]
        }
        let ns = instruction as NSString
        let matches = re.matches(in: instruction, range: NSRange(location: 0, length: ns.length))
        var parts: [String] = []
        var cursor = 0
        for match in matches {
            let range = NSRange(location: cursor, length: match.range.location - cursor)
            if range.length > 0 {
                let piece = ns.substring(with: range).trimmingCharacters(in: .whitespaces)
                if !piece.isEmpty { parts.append(piece) }
            }
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length {
            let piece = ns.substring(from: cursor).trimmingCharacters(in: .whitespaces)
            if !piece.isEmpty { parts.append(piece) }
        }
        if parts.isEmpty && !instruction.trimmingCharacters(in: .whitespaces).isEmpty {
            return [instruction.trimmingCharacters(in: .whitespaces)]
        }
        return parts
    }

    private static func has(_ low: String, _ keys: [String]) -> Bool {
        keys.contains { low.contains($0) }
    }

    static func detectBand(_ low: String) -> String? {
        if has(low, ["boxed", "boxy", "encajonada", "encajonado", "caja", "cajosa", "sonido de caja"]) {
            return "boxed"
        }
        if has(low, ["noise", "ruido", "ruidos", "hiss", "siseo", "zumbido", "hum", "fondo ruidoso"]) {
            return "noise"
        }
        if has(low, ["harsh", "harshness", "agresivo en altos", "agresivos en altos",
                     "sibilancia", "sibilant", "chillona", "chillon", "estridente", "afilado",
                     "en los altos", "en los agudos", "los altos", "los agudos", "highs"]) {
            if has(low, ["menos", "quita", "bajale", "reduce", "suaviza", "atenua", "demasiado", "muy"]) {
                return "presence"
            }
        }
        if has(low, ["adlibs", "adlib", "ad libs", "ad-libs"]) { return "adlibs" }
        if has(low, ["backs", "back vocal", "back vocals", "remarques", "remarque", "remates",
                     "terminaciones", "dobles", "doblajes", "coritos", "segunda voz",
                     "segundas voces", "voz secundaria", "voces secundarias", "voz del coro", "coros"]) {
            return "backs"
        }
        if has(low, ["voz principal", "main vocal", "lead vocal", "la voz", "las voces",
                     "a la voz", "a las voces", "de la voz", "de las voces", "vocal", "voz", "voces"]) {
            if has(low, ["brillo", "brillante", "presencia", "claridad", "aire", "opaca", "opaco"]) {
                return "presence"
            }
            return "vocal"
        }
        if has(low, ["brillo", "brillante", "presencia", "claridad", "aire", "opaca", "opaco", "apagada", "apagado"]) {
            return "presence"
        }
        let levelBajo = has(low, [
            "muy bajo", "muy baja", "esta bajo", "esta baja", "estan bajas", "estan muy bajas",
            "estan bajos", "se escucha bajo", "se oyen bajas", "voces bajas", "voz baja", "volumen bajo",
        ])
        if !levelBajo && has(low, [
            "graves", "grave", "lows", "low end", "lowend", "punch en", "mas punch", "más punch",
            "pegada", "cuerpo en graves", "en los graves", "los graves", "subgrave", "subgraves",
        ]) {
            return has(low, ["cuerpo", "punch", "pegada"]) ? "body" : "beat"
        }
        if !levelBajo && has(low, ["beat", "instrumental", "pista", "base", "track",
                                   "kick", "bombo", "sub bass", "bass", "el bajo", "al bajo", "del bajo"]) {
            return "beat"
        }
        if has(low, ["cuerpo", "pecho", "peso"]) && !low.contains("beat") { return "body" }
        if has(low, ["pegada", "punch", "corte", "adelante", "chillona", "nasal"]) { return "presence" }
        return nil
    }

    static func detectDirection(_ low: String, band: String?) -> String? {
        if band == "boxed" || band == "noise" { return "down" }
        if has(low, [
            "voces muy bajas", "las voces estan muy bajas", "voces estan muy bajas",
            "voz muy baja", "las voces estan bajas", "voces estan bajas", "voz baja", "voces bajas",
            "las voces se oyen bajas", "las voces suenan bajas", "voz enterrada", "voces enterradas",
            "voces escondidas", "esta enterrada", "esta escondida", "se escuchan poco", "no se escuchan",
        ]) { return "up" }
        let downWords = [
            "bajale", "bajarlo", "bajarle", "bajalo", "bajenle", "bajala", "baja ", "bajen",
            "quita", "quitar", "reduce", "reducir", "disminuye", "atenua", "atenuar", "menos",
            "demasiado fuerte", "muy fuerte", "muy alto", "muy alta", "domina", "esta encima",
            "retumba", "chillona", "chillon", "nasal", "mucho ruido", "muy brillante",
            "mas fuerte que", "se mete demasiado", "demasiado brillante", "opaca", "opaco", "apagada",
        ]
        if has(low, ["opaca", "opaco", "apagada", "apagado", "falta brillo", "falta presencia",
                     "falta aire", "necesita brillo", "necesita presencia", "le falta brillo",
                     "le falta presencia", "mas brillo", "mas presencia", "mas aire",
                     "dale brillo", "dale presencia", "brillo a", "presencia a"]) {
            if !has(low, ["menos brillo", "menos presencia", "menos aire", "quita brillo",
                          "demasiado brillante", "muy brillante", "muy chillona"]) {
                return "up"
            }
        }
        if has(low, downWords) { return "down" }
        let upWords = [
            "subele", "subelo", "subanle", "subela", "subirle", "subir", "sube", "suban", "dale", "darle",
            "aumenta", "aumentar", "realza", "realzar", "mas volumen", "mas fuerte", "mas alto", "mas alta",
            "muy bajo", "muy baja", "se escucha poco", "no se escucha", "esta escondida", "esta enterrada",
            "falta", "necesita", "mas al frente", "que corte", "poquito", "un poco",
        ]
        if has(low, upWords) { return "up" }
        if band == "presence" && has(low, ["brillo", "presencia", "aire"]) { return "up" }
        return nil
    }

    static func strength(band: String, low: String) -> Double {
        let base: [String: Double] = [
            "beat": 0.20, "adlibs": 0.16, "backs": 0.16, "vocal": 0.12, "presence": 0.10,
            "body": 0.12, "noise": 0.10, "boxed": 0.12,
        ]
        var mult = 1.0
        if has(low, ["poquito", "poquitito", "apenas", "ligeramente", "suave"]) {
            mult = 0.5
        } else if has(low, ["un poco", "un poquito"]) {
            mult = 0.75
        } else if has(low, ["mucho", "bastante", "demasiado"]) {
            mult = 1.5
        }
        return min((base[band] ?? 0.12) * mult, 0.32)
    }

    static func parse(_ instruction: String) -> [String] {
        let instruction = normalizeInstruction(instruction)
        if instruction.isEmpty { return [] }
        if has(instruction, ["saturad", "saturacion", "saturación", "distorsion", "distorsión", "clipea", "clipping"]) {
            return ["acompressor=threshold=-20dB:ratio=1.35:attack=15:release=180:makeup=1"]
        }
        let clauses = splitClauses(instruction)
        if instruction.contains("compres") && clauses.count < 2 {
            if has(instruction, ["menos", "bajale", "reduce", "afloja"]) {
                return ["acompressor=threshold=-18dB:ratio=1.15:attack=25:release=220:makeup=1"]
            }
            return ["acompressor=threshold=-18dB:ratio=2.2:attack=20:release=180:makeup=1"]
        }
        var actions: [String] = []
        for part in clauses {
            let low = normalizeInstruction(part)
            if has(low, ["saturad", "saturacion", "distorsion", "clipea", "clipping"]) {
                actions.append("acompressor=threshold=-20dB:ratio=1.35:attack=15:release=180:makeup=1")
                continue
            }
            if has(low, ["punch", "pegada"]) && has(low, ["grave", "graves", "bass", "bajo", "lows"]) {
                actions.append("MIXSEL:body:up:0.14")
                continue
            }
            if has(low, ["harsh", "agresiv", "sibil", "estridente", "afilado"]) &&
                has(low, ["alto", "altos", "agudo", "agudos", "high", "menos", "quita", "suaviza"]) {
                actions.append("MIXSEL:presence:down:0.12")
                continue
            }
            if has(low, ["mas cuerpo", "más cuerpo", "dale cuerpo", "cuerpo a"]) {
                actions.append("MIXSEL:body:up:0.12")
                continue
            }
            if has(low, ["mas aire", "más aire", "dale aire", "abrir los altos", "abre los altos"]) {
                actions.append("MIXSEL:presence:up:0.10")
                continue
            }
            var band = detectBand(low)
            var direction = detectDirection(low, band: band)
            if band == nil && has(low, ["brillo", "brillante", "opaca", "opaco"]) {
                band = "presence"
                direction = direction ?? (has(low, ["menos", "bajale", "quita"]) ? "down" : "up")
            }
            if band == nil && has(low, ["grave", "graves", "lows", "low end"]) {
                band = "body"
                if direction == nil {
                    direction = has(low, ["mas", "mas ", "punch", "pegada", "sube", "dale"]) ? "up" : nil
                }
            }
            guard let band else { continue }
            if band == "boxed" {
                actions.append("MIXSEL:boxed:down:0.12")
                continue
            }
            if band == "noise" {
                if has(low, ["noise", "ruido", "hiss", "siseo"]) {
                    actions.append("MIXSEL:noise:down:0.10")
                }
                continue
            }
            var dir = direction
            if dir == nil {
                if has(low, ["mas ", "más ", "dale", "sube", "aumenta", "punch", "pegada"]) {
                    dir = "up"
                } else if has(low, ["menos", "quita", "baja", "reduce", "suaviza"]) {
                    dir = "down"
                } else {
                    continue
                }
            }
            guard let dir else { continue }
            if low.contains("mas fuerte que") && (band == "backs" || band == "adlibs" || band == "vocal") {
                if band != "vocal" {
                    actions.append("MIXSEL:\(band):down:\(pyStrength(strength(band: band, low: low)))")
                    actions.append("MIXSEL:vocal:up:0.10")
                } else {
                    actions.append("MIXSEL:vocal:down:\(pyStrength(strength(band: band, low: low)))")
                }
                continue
            }
            actions.append("MIXSEL:\(band):\(dir):\(pyStrength(strength(band: band, low: low)))")
        }
        var seen = Set<String>()
        var out: [String] = []
        for action in actions where seen.insert(action).inserted {
            out.append(action)
        }
        return out
    }

    private static func pyStrength(_ value: Double) -> String {
        MixLogic.pyFormat(value, decimals: 2)
    }

    static func explain(_ instruction: String) -> MixFeedback {
        let normalized = normalizeInstruction(instruction)
        let actions = parse(normalized)
        let labels = [
            "beat": "beat", "adlibs": "adlibs", "backs": "backs", "vocal": "voces",
            "presence": "brillo/presencia", "body": "cuerpo/graves", "noise": "ruido", "boxed": "boxed",
        ]
        var lines: [String] = []
        for action in actions {
            if action.hasPrefix("MIXSEL:") {
                let parts = action.split(separator: ":").map(String.init)
                if parts.count >= 4 {
                    let verb = parts[2] == "up" ? "subir" : "bajar"
                    lines.append("• \(verb) \(labels[parts[1]] ?? parts[1]) (fuerza \(parts[3]))")
                }
            } else {
                let end = action.index(action.startIndex, offsetBy: min(48, action.count))
                lines.append("• dinámica: \(action[..<end])")
            }
        }
        let clauses = splitClauses(normalized)
        var ambiguous = false
        if actions.isEmpty { ambiguous = true }
        else if clauses.count > 1 && actions.count < clauses.count { ambiguous = true }
        let summary = lines.isEmpty ? "(sin acciones)" : lines.joined(separator: "\n")
        return MixFeedback(actions: actions, summary: summary, ambiguous: ambiguous, clauses: clauses)
    }
}

// MARK: - Analysis model

struct StereoDiag {
    var lrCorrelation: Double
    var leftRmsDbfs: Double
    var rightRmsDbfs: Double
    var leftRightRmsDifferenceDb: Double
    var sideToMidDb: Double
}

struct QuietRegion {
    var start: Double
    var end: Double
    var duration: Double
}

struct EnergyTransition {
    var time: Double
    var fromDbfs: Double
    var toDbfs: Double
    var changeDb: Double
}

struct WindowedRms {
    var minimum: Double
    var p10: Double
    var median: Double
    var p90: Double
    var maximum: Double
    var windows: Int
    var transitions: [EnergyTransition]
}

struct MixAnalysis {
    var sampleRate: Int
    var channels: Int
    var duration: Double
    var codec: String
    var bits: Int
    var loudness: [String: Double]
    var rmsDbfs: Double
    var peakDbfs: Double
    var crestFactorDb: Double
    var dcOffset: Double
    var spectrum: [String: Double]
    var nearFullScaleCount: Int
    var nearFullScaleRatio: Double
    var stereo: StereoDiag?
    var quietRegions: [QuietRegion]
    var windowed: WindowedRms?
}

enum MixAnalysisMath {
    static func db(_ value: Double) -> Double {
        20 * log10(max(value, 1e-12))
    }

    static func percentile(_ values: [Double], _ q: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        if sorted.count == 1 { return sorted[0] }
        let pos = (Double(sorted.count) - 1) * (q / 100)
        let lo = Int(pos)
        let hi = min(sorted.count - 1, lo + 1)
        let frac = pos - Double(lo)
        return sorted[lo] * (1 - frac) + sorted[hi] * frac
    }
}
