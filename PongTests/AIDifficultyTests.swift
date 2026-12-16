import XCTest
@testable import Pong

final class AIDifficultyTests: XCTestCase {

    func testNormalMatchesPreviousBehaviour() {
        XCTAssertEqual(AIDifficulty.normal.speedScale, 0.86, accuracy: 0.001)
        XCTAssertEqual(AIDifficulty.normal.deadZone, 0, accuracy: 0.001)
        XCTAssertFalse(AIDifficulty.normal.predictsBall)
    }

    func testDifficultyOrdering() {
        XCTAssertLessThan(AIDifficulty.easy.speedScale, AIDifficulty.normal.speedScale)
        XCTAssertLessThan(AIDifficulty.normal.speedScale, AIDifficulty.hard.speedScale)
        XCTAssertGreaterThan(AIDifficulty.easy.deadZone, AIDifficulty.normal.deadZone)
        XCTAssertEqual(AIDifficulty.normal.deadZone, AIDifficulty.hard.deadZone)
        XCTAssertTrue(AIDifficulty.hard.predictsBall)
        XCTAssertFalse(AIDifficulty.easy.predictsBall)
    }

    func testPersistenceRoundTripAndFallback() throws {
        let suiteName = "AIDifficultyTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(AIDifficulty.load(from: defaults), .normal, "No saved value defaults to Normal")

        AIDifficulty.hard.save(to: defaults)
        XCTAssertEqual(AIDifficulty.load(from: defaults), .hard)

        defaults.set("impossible", forKey: AIDifficulty.storageKey)
        XCTAssertEqual(AIDifficulty.load(from: defaults), .normal, "Unknown saved value falls back to Normal")
    }

    func testReflectedYFoldsWallBounces() {
        // Ball centre bounces inside inset...(height - inset): 8...92 here.
        XCTAssertEqual(GameEngine.reflectedY(50, height: 100, inset: 8), 50, accuracy: 0.001)
        XCTAssertEqual(GameEngine.reflectedY(92, height: 100, inset: 8), 92, accuracy: 0.001)
        XCTAssertEqual(GameEngine.reflectedY(8, height: 100, inset: 8), 8, accuracy: 0.001)
        // 20pt past the top wall (92 + 20) lands 20pt back down: 72.
        XCTAssertEqual(GameEngine.reflectedY(112, height: 100, inset: 8), 72, accuracy: 0.001)
        // Symmetric case off the bottom wall.
        XCTAssertEqual(GameEngine.reflectedY(-12, height: 100, inset: 8), 28, accuracy: 0.001)
        // Crossing both walls folds back into the range: 196 -> 28.
        XCTAssertEqual(GameEngine.reflectedY(196, height: 100, inset: 8), 28, accuracy: 0.001)
    }
}
