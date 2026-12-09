import SwiftUI

/// Approved vector wordmark: a custom angled-foot t and outlined JetBrains Mono Medium.
/// Glyphs retain their size and position as the shared badge reveals or conceals the name.
public struct TalkieSidebarWordmark: View {
    public static let height: CGFloat = 24
    public let progress: Double
    /// Ink for the glyphs. Defaults to the brand slate, which is drawn for
    /// light surfaces; a dark surface passes its own ink.
    public let color: Color

    public init(progress: Double, color: Color = TalkieBrandStyle.foreground) {
        self.progress = progress
        self.color = color
    }

    public var body: some View {
        let expansion = 1 - min(1, max(0, progress))
        let scale = Self.height / 28
        let glyphScale = CGAffineTransform(scaleX: scale, y: scale)
        ZStack(alignment: .leading) {
            WordmarkPaths.letters
                .applying(glyphScale)
                .fill(.foreground)
                .opacity(expansion)
            WordmarkPaths.t
                .applying(glyphScale)
                .fill(.foreground)
        }
        .foregroundStyle(color)
        .frame(width: 92.485 * scale, height: Self.height, alignment: .leading)
        .frame(width: (28 + 64.485 * expansion) * scale, height: Self.height, alignment: .leading)
        .clipped()
        .accessibilityHidden(true)
    }
}

