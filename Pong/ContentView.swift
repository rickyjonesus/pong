import SwiftUI

struct ContentView: View {
    @StateObject private var engine = GameEngine()
    @StateObject private var safeArea = SafeAreaProvider()
    @State private var showNearbyDuel = false
    @State private var showThemes = false
    @AppStorage(FeedbackSettings.key) private var soundHapticsEnabled = true
    @Environment(\.theme) private var theme

    var body: some View {
        GeometryReader { geo in
            ZStack {
                theme.background.ignoresSafeArea()

                CourtView(engine: engine)
                    .onAppear {
                        engine.configureCourt(geo.size)
                        engine.feedbackEnabled = soundHapticsEnabled
                        safeArea.begin()
                    }
                    .onChange(of: soundHapticsEnabled) { newValue in
                        engine.feedbackEnabled = newValue
                    }
                    .onChange(of: geo.size) { newSize in engine.configureCourt(newSize) }
                    .onReceive(safeArea.$insets) { insets in
                        engine.configureSafeArea(leading: insets.left, trailing: insets.right)
                    }

                switch engine.phase {
                case .menu:
                    MenuOverlay(engine: engine, showNearbyDuel: $showNearbyDuel, showThemes: $showThemes,
                                soundHapticsEnabled: $soundHapticsEnabled)
                case .serving:
                    ServeOverlay(engine: engine)
                case .gameOver:
                    GameOverOverlay(engine: engine)
                default:
                    EmptyView()
                }
            }
        }
        .ignoresSafeArea()
        .background(theme.background)
        .fullScreenCover(isPresented: $showNearbyDuel) {
            DuelView()
        }
        .fullScreenCover(isPresented: $showThemes) {
            ThemePickerView()
        }
    }
}

// MARK: - Court (gameplay canvas)

