import SwiftUI

struct DuelView: View {
    @StateObject private var engine = DuelEngine()
    @StateObject private var safeArea = SafeAreaProvider()
    @AppStorage(FeedbackSettings.key) private var soundHapticsEnabled = true
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    var body: some View {
        GeometryReader { geo in
            ZStack {
                theme.background.ignoresSafeArea()

                if engine.phase == .connecting || engine.phase == .connectionLost {
                    ConnectingOverlay(engine: engine, dismiss: dismiss)
                } else {
                    DuelCourtView(engine: engine)
                        .onAppear {
                            engine.configureCourt(geo.size)
                            engine.feedbackEnabled = soundHapticsEnabled
                        }
                        .onChange(of: soundHapticsEnabled) { newValue in
                            engine.feedbackEnabled = newValue
                        }
                        .onChange(of: geo.size) { newSize in engine.configureCourt(newSize) }
                        .onReceive(safeArea.$insets) { insets in
                            engine.configureSafeArea(leading: insets.left, trailing: insets.right)
                        }

                    if engine.phase == .gameOver {
                        DuelGameOverOverlay(engine: engine, dismiss: dismiss)
                    }
                }
            }
        }
        .ignoresSafeArea()
        .background(theme.background)
        .onAppear {
            engine.start()
            safeArea.begin()
        }
        .onDisappear {
            engine.stop()
            safeArea.stop()
        }
    }
}

// MARK: - Connecting

private struct ConnectingOverlay: View {
    @ObservedObject var engine: DuelEngine
    @Environment(\.theme) private var theme
    let dismiss: DismissAction

    var body: some View {
        VStack(spacing: 24) {
            Text("PONG")
                .font(.system(size: 48, weight: .heavy, design: .monospaced))
                .foregroundStyle(theme.text)
                .kerning(6)

            if engine.phase == .connectionLost {
                Text("CONNECTION LOST")
                    .font(.system(size: 18, weight: .bold, design: .monospaced))
                    .foregroundStyle(theme.text)
                Button { engine.start() } label: { pillLabel("SEARCH AGAIN") }
            } else {
                ProgressView()
                    .tint(theme.text)
                Text(engine.connectionLabel)
                    .font(.system(size: 15, weight: .medium, design: .monospaced))
                    .foregroundStyle(theme.text.opacity(0.7))
                    .multilineTextAlignment(.center)
                Text("Bring both phones close together.\nMake sure Wi-Fi and Bluetooth are on,\nand Pong is open on both.")
                    .font(.system(size: 12, weight: .regular, design: .monospaced))
                    .foregroundStyle(theme.text.opacity(0.4))
                    .multilineTextAlignment(.center)
            }

            Button { dismiss() } label: { pillLabel("CANCEL", filled: false) }
        }
        .padding(40)
    }

    private func pillLabel(_ text: String, filled: Bool = true) -> some View {
        Text(text)
            .font(.system(size: 16, weight: .bold, design: .monospaced))
            .foregroundStyle(filled ? theme.background : theme.text)
            .padding(.vertical, 12)
            .frame(width: 240)
            .background(filled ? theme.accent : Color.clear)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.accent, lineWidth: filled ? 0 : 2))
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Court

