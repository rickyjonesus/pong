import XCTest
@testable import Pong

final class AIDifficultyTests: XCTestCase {

    func testNormalMatchesPreviousBehaviour() {
        XCTAssertEqual(AIDifficulty.normal.speedScale, 0.86, accuracy: 0.001)
        XCTAssertFalse(AIDifficulty.normal.predictsBall)
    }

    func testDifficultyOrdering() {
        XCTAssertLessThan(AIDifficulty.easy.speedScale, AIDifficulty.normal.speedScale)
        XCTAssertLessThan(AIDifficulty.normal.speedScale, AIDifficulty.hard.speedScale)
        XCTAssertGreaterThan(AIDifficulty.easy.deadZone, AIDifficulty.normal.deadZone)
        XCTAssertGreaterThan(AIDifficulty.normal.deadZone, AIDifficulty.hard.deadZone)
        XCTAssertTrue(AIDifficulty.hard.predictsBall)
        XCTAssertFalse(AIDifficulty.easy.predictsBall)
    }

    func testPersistenceRoundTripAndFallback() {
        let defaults = UserDefaults(suiteName: "AIDifficultyTests")!
        defaults.removePersistentDomain(forName: "AIDifficultyTests")

        XCTAssertEqual(AIDifficulty.load(from: defaults), .normal, "No saved value defaults to Normal")

        AIDifficulty.hard.save(to: defaults)
        XCTAssertEqual(AIDifficulty.load(from: defaults), .hard)

        defaults.set("impossible", forKey: AIDifficulty.storageKey)
        XCTAssertEqual(AIDifficulty.load(from: defaults), .normal, "Unknown saved value falls back to Normal")

        defaults.removePersistentDomain(forName: "AIDifficultyTests")
    }

    func testReflectedYFoldsWallBounces() {
        XCTAssertEqual(GameEngine.reflectedY(50, height: 100), 50, accuracy: 0.001)
        XCTAssertEqual(GameEngine.reflectedY(150, height: 100), 50, accuracy: 0.001)
        XCTAssertEqual(GameEngine.reflectedY(250, height: 100), 50, accuracy: 0.001)
        XCTAssertEqual(GameEngine.reflectedY(-50, height: 100), 50, accuracy: 0.001)
        XCTAssertEqual(GameEngine.reflectedY(100, height: 100), 100, accuracy: 0.001)
        XCTAssertEqual(GameEngine.reflectedY(0, height: 100), 0, accuracy: 0.001)
    }
}
