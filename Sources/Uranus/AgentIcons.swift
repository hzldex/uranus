import SwiftUI
import AppKit

/// Minimalist Uranus planet emblem featuring its signature ~98° tilted ring and tiny moon.
struct UranusPlanetIcon: View {
    var size: CGFloat = 20
    var tint: Color = UranusTheme.indigo
    var isAnimating: Bool = false

    @State private var moonPhase: Double = 0

    var body: some View {
        Canvas { context, canvasSize in
            let w = canvasSize.width
            let h = canvasSize.height
            let center = CGPoint(x: w / 2, y: h / 2)
            let radius = min(w, h) * 0.255

            // Ring geometry (tilted steeply like Uranus)
            let ringRx = min(w, h) * 0.45
            let ringRy = min(w, h) * 0.145
            let tiltAngle: CGFloat = -.pi * 0.34 // ~ -61 deg dramatic Uranus tilt

            func ringPoint(angle: CGFloat) -> CGPoint {
                let x0 = cos(angle) * ringRx
                let y0 = sin(angle) * ringRy
                let xr = x0 * cos(tiltAngle) - y0 * sin(tiltAngle)
                let yr = x0 * sin(tiltAngle) + y0 * cos(tiltAngle)
                return CGPoint(x: center.x + xr, y: center.y + yr)
            }

            // Back half of ring (pi -> 2pi)
            var backRing = Path()
            let steps = 36
            for i in 0...steps {
                let t = CGFloat.pi + (CGFloat(i) / CGFloat(steps)) * CGFloat.pi
                let pt = ringPoint(angle: t)
                if i == 0 { backRing.move(to: pt) } else { backRing.addLine(to: pt) }
            }
            context.stroke(
                backRing,
                with: .color(tint.opacity(0.42)),
                style: StrokeStyle(lineWidth: max(1.0, size * 0.065), lineCap: .round)
            )

            // Planet body
            let planetRect = CGRect(
                x: center.x - radius,
                y: center.y - radius,
                width: radius * 2,
                height: radius * 2
            )
            let planetPath = Path(ellipseIn: planetRect)
            context.fill(planetPath, with: .color(UranusTheme.porcelain))
            context.stroke(
                planetPath,
                with: .color(tint.opacity(0.92)),
                style: StrokeStyle(lineWidth: max(1.15, size * 0.075))
            )

            // Subtle indigo tint inside planet
            let innerHighlight = Path(ellipseIn: planetRect.insetBy(dx: radius * 0.32, dy: radius * 0.32))
            context.fill(innerHighlight, with: .color(tint.opacity(0.16)))

            // Front half of ring (0 -> pi)
            var frontRing = Path()
            for i in 0...steps {
                let t = (CGFloat(i) / CGFloat(steps)) * CGFloat.pi
                let pt = ringPoint(angle: t)
                if i == 0 { frontRing.move(to: pt) } else { frontRing.addLine(to: pt) }
            }
            context.stroke(
                frontRing,
                with: .color(tint),
                style: StrokeStyle(lineWidth: max(1.15, size * 0.072), lineCap: .round)
            )

            // Tiny orbiting moon
            let moonAngle = CGFloat(moonPhase) + 0.55
            let moonPos = ringPoint(angle: moonAngle)
            let moonR = max(1.05, size * 0.062)
            let moonPath = Path(ellipseIn: CGRect(
                x: moonPos.x - moonR,
                y: moonPos.y - moonR,
                width: moonR * 2,
                height: moonR * 2
            ))
            context.fill(moonPath, with: .color(UranusTheme.ink.opacity(0.84)))
        }
        .frame(width: size, height: size)
        .onAppear {
            if isAnimating {
                startOrbit()
            }
        }
        .onChange(of: isAnimating) { _, active in
            if active {
                startOrbit()
            } else {
                withAnimation(.easeOut(duration: 0.4)) {
                    moonPhase = 0
                }
            }
        }
    }

    private func startOrbit() {
        moonPhase = 0
        withAnimation(.linear(duration: 2.2).repeatForever(autoreverses: false)) {
            moonPhase = Double.pi * 2
        }
    }
}

/// Renders a crisp, clean single-ring Uranus template NSImage for the macOS top menu bar.
/// Stays completely calm when idle; subtly orbits its tiny moon only while an agent is launching.
enum StatusBarIconRenderer {
    static func makeTemplateImage(orbitPhase: CGFloat = 0, showActiveDot: Bool = false) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let planetR: CGFloat = 3.85
            let ringRx: CGFloat = 7.6
            let ringRy: CGFloat = 2.45
            let tilt: CGFloat = .pi * 0.32

            func ringPoint(_ angle: CGFloat) -> CGPoint {
                let x0 = cos(angle) * ringRx
                let y0 = sin(angle) * ringRy
                let xr = x0 * cos(tilt) - y0 * sin(tilt)
                let yr = x0 * sin(tilt) + y0 * cos(tilt)
                return CGPoint(x: center.x + xr, y: center.y + yr)
            }