private struct CourtView: View {
    @ObservedObject var engine: GameEngine
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: engine.phase != .playing)) { context in
            Canvas { ctx, size in
                if engine.endlessMode {
                    drawWall(ctx: &ctx, size: size)
                } else {
                    drawNet(ctx: &ctx, size: size)
                    if let pickup = engine.activePickup { drawPickup(ctx: &ctx, pickup: pickup) }
                    drawPaddle(ctx: &ctx, x: engine.leftPaddleX, y: engine.leftPaddleY, height: engine.leftPaddleHeight, engine: engine)
                }
                drawPaddle(ctx: &ctx, x: engine.rightPaddleX, y: engine.rightPaddleY, height: engine.rightPaddleHeight, engine: engine)
                if !reduceMotion {
                    drawTrail(ctx: &ctx, engine: engine)
                    drawParticles(ctx: &ctx, engine: engine, now: context.date)
                }
                drawBall(ctx: &ctx, engine: engine)
                if let label = engine.lastCollectedLabel { drawCollectedLabel(ctx: &ctx, text: label, size: size) }
            }
            .onChange(of: context.date) { newDate in
                engine.tick(now: newDate)
            }
        }
        .onAppear { engine.visualEffectsEnabled = !reduceMotion }
        .onChange(of: reduceMotion) { newValue in engine.visualEffectsEnabled = !newValue }
        .overlay(alignment: .top) {
            ScoreBar(engine: engine)
                .padding(.top, 24)
        }
        .contentShape(Rectangle())
        .gesture(dragGesture)
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if engine.phase == .serving {
                    engine.serve()
                }
                let width = engine.courtSize.width
                guard width > 0 else { return }
                if engine.endlessMode {
                    engine.rightPaddleTarget = value.location.y
                    return
                }
                let isLeftSide = value.location.x < width / 2
                if isLeftSide {
                    if engine.twoPlayerMode {
                        engine.leftPaddleTarget = value.location.y
                    }
                } else {
                    engine.rightPaddleTarget = value.location.y
                }
            }
    }

    private func drawWall(ctx: inout GraphicsContext, size: CGSize) {
        let rect = CGRect(x: 0, y: 0, width: 6, height: size.height)
        ctx.fill(Path(rect), with: .color(theme.paddle))
    }

    private func drawNet(ctx: inout GraphicsContext, size: CGSize) {
        var path = Path()
        let dashHeight: CGFloat = 12
        let gap: CGFloat = 10
        var y: CGFloat = 0
        while y < size.height {
            path.addRect(CGRect(x: size.width / 2 - 2, y: y, width: 4, height: dashHeight))
            y += dashHeight + gap
        }
        ctx.fill(path, with: .color(theme.net))
    }

    private func drawPickup(ctx: inout GraphicsContext, pickup: PowerUpPickup) {
        let r = GameEngine.pickupRadius
        let rect = CGRect(x: pickup.position.x - r, y: pickup.position.y - r, width: r * 2, height: r * 2)
        let circle = Path(ellipseIn: rect)
        ctx.fill(circle, color: theme.accent.opacity(0.25), theme: theme)
        ctx.stroke(circle, with: .color(theme.accent), lineWidth: 2)
        ctx.draw(Text(pickup.kind.glyph).font(.system(size: 22, weight: .bold)).foregroundColor(theme.accent),
                 at: pickup.position, anchor: .center)
    }

    private func drawCollectedLabel(ctx: inout GraphicsContext, text: String, size: CGSize) {
        ctx.draw(Text(text).font(.system(size: 20, weight: .heavy, design: .monospaced)).foregroundColor(theme.accent),
                 at: CGPoint(x: size.width / 2, y: size.height * 0.32), anchor: .center)
    }

    private func drawPaddle(ctx: inout GraphicsContext, x: CGFloat, y: CGFloat, height: CGFloat, engine: GameEngine) {
        let rect = CGRect(x: x - engine.paddleWidth / 2, y: y - height / 2,
                           width: engine.paddleWidth, height: height)
        let path = Path(roundedRect: rect, cornerRadius: 3)
        ctx.fill(path, color: theme.paddle, theme: theme)
    }

    private func drawBall(ctx: inout GraphicsContext, engine: GameEngine) {
        let rect = CGRect(x: engine.ballPos.x - engine.ballSize / 2, y: engine.ballPos.y - engine.ballSize / 2,
                           width: engine.ballSize, height: engine.ballSize)
        let path = Path(ellipseIn: rect)
        ctx.fill(path, color: theme.ball, theme: theme)
    }

    private func drawTrail(ctx: inout GraphicsContext, engine: GameEngine) {
        let trail = engine.ballTrail
        for (index, point) in trail.points.enumerated() {
            let fade = trail.fade(at: index)
            let size = engine.ballSize * CGFloat(0.3 + 0.55 * fade)
            let rect = CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size)
            ctx.fill(Path(ellipseIn: rect), with: .color(theme.ball.opacity(0.4 * fade)))
        }
    }

    private func drawParticles(ctx: inout GraphicsContext, engine: GameEngine, now: Date) {
        for particle in engine.particles.particles {
            guard let progress = particle.progress(at: now),
                  let position = particle.position(at: now) else { continue }
            let size = 5 * CGFloat(1 - progress) + 1
            let rect = CGRect(x: position.x - size / 2, y: position.y - size / 2, width: size, height: size)
            ctx.fill(Path(ellipseIn: rect), with: .color(theme.ball.opacity(1 - progress)))
        }
    }
}

private struct ScoreBar: View {
    @ObservedObject var engine: GameEngine
    @Environment(\.theme) private var theme
    @State private var flashLeft = false
    @State private var flashRight = false

    var body: some View {
        VStack(spacing: 6) {
            scoreRow
            if engine.powerUpsEnabled && !engine.activeEffects.isEmpty {
                HStack(spacing: 8) {
                    ForEach(engine.activeEffects) { effect in
                        HStack(spacing: 4) {
                            Image(systemName: effect.kind.symbolName)
                            Text("\(chipLabel(effect)) \(Int(ceil(effect.remaining)))s")
                        }
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundStyle(theme.background)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(theme.accent)
                        .clipShape(Capsule())
                    }
                }
            }
        }
    }

    private func chipLabel(_ effect: ActivePowerUpEffect) -> String {
        // Shrink Foe names the paddle that shrank; the rest name who earned it.
        let side = effect.kind == .shrinkFoe ? effect.affectedSide : effect.beneficiary
        let player = side == .left ? (engine.twoPlayerMode ? "P1" : "CPU") : (engine.twoPlayerMode ? "P2" : "YOU")
        return "\(player) \(effect.kind.label)"
    }

