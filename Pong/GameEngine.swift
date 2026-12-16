import SwiftUI
import AudioToolbox
import Combine

enum GamePhase {
    case menu
    case serving
    case playing
    case pointScored
    case gameOver
}

/// How sharp the left-paddle CPU plays in 1-player mode.
/// Purely a speed/reaction change: physics and scoring never read this.
enum AIDifficulty: String, CaseIterable, Identifiable {
    case easy
    case normal
    case hard

    var id: String { rawValue }

    static let storageKey = "aiDifficulty"

    var label: String {
        switch self {
        case .easy: return "EASY"
        case .normal: return "NORMAL"
        case .hard: return "HARD"
        }
    }

    /// Multiplier on `GameEngine.paddleSpeed`. Normal matches the
    /// pre-difficulty behaviour (620 * 0.86) so existing players
    /// feel no change unless they pick something else.
    var speedScale: CGFloat {
        switch self {
        case .easy: return 0.55
        case .normal: return 0.86
        case .hard: return 1.0
        }
    }

    /// Distance from target the CPU ignores. Forgives small misses on Easy.
    /// Normal is 0 so it tracks exactly as the pre-difficulty build did.
    var deadZone: CGFloat {
        switch self {
        case .easy: return 28
        case .normal: return 0
        case .hard: return 0
        }
    }

    /// Hard reads the ball's flight and moves to where it will cross,
    /// instead of chasing where it is now.
    var predictsBall: Bool { self == .hard }

    static func load(from defaults: UserDefaults = .standard) -> AIDifficulty {
        guard let raw = defaults.string(forKey: storageKey),
              let value = AIDifficulty(rawValue: raw) else { return .normal }
        return value
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.storageKey)
    }
}

enum PlayerSide: Equatable {
    case left, right
    var opponent: PlayerSide { self == .left ? .right : .left }
}

enum PowerUpKind: CaseIterable, Equatable {
    case bigPaddle, slowBall, shrinkFoe

    var duration: TimeInterval {
        switch self {
        case .bigPaddle: return 10
        case .slowBall: return 6
        case .shrinkFoe: return 10
        }
    }
    var label: String {
        switch self {
        case .bigPaddle: return "BIG PADDLE"
        case .slowBall: return "SLOW BALL"
        case .shrinkFoe: return "SHRINK FOE"
        }
    }
    var symbolName: String {
        switch self {
        case .bigPaddle: return "arrow.up.and.down"
        case .slowBall: return "tortoise.fill"
        case .shrinkFoe: return "arrow.down.to.line"
        }
    }
    var glyph: String {
        switch self {
        case .bigPaddle: return "↕"
        case .slowBall: return "◔"
        case .shrinkFoe: return "↓"
        }
    }
}

struct PowerUpPickup: Equatable {
    let kind: PowerUpKind
    var position: CGPoint
    var age: TimeInterval = 0
}

struct ActivePowerUpEffect: Equatable, Identifiable {
    let kind: PowerUpKind
    /// Paddle this effect changes; `nil` for the global Slow Ball effect.
    let affectedSide: PlayerSide?
    /// Who earned the effect (for labels).
    let beneficiary: PlayerSide
    var remaining: TimeInterval
    var id: String { "\(kind)-\(String(describing: affectedSide))" }
}

final class GameEngine: ObservableObject {

    // MARK: - Tunables
    static let winningScore = 11
    let paddleWidth: CGFloat = 14
    let paddleHeight: CGFloat = 90
    let ballSize: CGFloat = 16
    let paddleSpeed: CGFloat = 620   // AI max speed, points/sec
    let baseBallSpeed: CGFloat = 380
    let maxBallSpeed: CGFloat = 900

    // MARK: - Published state
    @Published var phase: GamePhase = .menu
    @Published var twoPlayerMode: Bool = false
    @Published var endlessMode: Bool = false

    // Endless Rally state
    @Published var rallyHits: Int = 0
    @Published var elapsedTime: TimeInterval = 0
    @Published var isNewBest: Bool = false
    @Published private(set) var bestHits: Int = UserDefaults.standard.integer(forKey: "endlessBestHits")
    @Published private(set) var bestTime: TimeInterval = UserDefaults.standard.double(forKey: "endlessBestTime")

    /// 1-player CPU strength. Persisted on change; ignored in 2-player mode.
    @Published var aiDifficulty: AIDifficulty = AIDifficulty.load() {
        didSet { aiDifficulty.save() }
    }
    @Published var powerUpsEnabled: Bool = false

