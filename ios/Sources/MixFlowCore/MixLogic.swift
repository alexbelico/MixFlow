import Foundation

/// MIX-mode decisions ported from MixFlowAssistant.py and MixFlowAnalyzer.py.
/// Numeric thresholds, filter strings, and the loudness search match those files.
enum MixLogic {

    struct Snapshot {
        var inputI: Double?
        var inputTP: Double?
        var inputLRA: Double?
        var crestDB: Double
        var dcOffset: Double
        var spectrum: [String: Double]

        init(inputI: Double? = nil, inputTP: Double? = nil, inputLRA: Double? = nil,
             crestDB: Double = 0, dcOffset: Double = 0, spectrum: [String: Double] = [:]) {
            self.inputI = inputI
            self.inputTP = inputTP
            self.inputLRA = inputLRA
            self.crestDB = crestDB
            self.dcOffset = dcOffset
            self.spectrum = spectrum
        }
    }

    struct Recommendation {
        var key: String
        var target: Double
        var label: String
    }

    struct Explanation {
        var actions: [String]
        var summary: String
        var ambiguous: Bool
        var clauses: [String]
    }

    struct LoudnessReading {
        var inputI: Double
        var inputTP: Double
        var inputLRA: Double
    }

    struct TailCheck {
        var ok: Bool
        var peakDB: Double?
        var rmsDB: Double?
        var bodyRMSDB: Double?
        var burst: Bool
        var hardClip: Bool
        var spike: Bool
    }

    struct LoudnessReport {
        var status: String
        var target: Double?
        var finalLUFS: Double
        var finalTruePeakDBTP: Double
        var fixedGainDB: Double
        var plrDB: Double
        var linearCeilingLUFS: Double
        var estimatedSacrificeDB: Double
        var inputLRA: Double
        var lufsTolerance: Double
        var truePeakLimitDBTP: Double
        var limiterProfile: String
        var limitDBFS: Double
        var iterations: Int
        var lufsError: Double
        var tailOK: Bool
        var tailPeakDB: Double?
        var tailRMSDB: Double?
        var tailRepaired: Bool
    }

    struct MixProgress {
        var stage: String
        var detail: String
        var fraction: Double
    }

    protocol AudioBackend {
        func probeDuration(_ url: URL) throws -> Double
        func measureLoudnorm(_ url: URL, targetI: Double) throws -> LoudnessReading
        func render(input: URL, output: URL, filter: String?, sampleRate: Int, onFraction: ((Double) -> Void)?) throws
        func verifyTail(_ url: URL) throws -> TailCheck
    }

    static let totalSteps = 9

    // MARK: - Formatting (C locale, same fixed decimals as Python)