            // Back ring arc
            let backPath = NSBezierPath()
            for i in 0...28 {
                let a = CGFloat.pi + (CGFloat(i) / 28.0) * CGFloat.pi
                let p = ringPoint(a)
                if i == 0 { backPath.move(to: p) } else { backPath.line(to: p) }
            }
            backPath.lineWidth = 1.1
            backPath.lineCapStyle = .round
            NSColor.black.withAlphaComponent(0.45).setStroke()
            backPath.stroke()

            // Planet core
            let planetRect = CGRect(
                x: center.x - planetR,
                y: center.y - planetR,
                width: planetR * 2,
                height: planetR * 2
            )
            let planetPath = NSBezierPath(ovalIn: planetRect)
            NSColor.black.withAlphaComponent(0.14).setFill()
            planetPath.fill()
            planetPath.lineWidth = 1.45
            NSColor.black.setStroke()
            planetPath.stroke()

            // Front ring arc
            let frontPath = NSBezierPath()
            for i in 0...28 {
                let a = (CGFloat(i) / 28.0) * CGFloat.pi
                let p = ringPoint(a)
                if i == 0 { frontPath.move(to: p) } else { frontPath.line(to: p) }
            }
            frontPath.lineWidth = 1.4
            frontPath.lineCapStyle = .round
            NSColor.black.setStroke()
            frontPath.stroke()

            // Subtle dot only when launching or running
            if orbitPhase > 0 || showActiveDot {
                let moonAngle = orbitPhase > 0 ? orbitPhase : 0.62
                let mp = ringPoint(moonAngle)
                let mr: CGFloat = orbitPhase > 0 ? 1.55 : 1.25
                let moon = NSBezierPath(ovalIn: CGRect(x: mp.x - mr, y: mp.y - mr, width: mr * 2, height: mr * 2))
                NSColor.black.setFill()
                moon.fill()
            }

            return true
        }
        image.isTemplate = true
        return image
    }
}

/// Unified monochrome geometric emblems for all 4 agents (and custom entries).
struct AgentEmblemView: View {
    let kind: AgentIconKind
    let color: Color
    var size: CGFloat = 19

