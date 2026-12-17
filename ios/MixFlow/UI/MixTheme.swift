import SwiftUI

enum MixTheme {
    static let bg = Color.black
    static let card = Color(red: 0.07, green: 0.07, blue: 0.07)
    static let cardBorder = Color(red: 0.17, green: 0.17, blue: 0.17)
    static let titlebar = Color(red: 0.05, green: 0.05, blue: 0.05)
    static let fg = Color.white
    static let muted = Color(red: 0.64, green: 0.64, blue: 0.64)
    static let muted2 = Color(red: 0.42, green: 0.42, blue: 0.42)
    static let red = Color(red: 0.72, green: 0.11, blue: 0.11)
    static let redSoft = Color(red: 0.90, green: 0.22, blue: 0.21)
    static let input = Color(red: 0.04, green: 0.04, blue: 0.04)
    static let div = Color(red: 0.16, green: 0.16, blue: 0.16)

    static func kHz(_ sr: Int) -> String {
        String(format: "%.1f kHz", Double(sr) / 1000)
    }

    static func clock(_ seconds: Double) -> String {
        let s = max(0, seconds)
        return String(format: "%d:%02d", Int(s) / 60, Int(s) % 60)
    }
}

struct AMMark: View {
    var side: CGFloat = 72
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: side * 0.12, style: .continuous)
                .fill(LinearGradient(colors: [Color(white: 0.16), .black], startPoint: .top, endPoint: .bottom))
            RoundedRectangle(cornerRadius: side * 0.12, style: .continuous)
                .stroke(MixTheme.redSoft, lineWidth: 1.5)
            Text("AM")
                .font(.system(size: side * 0.38, weight: .black))
                .foregroundStyle(
                    LinearGradient(colors: [Color(white: 0.95), MixTheme.redSoft, Color(white: 0.55)],
                                   startPoint: .top, endPoint: .bottom))
                .shadow(color: MixTheme.red.opacity(0.9), radius: 3, y: 1)
        }
        .frame(width: side, height: side * 0.92)
        .accessibilityLabel("AM")
    }
}

struct MixHeader: View {
    var showMezcla: Bool
    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                AMMark(side: 68)
                VStack(alignment: .leading, spacing: 2) {
                    Text("MIXFLOW")
                        .font(.system(size: 30, weight: .black))
                        .foregroundStyle(MixTheme.fg)
                    Text("CREATED BY ALEXMOET")
                        .font(.system(size: 12, weight: .semibold))
                        .tracking(2.2)
                        .foregroundStyle(MixTheme.redSoft)
                }
                Spacer(minLength: 8)
                if showMezcla {
                    Text("MEZCLA")
                        .font(.system(size: 16, weight: .black))
                        .foregroundStyle(MixTheme.redSoft)
                }
                HeaderWave()
                    .frame(width: 92, height: 36)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            Rectangle().fill(MixTheme.red).frame(height: 2)
        }
        .background(MixTheme.titlebar)
    }
}

struct HeaderWave: View {
    var body: some View {
        Canvas { context, size in
            var rng = SeededRandom(seed: 7)
            let mid = size.height / 2
            var x: CGFloat = 0
            var i = 0
            while x < size.width {
                let amp = 4 + 14 * abs(sin(Double(i) * 0.35)) * (0.45 + rng.next())
                var bar = Path()
                bar.move(to: CGPoint(x: x, y: mid - amp))
                bar.addLine(to: CGPoint(x: x, y: mid + amp))
                context.stroke(bar, with: .color(MixTheme.redSoft), lineWidth: 2)
                x += 4
                i += 1
            }
        }
    }
}

struct StepBar: View {
    var title: String
    var detail: String
    var fraction: Double
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(MixTheme.fg)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color(white: 0.08))
                    Rectangle().fill(MixTheme.red)
                        .frame(width: max(0, geo.size.width * min(1, max(0, fraction))))
                }
            }
            .frame(height: 4)
            if !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 13))
                    .foregroundStyle(MixTheme.muted)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }
}

struct MixCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MixTheme.card)
            .overlay(RoundedRectangle(cornerRadius: 2).stroke(MixTheme.cardBorder, lineWidth: 1))
    }
}