    // MARK: - Power-ups
    static let pickupRadius: CGFloat = 22
    static let pickupLifetime: TimeInterval = 6
    @Published var activePickup: PowerUpPickup? = nil
    @Published var activeEffects: [ActivePowerUpEffect] = []
    /// Brief label shown right after a pickup is collected.
    @Published var lastCollectedLabel: String? = nil
    private var pickupSpawnTimer: TimeInterval = 0
    private var nextPickupDelay: TimeInterval = TimeInterval.random(in: 8...12)
    private var lastLabelTimer: TimeInterval = 0
    private var lastHitter: PlayerSide? = nil
    private var slowBallActive: Bool = false

    var leftPaddleHeight: CGFloat { effectivePaddleHeight(for: .left) }
    var rightPaddleHeight: CGFloat { effectivePaddleHeight(for: .right) }

    func effectivePaddleHeight(for side: PlayerSide) -> CGFloat {
        var height = paddleHeight
        for effect in activeEffects where effect.affectedSide == side {
            switch effect.kind {
            case .bigPaddle: height *= 1.4
            case .shrinkFoe: height *= 0.7
            case .slowBall: break
            }
        }
        return height
    }

    @Published var courtSize: CGSize = .zero
    @Published var safeAreaLeading: CGFloat = 0
    @Published var safeAreaTrailing: CGFloat = 0

    /// Paddle margin from the screen edge, pushed inward past the notch / Dynamic Island cutout when present.
    private let paddleMargin: CGFloat = 28
    var leftPaddleX: CGFloat { paddleMargin + safeAreaLeading }
    var rightPaddleX: CGFloat { courtSize.width - paddleMargin - safeAreaTrailing }

    @Published var leftPaddleY: CGFloat = 0
    @Published var rightPaddleY: CGFloat = 0
    @Published var ballPos: CGPoint = .zero

    @Published var leftScore: Int = 0
    @Published var rightScore: Int = 0
    @Published var winner: String? = nil

    // internal physics
    private var ballVelocity: CGVector = .zero
    private var servingToRight: Bool = true
    private var lastTick: Date? = nil

    // targets set by touch input; nil = no active touch (AI or idle)
    var leftPaddleTarget: CGFloat? = nil
    var rightPaddleTarget: CGFloat? = nil

    // MARK: - Game feel

    let feedback = GameFeedback()
    /// Gates sound and haptics together; driven by the menu toggle.
    var feedbackEnabled: Bool = true {
        didSet { feedback.enabled = feedbackEnabled }
    }
    /// False under Reduce Motion; driven by the court view.
    var visualEffectsEnabled: Bool = true

    @Published private(set) var ballTrail = BallTrail()
    @Published private(set) var particles = ParticleBurst()

    // MARK: - Lifecycle

    func configureCourt(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let firstTime = courtSize == .zero
        courtSize = size
        if firstTime {
            leftPaddleY = size.height / 2
            rightPaddleY = size.height / 2
            ballPos = CGPoint(x: size.width / 2, y: size.height / 2)
        }
    }

    func configureSafeArea(leading: CGFloat, trailing: CGFloat) {
        safeAreaLeading = leading
        safeAreaTrailing = trailing
    }

    func startGame(twoPlayer: Bool, powerUps: Bool = false) {
        endlessMode = false
        twoPlayerMode = twoPlayer
        powerUpsEnabled = powerUps
        leftScore = 0
        rightScore = 0
        winner = nil
        clearPowerUps()
        resetPositions()
        servingToRight = Bool.random()
        phase = .serving
    }

    func startEndless() {
        endlessMode = true
        powerUpsEnabled = false
        clearPowerUps()
        twoPlayerMode = false
        leftScore = 0
        rightScore = 0
        winner = nil
        rallyHits = 0
        elapsedTime = 0
        isNewBest = false
        resetPositions()
        servingToRight = true
        phase = .serving
    }

    static func formattedTime(_ time: TimeInterval) -> String {
        let totalTenths = Int(time * 10)
        return String(format: "%d:%02d.%d", totalTenths / 600, (totalTenths / 10) % 60, totalTenths % 10)
    }

    func backToMenu() {
        clearPowerUps()
        phase = .menu
    }

    /// Removes every pickup/effect; restores ball speed if Slow Ball was active.
    func clearPowerUps() {
        if slowBallActive {
            ballVelocity.dx /= 0.7
            ballVelocity.dy /= 0.7
            slowBallActive = false
        }
        activePickup = nil
        activeEffects = []
        lastCollectedLabel = nil
        lastLabelTimer = 0
        lastHitter = nil
        pickupSpawnTimer = 0
        nextPickupDelay = TimeInterval.random(in: 8...12)
    }

