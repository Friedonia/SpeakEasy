import SwiftUI

// MARK: - Palette matching user mockup (#DF5B00, #ED220D, #FEAE00, #666666, #1EB100)

private enum MockupPalette {
    static let orangeTop = Color(red: 234.0 / 255.0, green: 100.0 / 255.0, blue: 8.0 / 255.0)
    static let orange = Color(red: 223.0 / 255.0, green: 91.0 / 255.0, blue: 0.0 / 255.0)
    static let orangeBottom = Color(red: 209.0 / 255.0, green: 82.0 / 255.0, blue: 0.0 / 255.0)
    static let closeRed = Color(red: 237.0 / 255.0, green: 34.0 / 255.0, blue: 13.0 / 255.0)
    static let minimizeYellow = Color(red: 254.0 / 255.0, green: 174.0 / 255.0, blue: 0.0 / 255.0)
    static let recordingGray = Color(red: 102.0 / 255.0, green: 102.0 / 255.0, blue: 102.0 / 255.0)
    static let readyGreen = Color(red: 30.0 / 255.0, green: 177.0 / 255.0, blue: 0.0 / 255.0)

    static let appleOrangeGlowColors: [Color] = [
        Color.white,
        Color(red: 1.00, green: 0.90, blue: 0.45),
        Color(red: 1.00, green: 0.54, blue: 0.06),
        Color(red: 0.34, green: 0.08, blue: 0.00),
        Color(red: 0.22, green: 0.04, blue: 0.00),
        Color(red: 0.85, green: 0.32, blue: 0.02),
        Color.white
    ]
}

private enum WidgetMetrics {
    static let cardWidth: CGFloat = 104
    static let cardHeight: CGFloat = 80
    static let cornerRadius: CGFloat = 26
    static let outerShadowPadding: CGFloat = 7
}

struct WidgetView: View {
    @ObservedObject var controller: AppController
    let onClose: () -> Void
    let onMinimize: () -> Void

    @State private var hoverTrafficLights = false
    @State private var dropSuccessFlash = false
    @State private var copySuccessFlash = false
    @State private var copySparkleTrigger = 0
    @State private var isHoveringCard = false
    @State private var shakeOffset: CGFloat = 0