    private var scoreRow: some View {
        HStack {
            Spacer()
            if engine.endlessMode {
                Text("\(engine.rallyHits) HITS")
                    .frame(minWidth: 120)
                Spacer()
                Button {
                    engine.backToMenu()
                } label: {
                    Image(systemName: "pause.fill")
                        .foregroundStyle(theme.text.opacity(0.6))
                        .padding(10)
                }
                Spacer()
                Text(GameEngine.formattedTime(engine.elapsedTime))
                    .frame(minWidth: 120)
            } else {
                Text("\(engine.leftScore)")
                    .frame(minWidth: 60)
                    .scaleEffect(flashLeft ? 1.3 : 1)
                    .foregroundStyle(flashLeft ? theme.accent : theme.text)
                Spacer()
                Button {
                    engine.backToMenu()
                } label: {
                    Image(systemName: "pause.fill")
                        .foregroundStyle(theme.text.opacity(0.6))
                        .padding(10)
                }
                Spacer()
                Text("\(engine.rightScore)")
                    .frame(minWidth: 60)
                    .scaleEffect(flashRight ? 1.3 : 1)
                    .foregroundStyle(flashRight ? theme.accent : theme.text)
            }
            Spacer()
        }
        .font(.system(size: engine.endlessMode ? 30 : 44, weight: .bold, design: .monospaced))
        .foregroundStyle(theme.text)
        .onChange(of: engine.leftScore) { _ in
            flash { flashLeft = $0 }
        }
        .onChange(of: engine.rightScore) { _ in
            flash { flashRight = $0 }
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

// MARK: - Overlays

private struct MenuOverlay: View {
    @ObservedObject var engine: GameEngine
    @Binding var showNearbyDuel: Bool
    @Binding var showThemes: Bool
    @Binding var soundHapticsEnabled: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 20) {
            Text("PONG")
                .font(.system(size: 72, weight: .heavy, design: .monospaced))
                .foregroundStyle(theme.text)
                .kerning(8)

            VStack(spacing: 14) {
                // Difficulty is grouped with the 1-player button it affects.
                VStack(spacing: 8) {
                    Button {
                        engine.startGame(twoPlayer: false)
                    } label: {
                        menuLabel("1 PLAYER  (VS CPU)")
                    }
                    VStack(spacing: 4) {
                        Text("CPU DIFFICULTY")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(theme.text.opacity(0.6))
                            .kerning(2)
                        Picker("CPU Difficulty", selection: $engine.aiDifficulty) {
                            ForEach(AIDifficulty.allCases) { difficulty in
                                Text(difficulty.label).tag(difficulty)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 340)
                    }
                }
                Button {
                    engine.startGame(twoPlayer: true)
                } label: {
                    menuLabel("2 PLAYER  (PASS & PLAY)")
                }
                Button {
                    engine.startEndless()
                } label: {
                    menuLabel("ENDLESS RALLY")
                }
                Button {
                    engine.startGame(twoPlayer: false, powerUps: true)
                } label: {
                    menuLabel("1 PLAYER — POWER-UPS")
                }
                Button {
                    engine.startGame(twoPlayer: true, powerUps: true)
                } label: {
                    menuLabel("2 PLAYER — POWER-UPS")
                }
                Button {
                    showNearbyDuel = true
                } label: {
                    menuLabel("PLAY NEARBY  (2 DEVICES)")
                }
                Button {
                    showThemes = true
                } label: {
                    Text("THEMES")
                        .font(.system(size: 20, weight: .bold, design: .monospaced))
                        .foregroundStyle(theme.text)
                        .padding(.vertical, 12)
                        .frame(width: 340)
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.accent, lineWidth: 2))
                }

                HStack {
                    Text("SOUND & HAPTICS")
                        .font(.system(size: 15, weight: .bold, design: .monospaced))
                        .foregroundStyle(theme.text)
                    Spacer()
                    Toggle("Sound & Haptics", isOn: $soundHapticsEnabled)
                        .labelsHidden()
                        .tint(theme.accent)
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 16)
                .frame(width: 340)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.accent, lineWidth: 2))
            }

