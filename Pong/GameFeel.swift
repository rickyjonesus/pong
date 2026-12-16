import SwiftUI
import UIKit
import AudioToolbox

/// UserDefaults key for the menu's SOUND & HAPTICS toggle. One switch gates
/// both the system sounds and the haptics, and `@AppStorage` persists it.
enum FeedbackSettings {
    static let key = "soundHapticsEnabled"
}

// MARK: - Ball trail

/// The last few ball positions, oldest first. Capped so the Canvas pass
/// never draws more than `maxPoints` fading circles per frame.
struct BallTrail: Equatable {
    static let maxPoints = 10

    private(set) var points: [CGPoint] = []

    mutating func record(_ point: CGPoint) {
        points.append(point)
        if points.count > Self.maxPoints {
            points.removeFirst(points.count - Self.maxPoints)
        }
    }

    mutating func reset() {
        points.removeAll()
    }

    /// 0 (oldest, faintest) … 1 (newest) for a point at `index`.
    func fade(at index: Int) -> Double {
        guard points.count > 1 else { return 1 }
        return Double(index + 1) / Double(points.count)
    }
}

// MARK: - Hit particles

/// One dot in a paddle-hit burst. Pure value type: position is derived
/// from the clock, so the engines only spawn and prune.
struct HitParticle: Identifiable, Equatable {
    let id: UUID
    let origin: CGPoint
    let velocity: CGVector
    let bornAt: Date

    static let lifetime: TimeInterval = 0.35

    /// 0 at birth … 1 at death; nil once the particle should be gone.
    func progress(at date: Date) -> Double? {
        let age = date.timeIntervalSince(bornAt)
        guard age >= 0, age <= Self.lifetime else { return nil }
        return age / Self.lifetime
    }

    func position(at date: Date) -> CGPoint? {
        guard progress(at: date) != nil else { return nil }
        let age = CGFloat(date.timeIntervalSince(bornAt))
        return CGPoint(x: origin.x + velocity.dx * age,
                       y: origin.y + velocity.dy * age)
    }
}

/// A capped pool of live particles. Bursts are short-lived dots only —
/// no physics beyond straight-line drift.
struct ParticleBurst: Equatable {
    static let particlesPerBurst = 8
    static let maxParticles = 10

    private(set) var particles: [HitParticle] = []

    mutating func spawn(at origin: CGPoint, now: Date) {
        prune(now: now)
        for index in 0..<Self.particlesPerBurst {
            // Deterministic fan: evenly spread angles, alternating speeds.
            // Random angles look no better at 8 dots and make this untestable.
            let angle = (Double(index) / Double(Self.particlesPerBurst)) * 2 * .pi
            let speed: CGFloat = index.isMultiple(of: 2) ? 150 : 90
            particles.append(HitParticle(
                id: UUID(),
                origin: origin,
                velocity: CGVector(dx: cos(angle) * speed, dy: sin(angle) * speed),
                bornAt: now))
        }
        if particles.count > Self.maxParticles {
            particles.removeFirst(particles.count - Self.maxParticles)
        }
    }

    mutating func prune(now: Date) {
        particles.removeAll { $0.progress(at: now) == nil }
    }

    mutating func reset() {
        particles.removeAll()
    }
}

// MARK: - Haptics + sound

/// Distinct touch feedback per event, all gated by the one toggle.
/// Generators are prepared ahead of the hit and re-prepared after firing,
/// since a prepared generator only stays ready for a short window.
final class GameFeedback {
    var enabled = true

    private let light = UIImpactFeedbackGenerator(style: .light)
    private let medium = UIImpactFeedbackGenerator(style: .medium)
    private let notification = UINotificationFeedbackGenerator()
    private lazy var soft: UIImpactFeedbackGenerator? = {
        if #available(iOS 17.0, *) {
            return UIImpactFeedbackGenerator(style: .soft)
        }
        return nil
    }()

    func prepare() {
        guard enabled else { return }
        light.prepare()
        medium.prepare()
        notification.prepare()
        soft?.prepare()
    }

    func paddleHit() {
        guard enabled else { return }
        light.impactOccurred()
        prepare()
    }

    func wallBounce() {
        guard enabled else { return }
        if let soft {
            soft.impactOccurred()
        } else {
            light.impactOccurred(intensity: 0.5)
        }
        prepare()
    }

    func score() {
        guard enabled else { return }
        medium.impactOccurred()
        prepare()
    }

    func matchWin() {
        guard enabled else { return }
        notification.notificationOccurred(.success)
        prepare()
    }

    func playSound(_ id: SystemSoundID) {
        guard enabled else { return }
        AudioServicesPlaySystemSound(id)
    }
}