    var body: some View {
        ZStack {
            // Subtle orbiting shadow behind the orange card while transcribing
            if controller.phase == .transcribing {
                AppleIntelligenceOrangeGlow(cornerRadius: WidgetMetrics.cornerRadius)
                    .frame(width: WidgetMetrics.cardWidth, height: WidgetMetrics.cardHeight)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            // Main orange squircle container
            RoundedRectangle(cornerRadius: WidgetMetrics.cornerRadius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [MockupPalette.orangeTop, MockupPalette.orange, MockupPalette.orangeBottom],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: WidgetMetrics.cornerRadius, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(isHoveringCard ? 0.50 : 0.24), Color.white.opacity(isHoveringCard ? 0.20 : 0.05)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: isHoveringCard ? 1.4 : 0.9
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: WidgetMetrics.cornerRadius, style: .continuous)
                        .strokeBorder(
                            borderStrokeColor,
                            style: controller.isDropTargeted
                                ? StrokeStyle(lineWidth: 2.8, dash: [5, 4])
                                : StrokeStyle(lineWidth: dropSuccessFlash ? 2.6 : 0)
                        )
                )
                .shadow(color: .black.opacity(isHoveringCard ? 0.34 : 0.26), radius: isHoveringCard ? 7 : 5, x: 0, y: 3)

            VStack(spacing: 0) {
                // Standard-sized macOS traffic lights (13.5x13.5pt) with tight 4.5pt spacing
                HStack(spacing: 4.5) {
                    TrafficDot(
                        color: MockupPalette.closeRed,
                        symbol: "xmark",
                        showSymbol: hoverTrafficLights,
                        accessibilityLabel: "Widget ausblenden",
                        action: onClose
                    )
                    TrafficDot(
                        color: MockupPalette.minimizeYellow,
                        symbol: "minus",
                        showSymbol: hoverTrafficLights,
                        accessibilityLabel: "Minimieren",
                        action: onMinimize
                    )
                    Spacer()
                }
                .padding(.top, 9)
                .padding(.leading, 13)
                .onHover { hovering in
                    hoverTrafficLights = hovering
                }

                Spacer(minLength: 2)

                // Clean 2-button layout: Audio Record + Copy (+ Drag & Drop anywhere on card)
                HStack(spacing: 12) {
                    // Left: Microphone (Idle = White, Recording = Gray #666666 + live voice bubble)
                    WidgetIconButton(
                        tooltip: controller.phase == .recording
                            ? "Aufnahme beenden (⌥⌘I)"
                            : "Sprache aufnehmen (⌥⌘I)"
                    ) {
                        controller.toggleRecording()
                    } label: {
                        ZStack {
                            if controller.phase == .recording {
                                Circle()
                                    .fill(
                                        Color.white.opacity(0.14 + Double(controller.audioLevel) * 0.24)
                                    )
                                    .overlay(
                                        Circle()
                                            .stroke(
                                                Color.white.opacity(0.36 + Double(controller.audioLevel) * 0.60),
                                                lineWidth: 1.6
                                            )
                                    )
                                    .frame(width: 34, height: 34)
                                    .scaleEffect(0.95 + CGFloat(controller.audioLevel) * 0.36)
                            }

                            ZStack {
                                MicrophoneVectorIcon()
                                    .fill(micColor)

                                if controller.phase == .recording {
                                    MicrophoneVectorIcon()
                                        .fill(Color(white: 0.88))
                                        .mask(alignment: .bottom) {
                                            Rectangle()
                                                .frame(height: 25 * CGFloat(max(0.06, controller.audioLevel)))
                                        }
                                }
                            }
                            .frame(width: 22, height: 26)
                            .scaleEffect(
                                controller.phase == .recording
                                    ? 1.0 + CGFloat(controller.audioLevel) * 0.14
                                    : 1.0
                            )
                            .opacity(controller.phase == .transcribing ? 0.78 : 1.0)
                        }
                        .animation(.interactiveSpring(response: 0.10, dampingFraction: 0.72), value: controller.audioLevel)
                    }
                    .disabled(controller.phase == .transcribing)

                    // Right: Copy (Idle = White, Ready = Green #1EB100, green dot when photo attached)
                    WidgetIconButton(
                        tooltip: controller.phase == .readyToCopy
                            ? "Kopieren (⌃⌘C · ⌥: nur Bild · ⇧: nur Text)"
                            : "In Zwischenablage kopieren (⌃⌘C)"
                    ) {
                        controller.copyCurrentPayload()
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            SparkleBurstView(trigger: copySparkleTrigger)
                                .allowsHitTesting(false)

                            CopyVectorIcon(stagedCount: controller.stagedAttachmentPaths.count)
                                .foregroundStyle(copyColor)
                                .frame(width: 25, height: 26)
                                .scaleEffect(copySuccessFlash ? 1.22 : 1.0)

                            if controller.stagedAttachmentPaths.count == 1 {
                                Circle()
                                    .fill(MockupPalette.readyGreen)
                                    .overlay(Circle().stroke(Color.white, lineWidth: 1))
                                    .frame(width: 6.5, height: 6.5)
                                    .offset(x: 3, y: -3)
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)

                Spacer(minLength: 10)
            }

            // Purely visual Drop Target Overlay when dragging photos / documents / audio over widget
            if controller.isDropTargeted {
                RoundedRectangle(cornerRadius: WidgetMetrics.cornerRadius, style: .continuous)
                    .fill(Color.black.opacity(0.34))
                    .overlay {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 26, weight: .bold))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.35), radius: 4, x: 0, y: 2)
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .frame(width: WidgetMetrics.cardWidth, height: WidgetMetrics.cardHeight)
        .offset(x: shakeOffset)
        .padding(WidgetMetrics.outerShadowPadding)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                isHoveringCard = hovering
            }
        }
        .animation(.easeInOut(duration: 0.16), value: controller.phase)
        .animation(.easeInOut(duration: 0.14), value: controller.isDropTargeted)
        .animation(.easeInOut(duration: 0.16), value: dropSuccessFlash)
        .animation(.spring(response: 0.22, dampingFraction: 0.55), value: copySuccessFlash)
        .onChange(of: controller.copyFlashCounter) { _, _ in
            copySuccessFlash = true
            dropSuccessFlash = true
            copySparkleTrigger += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) {
                copySuccessFlash = false
                dropSuccessFlash = false
            }
        }
        .onChange(of: controller.uploadFlashCounter) { _, _ in
            dropSuccessFlash = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
                dropSuccessFlash = false
            }
        }
        .onChange(of: controller.errorFlashCounter) { _, _ in
            withAnimation(.easeInOut(duration: 0.06)) { shakeOffset = -4 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.07) {
                withAnimation(.easeInOut(duration: 0.06)) { shakeOffset = 4 }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                withAnimation(.easeInOut(duration: 0.06)) { shakeOffset = 0 }
            }
        }
    }

    private var borderStrokeColor: Color {
        if controller.isDropTargeted {
            return .white
        }
        if dropSuccessFlash {
            return MockupPalette.readyGreen
        }
        return .clear
    }

    private var micColor: Color {
        switch controller.phase {
        case .recording:
            return MockupPalette.recordingGray
        case .idle, .transcribing, .readyToCopy:
            return .white
        }
    }

    private var copyColor: Color {
        if copySuccessFlash {
            return MockupPalette.readyGreen
        }
        switch controller.phase {
        case .readyToCopy:
            return MockupPalette.readyGreen
        case .idle, .recording, .transcribing:
            return .white
        }
    }
}

