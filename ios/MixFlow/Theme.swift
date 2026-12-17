import SwiftUI

enum Theme {
    static let bg = Color.black
    static let card = Color(red: 0.071, green: 0.071, blue: 0.071)
    static let cardEdge = Color(red: 0.173, green: 0.173, blue: 0.173)
    static let text = Color.white
    static let muted = Color(red: 0.639, green: 0.639, blue: 0.639)
    static let muted2 = Color(red: 0.42, green: 0.42, blue: 0.42)
    static let red = Color(red: 0.898, green: 0.224, blue: 0.208)
    static let redDeep = Color(red: 0.545, green: 0.0, blue: 0.0)
    static let btn = Color(red: 0.04, green: 0.04, blue: 0.04)
    static let input = Color(red: 0.04, green: 0.04, blue: 0.04)
    static let titlebar = Color(red: 0.05, green: 0.05, blue: 0.05)
    static let track = Color(red: 0.082, green: 0.082, blue: 0.082)

    static func touch(_ width: CGFloat) -> CGFloat { width >= 700 ? 56 : 48 }
}

struct MixWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1024
}

extension EnvironmentValues {
    var mixWidth: CGFloat {
        get { self[MixWidthKey.self] }
        set { self[MixWidthKey.self] = newValue }
    }
}

struct TouchButton: View {
    var title: String
    var filled = false
    var danger = false
    var disabled = false
    var action: () -> Void
    @Environment(\.mixWidth) private var width

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: width >= 700 ? 17 : 15, weight: filled ? .semibold : .medium))
                .foregroundColor(disabled ? Theme.muted2 : (filled ? .white : (danger ? Theme.red : .white)))
                .frame(maxWidth: .infinity)
                .frame(minHeight: Theme.touch(width))
                .padding(.horizontal, 8)
                .background(filled && !disabled ? Theme.red : Theme.btn)
                .overlay(RoundedRectangle(cornerRadius: 2).stroke(disabled ? Color(white: 0.15) : (filled ? Color.clear : Color(white: 0.18)), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.55 : 1)
    }
}

struct Card<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card)
            .overlay(RoundedRectangle(cornerRadius: 2).stroke(Theme.cardEdge, lineWidth: 1))
    }
}

struct ProgressRule: View {
    var fraction: Double
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color(white: 0.08))
                Rectangle().fill(Theme.red).frame(width: max(0, geo.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: 4)
    }
}

struct LUFSGauge: View {
    var lufs: Double?
    var body: some View {
        ZStack {
            Circle().stroke(Color(white: 0.16), lineWidth: 6)
            Circle()
                .trim(from: 0, to: 0.75 * span)
                .stroke(Theme.red, style: StrokeStyle(lineWidth: 6, lineCap: .butt))
                .rotationEffect(.degrees(135))
            VStack(spacing: 0) {
                Text(lufs.map { String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), $0) } ?? "—")
                    .font(.system(size: 16, weight: .black))
                    .foregroundColor(.white)
                Text("LUFS").font(.system(size: 9, weight: .medium)).foregroundColor(Theme.muted)
            }
        }
        .frame(width: 86, height: 86)
        .overlay(alignment: .bottom) {
            Text("MASTER").font(.system(size: 9)).foregroundColor(Theme.muted2).offset(y: 16)
        }
        .padding(.bottom, 14)
    }

    private var span: Double {
        let value = lufs ?? -14
        return max(0.08, min(1, (-6 - value) / 14))
    }
}

struct LogoMark: View {
    var side: CGFloat = 72
    var body: some View {
        Canvas { ctx, size in
            let s = min(size.width, size.height)
            var path = Path()
            path.move(to: CGPoint(x: s * 0.08, y: s * 0.88))
            path.addLine(to: CGPoint(x: s * 0.28, y: s * 0.12))
            path.addLine(to: CGPoint(x: s * 0.48, y: s * 0.55))
            path.addLine(to: CGPoint(x: s * 0.62, y: s * 0.18))
            path.addLine(to: CGPoint(x: s * 0.92, y: s * 0.88))
            path.addLine(to: CGPoint(x: s * 0.72, y: s * 0.88))
            path.addLine(to: CGPoint(x: s * 0.60, y: s * 0.48))
            path.addLine(to: CGPoint(x: s * 0.50, y: s * 0.72))
            path.addLine(to: CGPoint(x: s * 0.36, y: s * 0.40))
            path.addLine(to: CGPoint(x: s * 0.26, y: s * 0.88))
            path.closeSubpath()
            ctx.fill(path, with: .linearGradient(
                Gradient(colors: [Color(white: 0.85), Theme.red, Color(white: 0.55)]),
                startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: s, y: s)))
        }
        .frame(width: side, height: side)
        .accessibilityLabel("AM")
    }
}

struct DecorativeWave: View {
    var bars: Int = 48
    var body: some View {
        Canvas { ctx, size in
            let mid = size.height / 2
            var rng = SeededRandom(seed: 42)
            let step = max(3, size.width / CGFloat(bars))
            for i in 0..<bars {
                let amp = 4 + size.height * 0.38 * abs(sin(Double(i) * 0.45)) * (0.45 + 0.55 * rng.next())
                let x = CGFloat(i) * step + 2
                let rect = CGRect(x: x, y: mid - CGFloat(amp) / 2, width: max(2, step - 2), height: CGFloat(amp))
                ctx.fill(Path(rect), with: .color(Theme.red))
            }
        }
    }
}

struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed == 0 ? 1 : seed }
    mutating func next() -> Double {
        state = state &* 6364136223846793005 &+ 1
        return Double((state >> 33) % 10_000) / 10_000
    }
}

func clock(_ seconds: Double) -> String {
    let s = max(0, seconds)
    return String(format: "%d:%02d", locale: Locale(identifier: "en_US_POSIX"), Int(s) / 60, Int(s) % 60)
}

func metaLine(bits: Int, sr: Int, channels: Int) -> String {
    let b = bits > 0 ? bits : 24
    let ch = channels == 2 ? "Stereo" : "\(channels) ch"
    let khz = String(format: "%.1f kHz", locale: Locale(identifier: "en_US_POSIX"), Double(sr) / 1000)
    return "\(b)-bit / \(khz) / \(ch)"
}