private struct DuelCourtView: View {
    @ObservedObject var engine: DuelEngine
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: engine.phase != .playing)) { context in
            Canvas { ctx, size in
                drawSeamHint(ctx: &ctx, size: size)
                drawPaddle(ctx: &ctx, size: size)
                if engine.ballVisible {
                    if !reduceMotion {
                        drawTrail(ctx: &ctx)
                        drawParticles(ctx: &ctx, now: context.date)
                    }
                    drawBall(ctx: &ctx)
                }
            }
            .onChange(of: context.date) { newDate in engine.tick(now: newDate) }
        }
        .onAppear { engine.visualEffectsEnabled = !reduceMotion }
        .onChange(of: reduceMotion) { newValue in engine.visualEffectsEnabled = !newValue }
        .overlay(alignment: .top) {
            DuelScoreBar(engine: engine).padding(.top, 24)
        }
        .overlay {
            statusOverlay
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if engine.phase == .serving { engine.serve() }
                    engine.paddleTarget = value.location.y
                }
        )
    }

    @ViewBuilder
    private var statusOverlay: some View {
        switch engine.phase {
        case .serving:
            Text("TAP TO SERVE")
                .font(.system(size: 22, weight: .bold, design: .monospaced))
                .foregroundStyle(theme.text)
                .padding(16)
                .background(theme.background.opacity(0.7))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .allowsHitTesting(false)
        case .waitingForBall:
            Text("OPPONENT'S SERVE…")
                .font(.system(size: 16, weight: .bold, design: .monospaced))
                .foregroundStyle(theme.text.opacity(0.5))
                .allowsHitTesting(false)
        default:
            EmptyView()
        }
    }

    private func drawSeamHint(ctx: inout GraphicsContext, size: CGSize) {
        // A faint bar marking the edge that's touching the other phone,
        // so it's clear which side the ball disappears/appears from.
        let x: CGFloat = engine.isLeftSide ? size.width - 3 : 0
        let rect = CGRect(x: x, y: 0, width: 3, height: size.height)
        ctx.fill(Path(rect), with: .color(theme.net.opacity(0.6)))
    }

    private func drawPaddle(ctx: inout GraphicsContext, size: CGSize) {
        let rect = CGRect(x: engine.paddleX - engine.paddleWidth / 2, y: engine.paddleY - engine.paddleHeight / 2,
                           width: engine.paddleWidth, height: engine.paddleHeight)
        ctx.fill(Path(roundedRect: rect, cornerRadius: 3), color: theme.paddle, theme: theme)
    }

    private func drawBall(ctx: inout GraphicsContext) {
        let rect = CGRect(x: engine.ballPos.x - engine.ballSize / 2, y: engine.ballPos.y - engine.ballSize / 2,
                           width: engine.ballSize, height: engine.ballSize)
        ctx.fill(Path(ellipseIn: rect), color: theme.ball, theme: theme)
    }

    private func drawTrail(ctx: inout GraphicsContext) {
        let trail = engine.ballTrail
        for (index, point) in trail.points.enumerated() {
            let fade = trail.fade(at: index)
            let size = engine.ballSize * CGFloat(0.3 + 0.55 * fade)
            let rect = CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size)
            ctx.fill(Path(ellipseIn: rect), with: .color(theme.ball.opacity(0.4 * fade)))
        }
    }

    private func drawParticles(ctx: inout GraphicsContext, now: Date) {
        for particle in engine.particles.particles {
            guard let progress = particle.progress(at: now),
                  let position = particle.position(at: now) else { continue }
            let size = 5 * CGFloat(1 - progress) + 1
            let rect = CGRect(x: position.x - size / 2, y: position.y - size / 2, width: size, height: size)
            ctx.fill(Path(ellipseIn: rect), with: .color(theme.ball.opacity(1 - progress)))
        }
    }
}

private struct DuelScoreBar: View {
    @ObservedObject var engine: DuelEngine
    @Environment(\.theme) private var theme
    @State private var flashLocal = false
    @State private var flashOpponent = false

    var body: some View {
        HStack(spacing: 32) {
            scoreBlock(label: "YOU", value: engine.localScore, flash: flashLocal)
            Text(":").foregroundStyle(theme.text.opacity(0.3))
            scoreBlock(label: "THEM", value: engine.opponentScore, flash: flashOpponent)
        }
        .font(.system(size: 32, weight: .bold, design: .monospaced))
        .foregroundStyle(theme.text)
        .onChange(of: engine.localScore) { _ in
            flash { flashLocal = $0 }
        }
        .onChange(of: engine.opponentScore) { _ in
            flash { flashOpponent = $0 }
        }
    }

    private func scoreBlock(label: String, value: Int, flash: Bool) -> some View {
        VStack(spacing: 2) {
            Text("\(value)")
                .scaleEffect(flash ? 1.3 : 1)
                .foregroundStyle(flash ? theme.accent : theme.text)
            Text(label)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(theme.text.opacity(0.5))
        }
    }

    private func flash(set: @escaping (Bool) -> Void) {
        withAnimation(.easeOut(duration: 0.12)) { set(true) }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            withAnimation(.easeIn(duration: 0.2)) { set(false) }
        }
    }
}

// MARK: - Game over

private struct DuelGameOverOverlay: View {
    @ObservedObject var engine: DuelEngine
    @Environment(\.theme) private var theme
    let dismiss: DismissAction

    var body: some View {
        VStack(spacing: 24) {
            Text(engine.winnerIsMe == true ? "YOU WIN" : "YOU LOSE")
                .font(.system(size: 40, weight: .heavy, design: .monospaced))
                .foregroundStyle(theme.text)

            Text("\(engine.localScore) — \(engine.opponentScore)")
                .font(.system(size: 22, weight: .bold, design: .monospaced))
                .foregroundStyle(theme.text.opacity(0.7))

            HStack(spacing: 16) {
                Button { engine.requestRematch() } label: {
                    Text("REMATCH")
                        .font(.system(size: 16, weight: .bold, design: .monospaced))
                        .foregroundStyle(theme.background)
                        .padding(.vertical, 12)
                        .frame(width: 150)
                        .background(theme.accent)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                Button { dismiss() } label: {
                    Text("EXIT")
                        .font(.system(size: 16, weight: .bold, design: .monospaced))
                        .foregroundStyle(theme.text)
                        .padding(.vertical, 12)
                        .frame(width: 150)
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.accent, lineWidth: 2))
                }
            }
        }
        .padding(40)
        .background(theme.background.opacity(0.001))
    }
}

#Preview {
    DuelView()
}