// MARK: - Copy Sparkle Burst Animation

private struct SparkleBurstView: View {
    let trigger: Int

    @State private var progress: CGFloat = 0
    @State private var visible = false

    private let particles: [(angle: Double, distance: CGFloat, size: CGFloat, color: Color)] = [
        (0, 17, 7, Color(red: 1.0, green: 0.90, blue: 0.35)),
        (45, 19, 6, .white),
        (90, 16, 7.5, Color(red: 0.35, green: 0.95, blue: 0.45)),
        (135, 18, 5.5, .white),
        (180, 17, 7, Color(red: 1.0, green: 0.90, blue: 0.35)),
        (225, 19, 6, Color(red: 0.35, green: 0.95, blue: 0.45)),
        (270, 16, 7, .white),
        (315, 18, 6, Color(red: 1.0, green: 0.90, blue: 0.35))
    ]

    var body: some View {
        ZStack {
            if visible {
                ForEach(0..<particles.count, id: \.self) { idx in
                    let p = particles[idx]
                    let rad = p.angle * .pi / 180.0
                    let r = p.distance * progress
                    SparkleStarShape()
                        .fill(p.color)
                        .frame(width: p.size, height: p.size)
                        .scaleEffect(progress < 0.45 ? (0.4 + progress * 1.4) : max(0.01, (1.0 - progress) * 1.8))
                        .rotationEffect(.degrees(Double(progress) * 90.0))
                        .opacity(Double(max(0, 1.0 - progress * 1.05)))
                        .offset(x: cos(rad) * r, y: sin(rad) * r)
                }
            }
        }
        .onChange(of: trigger) { _, _ in
            progress = 0
            visible = true
            withAnimation(.easeOut(duration: 0.52)) {
                progress = 1.0
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
                visible = false
                progress = 0
            }
        }
    }
}

private struct SparkleStarShape: Shape {
    func path(in rect: CGRect) -> Path {
        let cx = rect.midX
        let cy = rect.midY
        let rx = rect.width / 2
        let ry = rect.height / 2
        let inner = rx * 0.24

        var path = Path()
        path.move(to: CGPoint(x: cx, y: cy - ry))
        path.addQuadCurve(to: CGPoint(x: cx + rx, y: cy), control: CGPoint(x: cx + inner, y: cy - inner))
        path.addQuadCurve(to: CGPoint(x: cx, y: cy + ry), control: CGPoint(x: cx + inner, y: cy + inner))
        path.addQuadCurve(to: CGPoint(x: cx - rx, y: cy), control: CGPoint(x: cx - inner, y: cy + inner))
        path.addQuadCurve(to: CGPoint(x: cx, y: cy - ry), control: CGPoint(x: cx - inner, y: cy - inner))
        path.closeSubpath()
        return path
    }
}