            Text(engine.bestHits > 0
                 ? "Drag on your half to move your paddle\nFirst to \(GameEngine.winningScore) wins\nEndless best: \(engine.bestHits) hits · \(GameEngine.formattedTime(engine.bestTime))\n\nPlay Nearby: hold two iPhones side by side\nand rally the ball across both screens"
                 : "Drag on your half to move your paddle\nFirst to \(GameEngine.winningScore) wins\nEndless Rally: keep the rally alive — one miss ends it\n\nPlay Nearby: hold two iPhones side by side\nand rally the ball across both screens")
                .multilineTextAlignment(.center)
                .font(.system(size: 15, weight: .medium, design: .monospaced))
                .foregroundStyle(theme.text.opacity(0.5))
        }
        .padding(40)
        .background(theme.background.opacity(0.001)) // capture taps but stay invisible
    }

    private func menuLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 20, weight: .bold, design: .monospaced))
            .foregroundStyle(theme.background)
            .padding(.vertical, 14)
            .frame(width: 340)
            .background(theme.accent)
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

private struct ServeOverlay: View {
    @ObservedObject var engine: GameEngine
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 14) {
            Text("TAP TO SERVE")
                .font(.system(size: 26, weight: .bold, design: .monospaced))
                .foregroundStyle(theme.text)
            Text(engine.endlessMode ? "Keep the rally alive — one miss ends it" : (engine.twoPlayerMode ? "Player 1 (left) vs Player 2 (right)" : "You are the right paddle  •  CPU: \(engine.aiDifficulty.label)"))
                .font(.system(size: 14, weight: .medium, design: .monospaced))
                .foregroundStyle(theme.text.opacity(0.6))
        }
        .padding(20)
        .background(theme.background.opacity(0.7))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .allowsHitTesting(false)
    }
}

private struct GameOverOverlay: View {
    @ObservedObject var engine: GameEngine
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 24) {
            if engine.endlessMode {
                Text("RALLY OVER")
                    .font(.system(size: 40, weight: .heavy, design: .monospaced))
                    .foregroundStyle(theme.text)
                    .multilineTextAlignment(.center)
                if engine.isNewBest {
                    Text("NEW BEST!")
                        .font(.system(size: 20, weight: .heavy, design: .monospaced))
                        .foregroundStyle(theme.accent)
                }
                Text("\(engine.rallyHits) hits · \(GameEngine.formattedTime(engine.elapsedTime))")
                    .font(.system(size: 24, weight: .bold, design: .monospaced))
                    .foregroundStyle(theme.text.opacity(0.7))
                Text("Best: \(engine.bestHits) hits · \(GameEngine.formattedTime(engine.bestTime))")
                    .font(.system(size: 16, weight: .medium, design: .monospaced))
                    .foregroundStyle(theme.text.opacity(0.5))
            } else {
                Text("\(engine.winner ?? "") WINS")
                    .font(.system(size: 40, weight: .heavy, design: .monospaced))
                    .foregroundStyle(theme.text)
                    .multilineTextAlignment(.center)
                Text("\(engine.leftScore) — \(engine.rightScore)")
                    .font(.system(size: 24, weight: .bold, design: .monospaced))
                    .foregroundStyle(theme.text.opacity(0.7))
            }

            HStack(spacing: 16) {
                Button {
                    if engine.endlessMode { engine.startEndless() } else { engine.startGame(twoPlayer: engine.twoPlayerMode, powerUps: engine.powerUpsEnabled) }
                } label: {
                    Text("REMATCH")
                        .font(.system(size: 17, weight: .bold, design: .monospaced))
                        .foregroundStyle(theme.background)
                        .padding(.vertical, 12)
                        .frame(width: 160)
                        .background(theme.accent)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                Button {
                    engine.backToMenu()
                } label: {
                    Text("MENU")
                        .font(.system(size: 17, weight: .bold, design: .monospaced))
                        .foregroundStyle(theme.text)
                        .padding(.vertical, 12)
                        .frame(width: 160)
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.accent, lineWidth: 2))
                }
            }
        }
        .padding(40)
    }
}

#Preview {
    ContentView()
}