    // MARK: - Power-up mechanics

    private func updatePowerUps(dt: TimeInterval) {
        guard powerUpsEnabled else { return }

        // Expire effects.
        var expiredSlow = false
        activeEffects = activeEffects.compactMap { effect in
            var e = effect
            e.remaining -= dt
            if e.remaining <= 0 {
                if e.kind == .slowBall { expiredSlow = true }
                return nil
            }
            return e
        }
        if expiredSlow, slowBallActive {
            ballVelocity.dx /= 0.7
            ballVelocity.dy /= 0.7
            slowBallActive = false
        }

        // Brief collected label.
        if lastCollectedLabel != nil {
            lastLabelTimer += dt
            if lastLabelTimer > 1.6 {
                lastCollectedLabel = nil
                lastLabelTimer = 0
            }
        }

        // Spawn / expire pickup.
        if var pickup = activePickup {
            pickup.age += dt
            if pickup.age >= Self.pickupLifetime {
                activePickup = nil
                pickupSpawnTimer = 0
                nextPickupDelay = TimeInterval.random(in: 8...12)
            } else {
                activePickup = pickup
            }
        } else {
            pickupSpawnTimer += dt
            if pickupSpawnTimer >= nextPickupDelay {
                spawnPickup()
            }
        }

        // Ball-through-pickup collection.
        if let pickup = activePickup {
            let dx = ballPos.x - pickup.position.x
            let dy = ballPos.y - pickup.position.y
            let dist = sqrt(dx * dx + dy * dy)
            if dist <= Self.pickupRadius + ballSize / 2 {
                collectPickup(pickup)
            }
        }
    }

    private func spawnPickup() {
        guard courtSize.width > 0, courtSize.height > 0 else { return }
        let kind = PowerUpKind.allCases.randomElement() ?? .bigPaddle
        // Keep the pickup off the ball so it is seen before it can be collected.
        var position = CGPoint(x: courtSize.width / 2, y: courtSize.height / 2)
        for _ in 0..<10 {
            position = CGPoint(x: CGFloat.random(in: courtSize.width * 0.28...courtSize.width * 0.72),
                               y: CGFloat.random(in: courtSize.height * 0.18...courtSize.height * 0.82))
            let dx = position.x - ballPos.x, dy = position.y - ballPos.y
            if sqrt(dx * dx + dy * dy) > Self.pickupRadius + ballSize / 2 + 8 { break }
        }
        activePickup = PowerUpPickup(kind: kind, position: position)
        pickupSpawnTimer = 0
    }

    private func collectPickup(_ pickup: PowerUpPickup) {
        let beneficiary = lastHitter ?? (ballVelocity.dx >= 0 ? PlayerSide.left : .right)
        // Same-type replaces only the same target: Big Paddle/Shrink Foe are
        // per-side, so one player's pickup never cancels the opponent's.
        let newAffected: PlayerSide?
        switch pickup.kind {
        case .bigPaddle: newAffected = beneficiary
        case .shrinkFoe: newAffected = beneficiary.opponent
        case .slowBall: newAffected = nil
        }
        activeEffects.removeAll { $0.kind == pickup.kind && $0.affectedSide == newAffected }

        switch pickup.kind {
        case .bigPaddle:
            activeEffects.append(ActivePowerUpEffect(kind: .bigPaddle, affectedSide: beneficiary, beneficiary: beneficiary, remaining: pickup.kind.duration))
        case .shrinkFoe:
            activeEffects.append(ActivePowerUpEffect(kind: .shrinkFoe, affectedSide: beneficiary.opponent, beneficiary: beneficiary, remaining: pickup.kind.duration))
        case .slowBall:
            activeEffects.append(ActivePowerUpEffect(kind: .slowBall, affectedSide: nil, beneficiary: beneficiary, remaining: pickup.kind.duration))
            if !slowBallActive {
                ballVelocity.dx *= 0.7
                ballVelocity.dy *= 0.7
                slowBallActive = true
            }
        }
        lastCollectedLabel = pickup.kind.label
        lastLabelTimer = 0
        activePickup = nil
        pickupSpawnTimer = 0
        nextPickupDelay = TimeInterval.random(in: 8...12)
        playSound(1105)
    }

    private func resetPositions() {
        leftPaddleY = courtSize.height / 2
        rightPaddleY = courtSize.height / 2
        ballPos = CGPoint(x: courtSize.width / 2, y: courtSize.height / 2)
        ballVelocity = .zero
        ballTrail.reset()
        particles.reset()
    }