// MARK: - Subtle Outer Orbiting Shadow Glow While Transcribing

private struct AppleIntelligenceOrangeGlow: View {
    let cornerRadius: CGFloat

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: false)) { context in
            let elapsed = context.date.timeIntervalSinceReferenceDate
            let angle = Angle.degrees((elapsed * 130.0).truncatingRemainder(dividingBy: 360.0))

            let gradient = AngularGradient(
                gradient: Gradient(colors: MockupPalette.appleOrangeGlowColors),
                center: .center,
                angle: angle
            )

            RoundedRectangle(cornerRadius: cornerRadius + 1.5, style: .continuous)
                .stroke(gradient, lineWidth: 6.0)
                .blur(radius: 4.5)
                .opacity(0.90)
        }
    }
}

// MARK: - Subviews & Custom Mockup Vector Icons

private struct TrafficDot: View {
    let color: Color
    let symbol: String
    let showSymbol: Bool
    let accessibilityLabel: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(color)
                    .overlay(
                        Circle()
                            .strokeBorder(Color.black.opacity(0.16), lineWidth: 0.6)
                    )
                    .frame(width: 13.5, height: 13.5)
                if showSymbol {
                    Image(systemName: symbol)
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(Color.black.opacity(0.62))
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }
}

private struct PressConfirmButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                Circle()
                    .fill(Color.white.opacity(configuration.isPressed ? 0.28 : 0.0))
                    .scaleEffect(configuration.isPressed ? 1.15 : 0.85)
            )
            .scaleEffect(configuration.isPressed ? 0.82 : 1.0)
            .opacity(configuration.isPressed ? 0.88 : 1.0)
            .animation(.spring(response: 0.18, dampingFraction: 0.58), value: configuration.isPressed)
    }
}

private struct WidgetIconButton<Label: View>: View {
    let tooltip: String
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    @State private var isHovering = false
    @State private var tapFlash = false

    var body: some View {
        Button {
            tapFlash = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                tapFlash = false
            }
            action()
        } label: {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(tapFlash ? 0.68 : 0.0), lineWidth: 1.5)
                    .frame(width: 28, height: 28)
                    .scaleEffect(tapFlash ? 1.24 : 0.78)
                    .animation(.easeOut(duration: 0.24), value: tapFlash)

                label()
                    .frame(width: 31, height: 31)
                    .contentShape(Rectangle())
                    .scaleEffect(isHovering ? 1.06 : 1.0)
                    .animation(.easeOut(duration: 0.12), value: isHovering)
            }
        }
        .buttonStyle(PressConfirmButtonStyle())
        .help(tooltip)
        .onHover { hovering in
            isHovering = hovering
        }
    }
}

private struct MicrophoneVectorIcon: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let w = rect.width
        let h = rect.height

        let headW = w * 0.44
        let headH = h * 0.56
        let headRect = CGRect(x: (w - headW) / 2, y: h * 0.04, width: headW, height: headH)
        path.addRoundedRect(in: headRect, cornerSize: CGSize(width: headW / 2, height: headW / 2))

        var arc = Path()
        let arcW = w * 0.72
        let centerX = w / 2
        let arcTopY = h * 0.37
        let arcBottomY = h * 0.72
        arc.move(to: CGPoint(x: centerX - arcW / 2, y: arcTopY))
        arc.addLine(to: CGPoint(x: centerX - arcW / 2, y: h * 0.46))
        arc.addCurve(
            to: CGPoint(x: centerX, y: arcBottomY),
            control1: CGPoint(x: centerX - arcW / 2, y: h * 0.65),
            control2: CGPoint(x: centerX - arcW * 0.25, y: arcBottomY)
        )
        arc.addCurve(
            to: CGPoint(x: centerX + arcW / 2, y: h * 0.46),
            control1: CGPoint(x: centerX + arcW * 0.25, y: arcBottomY),
            control2: CGPoint(x: centerX + arcW / 2, y: h * 0.65)
        )
        arc.addLine(to: CGPoint(x: centerX + arcW / 2, y: arcTopY))

        arc.move(to: CGPoint(x: centerX, y: arcBottomY))
        arc.addLine(to: CGPoint(x: centerX, y: h * 0.92))

        arc.move(to: CGPoint(x: centerX - w * 0.22, y: h * 0.92))
        arc.addLine(to: CGPoint(x: centerX + w * 0.22, y: h * 0.92))

        path.addPath(
            arc.strokedPath(StrokeStyle(lineWidth: w * 0.095, lineCap: .round, lineJoin: .round))
        )
        return path
    }
}

