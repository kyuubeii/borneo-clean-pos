import SwiftUI

/**
 The 2.0 look: Liquid Glass for what floats (bars, buttons, banners) over a
 slowly drifting field of the brand's blue, mint and lilac, with the content
 itself on near-solid panels so amounts stay easy to read.
 */

/// The colour field behind every screen. The colours themselves travel: each
/// corner fades between two of the brand's colours while the shapes between them
/// swell and shift, on loops of 13 to 23 seconds that never line up, so it does
/// not visibly repeat. `lively` is the faster, brighter version shown while
/// pasted notes are read. It holds still under Reduce Motion and in Low Power Mode.
struct Backdrop: View {
    var lively = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || lowPower)) { ctx in
            let now = ctx.date.timeIntervalSinceReferenceDate * (lively ? 2.6 : 1.0)
            MeshGradient(width: 3, height: 3, points: points(now), colors: colours(now))
        }
        .ignoresSafeArea()
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .accessibilityHidden(true)
    }

    /// A slow swing between -1 and 1.
    private func wave(_ time: TimeInterval, _ period: Double, _ phase: Double) -> Double { sin(time * 2 * .pi / period + phase) }

    /// Corners stay pinned; the edge and centre points wander, each on its own period.
    private func points(_ t: TimeInterval) -> [SIMD2<Float>] {
        let reach = lively ? 0.30 : 0.26
        func at(_ period: Double, _ phase: Double) -> Float { Float(0.5 + reach * wave(t, period, phase)) }
        return [
            [0, 0], [at(17, 0.4), 0], [1, 0],
            [0, at(23, 1.9)], [at(13, 0), at(19, 2.6)], [1, at(15, 4.1)],
            [0, 1], [at(21, 3.3), 1], [1, 1],
        ]
    }

    private func colours(_ t: TimeInterval) -> [Color] {
        let dark = scheme == .dark
        let base = dark ? Color(hex: 0x0B1220) : Color(hex: 0xE6EFFF)
        let blue = dark ? Color(hex: 0x173B8C) : Color(hex: lively ? 0x6FA6FF : 0x8DB8FF)
        let mint = dark ? Color(hex: 0x0F5A47) : Color(hex: lively ? 0x62E2B8 : 0x8FE6C6)
        let lilac = dark ? Color(hex: 0x3A2F86) : Color(hex: lively ? 0xA493FF : 0xB9A8FF)
        let middle = dark ? Color(hex: 0x111A2E) : Color(hex: 0xF3F7FF)
        /// One colour giving way to another and back.
        func fade(_ a: Color, _ b: Color, _ period: Double, _ phase: Double) -> Color { a.mix(with: b, by: (wave(t, period, phase) + 1) / 2) }
        return [fade(blue, lilac, 19, 0), fade(base, mint, 23, 1.2), fade(mint, blue, 15, 2.1),
                fade(base, blue, 21, 3.0), middle, fade(base, lilac, 17, 0.7),
                fade(lilac, mint, 13, 4.0), fade(base, blue, 19, 5.2), fade(blue, lilac, 23, 2.8)]
    }
}

extension Color {
    /// One colour in light mode and another in dark.
    static func adaptive(light: Color, dark: Color) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light) })
    }
}

extension View {
    /// Puts the drifting colour field behind a screen and lets lists show it.
    func backdrop(lively: Bool = false) -> some View {
        scrollContentBackground(.hidden).background { Backdrop(lively: lively) }
    }

    /// A content panel: near-solid so text is easy to read, with a soft lift.
    func panel(radius: CGFloat = 28) -> some View {
        background {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground).opacity(0.86))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.adaptive(light: .white.opacity(0.55), dark: .white.opacity(0.10)), lineWidth: 1))
                .shadow(color: Color(hex: 0x18346E).opacity(0.09), radius: 11, y: 6)
        }
    }

    /// A floating glass surface, for banners and bars that sit over content.
    func glass(radius: CGFloat = 24, tint: Color? = nil) -> some View {
        glassEffect(tint.map { Glass.regular.tint($0) } ?? .regular, in: .rect(cornerRadius: radius, style: .continuous))
    }
}

/// A ring showing how much of a total has come in.
struct ProgressRing: View {
    var fraction: Double
    var label: String
    var size: CGFloat = 88
    @State private var shown = 0.0

    var body: some View {
        ZStack {
            Circle().stroke(Brand.b600.opacity(0.16), lineWidth: 9)
            Circle().trim(from: 0, to: shown)
                .stroke(Brand.b600, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
                Text("\(Int((fraction * 100).rounded()))%").font(.system(size: 19, weight: .bold)).monospacedDigit()
                    .contentTransition(.numericText())
                Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .onAppear { withAnimation(.smooth(duration: 0.9)) { shown = fraction } }
        .onChange(of: fraction) { withAnimation(.smooth(duration: 0.6)) { shown = fraction } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(Int((fraction * 100).rounded()))% \(label)")
    }
}

/// One of three marks a job carries on the calendar and the week list.
enum JobMark {
    case done, booked, overdue

    init(status: String, at: Date?) {
        if status == "COMPLETED" { self = .done }
        else if let at, at < Fmt.startOfDay(Date()) { self = .overdue }
        else { self = .booked }
    }

    /// Told apart by shape as well as colour: the overdue mark is a hollow ring.
    @ViewBuilder func dot(_ size: CGFloat = 7) -> some View {
        switch self {
        case .done: Circle().fill(Brand.good).frame(width: size, height: size)
        case .booked: Circle().fill(Brand.b600).frame(width: size, height: size)
        case .overdue: Circle().strokeBorder(Brand.warn, lineWidth: 2).frame(width: size, height: size)
        }
    }
}

/// Initials in a tinted circle, the tint picked from the name so it stays the same.
struct InitialsBadge: View {
    let name: String
    var size: CGFloat = 40
    private static let tints: [(Color, Color)] = [
        (Color(hex: 0xDCE8FF), Color(hex: 0x123E9C)), (Color(hex: 0xD8F3E7), Color(hex: 0x075E42)),
        (Color(hex: 0xE6E1FF), Color(hex: 0x3F2F9E)), (Color(hex: 0xFFE9C7), Color(hex: 0x7A4300)),
    ]
    var body: some View {
        let pair = Self.tints[abs(name.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }) % Self.tints.count]
        Text(Fmt.initials(name))
            .font(.system(size: size * 0.36, weight: .bold))
            .foregroundStyle(pair.1)
            .frame(width: size, height: size)
            .background(pair.0, in: .circle)
            .accessibilityHidden(true)
    }
}

/// Lays chips out left to right and wraps to a new line when a row is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: width.isFinite ? width : widest, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX { x = bounds.minX; y += rowHeight + spacing; rowHeight = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