    static func fixed(_ value: Double, _ decimals: Int) -> String {
        String(format: "%.\(decimals)f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    static func signedFixed(_ value: Double, _ decimals: Int) -> String {
        String(format: "%+.\(decimals)f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    /// Python's default `str(float)` / f"{x:g}" for the finite values MixFlow prints.
    static func pythonG(_ value: Double) -> String {
        var s = fixed(value, 10)
        if s.contains(".") {
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
        }
        return s
    }

    // MARK: - Loudness recommendation (recommend_loudness / loudness presets)

    static func recommend(_ analysis: Snapshot?) -> Recommendation {
        guard let analysis else { return Recommendation(key: "3", target: -10, label: "Habitual") }
        let lufs = analysis.inputI ?? -14
        let tp = analysis.inputTP ?? -1
        let lra = analysis.inputLRA ?? 0
        let crest = analysis.crestDB
        if tp > -0.3 || lufs > -8.5 { return Recommendation(key: "1", target: -14, label: "Light") }
        if lra > 12 || crest > 16 { return Recommendation(key: "2", target: -12, label: "Básico") }
        if lufs < -16 { return Recommendation(key: "3", target: -10, label: "Habitual") }
        return Recommendation(key: "2", target: -12, label: "Básico")
    }

    static func estimateLinearCeiling(inputI: Double, inputTP: Double, tpLimit: Double = -1) -> Double {
        tpLimit - (inputTP - inputI)
    }

    static func suggestAttainableTarget(inputI: Double, inputTP: Double, wanted: Double?, tpLimit: Double = -1) -> (target: Double, ceiling: Double) {
        let ceiling = estimateLinearCeiling(inputI: inputI, inputTP: inputTP, tpLimit: tpLimit) + 1.5
        let presets = [-14.0, -12.0, -10.0, -8.0]
        let reachable = presets.filter { $0 <= ceiling + 0.05 }
        if let wanted, wanted <= ceiling + 0.05 { return (wanted, ceiling) }
        if !reachable.isEmpty {
            let below = reachable.filter { wanted == nil || $0 <= (wanted ?? 0) + 0.05 }
            return ((below.max() ?? reachable.max() ?? -14), ceiling)
        }
        return (-14, ceiling)
    }

    static func dynamicSacrificeDB(target: Double, ceiling: Double) -> Double {
        max(0, target - ceiling)
    }

    // MARK: - Adaptive recipe (adaptive_mix_filters)

    static func adaptiveMixFilters(_ analysis: Snapshot) -> [String] {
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
        let lra = analysis.inputLRA ?? 0
        let crest = analysis.crestDB
        if lra > 8 && crest > 14 {
            filters.append("acompressor=threshold=-18dB:ratio=1.35:attack=20:release=180:makeup=1")
        } else if lra > 8 && crest > 10 {
            filters.append("acompressor=threshold=-18dB:ratio=1.2:attack=25:release=220:makeup=1")
        }
        let dc = analysis.dcOffset
        if abs(dc) > 0.001 {
            let shift = max(-0.1, min(0.1, -dc))
            filters.append("dcshift=shift=\(fixed(shift, 6))")
        }
        return filters
    }

    // MARK: - Loudness chain (_loudness_filter_chain)

    static func loudnessFilterChain(gainDB: Double, duration: Double, limitDBFS: Double = -1.30, heavy: Bool = false) -> String {
        let gainAmp = pow(10.0, gainDB / 20.0)
        let limitAmp = pow(10.0, limitDBFS / 20.0)
        let fadeIn = 0.003
        let fadeOut = heavy ? 0.035 : 0.018
        let release = heavy ? 200 : 140
        var parts = [
            "volume=\(fixed(gainAmp, 10))",
            "aresample=176400",
            "alimiter=limit=\(fixed(limitAmp, 10)):attack=1:release=\(release):level=false",
            "afade=t=in:st=0:d=\(fixed(fadeIn, 3))",
        ]
        if duration > fadeOut * 3 {
            let start = max(0, duration - fadeOut)
            parts.append("afade=t=out:st=\(fixed(start, 4)):d=\(fixed(fadeOut, 3))")
        }
        parts.append("aresample=44100")
        return parts.joined(separator: ",")
    }

    static func loudnormMeasureFilter(targetI: Double) -> String {
        "loudnorm=I=\(targetI):TP=-1:LRA=11:print_format=json"
    }

    static let analysisLoudnormFilter = "loudnorm=I=-10:TP=-1:LRA=11:print_format=json"

    // MARK: - Selective EQ (apply_mix_selective graph, without running FFmpeg)

    /// nil when the spec produces no filters (Python then reencodes pcm_s24le with no -af and no -ar).
    static func selectiveFilterChain(_ spec: String) -> String? {
        // q is Python's default float text for 0.70 / 0.80 / 0.90 ("0.7", "0.8", "0.9").
        let simpleBands: [String: (Int, String)] = [
            "beat": (110, "0.7"), "body": (205, "0.8"), "boxed": (470, "0.9"), "noise": (10500, "0.8"),
        ]
        let voiceLike: Set<String> = ["vocal", "presence", "adlibs", "backs"]
        var filters: [String] = []
        for part in spec.split(separator: ";") {
            let bits = part.split(separator: ":").map { String($0).trimmingCharacters(in: .whitespaces) }
            if bits.count < 3 || bits[0] != "MIXSEL" { continue }
            let target = bits[1]
            let direction = bits[2]
            guard let strength = bits.count > 3 ? Double(bits[3]) : 0.15 else { continue }
            var gainDB = max(0.4, min(3.0, abs(strength) * 10.0))
            if direction != "up" { gainDB = -gainDB }
            if voiceLike.contains(target) {
                let g1 = gainDB * 0.85
                let g2 = gainDB * ((target == "presence" || target == "adlibs") ? 1.0 : 0.75)
                let freqs = (target == "presence" || target == "adlibs") ? (2500, 3800) : (1800, 3200)
                filters.append("equalizer=f=\(freqs.0):t=q:w=1.05:g=\(fixed(g1, 3))")
                filters.append("equalizer=f=\(freqs.1):t=q:w=0.95:g=\(fixed(g2, 3))")
                let bassComp = gainDB > 0 ? -abs(gainDB) * 0.40 : abs(gainDB) * 0.25
                filters.append("equalizer=f=95:t=q:w=0.85:g=\(fixed(bassComp, 3))")
                let levelComp = gainDB > 0 ? -abs(gainDB) * 0.28 : abs(gainDB) * 0.12
                let volume = pow(10.0, levelComp / 20.0)
                filters.append("volume=\(fixed(volume, 8))")
            } else if let band = simpleBands[target] {
                filters.append("equalizer=f=\(band.0):t=q:w=\(band.1):g=\(fixed(gainDB, 3))")
            }
        }
        if filters.isEmpty { return nil }
        return filters.joined(separator: ",")
    }

    // MARK: - Natural language (normalize_instruction + parse_mezcla_feedback)

    static func normalizeInstruction(_ raw: String) -> String {
        var s = raw.lowercased(with: Locale(identifier: "en_US_POSIX")).trimmingCharacters(in: .whitespacesAndNewlines)
        let replacements: [(String, String)] = [
            ("súbele", "subele"), ("súbelo", "subelo"), ("súbanle", "subanle"), ("súbela", "subela"),
            ("subirle", "subele"), ("subíle", "subele"),
            ("bájale", "bajale"), ("bájalo", "bajalo"), ("bájenle", "bajenle"), ("bájala", "bajala"),
            ("más", "mas"), ("está", "esta"), ("están", "estan"), ("aquí", "aqui"),
            ("escuha", "escucha"), ("escuhan", "escuchan"), ("escuchar", "escuchar"),
            ("escucha", "escucha"), ("escuchan", "escuchan"), ("se escucha", "se escucha"),
            ("main vocal", "voz principal"), ("lead vocal", "voz principal"),
            ("back vocals", "backs"), ("back vocal", "backs"), ("background vocals", "backs"),
            ("ad libs", "adlibs"), ("ad-libs", "adlibs"), ("remarque", "remarques"),
            ("terminaciones", "backs / remarques"), ("poquitito", "poquito"), ("un poquitito", "un poquito"),
        ]
        for (a, b) in replacements { s = s.replacingOccurrences(of: a, with: b) }
        return collapseWhitespace(s)
    }

    static func splitClauses(_ instruction: String) -> [String] {
        let pattern = "\\s*(?:\\by\\b|\\bademas\\b|\\bademás\\b|\\btambien\\b|\\btambién\\b|,|;|\\+)\\s*"
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            let t = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? [] : [t]
        }
        let ns = instruction as NSString
        let range = NSRange(location: 0, length: ns.length)
        let matches = re.matches(in: instruction, range: range)
        var parts: [String] = []
        var cursor = 0
        for match in matches {
            let loc = match.range.location
            if loc > cursor {
                parts.append(ns.substring(with: NSRange(location: cursor, length: loc - cursor)))
            }
            cursor = loc + match.range.length
        }
        if cursor < ns.length { parts.append(ns.substring(from: cursor)) }
        return parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    static func detectBand(_ low: String) -> String? {
        if containsAny(low, ["boxed", "boxy", "encajonada", "encajonado", "caja", "cajosa", "sonido de caja"]) {
            return "boxed"
        }
        if containsAny(low, ["noise", "ruido", "ruidos", "hiss", "siseo", "zumbido", "hum", "fondo ruidoso"]) {
            return "noise"
        }
        if containsAny(low, ["harsh", "harshness", "agresivo en altos", "agresivos en altos",
                             "sibilancia", "sibilant", "chillona", "chillon", "estridente", "afilado",
                             "en los altos", "en los agudos", "los altos", "los agudos", "highs"]) {
            if containsAny(low, ["menos", "quita", "bajale", "reduce", "suaviza", "atenua", "demasiado", "muy"]) {
                return "presence"
            }
        }
        if containsAny(low, ["adlibs", "adlib", "ad libs", "ad-libs"]) { return "adlibs" }
        if containsAny(low, ["backs", "back vocal", "back vocals", "remarques", "remarque", "remates",
                             "terminaciones", "dobles", "doblajes", "coritos", "segunda voz",
                             "segundas voces", "voz secundaria", "voces secundarias", "voz del coro", "coros"]) {
            return "backs"
        }
        if containsAny(low, ["voz principal", "main vocal", "lead vocal", "la voz", "las voces",
                             "a la voz", "a las voces", "de la voz", "de las voces", "vocal", "voz", "voces"]) {
            if containsAny(low, ["brillo", "brillante", "presencia", "claridad", "aire", "opaca", "opaco"]) {
                return "presence"
            }
            return "vocal"
        }
        if containsAny(low, ["brillo", "brillante", "presencia", "claridad", "aire", "opaca", "opaco", "apagada", "apagado"]) {
            return "presence"
        }
        let levelBajo = containsAny(low, [
            "muy bajo", "muy baja", "esta bajo", "esta baja", "estan bajas", "estan muy bajas",
            "estan bajos", "se escucha bajo", "se oyen bajas", "voces bajas", "voz baja", "volumen bajo",
        ])
        if !levelBajo && containsAny(low, [
            "graves", "grave", "lows", "low end", "lowend", "punch en", "mas punch", "más punch",
            "pegada", "cuerpo en graves", "en los graves", "los graves", "subgrave", "subgraves",
        ]) {
            return containsAny(low, ["cuerpo", "punch", "pegada"]) ? "body" : "beat"
        }
        if !levelBajo && containsAny(low, ["beat", "instrumental", "pista", "base", "track",
                                           "kick", "bombo", "sub bass", "bass", "el bajo", "al bajo", "del bajo"]) {
            return "beat"
        }
        if containsAny(low, ["cuerpo", "pecho", "peso"]) && !low.contains("beat") { return "body" }
        if containsAny(low, ["pegada", "punch", "corte", "adelante", "chillona", "nasal"]) { return "presence" }
        return nil
    }

    static func detectDirection(_ low: String, band: String?) -> String? {
        if band == "boxed" || band == "noise" { return "down" }
        if containsAny(low, [
            "voces muy bajas", "las voces estan muy bajas", "voces estan muy bajas",
            "voz muy baja", "las voces estan bajas", "voces estan bajas", "voz baja", "voces bajas",
            "las voces se oyen bajas", "las voces suenan bajas", "voz enterrada", "voces enterradas",
            "voces escondidas", "esta enterrada", "esta escondida", "se escuchan poco", "no se escuchan",
        ]) { return "up" }
        let downWords = ["bajale", "bajarlo", "bajarle", "bajalo", "bajenle", "bajala", "baja ", "bajen",
                         "quita", "quitar", "reduce", "reducir", "disminuye", "atenua", "atenuar", "menos",
                         "demasiado fuerte", "muy fuerte", "muy alto", "muy alta", "domina", "esta encima",
                         "retumba", "chillona", "chillon", "nasal", "mucho ruido", "muy brillante",
                         "mas fuerte que", "se mete demasiado", "demasiado brillante", "opaca", "opaco", "apagada"]
        if containsAny(low, ["opaca", "opaco", "apagada", "apagado", "falta brillo", "falta presencia",
                             "falta aire", "necesita brillo", "necesita presencia", "le falta brillo",
                             "le falta presencia", "mas brillo", "mas presencia", "mas aire",
                             "dale brillo", "dale presencia", "brillo a", "presencia a"]) {
            if !containsAny(low, ["menos brillo", "menos presencia", "menos aire", "quita brillo",
                                  "demasiado brillante", "muy brillante", "muy chillona"]) {
                return "up"
            }
        }
        if containsAny(low, downWords) { return "down" }
        let upWords = ["subele", "subelo", "subanle", "subela", "subirle", "subir", "sube", "suban", "dale", "darle",
                       "aumenta", "aumentar", "realza", "realzar", "mas volumen", "mas fuerte", "mas alto", "mas alta",
                       "muy bajo", "muy baja", "se escucha poco", "no se escucha", "esta escondida", "esta enterrada",
                       "falta", "necesita", "mas al frente", "que corte", "poquito", "un poco"]
        if containsAny(low, upWords) { return "up" }
        if band == "presence" && containsAny(low, ["brillo", "presencia", "aire"]) { return "up" }
        return nil
    }

    static func mezclaStrength(band: String?, _ low: String) -> Double {
        let base: [String: Double] = [
            "beat": 0.20, "adlibs": 0.16, "backs": 0.16, "vocal": 0.12, "presence": 0.10,
            "body": 0.12, "noise": 0.10, "boxed": 0.12,
        ]
        let b = base[band ?? ""] ?? 0.12
        var mult = 1.0
        if containsAny(low, ["poquito", "poquitito", "apenas", "ligeramente", "suave"]) { mult = 0.5 }
        else if containsAny(low, ["un poco", "un poquito"]) { mult = 0.75 }
        else if containsAny(low, ["mucho", "bastante", "demasiado"]) { mult = 1.5 }
        return min(b * mult, 0.32)
    }

    static func parseMezclaFeedback(_ instruction: String) -> [String] {
        let instruction = normalizeInstruction(instruction)
        if instruction.isEmpty { return [] }
        if containsAny(instruction, ["saturad", "saturacion", "saturación", "distorsion", "distorsión", "clipea", "clipping"]) {
            return ["acompressor=threshold=-20dB:ratio=1.35:attack=15:release=180:makeup=1"]
        }
        let clauses = splitClauses(instruction)
        if instruction.contains("compres") && clauses.count < 2 {
            if containsAny(instruction, ["menos", "bajale", "reduce", "afloja"]) {
                return ["acompressor=threshold=-18dB:ratio=1.15:attack=25:release=220:makeup=1"]
            }
            return ["acompressor=threshold=-18dB:ratio=2.2:attack=20:release=180:makeup=1"]
        }
        var actions: [String] = []
        for part in clauses {
            let low = normalizeInstruction(part)
            if containsAny(low, ["saturad", "saturacion", "distorsion", "clipea", "clipping"]) {
                actions.append("acompressor=threshold=-20dB:ratio=1.35:attack=15:release=180:makeup=1")
                continue
            }
            if containsAny(low, ["punch", "pegada"]) && containsAny(low, ["grave", "graves", "bass", "bajo", "lows"]) {
                actions.append("MIXSEL:body:up:0.14")
                continue
            }
            if containsAny(low, ["harsh", "agresiv", "sibil", "estridente", "afilado"]) &&
                containsAny(low, ["alto", "altos", "agudo", "agudos", "high", "menos", "quita", "suaviza"]) {
                actions.append("MIXSEL:presence:down:0.12")
                continue
            }
            if containsAny(low, ["mas cuerpo", "más cuerpo", "dale cuerpo", "cuerpo a"]) {
                actions.append("MIXSEL:body:up:0.12")
                continue
            }
            if containsAny(low, ["mas aire", "más aire", "dale aire", "abrir los altos", "abre los altos"]) {
                actions.append("MIXSEL:presence:up:0.10")
                continue
            }
            var band = detectBand(low)
            var direction = detectDirection(low, band: band)
            if band == nil && containsAny(low, ["brillo", "brillante", "opaca", "opaco"]) {
                band = "presence"
                if direction == nil {
                    direction = containsAny(low, ["menos", "bajale", "quita"]) ? "down" : "up"
                }
            }
            if band == nil && containsAny(low, ["grave", "graves", "lows", "low end"]) {
                band = "body"
                if direction == nil && containsAny(low, ["mas", "mas ", "punch", "pegada", "sube", "dale"]) {
                    direction = "up"
                }
            }
            if band == nil { continue }
            if band == "boxed" { actions.append("MIXSEL:boxed:down:0.12"); continue }
            if band == "noise" {
                if containsAny(low, ["noise", "ruido", "hiss", "siseo"]) {
                    actions.append("MIXSEL:noise:down:0.10")
                }
                continue
            }
            if direction == nil {
                if containsAny(low, ["mas ", "más ", "dale", "sube", "aumenta", "punch", "pegada"]) { direction = "up" }
                else if containsAny(low, ["menos", "quita", "baja", "reduce", "suaviza"]) { direction = "down" }
                else { continue }
            }
            if low.contains("mas fuerte que") && (band == "backs" || band == "adlibs" || band == "vocal") {
                if band != "vocal" {
                    actions.append("MIXSEL:\(band!):down:\(fixed(mezclaStrength(band: band, low), 2))")
                    actions.append("MIXSEL:vocal:up:0.10")
                } else {
                    actions.append("MIXSEL:vocal:down:\(fixed(mezclaStrength(band: band, low), 2))")
                }
                continue
            }
            let strength = mezclaStrength(band: band, low)
            actions.append("MIXSEL:\(band!):\(direction!):\(fixed(strength, 2))")
        }
        var seen = Set<String>()
        var out: [String] = []
        for action in actions where seen.insert(action).inserted { out.append(action) }
        return out
    }

    static func explain(_ instruction: String) -> Explanation {
        let normalized = normalizeInstruction(instruction)
        let actions = parseMezclaFeedback(instruction)
        let labels = ["beat": "beat", "adlibs": "adlibs", "backs": "backs", "vocal": "voces",
                      "presence": "brillo/presencia", "body": "cuerpo/graves", "noise": "ruido", "boxed": "boxed"]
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
        return Explanation(actions: actions, summary: summary, ambiguous: ambiguous, clauses: clauses)
    }

    // MARK: - apply_loudness

    static func applyLoudness(source: URL, target: Double?, output: URL, backend: AudioBackend,
                              onProgress: ((MixProgress) -> Void)? = nil) throws -> LoudnessReport {
        if target == nil {
            if source.path != output.path {
                if FileManager.default.fileExists(atPath: output.path) {
                    try FileManager.default.removeItem(at: output)
                }
                try FileManager.default.copyItem(at: source, to: output)
            }
            return LoudnessReport(status: "unchanged", target: nil, finalLUFS: .nan, finalTruePeakDBTP: .nan,
                                  fixedGainDB: 0, plrDB: 0, linearCeilingLUFS: .nan, estimatedSacrificeDB: 0,
                                  inputLRA: .nan, lufsTolerance: 0.5, truePeakLimitDBTP: -1, limiterProfile: "unchanged",
                                  limitDBFS: 0, iterations: 0, lufsError: 0, tailOK: true, tailPeakDB: nil,
                                  tailRMSDB: nil, tailRepaired: false)
        }
        let toleranceLU = 0.5
        let softToleranceLU = 0.85
        let extremeLU = 1.55
        let tpLimit = -1.0
        let tpAccept = -0.95
        let wanted = target!
        onProgress?(MixProgress(stage: "Normalizando loudness…",
                                detail: "Objetivo \(pythonG(wanted)) LUFS (ganancia fija iterativa)",
                                fraction: 0))
        let measured = try backend.measureLoudnorm(source, targetI: wanted)
        let inputI = measured.inputI
        let inputTP = measured.inputTP
        let inputLRA = measured.inputLRA
        if !inputI.isFinite || !inputTP.isFinite {
            throw MixError("Mediciones LUFS/true peak inválidas; se cancela el render.")
        }
        let requestedGain = wanted - inputI
        let plr = inputTP - inputI
        let linearCeiling = estimateLinearCeiling(inputI: inputI, inputTP: inputTP, tpLimit: tpLimit)
        let estimatedReduction = max(0, wanted - linearCeiling)
        let duration = try backend.probeDuration(source)
        // Python: out.stem + "_fixedgain_work.wav" beside the preview.
        let tmpURL = output.deletingLastPathComponent().appendingPathComponent(output.deletingPathExtension().lastPathComponent + "_fixedgain_work.wav")
        let bestURL = output.deletingLastPathComponent().appendingPathComponent(output.deletingPathExtension().lastPathComponent + "_fixedgain_best.wav")
        var heavy = estimatedReduction > 3
        var limitDBFS = heavy ? -1.35 : -1.30
        var gainDB = requestedGain
        if estimatedReduction > 2 {
            gainDB = requestedGain + min(estimatedReduction * 0.55, 6)
        }
        struct Best { var finalI: Double; var finalTP: Double; var gain: Double; var iteration: Int; var absErr: Double }
        var best: Best?
        let maxIters = 8
        let maxGain = requestedGain + 18
        let minGain = requestedGain - 3
        for it in 1...maxIters {
            gainDB = max(minGain, min(maxGain, gainDB))
            if FileManager.default.fileExists(atPath: tmpURL.path) {
                try? FileManager.default.removeItem(at: tmpURL)
            }
            onProgress?(MixProgress(stage: "Normalizando loudness…",
                                    detail: "Intento \(it)/\(maxIters) · ganancia \(signedFixed(gainDB, 2)) dB",
                                    fraction: Double(it - 1) / Double(maxIters)))
            let chainHeavy = heavy || it > 2
            let filter = loudnessFilterChain(gainDB: gainDB, duration: duration, limitDBFS: limitDBFS, heavy: chainHeavy)
            try backend.render(input: source, output: tmpURL, filter: filter, sampleRate: 44100) { frac in
                onProgress?(MixProgress(stage: "Normalizando loudness…",
                                        detail: "Intento \(it)/\(maxIters) · ganancia \(signedFixed(gainDB, 2)) dB",
                                        fraction: (Double(it - 1) + frac) / Double(maxIters)))
            }
            let final: LoudnessReading
            do { final = try backend.measureLoudnorm(tmpURL, targetI: wanted) }
            catch { continue }
            let finalI = final.inputI
            let finalTP = final.inputTP
            if !finalI.isFinite || !finalTP.isFinite { continue }
            let tpOK = finalTP <= tpAccept
            let err = wanted - finalI
            let absErr = abs(err)
            if tpOK {
                if best == nil || absErr < best!.absErr {
                    if FileManager.default.fileExists(atPath: bestURL.path) {
                        try? FileManager.default.removeItem(at: bestURL)
                    }
                    try FileManager.default.copyItem(at: tmpURL, to: bestURL)
                    best = Best(finalI: finalI, finalTP: finalTP, gain: gainDB, iteration: it, absErr: absErr)
                }
                if absErr <= toleranceLU { break }
                let boost = err * ((heavy || absErr > 0.4) ? 1.15 : 1.05)
                if abs(boost) < 0.05 { break }
                gainDB += boost
                heavy = true
                limitDBFS = min(limitDBFS, -1.32)
                continue
            }
            limitDBFS = max(limitDBFS - 0.08, -1.55)
            heavy = true
            if let best, best.absErr <= softToleranceLU { break }
            gainDB -= 0.15
        }
        if FileManager.default.fileExists(atPath: tmpURL.path) {
            try? FileManager.default.removeItem(at: tmpURL)
        }
        guard let best, FileManager.default.fileExists(atPath: bestURL.path) else {
            throw MixError("Loudness rechazado: no se pudo obtener una medición válida tras \(maxIters) intentos. Objetivo=\(pythonG(wanted)) LUFS.")
        }
        if FileManager.default.fileExists(atPath: output.path) {
            try? FileManager.default.removeItem(at: output)
        }
        try FileManager.default.copyItem(at: bestURL, to: output)
        try? FileManager.default.removeItem(at: bestURL)
        let sacrifice = max(estimatedReduction, max(0, best.gain - (tpLimit - inputTP)))
        let absErr = best.absErr
        let status: String
        if absErr <= toleranceLU { status = "verified" }
        else if absErr <= softToleranceLU { status = "verified_soft" }
        else if absErr <= extremeLU && best.finalTP <= tpAccept { status = "delivered_limited" }
        else {
            try? FileManager.default.removeItem(at: output)
            let suggested = suggestAttainableTarget(inputI: inputI, inputTP: inputTP, wanted: wanted, tpLimit: tpLimit).target
            throw MixError("Loudness rechazado: fuera de rango extremo tras \(best.iteration) intentos. Objetivo=\(pythonG(wanted)) LUFS; final=\(fixed(best.finalI, 2)) LUFS; true peak=\(fixed(best.finalTP, 2)) dBTP; techo lineal≈\(fixed(linearCeiling, 1)) LUFS; sugerido≈\(pythonG(suggested)) LUFS.")
        }
        var report = LoudnessReport(
            status: status, target: wanted, finalLUFS: best.finalI, finalTruePeakDBTP: best.finalTP,
            fixedGainDB: best.gain, plrDB: plr, linearCeilingLUFS: linearCeiling,
            estimatedSacrificeDB: sacrifice, inputLRA: inputLRA, lufsTolerance: toleranceLU,
            truePeakLimitDBTP: tpLimit, limiterProfile: heavy ? "iterative_heavy" : "iterative",
            limitDBFS: limitDBFS, iterations: best.iteration, lufsError: absErr,
            tailOK: true, tailPeakDB: nil, tailRMSDB: nil, tailRepaired: false)
        let tail = (try? backend.verifyTail(output)) ?? TailCheck(ok: true, peakDB: nil, rmsDB: nil, bodyRMSDB: nil, burst: false, hardClip: false, spike: false)
        report.tailOK = tail.ok
        report.tailPeakDB = tail.peakDB
        report.tailRMSDB = tail.rmsDB
        if !report.tailOK {
            do {
                let repaired = output.deletingLastPathComponent().appendingPathComponent(output.deletingPathExtension().lastPathComponent + "_tailfix.wav")
                let dur = (try? backend.probeDuration(output)) ?? duration
                let fade = min(0.08, max(0.04, (dur > 0 ? dur : 1) * 0.02))
                let st = max(0, (dur > 0 ? dur : fade) - fade)
                let af = "afade=t=out:st=\(fixed(st, 4)):d=\(fixed(fade, 3))"
                try backend.render(input: output, output: repaired, filter: af, sampleRate: 44100, onFraction: nil)
                if FileManager.default.fileExists(atPath: output.path) { try? FileManager.default.removeItem(at: output) }
                try FileManager.default.copyItem(at: repaired, to: output)
                try? FileManager.default.removeItem(at: repaired)
                let tail2 = (try? backend.verifyTail(output)) ?? tail
                report.tailOK = tail2.ok
                report.tailRepaired = true
                report.tailPeakDB = tail2.peakDB
                report.tailRMSDB = tail2.rmsDB
            } catch {
                report.tailRepaired = false
            }
        }
        return report
    }

    // MARK: - helpers

    private static func containsAny(_ text: String, _ keys: [String]) -> Bool {
        keys.contains { text.contains($0) }
    }

    private static func collapseWhitespace(_ s: String) -> String {
        guard let re = try? NSRegularExpression(pattern: "\\s+") else { return s }
        let ns = s as NSString
        return re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: ns.length), withTemplate: " ")
    }
}

struct MixError: LocalizedError, CustomStringConvertible {
    var description: String
    var errorDescription: String? { description }
    init(_ description: String) { self.description = description }
}
