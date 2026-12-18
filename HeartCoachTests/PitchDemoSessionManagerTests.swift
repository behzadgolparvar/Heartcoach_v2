import XCTest
import HeartRateCoachCore
@testable import HeartCoach

@MainActor
final class PitchDemoSessionManagerTests: XCTestCase {

    private var voice: MockVoiceFeedbackService!
    private var watch: MockWatchBridge!
    private var health: MockHealthKitService!

    override func setUp() async throws {
        try await super.setUp()
        voice = MockVoiceFeedbackService()
        watch = MockWatchBridge()
        health = MockHealthKitService()
    }

    private func makeManager(age: Int = 35) -> PitchDemoSessionManager {
        PitchDemoSessionManager(age: age, voice: voice, watch: watch, healthKit: health)
    }

    /// Steps the demo clock with a fresh reading each second.
    private func run(_ m: PitchDemoSessionManager, seconds: Int, hr: Int) {
        for _ in 0..<seconds {
            m.ingest(HRReading(value: hr))
            m.tick()
        }
    }

    /// One tick to leave `connecting`, then the full baseline.
    private func runBaseline(_ m: PitchDemoSessionManager, hr: Int) {
        run(m, seconds: 1 + PitchDemoSessionManager.baselineSec, hr: hr)
    }

    // MARK: - Targets

    func test_targets_useMultipliersWhenThereIsRoom() {
        XCTAssertEqual(PitchDemoSessionManager.targets(baseline: 70, stopThreshold: 157), [84, 91, 98])
    }

    func test_targets_compressBelowSafetyStop() {
        // Age 60: stop 136. Uncapped level 3 would be 137.
        XCTAssertEqual(PitchDemoSessionManager.targets(baseline: 98, stopThreshold: 136), [113, 121, 128])
    }

    func test_targets_nilWhenNoRoomToClimb() {
        XCTAssertNil(PitchDemoSessionManager.targets(baseline: 120, stopThreshold: 136))
    }

    func test_targets_neverReachStopForAnyAge() {
        for age in 18...90 {
            let stop = makeManager(age: age).stopThreshold
            for baseline in 40...130 {
                guard let t = PitchDemoSessionManager.targets(baseline: baseline, stopThreshold: stop) else { continue }
                XCTAssertLessThan(t[2], stop, "age \(age), baseline \(baseline)")
                XCTAssertTrue(baseline < t[0] && t[0] < t[1] && t[1] < t[2], "age \(age), baseline \(baseline)")
            }
        }
    }

    // MARK: - Flow

    func test_fullRun_reachesResultsAndStopsWatch() {
        let m = makeManager()
        runBaseline(m, hr: 70)
        XCTAssertEqual(m.phase, .level(1))
        run(m, seconds: PitchDemoSessionManager.levelSec, hr: 85)
        run(m, seconds: PitchDemoSessionManager.levelSec, hr: 92)
        run(m, seconds: PitchDemoSessionManager.levelSec, hr: 100)
        XCTAssertEqual(m.phase, .wrapUp)
        run(m, seconds: PitchDemoSessionManager.wrapUpSec, hr: 90)
        XCTAssertEqual(m.phase, .results)
        XCTAssertEqual(m.levelsReached, [true, true, true])
        XCTAssertEqual(m.peakHR, 100)
        XCTAssertEqual(m.trace.count, PitchDemoSessionManager.totalSec)
        XCTAssertEqual(watch.sentCommands.last, "workoutStopped")
    }

    func test_level_isNotReachedDuringItsIntro() {
        let m = makeManager()
        runBaseline(m, hr: 70)
        run(m, seconds: PitchDemoSessionManager.minReachSec - 1, hr: 100)
        XCTAssertFalse(m.reachedCurrent)
        run(m, seconds: 1, hr: 100)
        XCTAssertTrue(m.reachedCurrent)
    }

    func test_elevatedStart_waitsOnceThenProceeds() {
        let m = makeManager()
        runBaseline(m, hr: 104)
        XCTAssertEqual(m.phase, .settling)
        run(m, seconds: PitchDemoSessionManager.settleSec, hr: 104)
        XCTAssertEqual(m.phase, .baseline)
        run(m, seconds: PitchDemoSessionManager.baselineSec, hr: 104)
        XCTAssertEqual(m.phase, .level(1))
    }

    // MARK: - Safety

    func test_safetyStop_lineIsNotCutOff() {
        let m = makeManager()
        runBaseline(m, hr: 70)
        m.ingest(HRReading(value: m.stopThreshold))
        XCTAssertEqual(m.phase, .safetyStopped)
        XCTAssertEqual(voice.spokenMessages.last?.layer, 1)
        XCTAssertEqual(voice.stopSpeakingCallCount, 0)
        XCTAssertEqual(watch.sentCommands.last, "workoutStopped")
    }

    func test_signalLoss_holdsTheClockAndResumes() {
        let m = makeManager()
        runBaseline(m, hr: 70)
        for _ in 0..<PitchDemoSessionManager.signalLostSec { m.tick() }
        XCTAssertTrue(m.signalLost)
        let held = m.stageRemaining
        for _ in 0..<10 { m.tick() }
        XCTAssertEqual(m.stageRemaining, held)
        run(m, seconds: 1, hr: 80)
        XCTAssertFalse(m.signalLost)
        XCTAssertEqual(m.stageRemaining, held - 1)
    }

    func test_readingAfterStop_isIgnored() {
        let m = makeManager()
        runBaseline(m, hr: 70)
        m.stop()
        let spoken = voice.spokenMessages.count
        m.ingest(HRReading(value: 200))
        XCTAssertNotEqual(m.phase, .safetyStopped)
        XCTAssertEqual(voice.spokenMessages.count, spoken)
    }

    // MARK: - Connection + settings

    func test_slowConnection_offersRetry() {
        let m = makeManager()
        for _ in 0..<PitchDemoSessionManager.slowConnectSec { m.tick() }
        XCTAssertTrue(m.connectionSlow)
        m.retryConnection()
        XCTAssertFalse(m.connectionSlow)
        XCTAssertEqual(health.startWatchWorkoutCallCount, 1)
    }

    func test_stop_restoresMutePreference() {
        voice.isMuted = true
        let m = makeManager()
        m.start()
        XCTAssertFalse(voice.isMuted)
        m.stop()
        XCTAssertTrue(voice.isMuted)
    }
}