    var body: some View {
        Canvas { context, canvasSize in
            let w = canvasSize.width
            let h = canvasSize.height
            let c = CGPoint(x: w / 2, y: h / 2)
            let stroke = StrokeStyle(lineWidth: 1.45, lineCap: .round, lineJoin: .round)

            switch kind {
            case .claude:
                // Precision 8-ray geometric sunburst with alternating lengths
                var path = Path()
                let innerR = w * 0.14
                for i in 0..<8 {
                    let angle = (CGFloat(i) * .pi / 4.0) - (.pi / 8.0)
                    let outerR = (i % 2 == 0) ? w * 0.43 : w * 0.31
                    path.move(to: CGPoint(x: c.x + cos(angle) * innerR, y: c.y + sin(angle) * innerR))
                    path.addLine(to: CGPoint(x: c.x + cos(angle) * outerR, y: c.y + sin(angle) * outerR))
                }
                context.stroke(path, with: .color(color), style: stroke)
                let core = Path(ellipseIn: CGRect(x: c.x - 1.3, y: c.y - 1.3, width: 2.6, height: 2.6))
                context.fill(core, with: .color(color))

            case .antigravity:
                // Minimal levitating delta-orb over an inverted gravity arc
                var delta = Path()
                delta.move(to: CGPoint(x: c.x, y: h * 0.14))
                delta.addLine(to: CGPoint(x: w * 0.78, y: h * 0.74))
                delta.addQuadCurve(
                    to: CGPoint(x: w * 0.22, y: h * 0.74),
                    control: CGPoint(x: c.x, y: h * 0.54)
                )
                delta.closeSubpath()
                context.stroke(delta, with: .color(color), style: stroke)

                // Floating gravity base horizon
                var wave = Path()
                wave.move(to: CGPoint(x: w * 0.20, y: h * 0.86))
                wave.addQuadCurve(
                    to: CGPoint(x: w * 0.80, y: h * 0.86),
                    control: CGPoint(x: c.x, y: h * 0.78)
                )
                context.stroke(wave, with: .color(color.opacity(0.65)), style: StrokeStyle(lineWidth: 1.25, lineCap: .round))

            case .chatgpt:
                // Precision 6-node geometric aperture / hexagonal bloom
                let outerR = w * 0.39
                let innerR = w * 0.16
                var hex = Path()
                for i in 0..<6 {
                    let a1 = CGFloat(i) * (.pi / 3.0) - (.pi / 2.0)
                    let a2 = CGFloat(i + 1) * (.pi / 3.0) - (.pi / 2.0)
                    let p1 = CGPoint(x: c.x + cos(a1) * outerR, y: c.y + sin(a1) * outerR)
                    let p2 = CGPoint(x: c.x + cos(a2) * outerR, y: c.y + sin(a2) * outerR)
                    let midAngle = (a1 + a2) / 2.0
                    let ctrl = CGPoint(x: c.x + cos(midAngle) * (outerR * 1.18), y: c.y + sin(midAngle) * (outerR * 1.18))
                    if i == 0 { hex.move(to: p1) }
                    hex.addQuadCurve(to: p2, control: ctrl)

                    // Inner tangential spoke
                    var spoke = Path()
                    let innerPt = CGPoint(x: c.x + cos(a1 + 0.42) * innerR, y: c.y + sin(a1 + 0.42) * innerR)
                    spoke.move(to: p1)
                    spoke.addLine(to: innerPt)
                    context.stroke(spoke, with: .color(color.opacity(0.8)), style: StrokeStyle(lineWidth: 1.15, lineCap: .round))
                }
                context.stroke(hex, with: .color(color), style: stroke)

            case .deepseek:
                // Precision diamond harness with orbital nodes
                var prism = Path()
                prism.move(to: CGPoint(x: c.x, y: h * 0.13))
                prism.addLine(to: CGPoint(x: w * 0.85, y: c.y))
                prism.addLine(to: CGPoint(x: c.x, y: h * 0.87))
                prism.addLine(to: CGPoint(x: w * 0.15, y: c.y))
                prism.closeSubpath()
                context.stroke(prism, with: .color(color), style: stroke)

                // Internal harness cross-link
                var cross = Path()
                cross.move(to: CGPoint(x: w * 0.30, y: c.y))
                cross.addLine(to: CGPoint(x: w * 0.70, y: c.y))
                cross.move(to: CGPoint(x: c.x, y: h * 0.30))
                cross.addLine(to: CGPoint(x: c.x, y: h * 0.70))
                context.stroke(cross, with: .color(color.opacity(0.55)), style: StrokeStyle(lineWidth: 1.15, lineCap: .round))

                // Precision core node
                let core = Path(ellipseIn: CGRect(x: c.x - 2.1, y: c.y - 2.1, width: 4.2, height: 4.2))
                context.fill(core, with: .color(color))

            case .opencodex:
                // Precision rounded terminal frame with minimalist >_ prompt glyph
                let frameRect = CGRect(x: w * 0.14, y: h * 0.17, width: w * 0.72, height: h * 0.66)
                let framePath = Path(roundedRect: frameRect, cornerRadius: w * 0.18)
                context.stroke(framePath, with: .color(color), style: stroke)

                var chevron = Path()
                chevron.move(to: CGPoint(x: w * 0.31, y: h * 0.38))
                chevron.addLine(to: CGPoint(x: w * 0.46, y: c.y))
                chevron.addLine(to: CGPoint(x: w * 0.31, y: h * 0.62))
                context.stroke(chevron, with: .color(color), style: stroke)

                var cursor = Path()
                cursor.move(to: CGPoint(x: w * 0.53, y: h * 0.61))
                cursor.addLine(to: CGPoint(x: w * 0.71, y: h * 0.61))
                context.stroke(cursor, with: .color(color.opacity(0.75)), style: StrokeStyle(lineWidth: 1.45, lineCap: .round))

            case .custom:
                var star = Path()
                star.move(to: CGPoint(x: c.x, y: h * 0.15))
                star.addQuadCurve(to: CGPoint(x: w * 0.85, y: c.y), control: c)
                star.addQuadCurve(to: CGPoint(x: c.x, y: h * 0.85), control: c)
                star.addQuadCurve(to: CGPoint(x: w * 0.15, y: c.y), control: c)
                star.addQuadCurve(to: CGPoint(x: c.x, y: h * 0.15), control: c)
                context.stroke(star, with: .color(color), style: stroke)
            }
        }
        .frame(width: size, height: size)
    }
}

/// Ultra-fine orbital loading spinner in Sovereign Indigo.
struct OrbitalSpinner: View {
    var size: CGFloat = 16
    @State private var rotation: Double = 0

    var body: some View {
        ZStack {
            Circle()
                .stroke(UranusTheme.ink.opacity(0.10), lineWidth: 1.35)
            Circle()
                .trim(from: 0.0, to: 0.34)
                .stroke(
                    AngularGradient(
                        colors: [UranusTheme.indigo.opacity(0.06), UranusTheme.indigo],
                        center: .center
                    ),
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round)
                )
                .rotationEffect(.degrees(rotation))
        }
        .frame(width: size, height: size)
        .onAppear {
            withAnimation(.linear(duration: 0.95).repeatForever(autoreverses: false)) {
                rotation = 360
            }
        }
    }
}

/// Calm breathing indicator dot strictly in Sovereign Indigo.
struct BreathingDot: View {
    var size: CGFloat = 6
    var active: Bool = true
    @State private var pulse = false

    var body: some View {
        ZStack {
            if active {
                Circle()
                    .fill(UranusTheme.indigo.opacity(pulse ? 0.05 : 0.28))
                    .frame(width: size * (pulse ? 2.5 : 1.3), height: size * (pulse ? 2.5 : 1.3))
                Circle()
                    .fill(UranusTheme.indigo)
                    .frame(width: size, height: size)
            } else {
                Circle()
                    .stroke(UranusTheme.ink.opacity(0.32), lineWidth: 1.1)
                    .frame(width: size, height: size)
            }
        }
        .frame(width: size * 2.5, height: size * 2.5)
        .onAppear {
            if active {
                withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) {
                    pulse = true
                }
            }
        }
    }
}
