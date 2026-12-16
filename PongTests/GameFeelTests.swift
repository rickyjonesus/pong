import XCTest
@testable import Pong

final class BallTrailTests: XCTestCase {
    func testTrailCapsAtMaxPointsAndKeepsNewest() {
        var trail = BallTrail()
        for i in 0..<25 {
            trail.record(CGPoint(x: i, y: i))
        }
        XCTAssertEqual(trail.points.count, BallTrail.maxPoints)
        XCTAssertEqual(trail.points.first, CGPoint(x: 15, y: 15))
        XCTAssertEqual(trail.points.last, CGPoint(x: 24, y: 24))
    }

    func testTrailResetEmpties() {
        var trail = BallTrail()
        trail.record(CGPoint(x: 1, y: 2))
        trail.reset()
        XCTAssertTrue(trail.points.isEmpty)
    }

    func testFadeIsMonotonicFromFaintToFull() {
        var trail = BallTrail()
        for i in 0..<4 { trail.record(CGPoint(x: i, y: 0)) }
        let fades = (0..<4).map { trail.fade(at: $0) }
        XCTAssertEqual(fades, fades.sorted())
        XCTAssertEqual(fades.last, 1)
        XCTAssertLessThan(fades.first ?? 1, 1)
    }
}

final class ParticleBurstTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000)

    func testSpawnCreatesOneBurstWithinCap() {
        var burst = ParticleBurst()
        burst.spawn(at: CGPoint(x: 10, y: 10), now: now)
        XCTAssertEqual(burst.particles.count, ParticleBurst.particlesPerBurst)
        XCTAssertLessThanOrEqual(burst.particles.count, ParticleBurst.maxParticles)
    }

    func testRepeatedBurstsNeverExceedCap() {
        var burst = ParticleBurst()
        for _ in 0..<5 {
            burst.spawn(at: .zero, now: now)
        }
        XCTAssertEqual(burst.particles.count, ParticleBurst.maxParticles)
    }

    func testParticlesExpireAfterLifetimeAndPrune() {
        var burst = ParticleBurst()
        burst.spawn(at: .zero, now: now)
        let later = now.addingTimeInterval(HitParticle.lifetime + 0.01)
        XCTAssertNil(burst.particles.first?.progress(at: later))
        burst.prune(now: later)
        XCTAssertTrue(burst.particles.isEmpty)
    }

    func testParticleMovesOutwardWhileAlive() {
        var burst = ParticleBurst()
        burst.spawn(at: CGPoint(x: 100, y: 100), now: now)
        let mid = now.addingTimeInterval(HitParticle.lifetime / 2)
        for particle in burst.particles {
            let position = try? XCTUnwrap(particle.position(at: mid))
            XCTAssertNotNil(position)
            if let position {
                XCTAssertNotEqual(position, particle.origin)
            }
        }
    }

    func testSpawnPrunesExpiredParticlesFirst() {
        var burst = ParticleBurst()
        burst.spawn(at: .zero, now: now)
        let later = now.addingTimeInterval(HitParticle.lifetime + 1)
        burst.spawn(at: .zero, now: later)
        XCTAssertEqual(burst.particles.count, ParticleBurst.particlesPerBurst)
        XCTAssertTrue(burst.particles.allSatisfy { $0.bornAt == later })
    }
}