private struct CopyVectorIcon: View {
    var stagedCount: Int = 0

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let stroke = max(w * 0.11, 2.8)
            let cardW = w * 0.66
            let cardH = h * 0.72
            let radius = cardW * 0.30

            ZStack {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(lineWidth: stroke)
                    .frame(width: cardW, height: cardH)
                    .offset(x: -w * 0.13, y: -h * 0.11)

                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(MockupPalette.orange)
                    .frame(width: cardW, height: cardH)
                    .offset(x: w * 0.12, y: h * 0.11)

                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(lineWidth: stroke)
                    .frame(width: cardW, height: cardH)
                    .offset(x: w * 0.12, y: h * 0.11)

                if stagedCount >= 2 {
                    Text("\(stagedCount)")
                        .font(.system(size: stagedCount >= 10 ? 8.5 : 10.5, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                        .offset(x: w * 0.12, y: h * 0.11)
                }
            }
            .frame(width: w, height: h)
        }
    }
}

private struct FloppyDiskVectorIcon: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        let chamfer = w * 0.18
        let r = w * 0.08

        var body = Path()
        body.move(to: CGPoint(x: r, y: 0))
        body.addLine(to: CGPoint(x: w - chamfer, y: 0))
        body.addLine(to: CGPoint(x: w, y: chamfer))
        body.addLine(to: CGPoint(x: w, y: h - r))
        body.addQuadCurve(to: CGPoint(x: w - r, y: h), control: CGPoint(x: w, y: h))
        body.addLine(to: CGPoint(x: r, y: h))
        body.addQuadCurve(to: CGPoint(x: 0, y: h - r), control: CGPoint(x: 0, y: h))
        body.addLine(to: CGPoint(x: 0, y: r))
        body.addQuadCurve(to: CGPoint(x: r, y: 0), control: CGPoint(x: 0, y: 0))
        body.closeSubpath()

        let shutter = CGRect(x: w * 0.22, y: h * 0.06, width: w * 0.48, height: h * 0.28)
        body.addRoundedRect(in: shutter, cornerSize: CGSize(width: w * 0.04, height: w * 0.04))

        let notch = CGRect(x: w * 0.54, y: h * 0.10, width: w * 0.10, height: h * 0.20)
        body.addRoundedRect(in: notch, cornerSize: CGSize(width: w * 0.02, height: w * 0.02))

        let label = CGRect(x: w * 0.17, y: h * 0.50, width: w * 0.66, height: h * 0.42)
        body.addRoundedRect(in: label, cornerSize: CGSize(width: w * 0.05, height: w * 0.05))

        return body
    }
}

private extension FloppyDiskVectorIcon {
    func fill(_ color: Color) -> some View {
        self.fill(color, style: FillStyle(eoFill: true))
    }
}

private struct PlusVectorIcon: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let w = rect.width
        let h = rect.height
        let thickness = w * 0.16

        path.addRect(CGRect(x: (w - thickness) / 2, y: h * 0.04, width: thickness, height: h * 0.92))
        path.addRect(CGRect(x: w * 0.04, y: (h - thickness) / 2, width: w * 0.92, height: thickness))
        return path
    }
}