    func serve() {
        guard phase == .serving else { return }
        let angle = CGFloat.random(in: -0.35...0.35)
        let dir: CGFloat = servingToRight ? 1 : -1
        ballVelocity = CGVector(dx: cos(angle) * baseBallSpeed * dir,
                                 dy: sin(angle) * baseBallSpeed)
        phase = .playing
        feedback.prepare()
        playSound(1103) // pop
    }

    // MARK: - Game loop

    func tick(now: Date) {
        defer { lastTick = now }
        guard courtSize != .zero else { return }
        guard phase == .playing else {
            lastTick = now
            return
        }
        let dt = min(lastTick.map { now.timeIntervalSince($0) } ?? 1.0/60.0, 1.0/30.0)

        particles.prune(now: now)
        if endlessMode { elapsedTime += dt }
        updatePaddles(dt: dt)
        updateBall(dt: dt, now: now)
        if phase == .playing { updatePowerUps(dt: dt) }
        clampPaddlesToCourt()
    }

    /// Keeps both paddles fully on court even when an effect changes a
    /// paddle's height mid-rally (growth at the edge, shrink expiry, clear).
    private func clampPaddlesToCourt() {
        let leftHalf = leftPaddleHeight / 2
        leftPaddleY = min(courtSize.height - leftHalf, max(leftHalf, leftPaddleY))
        let rightHalf = rightPaddleHeight / 2
        rightPaddleY = min(courtSize.height - rightHalf, max(rightHalf, rightPaddleY))
    }

    private func updatePaddles(dt: TimeInterval) {
        // Right paddle: player-controlled always
        if let target = rightPaddleTarget {
            let half = rightPaddleHeight / 2
            rightPaddleY = clampMove(current: rightPaddleY, target: target, dt: dt, minY: half, maxY: courtSize.height - half)
        }

        // Left paddle: none in Endless (wall instead); AI unless two-player mode
        if endlessMode {
            // no left paddle to move
        } else if twoPlayerMode {
            if let target = leftPaddleTarget {
                let half = leftPaddleHeight / 2
                leftPaddleY = clampMove(current: leftPaddleY, target: target, dt: dt, minY: half, maxY: courtSize.height - half)
            }
        } else {
            let aiTarget = aiTargetY()
            if abs(aiTarget - leftPaddleY) > aiDifficulty.deadZone {
                let half = leftPaddleHeight / 2
                leftPaddleY = clampMove(current: leftPaddleY, target: aiTarget, dt: dt, minY: half, maxY: courtSize.height - half, speedScale: aiDifficulty.speedScale)
            }
        }
    }

    /// Where the CPU wants to be. Chases the ball while it approaches,
    /// drifts to centre otherwise. Hard predicts the crossing point,
    /// folding wall bounces, instead of chasing the ball's current Y.
    private func aiTargetY() -> CGFloat {
        guard ballVelocity.dx < 0 else { return courtSize.height / 2 }
        guard aiDifficulty.predictsBall, ballVelocity.dx != 0 else { return ballPos.y }
        let time = (leftPaddleX - ballPos.x) / ballVelocity.dx
        guard time > 0 else { return ballPos.y }
        return Self.reflectedY(ballPos.y + ballVelocity.dy * CGFloat(time), height: courtSize.height, inset: ballSize / 2)
    }

    /// Folds an unbounded Y into the ball centre's range
    /// `inset...(height - inset)`, matching how `updateBall`
    /// bounces the centre off the top and bottom walls.
    static func reflectedY(_ y: CGFloat, height: CGFloat, inset: CGFloat) -> CGFloat {
        let range = height - inset * 2
        guard range > 0 else { return y }
        let period = range * 2
        var value = (y - inset).truncatingRemainder(dividingBy: period)
        if value < 0 { value += period }
        return inset + (value > range ? period - value : value)
    }

    private func clampMove(current: CGFloat, target: CGFloat, dt: TimeInterval, minY: CGFloat, maxY: CGFloat, speedScale: CGFloat = 1.0) -> CGFloat {
        let maxDelta = paddleSpeed * speedScale * CGFloat(dt)
        let delta = (target - current)
        let clampedDelta = max(-maxDelta, min(maxDelta, delta))
        return min(maxY, max(minY, current + clampedDelta))
    }