struct PrimaryButton: View {
    var title: String
    var systemImage: String? = nil
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let systemImage { Image(systemName: systemImage) }
                Text(title).font(.system(size: 15, weight: .semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .foregroundStyle(.white)
            .background(MixTheme.red)
        }
        .buttonStyle(.plain)
    }
}

struct GhostButton: View {
    var title: String
    var systemImage: String? = nil
    var selected = false
    var danger = false
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage { Image(systemName: systemImage) }
                Text(title).font(.system(size: 13, weight: .semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .foregroundStyle(selected ? .white : (danger ? MixTheme.redSoft : MixTheme.fg))
            .background(selected ? MixTheme.red : Color(white: 0.04))
            .overlay(Rectangle().stroke(MixTheme.red.opacity(selected ? 0 : 0.9), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

struct LUFSRing: View {
    var lufs: Double?
    var body: some View {
        let span = max(0.08, min(1, (-6 - (lufs ?? -14)) / 14))
        VStack(spacing: 2) {
            ZStack {
                Circle().stroke(Color(white: 0.16), lineWidth: 5)
                Circle()
                    .trim(from: 0, to: 0.75 * span)
                    .stroke(MixTheme.redSoft, style: StrokeStyle(lineWidth: 5, lineCap: .butt))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 0) {
                    Text(lufs.map { String(format: "%.1f", $0) } ?? "—")
                        .font(.system(size: 16, weight: .black))
                    Text("LUFS")
                        .font(.system(size: 8, weight: .medium))
                        .foregroundStyle(MixTheme.muted)
                }
            }
            .frame(width: 72, height: 72)
            Text("MASTER")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(MixTheme.muted2)
        }
    }
}

struct WaveformView: View {
    var envelope: [Float]
    var position: Double
    var duration: Double
    var onSeek: (Double) -> Void
    var body: some View {
        GeometryReader { geo in
            let frac = duration > 0 ? min(1, max(0, position / duration)) : 0
            Canvas { context, size in
                let mid = size.height / 2
                let n = max(envelope.count, 1)
                for i in 0..<n {
                    let amp = CGFloat(envelope.isEmpty ? 0.2 : envelope[i])
                    let x = CGFloat(i) / CGFloat(n) * size.width
                    let h = max(2, amp * size.height * 0.46)
                    var bar = Path()
                    bar.move(to: CGPoint(x: x, y: mid - h))
                    bar.addLine(to: CGPoint(x: x, y: mid + h))
                    context.stroke(bar, with: .color(MixTheme.redSoft), lineWidth: 2)
                }
                let px = frac * size.width
                var head = Path()
                head.move(to: CGPoint(x: px, y: 0))
                head.addLine(to: CGPoint(x: px, y: size.height))
                context.stroke(head, with: .color(.white), lineWidth: 1)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                let f = min(1, max(0, value.location.x / max(geo.size.width, 1)))
                onSeek(f * duration)
            })
        }
        .frame(height: 72)
        .background(Color(white: 0.04))
    }
}

struct TimelineView: View {
    var position: Double
    var duration: Double
    var onSeek: (Double) -> Void
    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                let frac = duration > 0 ? min(1, max(0, position / duration)) : 0
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color(white: 0.22)).frame(height: 2)
                    Rectangle().fill(MixTheme.red).frame(width: geo.size.width * frac, height: 2)
                    Circle().fill(MixTheme.red)
                        .frame(width: 10, height: 10)
                        .offset(x: max(0, geo.size.width * frac - 5))
                }
                .frame(maxHeight: .infinity, alignment: .center)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    let f = min(1, max(0, value.location.x / max(geo.size.width, 1)))
                    onSeek(f * duration)
                })
            }
            .frame(height: 18)
            HStack {
                Text(MixTheme.clock(position)).foregroundStyle(MixTheme.redSoft)
                Spacer()
                Text(MixTheme.clock(duration)).foregroundStyle(MixTheme.fg)
            }
            .font(.system(size: 12, weight: .semibold))
        }
    }
}

struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed == 0 ? 1 : seed }
    mutating func next() -> Double {
        state = 6364136223846793005 &* state &+ 1
        return Double((state >> 33) % 10_000) / 10_000
    }
}