// Derived from assets/wordmark-explorations/2026-09-07-custom-t.
// Font outlines are embedded so the approved lettering is independent of user UI font settings.
private enum WordmarkPaths {
    static let t: Path = {
        var path = Path()
        path.move(to: CGPoint(x: 11.87879, y: 6.78788))
        path.addLine(to: CGPoint(x: 14.00000, y: 6.78788))
        path.addLine(to: CGPoint(x: 14.00000, y: 10.39394))
        path.addLine(to: CGPoint(x: 17.60606, y: 10.39394))
        path.addLine(to: CGPoint(x: 17.60606, y: 12.51515))
        path.addLine(to: CGPoint(x: 14.00000, y: 12.51515))
        path.addLine(to: CGPoint(x: 14.00000, y: 17.81818))
        path.addCurve(to: CGPoint(x: 17.60606, y: 19.51515), control1: CGPoint(x: 14.00000, y: 19.93939), control2: CGPoint(x: 15.27273, y: 20.36364))
        path.addLine(to: CGPoint(x: 18.24242, y: 21.42424))
        path.addCurve(to: CGPoint(x: 11.87879, y: 17.81818), control1: CGPoint(x: 14.00000, y: 22.90909), control2: CGPoint(x: 11.87879, y: 21.21212))
        path.addLine(to: CGPoint(x: 11.87879, y: 12.51515))
        path.addLine(to: CGPoint(x: 9.75758, y: 12.51515))
        path.addLine(to: CGPoint(x: 9.75758, y: 10.39394))
        path.addLine(to: CGPoint(x: 11.87879, y: 10.39394))
        path.addLine(to: CGPoint(x: 11.87879, y: 6.78788))
        path.closeSubpath()
        // Match the neighboring glyphs optically: the custom t is narrower than
        // JetBrains Mono and needs a little more width to balance the word.
        // Keep the compact badge center and baseline fixed while matching l's height.
        return path.applying(CGAffineTransform(
            a: 1.15, b: 0, c: 0, d: 1.04225,
            tx: -14 * 0.15, ty: -21.85 * 0.04225
        ))
    }()
    static let letters: Path = {
        var path = Path()
        path.move(to: CGPoint(x: 26.06970, y: 21.84848))
        path.addQuadCurve(to: CGPoint(x: 23.21667, y: 20.84091), control: CGPoint(x: 24.26667, y: 21.84848))
        path.addQuadCurve(to: CGPoint(x: 22.16667, y: 18.20000), control: CGPoint(x: 22.16667, y: 19.83333))
        path.addQuadCurve(to: CGPoint(x: 23.25909, y: 15.56970), control: CGPoint(x: 22.16667, y: 16.56667))
        path.addQuadCurve(to: CGPoint(x: 26.13333, y: 14.57273), control: CGPoint(x: 24.35152, y: 14.57273))
        path.addLine(to: CGPoint(x: 29.54848, y: 14.57273))
        path.addLine(to: CGPoint(x: 29.54848, y: 13.68182))
        path.addQuadCurve(to: CGPoint(x: 27.17273, y: 11.53939), control: CGPoint(x: 29.54848, y: 11.53939))
        path.addQuadCurve(to: CGPoint(x: 25.46515, y: 11.93182), control: CGPoint(x: 26.11212, y: 11.53939))
        path.addQuadCurve(to: CGPoint(x: 24.77576, y: 13.02424), control: CGPoint(x: 24.81818, y: 12.32424))
        path.addLine(to: CGPoint(x: 22.69697, y: 13.02424))
        path.addQuadCurve(to: CGPoint(x: 23.99091, y: 10.68030), control: CGPoint(x: 22.80303, y: 11.60303))
        path.addQuadCurve(to: CGPoint(x: 27.17273, y: 9.75758), control: CGPoint(x: 25.17879, y: 9.75758))
        path.addQuadCurve(to: CGPoint(x: 30.48182, y: 10.77576), control: CGPoint(x: 29.31515, y: 9.75758))
        path.addQuadCurve(to: CGPoint(x: 31.64848, y: 13.63939), control: CGPoint(x: 31.64848, y: 11.79394))
        path.addLine(to: CGPoint(x: 31.64848, y: 21.63636))
        path.addLine(to: CGPoint(x: 29.59091, y: 21.63636))
        path.addLine(to: CGPoint(x: 29.59091, y: 19.49394))
        path.addLine(to: CGPoint(x: 29.54848, y: 19.49394))
        path.addQuadCurve(to: CGPoint(x: 28.47727, y: 21.21212), control: CGPoint(x: 29.40000, y: 20.57576))
        path.addQuadCurve(to: CGPoint(x: 26.06970, y: 21.84848), control: CGPoint(x: 27.55455, y: 21.84848))
        path.closeSubpath()
        path.move(to: CGPoint(x: 26.62121, y: 20.08788))
        path.addQuadCurve(to: CGPoint(x: 28.75303, y: 19.44091), control: CGPoint(x: 27.95758, y: 20.08788))
        path.addQuadCurve(to: CGPoint(x: 29.54848, y: 17.66970), control: CGPoint(x: 29.54848, y: 18.79394))
        path.addLine(to: CGPoint(x: 29.54848, y: 16.12121))
        path.addLine(to: CGPoint(x: 26.32424, y: 16.12121))
        path.addQuadCurve(to: CGPoint(x: 24.85000, y: 16.66212), control: CGPoint(x: 25.41212, y: 16.12121))
        path.addQuadCurve(to: CGPoint(x: 24.28788, y: 18.09394), control: CGPoint(x: 24.28788, y: 17.20303))
        path.addQuadCurve(to: CGPoint(x: 24.90303, y: 19.54697), control: CGPoint(x: 24.28788, y: 19.00606))
        path.addQuadCurve(to: CGPoint(x: 26.62121, y: 20.08788), control: CGPoint(x: 25.51818, y: 20.08788))
        path.closeSubpath()
        path.move(to: CGPoint(x: 41.61818, y: 21.63636))
        path.addQuadCurve(to: CGPoint(x: 39.07273, y: 20.70303), control: CGPoint(x: 40.02727, y: 21.63636))
        path.addQuadCurve(to: CGPoint(x: 38.11818, y: 18.22121), control: CGPoint(x: 38.11818, y: 19.76970))
        path.addLine(to: CGPoint(x: 38.11818, y: 8.06061))
        path.addLine(to: CGPoint(x: 34.13030, y: 8.06061))
        path.addLine(to: CGPoint(x: 34.13030, y: 6.15152))
        path.addLine(to: CGPoint(x: 40.21818, y: 6.15152))
        path.addLine(to: CGPoint(x: 40.21818, y: 18.20000))
        path.addQuadCurve(to: CGPoint(x: 40.61061, y: 19.31364), control: CGPoint(x: 40.21818, y: 18.90000))
        path.addQuadCurve(to: CGPoint(x: 41.68182, y: 19.72727), control: CGPoint(x: 41.00303, y: 19.72727))
        path.addLine(to: CGPoint(x: 45.22424, y: 19.72727))
        path.addLine(to: CGPoint(x: 45.22424, y: 21.63636))
        path.closeSubpath()
        path.move(to: CGPoint(x: 48.21515, y: 21.63636))
        path.addLine(to: CGPoint(x: 48.21515, y: 6.15152))
        path.addLine(to: CGPoint(x: 50.31515, y: 6.15152))
        path.addLine(to: CGPoint(x: 50.31515, y: 14.72121))
        path.addLine(to: CGPoint(x: 52.45758, y: 14.72121))
        path.addLine(to: CGPoint(x: 55.59697, y: 9.96970))
        path.addLine(to: CGPoint(x: 57.97273, y: 9.96970))
        path.addLine(to: CGPoint(x: 54.30303, y: 15.54848))
        path.addLine(to: CGPoint(x: 58.16364, y: 21.63636))
        path.addLine(to: CGPoint(x: 55.74545, y: 21.63636))
        path.addLine(to: CGPoint(x: 52.47879, y: 16.52424))
        path.addLine(to: CGPoint(x: 50.31515, y: 16.52424))
        path.addLine(to: CGPoint(x: 50.31515, y: 21.63636))
        path.closeSubpath()
        path.move(to: CGPoint(x: 60.73030, y: 21.63636))
        path.addLine(to: CGPoint(x: 60.73030, y: 19.72727))
        path.addLine(to: CGPoint(x: 64.82424, y: 19.72727))
        path.addLine(to: CGPoint(x: 64.82424, y: 11.87879))
        path.addLine(to: CGPoint(x: 61.15455, y: 11.87879))
        path.addLine(to: CGPoint(x: 61.15455, y: 9.96970))
        path.addLine(to: CGPoint(x: 66.92424, y: 9.96970))
        path.addLine(to: CGPoint(x: 66.92424, y: 19.72727))
        path.addLine(to: CGPoint(x: 70.76364, y: 19.72727))
        path.addLine(to: CGPoint(x: 70.76364, y: 21.63636))
        path.closeSubpath()
        path.move(to: CGPoint(x: 65.67273, y: 7.91212))
        path.addQuadCurve(to: CGPoint(x: 64.52727, y: 7.54091), control: CGPoint(x: 64.95152, y: 7.91212))
        path.addQuadCurve(to: CGPoint(x: 64.10303, y: 6.53333), control: CGPoint(x: 64.10303, y: 7.16970))
        path.addQuadCurve(to: CGPoint(x: 64.52727, y: 5.49394), control: CGPoint(x: 64.10303, y: 5.87576))
        path.addQuadCurve(to: CGPoint(x: 65.67273, y: 5.11212), control: CGPoint(x: 64.95152, y: 5.11212))
        path.addQuadCurve(to: CGPoint(x: 66.81818, y: 5.49394), control: CGPoint(x: 66.39394, y: 5.11212))
        path.addQuadCurve(to: CGPoint(x: 67.24242, y: 6.53333), control: CGPoint(x: 67.24242, y: 5.87576))
        path.addQuadCurve(to: CGPoint(x: 66.81818, y: 7.54091), control: CGPoint(x: 67.24242, y: 7.16970))
        path.addQuadCurve(to: CGPoint(x: 65.67273, y: 7.91212), control: CGPoint(x: 66.39394, y: 7.91212))
        path.closeSubpath()
        path.move(to: CGPoint(x: 78.06061, y: 21.84848))
        path.addQuadCurve(to: CGPoint(x: 74.67727, y: 20.59697), control: CGPoint(x: 75.96061, y: 21.84848))
        path.addQuadCurve(to: CGPoint(x: 73.39394, y: 17.18182), control: CGPoint(x: 73.39394, y: 19.34545))
        path.addLine(to: CGPoint(x: 73.39394, y: 14.42424))
        path.addQuadCurve(to: CGPoint(x: 74.67727, y: 11.00909), control: CGPoint(x: 73.39394, y: 12.26061))
        path.addQuadCurve(to: CGPoint(x: 78.06061, y: 9.75758), control: CGPoint(x: 75.96061, y: 9.75758))
        path.addQuadCurve(to: CGPoint(x: 80.51061, y: 10.31970), control: CGPoint(x: 79.46061, y: 9.75758))
        path.addQuadCurve(to: CGPoint(x: 82.14394, y: 11.88939), control: CGPoint(x: 81.56061, y: 10.88182))
        path.addQuadCurve(to: CGPoint(x: 82.72727, y: 14.23333), control: CGPoint(x: 82.72727, y: 12.89697))
        path.addLine(to: CGPoint(x: 82.72727, y: 16.33333))
        path.addLine(to: CGPoint(x: 75.45152, y: 16.33333))
        path.addLine(to: CGPoint(x: 75.45152, y: 17.35152))
        path.addQuadCurve(to: CGPoint(x: 76.15152, y: 19.34545), control: CGPoint(x: 75.45152, y: 18.62424))
        path.addQuadCurve(to: CGPoint(x: 78.06061, y: 20.06667), control: CGPoint(x: 76.85152, y: 20.06667))
        path.addQuadCurve(to: CGPoint(x: 79.73636, y: 19.68485), control: CGPoint(x: 79.07879, y: 20.06667))
        path.addQuadCurve(to: CGPoint(x: 80.52121, y: 18.62424), control: CGPoint(x: 80.39394, y: 19.30303))
        path.addLine(to: CGPoint(x: 82.62121, y: 18.62424))
        path.addQuadCurve(to: CGPoint(x: 81.15758, y: 20.97879), control: CGPoint(x: 82.40909, y: 20.10909))
        path.addQuadCurve(to: CGPoint(x: 78.06061, y: 21.84848), control: CGPoint(x: 79.90606, y: 21.84848))
        path.closeSubpath()
        path.move(to: CGPoint(x: 75.45152, y: 14.23333))
        path.addLine(to: CGPoint(x: 75.45152, y: 14.78485))
        path.addLine(to: CGPoint(x: 80.66970, y: 14.78485))
        path.addLine(to: CGPoint(x: 80.66970, y: 14.23333))
        path.addQuadCurve(to: CGPoint(x: 79.99091, y: 12.17576), control: CGPoint(x: 80.66970, y: 12.89697))
        path.addQuadCurve(to: CGPoint(x: 78.06061, y: 11.45455), control: CGPoint(x: 79.31212, y: 11.45455))
        path.addQuadCurve(to: CGPoint(x: 76.13030, y: 12.17576), control: CGPoint(x: 76.80909, y: 11.45455))
        path.addQuadCurve(to: CGPoint(x: 75.45152, y: 14.23333), control: CGPoint(x: 75.45152, y: 12.89697))
        path.closeSubpath()
        return path
    }()
}