    private func updateBall(dt: TimeInterval, now: Date) {
        var pos = ballPos
        var vel = ballVelocity

        pos.x += vel.dx * CGFloat(dt)
        pos.y += vel.dy * CGFloat(dt)

        let half = ballSize / 2

        // Top / bottom walls
        if pos.y - half < 0 {
            pos.y = half
            vel.dy = abs(vel.dy)
            feedback.wallBounce()
            playSound(1104)
        } else if pos.y + half > courtSize.height {
            pos.y = courtSize.height - half
            vel.dy = -abs(vel.dy)
            feedback.wallBounce()
            playSound(1104)
        }

        // Endless: left edge is a wall
        if endlessMode, vel.dx < 0, pos.x - half <= 0 {
            pos.x = half
            vel.dx = abs(vel.dx)
            playSound(1104)
        }

        // Left paddle collision
        if !endlessMode, vel.dx < 0,
           pos.x - half <= leftPaddleX + paddleWidth / 2,
           pos.x - half >= leftPaddleX - paddleWidth / 2,
           pos.y >= leftPaddleY - leftPaddleHeight / 2 - half,
           pos.y <= leftPaddleY + leftPaddleHeight / 2 + half {
            pos.x = leftPaddleX + paddleWidth / 2 + half
            vel = bounced(vel: vel, paddleY: leftPaddleY, ballY: pos.y, movingRight: true, paddleHeight: leftPaddleHeight)
            lastHitter = .left
            paddleHit(at: pos, now: now)
        }

        // Right paddle collision
        if vel.dx > 0,
           pos.x + half >= rightPaddleX - paddleWidth / 2,
           pos.x + half <= rightPaddleX + paddleWidth / 2,
           pos.y >= rightPaddleY - rightPaddleHeight / 2 - half,
           pos.y <= rightPaddleY + rightPaddleHeight / 2 + half {
            pos.x = rightPaddleX - paddleWidth / 2 - half
            vel = bounced(vel: vel, paddleY: rightPaddleY, ballY: pos.y, movingRight: false, paddleHeight: rightPaddleHeight)
            if endlessMode { rallyHits += 1 }
            lastHitter = .right
            paddleHit(at: pos, now: now)
        }

        ballPos = pos
        ballVelocity = vel
        if visualEffectsEnabled {
            ballTrail.record(pos)
        }

        // Scoring / Endless miss
        if endlessMode {
            if pos.x > courtSize.width + ballSize {
                handleEndlessGameOver()
            }
            return
        }
        if pos.x < -ballSize {
            rightScore += 1
            handlePointScored(servingToRightNext: false)
        } else if pos.x > courtSize.width + ballSize {
            leftScore += 1
            handlePointScored(servingToRightNext: true)
        }
    }

    private func bounced(vel: CGVector, paddleY: CGFloat, ballY: CGFloat, movingRight: Bool, paddleHeight: CGFloat) -> CGVector {
        let relative = (ballY - paddleY) / (paddleHeight / 2) // -1...1
        let clampedRel = max(-1, min(1, relative))
        let bounceAngle = clampedRel * (.pi / 3) // up to 60 degrees
        let currentSpeed = sqrt(vel.dx * vel.dx + vel.dy * vel.dy)
        let newSpeed = min(maxBallSpeed, currentSpeed * 1.06)
        let dir: CGFloat = movingRight ? 1 : -1
        return CGVector(dx: cos(bounceAngle) * newSpeed * dir, dy: sin(bounceAngle) * newSpeed)
    }

    private func paddleHit(at pos: CGPoint, now: Date) {
        feedback.paddleHit()
        playSound(1103)
        if visualEffectsEnabled {
            particles.spawn(at: pos, now: now)
        }
    }

    private func handleEndlessGameOver() {
        playSound(1025)
        isNewBest = rallyHits > bestHits || elapsedTime > bestTime
        if isNewBest {
            bestHits = max(bestHits, rallyHits)
            bestTime = max(bestTime, elapsedTime)
            UserDefaults.standard.set(bestHits, forKey: "endlessBestHits")
            UserDefaults.standard.set(bestTime, forKey: "endlessBestTime")
        }
        phase = .gameOver
        resetPositions()
    }

    private func handlePointScored(servingToRightNext: Bool) {
        feedback.score()
        playSound(1025) // score sound
        clearPowerUps()
        servingToRight = servingToRightNext
        if leftScore >= Self.winningScore || rightScore >= Self.winningScore {
            winner = leftScore > rightScore ? "PLAYER 1" : (twoPlayerMode ? "PLAYER 2" : "COMPUTER")
            phase = .gameOver
            // In single-player the human is the right paddle, so a left win
            // is the computer's — no success haptic for losing.
            let humanWon = twoPlayerMode || rightScore > leftScore
            if humanWon {
                feedback.matchWin()
            }
            resetPositions()
        } else {
            resetPositions()
            phase = .serving
        }
    }

    private func playSound(_ id: SystemSoundID) {
        feedback.playSound(id)
    }
}
