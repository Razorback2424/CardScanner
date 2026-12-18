import AVFoundation
import Vision
import XCTest
@testable import TradingCardScanner

/// The latch is the reason automatic collection entry is defensible, so these
/// cases are written as the physical situations they stand for.
@MainActor
final class CardLatchTests: XCTestCase {
    func testRecognitionEligibilityRequiresActiveVisibleUnblockedScanner() {
        var eligibility = ScannerRecognitionEligibility()
        XCTAssertFalse(eligibility.allowsRecognition)

        eligibility.isScannerVisible = true
        XCTAssertTrue(eligibility.allowsRecognition)

        eligibility.isSceneActive = false
        XCTAssertFalse(eligibility.allowsRecognition)
        eligibility.isSceneActive = true

        eligibility.isBlockedByPresentation = true
        XCTAssertFalse(eligibility.allowsRecognition)
        eligibility.isBlockedByPresentation = false

        eligibility.isCameraInterrupted = true
        XCTAssertFalse(eligibility.allowsRecognition)
    }

    func testTrackerFeedsLatestObservationIntoTheNextRequest() {
        let seed = VNDetectedObjectObservation(
            boundingBox: CGRect(x: 0.2, y: 0.2, width: 0.4, height: 0.4)
        )
        let latest = VNDetectedObjectObservation(
            boundingBox: CGRect(x: 0.3, y: 0.25, width: 0.35, height: 0.4)
        )
        let request = VNTrackObjectRequest(detectedObjectObservation: seed)

        XCTAssertEqual(request.inputObservation.boundingBox, seed.boundingBox)
        CardScanner.feedForwardTrackerObservation(latest, into: request)

        XCTAssertEqual(request.inputObservation.boundingBox, latest.boundingBox)
    }

    func testLongStackReleasesEachReplacedTrackingSequenceAndRequest() {
        let scanner = CardScanner()

        for number in 1...100 {
            weak let previousSequence = scanner.trackingSequenceForTesting
            weak let previousRequest = scanner.trackingRequestForTesting
            scanner.beginTrackingPresentationForTesting(subject(pokemon(number)))

            XCTAssertNil(previousSequence, "Sequence retained after card \(number)")
            XCTAssertNil(previousRequest, "Tracker retained after card \(number)")
            XCTAssertNotNil(scanner.trackingSequenceForTesting)
            XCTAssertNotNil(scanner.trackingRequestForTesting)
        }

        weak let finalSequence = scanner.trackingSequenceForTesting
        weak let finalRequest = scanner.trackingRequestForTesting
        scanner.endSession()
        scanner.drainVisionQueueForTesting()

        XCTAssertNil(finalSequence)
        XCTAssertNil(finalRequest)
        XCTAssertNil(scanner.trackingSequenceForTesting)
    }

    func testTrackerLossReleasesResourcesAndDoesNotReseedTheSamePresentation() {
        let scanner = CardScanner()
        let card = subject(pokemon(1))
        scanner.beginTrackingPresentationForTesting(card)
        weak let sequence = scanner.trackingSequenceForTesting
        weak let request = scanner.trackingRequestForTesting

        scanner.invalidateSpatialContinuity()
        scanner.drainVisionQueueForTesting()
        XCTAssertNil(sequence)
        XCTAssertNil(request)

        scanner.beginTrackingPresentationForTesting(card)
        XCTAssertNil(scanner.trackingSequenceForTesting)
        XCTAssertNil(scanner.trackingRequestForTesting)

        scanner.beginTrackingPresentationForTesting(subject(pokemon(2)))
        XCTAssertNotNil(scanner.trackingSequenceForTesting)
        XCTAssertNotNil(scanner.trackingRequestForTesting)
    }

    func testFailedLensSwitchRestoresLastConfirmedLensAndKeepsRecognitionPaused() {
        struct AttachmentFailure: Error {}
        let scanner = CardScanner()
        var attempts: [CameraLens] = []
        scanner.simulateLensAttachmentsForTesting { lens in
            attempts.append(lens)
            if lens == .standard { throw AttachmentFailure() }
        }
        scanner.pauseRecognition()

        scanner.setLens(.standard)
        scanner.drainSessionQueueForTesting()
        scanner.drainVisionQueueForTesting()

        XCTAssertEqual(attempts, [.standard, .macro])
        XCTAssertEqual(scanner.uiState.lens, .macro)
        XCTAssertTrue(scanner.isRecognitionPausedForTesting)
    }

    func testSetLensBeforeConfigurationUpdatesSelectedLens() async {
        let defaults = UserDefaults.standard
        let priorHasMacro = defaults.object(forKey: "camera.hasMacroLens.v2")
        let priorModel = defaults.object(forKey: "camera.probedModelIdentifier.v2")
        defer {
            if let priorHasMacro { defaults.set(priorHasMacro, forKey: "camera.hasMacroLens.v2") }
            else { defaults.removeObject(forKey: "camera.hasMacroLens.v2") }
            if let priorModel { defaults.set(priorModel, forKey: "camera.probedModelIdentifier.v2") }
            else { defaults.removeObject(forKey: "camera.probedModelIdentifier.v2") }
        }

        defaults.set(CameraCapabilities.modelIdentifier, forKey: "camera.probedModelIdentifier.v2")
        defaults.set(true, forKey: "camera.hasMacroLens.v2")
        let macroCapable = CardScanner()
        XCTAssertEqual(macroCapable.uiState.lens, .macro)
        macroCapable.setLens(.standard)
        await settleScanLight(macroCapable)
        XCTAssertEqual(macroCapable.uiState.lens, .standard)

        defaults.set(false, forKey: "camera.hasMacroLens.v2")
        let standardOnly = CardScanner()
        XCTAssertEqual(standardOnly.uiState.lens, .standard)
        standardOnly.setLens(.macro)
        await settleScanLight(standardOnly)
        XCTAssertEqual(standardOnly.uiState.lens, .standard)
    }

    func testCameraLensOrderedForDisplayPutsMacroFirst() {
        XCTAssertEqual(CameraLens.orderedForDisplay([.standard, .macro]), [.macro, .standard])
        XCTAssertEqual(CameraLens.orderedForDisplay([.macro, .standard]), [.macro, .standard])
        XCTAssertEqual(CameraLens.orderedForDisplay([.standard]), [.standard])
    }


    // MARK: - Scan light

    private final class FakeTorch: ScanLightDevice {
        var hasTorch = true
        var isTorchAvailable = true
        var isTorchActive = false
        var torchMode: AVCaptureDevice.TorchMode = .off
        var torchLevel: Float = 0
        var failsToTurnOn = false
        var levelsApplied: [Float?] = []

        func isTorchModeSupported(_ mode: AVCaptureDevice.TorchMode) -> Bool { hasTorch }

        func setScanLight(level: Float?) throws {
            struct TorchFailure: Error {}
            levelsApplied.append(level)
            if let level {
                if failsToTurnOn { throw TorchFailure() }
                torchMode = .on
                torchLevel = level
                isTorchActive = true
            } else {
                torchMode = .off
                torchLevel = 0
                isTorchActive = false
            }
        }
    }

    /// Scanner publications hop to the main queue; this runs after them.
    private func settleScanLight(_ scanner: CardScanner) async {
        scanner.drainSessionQueueForTesting()
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    func testScanLightTurnsOnAtChosenLevelFollowsSliderAndTurnsOff() async {
        let scanner = CardScanner()
        let torch = FakeTorch()
        scanner.simulateScanLightForTesting(device: torch)

        scanner.setScanLight(on: true, level: 0.22)
        await settleScanLight(scanner)
        XCTAssertEqual(scanner.uiState.scanLight, .on)
        XCTAssertEqual(torch.torchLevel, 0.22)

        scanner.setScanLightLevel(0.6)
        await settleScanLight(scanner)
        XCTAssertEqual(torch.torchLevel, 0.6)
        XCTAssertEqual(scanner.scanLightRequestedLevelForTesting, 0.6)

        scanner.setScanLight(on: false, level: 0.6)
        await settleScanLight(scanner)
        XCTAssertEqual(torch.torchMode, .off)
        XCTAssertEqual(scanner.uiState.scanLight, .off)
        XCTAssertNil(scanner.scanLightRequestedLevelForTesting)
    }

    func testScanLightSliderDoesNotTurnTheLightOn() async {
        let scanner = CardScanner()
        let torch = FakeTorch()
        scanner.simulateScanLightForTesting(device: torch)

        scanner.setScanLightLevel(0.8)
        await settleScanLight(scanner)
        XCTAssertEqual(torch.torchMode, .off)
        XCTAssertTrue(torch.levelsApplied.isEmpty)
    }

    func testScanLightLevelIsClampedToTheTorchRange() {
        XCTAssertEqual(ScanLightLevel.clamped(0), ScanLightLevel.range.lowerBound)
        XCTAssertEqual(ScanLightLevel.clamped(4), 1)
        XCTAssertEqual(ScanLightLevel.clamped(.nan), ScanLightLevel.defaultLevel)
        XCTAssertEqual(ScanLightLevel.clamped(0.4), 0.4)
    }

    func testScanLightIsHiddenWithoutATorch() async {
        let scanner = CardScanner()
        let torch = FakeTorch()
        torch.hasTorch = false
        scanner.simulateScanLightForTesting(device: torch)

        scanner.setScanLight(on: true, level: 0.3)
        await settleScanLight(scanner)
        XCTAssertEqual(scanner.uiState.scanLight, .unsupported)
        XCTAssertNil(scanner.scanLightRequestedLevelForTesting)
        XCTAssertTrue(torch.levelsApplied.isEmpty)
    }

    func testScanLightRequestIsDroppedWhileTheCameraIsNotLive() async {
        let scanner = CardScanner()
        let torch = FakeTorch()
        scanner.simulateScanLightForTesting(device: torch, sessionLive: false)

        scanner.setScanLight(on: true, level: 0.3)
        await settleScanLight(scanner)
        XCTAssertEqual(torch.torchMode, .off)
        XCTAssertEqual(scanner.uiState.scanLight, .off)
        XCTAssertNil(scanner.scanLightRequestedLevelForTesting)
    }

    func testFailedScanLightActivationClearsTheRequest() async {
        let scanner = CardScanner()
        let torch = FakeTorch()
        torch.failsToTurnOn = true
        scanner.simulateScanLightForTesting(device: torch)

        scanner.setScanLight(on: true, level: 0.3)
        await settleScanLight(scanner)
        XCTAssertEqual(scanner.uiState.scanLight, .off)
        XCTAssertNil(scanner.scanLightRequestedLevelForTesting)
    }

    func testUnavailableTorchDisablesTheLightAndClearsTheRequest() async {
        let scanner = CardScanner()
        let torch = FakeTorch()
        scanner.simulateScanLightForTesting(device: torch)
        scanner.setScanLight(on: true, level: 0.3)
        await settleScanLight(scanner)

        // Heat shuts the LED off underneath Scan.
        torch.isTorchAvailable = false
        torch.isTorchActive = false
        torch.torchMode = .off
        scanner.receiveScanLightHardwareChangeForTesting()
        await settleScanLight(scanner)
        XCTAssertEqual(scanner.uiState.scanLight, .unavailable)
        XCTAssertNil(scanner.scanLightRequestedLevelForTesting)

        // Coming back available does not relight without a tap.
        torch.isTorchAvailable = true
        scanner.receiveScanLightHardwareChangeForTesting()
        await settleScanLight(scanner)
        XCTAssertEqual(scanner.uiState.scanLight, .off)
        XCTAssertEqual(torch.torchMode, .off)
    }

    func testUnexpectedTorchShutoffClearsTheRequest() async {
        let scanner = CardScanner()
        let torch = FakeTorch()
        scanner.simulateScanLightForTesting(device: torch)
        scanner.setScanLight(on: true, level: 0.3)
        await settleScanLight(scanner)

        torch.isTorchActive = false
        scanner.receiveScanLightHardwareChangeForTesting()
        await settleScanLight(scanner)
        XCTAssertNil(scanner.scanLightRequestedLevelForTesting)
        XCTAssertEqual(torch.torchMode, .off)
        XCTAssertEqual(scanner.uiState.scanLight, .off)
    }

    func testLifecycleExitsTurnTheScanLightOff() async {
        let scanner = CardScanner()
        let torch = FakeTorch()
        scanner.simulateScanLightForTesting(device: torch)

        scanner.setScanLight(on: true, level: 0.3)
        scanner.turnOffScanLight()
        await settleScanLight(scanner)
        XCTAssertEqual(torch.torchMode, .off)
        XCTAssertEqual(scanner.uiState.scanLight, .off)

        scanner.setScanLight(on: true, level: 0.3)
        await settleScanLight(scanner)
        XCTAssertEqual(torch.torchMode, .on)
        scanner.stopCaptureForTesting()
        await settleScanLight(scanner)
        XCTAssertEqual(torch.torchMode, .off)
        XCTAssertNil(scanner.scanLightRequestedLevelForTesting)
        XCTAssertFalse(scanner.wantsRunningForTesting)
    }

    func testScanLightSurvivesAnEligibleLensSwitch() async {
        let scanner = CardScanner()
        let torch = FakeTorch()
        scanner.simulateLensAttachmentsForTesting()
        scanner.simulateScanLightForTesting(device: torch)
        scanner.setScanLight(on: true, level: 0.3)
        await settleScanLight(scanner)

        scanner.setLens(.standard)
        await settleScanLight(scanner)
        // Off before detaching the outgoing input, then back on at the same level.
        XCTAssertEqual(torch.levelsApplied, [0.3, nil, 0.3])
        XCTAssertEqual(scanner.uiState.scanLight, .on)
        XCTAssertEqual(scanner.uiState.lens, .standard)
    }

    func testFailedLensSwitchClearsTheScanLight() async {
        struct AttachmentFailure: Error {}
        let scanner = CardScanner()
        let torch = FakeTorch()
        scanner.simulateLensAttachmentsForTesting { lens in
            if lens == .standard { throw AttachmentFailure() }
        }
        scanner.simulateScanLightForTesting(device: torch)
        scanner.setScanLight(on: true, level: 0.3)
        await settleScanLight(scanner)

        scanner.setLens(.standard)
        await settleScanLight(scanner)
        XCTAssertEqual(torch.torchMode, .off)
        XCTAssertNil(scanner.scanLightRequestedLevelForTesting)
        XCTAssertEqual(scanner.uiState.scanLight, .off)
    }

    func testRepeatedVisionFailuresRebuildOnceWithoutForgettingConsumedCard() async {
        let scanner = CardScanner()
        let card = subject(pokemon(1))
        scanner.receiveFooterOutcomeForTesting(.identified(card), at: 0)
        scanner.receiveFooterOutcomeForTesting(.identified(card), at: 0.25)
        weak let originalRequest = scanner.footerRequestForTesting
        let error = NSError(domain: "VisionTest", code: 1)

        for _ in 0..<2 { scanner.receiveVisionFrameResultForTesting(error: error) }
        XCTAssertNotNil(originalRequest)
        XCTAssertNil(scanner.cameraIssue)
        scanner.receiveVisionFrameResultForTesting(error: error)
        XCTAssertNil(originalRequest)
        weak let rebuiltRequest = scanner.footerRequestForTesting

        for _ in 0..<100 { scanner.receiveVisionFrameResultForTesting(error: error) }
        await flushCameraCallbacks(scanner)
        XCTAssertNotNil(rebuiltRequest, "A continuous failure must not endlessly allocate new requests")
        XCTAssertEqual(scanner.cameraIssue, .recognitionFailed)
        XCTAssertEqual(scanner.latchedSubjectForTesting, card)

        scanner.receiveVisionFrameResultForTesting()
        await flushCameraCallbacks(scanner)
        XCTAssertNil(scanner.cameraIssue)
        XCTAssertEqual(scanner.latchedSubjectForTesting, card)
    }

    func testVisionFailureDiscardsPartialConfirmationWithoutReleasingConsumedCard() {
        let scanner = CardScanner()
        let consumed = subject(pokemon(1))
        let partial = subject(pokemon(2))
        scanner.receiveFooterOutcomeForTesting(.identified(consumed), at: 0)
        scanner.receiveFooterOutcomeForTesting(.identified(consumed), at: 0.25)
        XCTAssertNil(scanner.observeConfirmationSubjectForTesting(partial))

        for _ in 0..<8 {
            scanner.receiveVisionFrameResultForTesting(error: NSError(domain: "VisionTest", code: 1))
        }

        XCTAssertEqual(scanner.latchedSubjectForTesting, consumed)
        XCTAssertNil(scanner.observeConfirmationSubjectForTesting(partial))
        scanner.receiveFooterOutcomeForTesting(.identified(consumed), at: 10)
        XCTAssertEqual(scanner.latchedSubjectForTesting, consumed)
    }

    func testVisionFailureRecoveryPreservesSlabModeAndSessionEndClearsFailure() async {
        let scanner = CardScanner()
        scanner.setSubjectMode(.slab)
        scanner.drainVisionQueueForTesting()
        let roi = scanner.footerRegionOfInterestForTesting
        let words = scanner.footerRequestForTesting.customWords
        for _ in 0..<6 {
            scanner.receiveVisionFrameResultForTesting(error: NSError(domain: "VisionTest", code: 1))
        }
        await flushCameraCallbacks(scanner)
        XCTAssertEqual(scanner.cameraIssue, .recognitionFailed)
        XCTAssertEqual(scanner.footerRegionOfInterestForTesting, roi)
        XCTAssertEqual(scanner.footerRequestForTesting.customWords, words)
        XCTAssertEqual(scanner.subjectModeForTesting, .slab)

        weak let previousRequest = scanner.footerRequestForTesting
        scanner.endSession()
        await flushCameraCallbacks(scanner)
        XCTAssertNil(previousRequest)
        XCTAssertNil(scanner.cameraIssue)
    }

    func testVisionRecoveryCannotClearAnIndependentCameraFailure() {
        let state = CardScannerUIState()
        state.setCameraIssue(.configurationFailed)
        state.setRecognitionFailed(true)
        state.setRecognitionFailed(false)
        XCTAssertEqual(state.cameraIssue, .configurationFailed)
        state.setRecognitionFailed(true)
        state.setCameraIssue(nil)
        XCTAssertEqual(state.cameraIssue, .recognitionFailed)
    }

    func testMultitaskingInterruptionShowsRecoveryAndClearsWhenEnded() async {
        let scanner = CardScanner()
        var events: [String] = []
        scanner.onCameraInterruption = { events.append("interrupted") }
        scanner.onCameraInterruptionEnded = { events.append("recovered") }
        NotificationCenter.default.post(
            name: AVCaptureSession.wasInterruptedNotification, object: scanner.session,
            userInfo: [AVCaptureSessionInterruptionReasonKey: NSNumber(value:
                AVCaptureSession.InterruptionReason.videoDeviceNotAvailableWithMultipleForegroundApps.rawValue)]
        )
        await flushCameraCallbacks(scanner)
        XCTAssertEqual(scanner.cameraIssue, .multitaskingUnavailable)
        XCTAssertEqual(events, ["interrupted"])

        NotificationCenter.default.post(name: AVCaptureSession.interruptionEndedNotification, object: scanner.session)
        await flushCameraCallbacks(scanner)
        XCTAssertNil(scanner.cameraIssue)
        XCTAssertEqual(events, ["interrupted", "recovered"])
    }

    func testInterruptionEndPreservesIndependentCameraFailure() async {
        let scanner = CardScanner()
        scanner.uiState.setCameraIssue(.configurationFailed)
        NotificationCenter.default.post(name: AVCaptureSession.interruptionEndedNotification, object: scanner.session)
        await flushCameraCallbacks(scanner)
        XCTAssertEqual(scanner.cameraIssue, .configurationFailed)
    }

    func testBackgroundInterruptionDoesNotShowAFaultOrInterruptRecognition() async {
        let scanner = CardScanner()
        var interruptions = 0
        scanner.onCameraInterruption = { interruptions += 1 }
        NotificationCenter.default.post(
            name: AVCaptureSession.wasInterruptedNotification, object: scanner.session,
            userInfo: [AVCaptureSessionInterruptionReasonKey: NSNumber(value:
                AVCaptureSession.InterruptionReason.videoDeviceNotAvailableInBackground.rawValue)]
        )
        await flushCameraCallbacks(scanner)
        XCTAssertNil(scanner.cameraIssue)
        XCTAssertEqual(interruptions, 0)
    }

    func testMediaServicesResetRestartsOnlyAnActiveCameraAndResumesAfterRecovery() async {
        for wantsRunning in [false, true] {
            let scanner = CardScanner()
            var restarts = 0
            var events: [String] = []
            scanner.prepareRuntimeRecoveryForTesting(wantsRunning: wantsRunning) {
                restarts += 1
                return true
            }
            scanner.onCameraInterruption = { events.append("interrupted") }
            scanner.onCameraInterruptionEnded = { events.append("recovered") }
            NotificationCenter.default.post(
                name: AVCaptureSession.runtimeErrorNotification, object: scanner.session,
                userInfo: [AVCaptureSessionErrorKey: NSError(
                    domain: AVFoundationErrorDomain,
                    code: AVError.Code.mediaServicesWereReset.rawValue
                )]
            )
            await flushCameraCallbacks(scanner)
            XCTAssertEqual(restarts, wantsRunning ? 1 : 0)
            XCTAssertEqual(events, wantsRunning ? ["interrupted", "recovered"] : [])
            XCTAssertNil(scanner.cameraIssue)
        }
    }

    func testUnrecoverableCameraErrorsStayVisibleWithoutPretendingToResume() async {
        for code in [AVError.Code.mediaServicesWereReset, .unknown] {
            let scanner = CardScanner()
            var restarts = 0
            var events: [String] = []
            scanner.prepareRuntimeRecoveryForTesting(wantsRunning: true) {
                restarts += 1
                return false
            }
            scanner.onCameraInterruption = { events.append("interrupted") }
            scanner.onCameraInterruptionEnded = { events.append("recovered") }
            NotificationCenter.default.post(
                name: AVCaptureSession.runtimeErrorNotification, object: scanner.session,
                userInfo: [AVCaptureSessionErrorKey: NSError(domain: AVFoundationErrorDomain, code: code.rawValue)]
            )
            await flushCameraCallbacks(scanner)
            XCTAssertEqual(restarts, code == .mediaServicesWereReset ? 1 : 0)
            XCTAssertEqual(events, ["interrupted"])
            XCTAssertEqual(scanner.cameraIssue, .configurationFailed)
        }
    }

    func testRepeatedMediaServicesResetDoesNotCreateARestartLoop() async {
        let scanner = CardScanner()
        var restarts = 0
        scanner.prepareRuntimeRecoveryForTesting(wantsRunning: true) {
            restarts += 1
            return true
        }
        for _ in 0..<3 {
            NotificationCenter.default.post(
                name: AVCaptureSession.runtimeErrorNotification, object: scanner.session,
                userInfo: [AVCaptureSessionErrorKey: NSError(
                    domain: AVFoundationErrorDomain, code: AVError.Code.mediaServicesWereReset.rawValue
                )]
            )
            await flushCameraCallbacks(scanner)
        }
        XCTAssertEqual(restarts, 1)
        XCTAssertEqual(scanner.cameraIssue, .configurationFailed)
    }

    func testHealthyLongStackRearmsRecoveryForALaterCameraReset() async {
        let scanner = CardScanner()
        var restarts = 0
        var recoveries = 0
        scanner.prepareRuntimeRecoveryForTesting(wantsRunning: true) {
            restarts += 1
            return true
        }
        scanner.onCameraInterruptionEnded = { recoveries += 1 }
        func resetCamera() {
            NotificationCenter.default.post(
                name: AVCaptureSession.runtimeErrorNotification, object: scanner.session,
                userInfo: [AVCaptureSessionErrorKey: NSError(
                    domain: AVFoundationErrorDomain, code: AVError.Code.mediaServicesWereReset.rawValue
                )]
            )
        }
        resetCamera()
        await flushCameraCallbacks(scanner)
        for number in 1...120 {
            let card = subject(pokemon(number))
            let now = Double(number) * 3
            scanner.receiveFooterOutcomeForTesting(.identified(card), at: now)
            scanner.receiveFooterOutcomeForTesting(.identified(card), at: now + 0.25)
            scanner.receiveVisionFrameResultForTesting()
            await flushCameraCallbacks(scanner)
            XCTAssertEqual(scanner.latchedSubjectForTesting, card, "Card \(number) stopped recognizing")
            if number == 91 {
                resetCamera()
                await flushCameraCallbacks(scanner)
                XCTAssertEqual(restarts, 2, "A recovered earlier reset must not disable recovery for the rest of the stack")
                XCTAssertNil(scanner.cameraIssue)
            }
        }
        XCTAssertEqual(recoveries, 2)
    }

    func testAFrameStartedBeforeTheResetCannotRearmItsRestartBudget() async {
        let scanner = CardScanner()
        var restarts = 0
        scanner.prepareRuntimeRecoveryForTesting(wantsRunning: true) {
            restarts += 1
            return true
        }
        func resetCamera() {
            NotificationCenter.default.post(
                name: AVCaptureSession.runtimeErrorNotification, object: scanner.session,
                userInfo: [AVCaptureSessionErrorKey: NSError(
                    domain: AVFoundationErrorDomain, code: AVError.Code.mediaServicesWereReset.rawValue
                )]
            )
        }
        resetCamera()
        await flushCameraCallbacks(scanner)
        scanner.receiveVisionFrameResultForTesting(at: 0)
        await flushCameraCallbacks(scanner)
        resetCamera()
        await flushCameraCallbacks(scanner)
        XCTAssertEqual(restarts, 1)
        XCTAssertEqual(scanner.cameraIssue, .configurationFailed)
    }

    private func flushCameraCallbacks(_ scanner: CardScanner) async {
        scanner.drainSessionQueueForTesting()
        scanner.drainVisionQueueForTesting()
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    private func pokemon(_ number: Int, code: String = "OBF") -> ScanIdentifier {
        let definition = SetCodeMap.definitions[code]!
        return .pokemon(
            setCode: code,
            cardNumber: String(format: "%03d", number),
            printedTotal: definition.officialCount,
            setDefinition: definition
        )
    }

    private func subject(_ identifier: ScanIdentifier) -> ScanSubject {
        ScanSubject(identifier: identifier)
    }

    private func armPostCommitLabelWatch(_ scanner: CardScanner) {
        guard let encounterID = scanner.latchEncounterIDForTesting else {
            XCTFail("the confirmed raw encounter should have a latch encounter id")
            return
        }
        scanner.armPostCommitLabelWatch(encounterID: encounterID)
        scanner.drainVisionQueueForTesting()
    }

    private func slabEvidence(
        grade: CardGrade = CardGrade(value: "10", label: "Gem Mint"),
        certificate: String? = nil,
        text: [String] = ["CHARIZARD"]
    ) -> GradedSlabEvidence {
        GradedSlabEvidence(
            company: .psa,
            grade: grade,
            certificationNumber: certificate,
            labelCardText: text
        )
    }

    /// A card left sitting in the band is read over and over. It must go in once.
    func testContinuouslyVisibleCardIsConsumedOnlyOnce() {
        var latch = CardLatch()
        let card = pokemon(223)
        latch.engage(on: subject(card), at: 0)

        for pass in 1...40 {
            XCTAssertEqual(latch.observeSubject(subject(card), at: Double(pass) * 0.25), .holdingLatch)
        }
        XCTAssertEqual(latch.latched, subject(card))
    }

    func testForgetReleasesOnlyItsKeyAndRetainsOtherDuplicateProtection() {
        var latch = CardLatch()
        let first = subject(pokemon(223))
        let second = subject(pokemon(204, code: "PAL"))
        latch.engage(on: first, at: 0)
        latch.engage(on: second, at: 1)

        latch.forget(first.suppressionKey)

        XCTAssertEqual(latch.latched, second)
        XCTAssertTrue(latch.admits(first))
        XCTAssertFalse(latch.admits(second))

        latch.forget(second.suppressionKey)
        XCTAssertNil(latch.latched)
        XCTAssertTrue(latch.admits(second))
    }

    func testCertificateRefinementRekeysTheHeldSlabBeforeASecondCopyArrives() {
        var latch = CardLatch()
        let identifier = pokemon(223)
        let certless = ScanSubject(identifier: identifier, slab: slabEvidence())
        let certified = ScanSubject(identifier: identifier, slab: slabEvidence(certificate: "12345678"))
        let secondCopy = ScanSubject(identifier: identifier, slab: slabEvidence(certificate: "87654321"))
        latch.engage(on: certless, at: 0)

        XCTAssertTrue(latch.refineLatchedSlab(to: certified))
        XCTAssertEqual(latch.latched, certified)
        XCTAssertEqual(
            latch.observeSubject(secondCopy, at: 0.25),
            .forwardSubject(secondCopy),
            "a new certificate must reach the normal confirmation window"
        )
        XCTAssertEqual(latch.replaceHeldCertifiedSlab(with: secondCopy), certified)
        XCTAssertTrue(latch.admits(secondCopy))
    }

    func testLatchReleasesOnceTheIdentifierStopsBeingRead() {
        var latch = CardLatch(releaseAfterAbsences: 4)
        latch.engage(on: subject(pokemon(223)), at: 0)

        for pass in 1...3 {
            XCTAssertEqual(latch.observeSubject(nil, at: Double(pass) * 0.25), .forwardSubject(nil))
            XCTAssertNotNil(latch.latched)
        }

        XCTAssertEqual(latch.observeSubject(nil, at: 1.0), .forwardSubject(nil))
        XCTAssertNil(latch.latched)
    }

    /// Different cards in a row must stay fast: no blank frame required between them.
    func testDifferentCardIsForwardedAndAdmittedImmediately() {
        var latch = CardLatch()
        let first = pokemon(223)
        let second = pokemon(204, code: "PAL")
        latch.engage(on: subject(first), at: 0)

        XCTAssertEqual(latch.observeSubject(subject(second), at: 0.25), .forwardSubject(subject(second)))
        XCTAssertTrue(latch.admits(subject(second)))
    }

    /// One garbage reading must not unlock the card that is still sitting there.
    func testSingleStrayReadingDoesNotReleaseTheLatch() {
        var latch = CardLatch(releaseAfterAbsences: 4)
        let card = pokemon(223)
        latch.engage(on: subject(card), at: 0)

        _ = latch.observeSubject(subject(pokemon(204, code: "PAL")), at: 0.25)
        XCTAssertEqual(latch.latched, subject(card))
        XCTAssertEqual(latch.observeSubject(subject(card), at: 0.5), .holdingLatch)
    }

    /// A focus wobble can produce several different valid-looking OCR parses
    /// without the physical card leaving. Those mismatches must not age out the
    /// latch or allow the original card to be counted again.
    func testValidOCRMismatchesDoNotCountAsCardAbsence() {
        var latch = CardLatch(releaseAfterAbsences: 4, minimumAbsenceBeforeRelatch: 2.0)
        let card = pokemon(223)
        let blurRead = pokemon(204, code: "PAL")
        latch.engage(on: subject(card), at: 0)

        for pass in 1...8 {
            _ = latch.observeSubject(subject(blurRead), at: Double(pass) * 0.25)
        }

        XCTAssertEqual(latch.latched, subject(card))
        XCTAssertFalse(latch.admits(subject(card)))
        XCTAssertEqual(latch.observeSubject(subject(card), at: 2.25), .holdingLatch)
    }

    /// OCR losing the card to glare is not the card leaving. Even after the latch
    /// times out, an identical reading that never really went away is refused.
    func testGlareGapCannotProduceADuplicate() {
        var latch = CardLatch(releaseAfterAbsences: 4, minimumAbsenceBeforeRelatch: 2.0)
        let card = pokemon(223)
        latch.engage(on: subject(card), at: 0)

        for pass in 1...4 {
            _ = latch.observeSubject(nil, at: Double(pass) * 0.25)
        }
        XCTAssertNil(latch.latched, "the absence budget really did run out")

        // The card is read continuously from here on, as it would be in a real
        // session at four passes a second.
        for pass in stride(from: 1.25, through: 6.0, by: 0.25) {
            _ = latch.observeSubject(subject(card), at: pass)
            XCTAssertFalse(latch.admits(subject(card)), "no duplicate while the card is still being read")
        }
    }

    func testShortOCRAbsenceDoesNotReadmitConsumedCard() {
        var latch = CardLatch(releaseAfterAbsences: 4, minimumAbsenceBeforeRelatch: 2.0)
        let card = pokemon(223)
        latch.engage(on: subject(card), at: 0)

        for pass in 1...6 {
            _ = latch.observeSubject(nil, at: Double(pass) * 0.25)
        }
        XCTAssertNil(latch.latched)

        _ = latch.observeSubject(subject(card), at: 1.75)
        XCTAssertFalse(latch.admits(subject(card)))
    }

    func testPausedRecognitionDoesNotAgeConsumedPrinting() {
        var latch = CardLatch(presumedGoneAfter: 6.0)
        let card = pokemon(223)
        latch.engage(on: subject(card), at: 0)

        // No observation reaches the latch while a presentation sheet owns the
        // camera. The explicit clock shift is what the real scanner performs
        // on resume; without it this first blurry/empty frame would make the
        // stationary card look as though it had been gone for 30 seconds.
        latch.advanceObservedClock(by: 30)
        _ = latch.observeSubject(nil, cardPresent: false, at: 30.25)
        _ = latch.observeSubject(subject(card), cardPresent: true, at: 30.50)

        XCTAssertFalse(latch.admits(subject(card)))
    }

    func testUnpausedResumeDoesNotDiscardPartiallyAccumulatedConfirmationWindow() {
        let scanner = CardScanner()
        let expected = subject(pokemon(223))

        scanner.receiveFooterOutcomeForTesting(.identified(expected), at: 0.25)

        // The automatic commit path may call resume even though recognition
        // was never paused. Flush that resume ahead of the next test frame by
        // queueing a pause after it and waiting for the pause to be visible.
        scanner.resumeRecognition(at: 1.0)
        scanner.pauseRecognition(at: 1.1)
        let deadline = Date().addingTimeInterval(1)
        while !scanner.isRecognitionPausedForTesting && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertTrue(scanner.isRecognitionPausedForTesting)

        scanner.receiveFooterOutcomeForTesting(.identified(expected), at: 0.5)

        XCTAssertEqual(
            scanner.latchedSubjectForTesting,
            expected,
            "a resume without a preceding pause must not erase the first matching reading"
        )
    }

    private func historical(_ localID: String, titles: [String]) -> ScanIdentifier {
        .pokemonHistorical(
            PokemonHistoricalScanEvidence(
                number: PokemonPrintedNumberEvidence(
                    localID: localID,
                    denominator: 102,
                    scheme: .officialSet
                ),
                titleCandidates: titles
            )
        )
    }

    /// The reported bug, as a sequence of readings.
    ///
    /// A card is added, then lifted. On the way out a blurred frame reads a
    /// neighbouring collector number twice, which confirms — and the scanner
    /// engages on it before anything has tried to resolve it. The card being
    /// lifted is still in the band, and must not go in a second time because
    /// something else briefly appeared to be there.
    func testAStrayConfirmationDoesNotReadmitTheCardStillInTheBand() {
        var latch = CardLatch()
        let card = pokemon(40)
        let blurredNeighbour = pokemon(46)
        latch.engage(on: subject(card), at: 0)

        latch.engage(on: subject(blurredNeighbour), at: 0.5)

        _ = latch.observeSubject(subject(card), at: 0.75)
        XCTAssertFalse(
            latch.admits(subject(card)),
            "the card that was just added has not left the band"
        )
    }

    /// The same defect without any misreading at all.
    ///
    /// A historical identifier carries every title observation, so one physical
    /// card produces a new identifier as soon as OCR picks up one more line of
    /// its name. That is a different `ScanIdentifier` for the same piece of
    /// cardboard, and it must not be treated as a different card arriving.
    func testATitleReadingDriftingDoesNotReadmitTheSamePhysicalCard() {
        var latch = CardLatch()
        let firstReading = historical("004", titles: ["CHARIZARD"])
        let driftedReading = historical("004", titles: ["CHARIZARD", "STAGE 2"])
        latch.engage(on: subject(firstReading), at: 0)

        latch.engage(on: subject(driftedReading), at: 0.5)

        _ = latch.observeSubject(subject(firstReading), at: 0.75)
        XCTAssertFalse(
            latch.admits(subject(firstReading)),
            "one card whose name read differently for a frame is still one card"
        )
    }

    /// The fix must not swallow real cards. Two different printings in a row,
    /// each leaving before the next arrives, both go in.
    func testTwoDifferentCardsInSuccessionAreBothAdmitted() {
        var latch = CardLatch(releaseAfterAbsences: 2, minimumAbsenceBeforeRelatch: 0.5)
        let first = pokemon(40)
        let second = pokemon(46)
        latch.engage(on: subject(first), at: 0)

        for pass in stride(from: 0.25, through: 1.5, by: 0.25) {
            _ = latch.observeSubject(nil, at: pass)
        }

        _ = latch.observeSubject(subject(second), at: 1.75)
        XCTAssertTrue(latch.admits(subject(second)), "a different card must not be blocked")
    }

    /// The reported workflow, exactly: the phone is stationary over the table and
    /// the card is picked up and moved aside.
    ///
    /// The card is right in front of the lens for the whole lift, so there is
    /// always text in the band — it is just tilting and blurring, and parses as
    /// nothing for a second or two before coming back into focus on its way out.
    /// It never left, so it must not go in again.
    func testACardBeingLiftedOutOfTheBandIsNotReadmitted() {
        var latch = CardLatch()
        let card = pokemon(40)
        latch.engage(on: subject(card), at: 0)

        for pass in stride(from: 0.25, through: 2.5, by: 0.25) {
            _ = latch.observeSubject(nil, cardPresent: true, at: pass)
        }

        _ = latch.observeSubject(subject(card), cardPresent: true, at: 2.75)
        XCTAssertFalse(
            latch.admits(subject(card)),
            "unreadable is not gone — the band was occupied the whole time"
        )
    }

    /// The same lift, but the blur parses as a neighbouring number for a frame or
    /// two on the way out. Still one card, still never left.
    func testAMisreadDuringTheLiftDoesNotReadmitTheCard() {
        var latch = CardLatch()
        let card = pokemon(40)
        latch.engage(on: subject(card), at: 0)

        for pass in stride(from: 0.25, through: 1.5, by: 0.25) {
            _ = latch.observeSubject(nil, cardPresent: true, at: pass)
        }
        _ = latch.observeSubject(subject(pokemon(46)), cardPresent: true, at: 1.75)
        _ = latch.observeSubject(subject(pokemon(46)), cardPresent: true, at: 2.0)

        _ = latch.observeSubject(subject(card), cardPresent: true, at: 2.25)
        XCTAssertFalse(latch.admits(subject(card)))
    }

    /// The distinction the fix rests on: an empty band still means the card left.
    func testAnEmptyBandStillMeansTheCardLeft() {
        var latch = CardLatch()
        let card = pokemon(40)
        latch.engage(on: subject(card), at: 0)

        for pass in stride(from: 0.25, through: 2.5, by: 0.25) {
            _ = latch.observeSubject(nil, cardPresent: false, at: pass)
        }

        _ = latch.observeSubject(subject(card), cardPresent: true, at: 2.75)
        XCTAssertTrue(latch.admits(subject(card)), "nothing was in the band for two seconds")
    }

    /// Nothing may be suppressed forever. A band that is never empty — because
    /// other cards keep passing through it — must still let a printing back in
    /// eventually, or a second copy later in a long run would be refused.
    func testAPrintingIsPresumedGoneOnceItHasNotBeenReadForALongTime() {
        var latch = CardLatch(presumedGoneAfter: 6.0)
        let card = pokemon(40)
        latch.engage(on: subject(card), at: 0)

        for pass in stride(from: 0.25, through: 6.5, by: 0.25) {
            _ = latch.observeSubject(subject(pokemon(46)), cardPresent: true, at: pass)
        }

        _ = latch.observeSubject(subject(card), cardPresent: true, at: 6.75)
        XCTAssertTrue(latch.admits(subject(card)))
    }

    /// A genuine second copy: the first one leaves, then an identical card lands.
    func testSecondPhysicalCopyIsAdmittedAfterTheFirstLeaves() {
        var latch = CardLatch(releaseAfterAbsences: 2, minimumAbsenceBeforeRelatch: 2.0)
        let card = pokemon(223)
        latch.engage(on: subject(card), at: 0)

        for pass in stride(from: 0.25, through: 2.0, by: 0.25) {
            _ = latch.observeSubject(nil, at: pass)
        }

        _ = latch.observeSubject(subject(card), at: 2.25)
        XCTAssertTrue(latch.admits(subject(card)))
    }

    /// Undo and dismissing a question both keep the memory: the card is still in
    /// the band, and re-adding it instantly would undo the undo.
    func testPlainReleaseKeepsRefusingTheCardStillInView() {
        var latch = CardLatch()
        let card = pokemon(223)
        latch.engage(on: subject(card), at: 0)
        latch.release()

        XCTAssertNil(latch.latched)
        XCTAssertFalse(latch.admits(subject(card)))
    }

    /// A dropped network request wrote nothing, so it must cost a re-read at most.
    func testReleaseAndForgetAdmitsTheVeryNextConfirmation() {
        var latch = CardLatch()
        let card = pokemon(223)
        latch.engage(on: subject(card), at: 0)
        latch.releaseAndForget()

        XCTAssertEqual(latch.observeSubject(subject(card), at: 0.25), .forwardSubject(subject(card)))
        XCTAssertTrue(latch.admits(subject(card)))
    }

    func testArmedRecheckBecomesAdmissibleOnlyAfterItsDelay() {
        var latch = CardLatch()
        let card = pokemon(223)
        latch.engage(on: subject(card), at: 0)
        latch.armRecheck(for: subject(card), at: 0.5, after: 1.25)

        XCTAssertEqual(latch.observeSubject(subject(card), at: 1.749), .holdingLatch)
        XCTAssertFalse(latch.admits(subject(card)))

        XCTAssertEqual(latch.observeSubject(subject(card), at: 1.75), .forwardSubject(subject(card)))
        XCTAssertNil(latch.latched)
        XCTAssertTrue(latch.admits(subject(card)))
    }

    func testArmedRecheckExpiresForAStationaryCardBeforeItsMatchingReadContinues() {
        var latch = CardLatch()
        let card = pokemon(223)
        latch.engage(on: subject(card), at: 0)
        latch.armRecheck(for: subject(card), at: 0, after: 1.25)

        for time in stride(from: 0.25, through: 1.0, by: 0.25) {
            XCTAssertEqual(latch.observeSubject(subject(card), at: time), .holdingLatch)
            XCTAssertFalse(latch.admits(subject(card)))
        }

        // A matching reading used to take the `continue` above, refresh
        // `lastSeenAt`, and keep the price-check latch engaged forever.
        XCTAssertEqual(latch.observeSubject(subject(card), at: 1.25), .forwardSubject(subject(card)))
        XCTAssertTrue(latch.admits(subject(card)))
    }

    func testArmingOneRecheckDoesNotForgetOtherConsumedPrintings() {
        var latch = CardLatch()
        let first = pokemon(223)
        let second = pokemon(204, code: "PAL")
        latch.engage(on: subject(first), at: 0)
        latch.engage(on: subject(second), at: 0.25)
        latch.armRecheck(for: subject(first), at: 0.5, after: 1.25)

        XCTAssertEqual(latch.observeSubject(subject(first), at: 1.75), .forwardSubject(subject(first)))
        XCTAssertTrue(latch.admits(subject(first)))
        XCTAssertFalse(latch.admits(subject(second)), "arming one Price Check re-read must keep other duplicate protection")
    }

    func testHeldMatchCountTracksHowLongTheSameCardHasBeenSittingThere() {
        var latch = CardLatch()
        let card = pokemon(223)
        latch.engage(on: subject(card), at: 0)

        for pass in 1...5 {
            _ = latch.observeSubject(subject(card), at: Double(pass) * 0.25)
        }
        XCTAssertEqual(latch.heldMatchCount, 5)

        latch.engage(on: subject(card), at: 2)
        XCTAssertEqual(latch.heldMatchCount, 0)
    }

    func testTrackingAndOCRCadencesAreIndependent() {
        var scheduler = ScanCadenceScheduler()

        XCTAssertTrue(scheduler.shouldRun(.tracking, at: 0))
        XCTAssertTrue(scheduler.shouldRun(.ocr, at: 0))
        XCTAssertFalse(scheduler.shouldRun(.tracking, at: 0.05))
        XCTAssertFalse(scheduler.shouldRun(.ocr, at: 0.05))

        // Tracking continues at roughly 8 Hz while OCR is still inside its
        // 0.24-second window.
        XCTAssertTrue(scheduler.shouldRun(.tracking, at: 0.13))
        XCTAssertFalse(scheduler.shouldRun(.ocr, at: 0.13))
        XCTAssertTrue(scheduler.shouldRun(.ocr, at: 0.24))

        // An OCR start does not postpone the next tracking start.
        XCTAssertTrue(scheduler.shouldRun(.tracking, at: 0.26))
    }

    func testOCRWinsWhenTrackingAndOCRAreDueOnTheSameFrame() {
        var scheduler = ScanCadenceScheduler(trackingRate: 8)

        XCTAssertEqual(scheduler.nextVisionWork(at: 0, ocrAllowed: true), .ocr)
        XCTAssertEqual(scheduler.nextVisionWork(at: 0.13, ocrAllowed: true), .tracking)

        // At this timestamp both clocks are due. The footer owns the frame and
        // tracking waits for the next non-OCR frame.
        XCTAssertEqual(scheduler.nextVisionWork(at: 0.25, ocrAllowed: true), .ocr)
        XCTAssertEqual(scheduler.nextVisionWork(at: 0.26, ocrAllowed: true), .tracking)

        // A paused OCR pipeline still permits tracking to preserve the spatial
        // exit proof while a choice sheet is visible.
        XCTAssertEqual(scheduler.nextVisionWork(at: 0.50, ocrAllowed: false), .tracking)
    }

#if DEBUG
    func testExplicitRetryForgetsOnlyFailedPrintingAndHistoricalTitleEvidence() {
        let scanner = CardScanner()
        let targetIdentifier = historical("001", titles: ["CHARIZARD"])
        let target = subject(targetIdentifier)
        let other = subject(pokemon(204, code: "PAL"))

        scanner.receiveFooterOutcomeForTesting(.identified(target), at: 0.25)
        scanner.receiveFooterOutcomeForTesting(.identified(target), at: 0.5)
        XCTAssertEqual(scanner.latchedSubjectForTesting, target)

        scanner.receiveFooterOutcomeForTesting(.identified(other), at: 0.75)
        scanner.receiveFooterOutcomeForTesting(.identified(other), at: 1.0)
        XCTAssertEqual(scanner.latchedSubjectForTesting, other)

        let number = PokemonPrintedNumberEvidence(
            localID: "001",
            denominator: 102,
            scheme: .officialSet
        )
        XCTAssertTrue(scanner.advanceHistoricalAttemptForTesting(number, at: 1.25))
        scanner.setHistoricalTitleCandidatesForTesting(["STALE TITLE"])

        scanner.retryFailedScan(for: target)
        scanner.drainVisionQueueForTesting()

        XCTAssertEqual(scanner.latchedSubjectForTesting, other)
        XCTAssertTrue(scanner.historicalTitleCandidatesForTesting.isEmpty)
    }

    func testExplicitRetryPreservesAnotherCardsConfirmationAndHistoricalEvidence() {
        let scanner = CardScanner()
        let target = subject(historical("001", titles: ["CHARIZARD"]))
        let other = subject(pokemon(204, code: "PAL"))
        let partial = subject(pokemon(223, code: "OBF"))

        scanner.receiveFooterOutcomeForTesting(.identified(target), at: 0.25)
        scanner.receiveFooterOutcomeForTesting(.identified(target), at: 0.5)
        scanner.receiveFooterOutcomeForTesting(.identified(other), at: 0.75)
        scanner.receiveFooterOutcomeForTesting(.identified(other), at: 1.0)
        XCTAssertEqual(scanner.latchedSubjectForTesting, other)

        XCTAssertNil(scanner.observeConfirmationSubjectForTesting(partial))
        let unrelatedNumber = PokemonPrintedNumberEvidence(
            localID: "002",
            denominator: 102,
            scheme: .officialSet
        )
        XCTAssertTrue(scanner.advanceHistoricalAttemptForTesting(unrelatedNumber, at: 1.25))
        scanner.setHistoricalTitleCandidatesForTesting(["OTHER CARD TITLE"])

        scanner.retryFailedScan(for: target)
        scanner.drainVisionQueueForTesting()

        XCTAssertEqual(scanner.latchedSubjectForTesting, other)
        XCTAssertEqual(scanner.historicalTitleCandidatesForTesting, ["OTHER CARD TITLE"])
        XCTAssertEqual(
            scanner.observeConfirmationSubjectForTesting(partial),
            partial,
            "the second frame should complete progress started by the other card"
        )
    }

    func testRawModeDoesNotReadSlabLabelsBeforeACommit() {
        let scanner = CardScanner()
        let identifier = pokemon(223)
        let evidence = GradedSlabEvidence(
            company: .psa,
            grade: CardGrade(value: "10", label: "Gem Mint"),
            certificationNumber: "12345678",
            labelCardText: ["CHARIZARD"]
        )

        XCTAssertEqual(scanner.subjectModeForTesting, .raw)
        XCTAssertNil(scanner.receiveSlabLabelEvidenceForTesting(
            evidence,
            footerHasText: true,
            for: identifier,
            at: 0
        ))
        XCTAssertEqual(scanner.labelOCRReadCountForTesting, 0)
        XCTAssertNil(scanner.activeSlabEvidenceForTesting)
    }

    func testSlabModeRequiresAFooterKeyAndTwoMatchingLabelReads() {
        let scanner = CardScanner()
        let identifier = pokemon(223)
        let evidence = GradedSlabEvidence(
            company: .psa,
            grade: CardGrade(value: "10", label: "Gem Mint"),
            certificationNumber: "12345678",
            labelCardText: ["CHARIZARD"]
        )
        scanner.setSubjectMode(.slab)
        XCTAssertEqual(scanner.subjectModeForTesting, .slab)

        XCTAssertNil(scanner.receiveSlabLabelEvidenceForTesting(
            evidence,
            footerHasText: false,
            for: identifier,
            at: 0
        ))
        XCTAssertNil(scanner.activeSlabEvidenceForTesting)
        XCTAssertNil(scanner.receiveSlabLabelEvidenceForTesting(
            evidence,
            footerHasText: true,
            for: identifier,
            at: 0.5
        ))
        XCTAssertEqual(
            scanner.receiveSlabLabelEvidenceForTesting(
                evidence,
                footerHasText: true,
                for: identifier,
                at: 1.0
            ),
            evidence
        )
        XCTAssertEqual(scanner.activeSlabEvidenceForTesting, evidence)
    }

    func testSlabLabelOCRRequiresAMatchingFooterAndKeepsHalfSecondCadence() {
        let scanner = CardScanner()
        let identifier = pokemon(223)
        let evidence = slabEvidence()
        scanner.setSubjectMode(.slab)
        _ = scanner.subjectModeForTesting

        _ = scanner.receiveSlabLabelEvidenceForTesting(
            evidence,
            footerHasText: false,
            for: identifier,
            at: 0
        )
        XCTAssertEqual(scanner.labelOCRReadCountForTesting, 0)

        _ = scanner.receiveSlabLabelEvidenceForTesting(
            evidence,
            footerHasText: true,
            for: identifier,
            at: 0.25
        )
        _ = scanner.receiveSlabLabelEvidenceForTesting(
            evidence,
            footerHasText: true,
            for: identifier,
            at: 0.49
        )
        XCTAssertEqual(scanner.labelOCRReadCountForTesting, 1)

        _ = scanner.receiveSlabLabelEvidenceForTesting(
            evidence,
            footerHasText: true,
            for: identifier,
            at: 0.75
        )
        XCTAssertEqual(scanner.labelOCRReadCountForTesting, 2)
        XCTAssertEqual(scanner.activeSlabEvidenceForTesting, evidence)
    }

    func testOneFooterMisreadDoesNotResetSlabLabelConfirmationProgress() {
        let scanner = CardScanner()
        let expectedIdentifier = pokemon(223)
        let misreadIdentifier = pokemon(222)
        let evidence = slabEvidence()
        scanner.setSubjectMode(.slab)
        _ = scanner.subjectModeForTesting

        _ = scanner.receiveSlabLabelEvidenceForTesting(
            evidence,
            footerHasText: true,
            for: expectedIdentifier,
            at: 0
        )
        _ = scanner.receiveSlabLabelEvidenceForTesting(
            evidence,
            footerHasText: true,
            for: misreadIdentifier,
            at: 0.25
        )
        XCTAssertEqual(scanner.labelOCRReadCountForTesting, 1)
        XCTAssertNil(scanner.activeSlabEvidenceForTesting)

        XCTAssertEqual(
            scanner.receiveSlabLabelEvidenceForTesting(
                evidence,
                footerHasText: true,
                for: expectedIdentifier,
                at: 0.5
            ),
            evidence
        )
        XCTAssertEqual(scanner.activeSlabEvidenceForTesting, evidence)
    }

    func testSlabFooterMissAgesTheCommitWindowInsteadOfResettingIt() {
        let scanner = CardScanner()
        let identifier = pokemon(223)
        let evidence = slabEvidence()
        scanner.setSubjectMode(.slab)
        _ = scanner.subjectModeForTesting
        _ = scanner.receiveSlabLabelEvidenceForTesting(
            evidence,
            footerHasText: true,
            for: identifier,
            at: 0
        )
        _ = scanner.receiveSlabLabelEvidenceForTesting(
            evidence,
            footerHasText: true,
            for: identifier,
            at: 0.5
        )

        let raw = subject(identifier)
        scanner.receiveFooterOutcomeForTesting(.identified(raw), at: 0.75)
        scanner.receiveFooterOutcomeForTesting(.ambiguous, footerHasText: true, at: 1.0)
        scanner.receiveFooterOutcomeForTesting(.identified(raw), at: 1.25)

        XCTAssertEqual(scanner.latchedSubjectForTesting, ScanSubject(identifier: identifier, slab: evidence))
    }

    func testHeldCertlessSlabDoesNotTakeCertificateFromMismatchedCardText() {
        let scanner = CardScanner()
        let identifier = pokemon(223)
        let gradeTen = slabEvidence()
        let gradeNine = slabEvidence(grade: CardGrade(value: "9", label: "Mint"))
        let certifiedWithWrongName = slabEvidence(certificate: "12345678", text: ["PIKACHU"])
        scanner.setSubjectMode(.slab)
        _ = scanner.subjectModeForTesting

        _ = scanner.receiveSlabLabelEvidenceForTesting(gradeTen, footerHasText: true, for: identifier, at: 0)
        _ = scanner.receiveSlabLabelEvidenceForTesting(gradeTen, footerHasText: true, for: identifier, at: 0.5)
        let raw = subject(identifier)
        scanner.receiveFooterOutcomeForTesting(.identified(raw), at: 0.55)
        scanner.receiveFooterOutcomeForTesting(.identified(raw), at: 0.8)
        XCTAssertEqual(scanner.latchedSubjectForTesting, ScanSubject(identifier: identifier, slab: gradeTen))

        _ = scanner.receiveSlabLabelEvidenceForTesting(gradeNine, footerHasText: true, for: identifier, at: 1.0)
        _ = scanner.receiveSlabLabelEvidenceForTesting(gradeNine, footerHasText: true, for: identifier, at: 1.5)
        scanner.receiveFooterOutcomeForTesting(.identified(raw), at: 1.75)
        scanner.receiveFooterOutcomeForTesting(.identified(raw), at: 2.0)
        XCTAssertEqual(scanner.activeSlabEvidenceForTesting, gradeTen)
        XCTAssertEqual(scanner.latchedSubjectForTesting?.slab, gradeTen)

        _ = scanner.receiveSlabLabelEvidenceForTesting(
            certifiedWithWrongName,
            footerHasText: true,
            for: identifier,
            at: 2.5
        )
        _ = scanner.receiveSlabLabelEvidenceForTesting(
            certifiedWithWrongName,
            footerHasText: true,
            for: identifier,
            at: 3.0
        )
        XCTAssertEqual(scanner.activeSlabEvidenceForTesting, gradeTen)
        XCTAssertEqual(scanner.latchedSubjectForTesting?.slab, gradeTen)
    }

    func testDifferentConfirmedCertificateOnSameFooterCanRelatchQuickCopySwap() {
        let scanner = CardScanner()
        let identifier = pokemon(223)
        let firstCopy = slabEvidence(certificate: "12345678")
        let secondCopy = slabEvidence(certificate: "87654321")
        scanner.setSubjectMode(.slab)
        _ = scanner.subjectModeForTesting

        _ = scanner.receiveSlabLabelEvidenceForTesting(firstCopy, footerHasText: true, for: identifier, at: 0)
        _ = scanner.receiveSlabLabelEvidenceForTesting(firstCopy, footerHasText: true, for: identifier, at: 0.5)
        let raw = subject(identifier)
        scanner.receiveFooterOutcomeForTesting(.identified(raw), at: 0.6)
        scanner.receiveFooterOutcomeForTesting(.identified(raw), at: 0.85)
        XCTAssertEqual(scanner.latchedSubjectForTesting?.slab, firstCopy)

        _ = scanner.receiveSlabLabelEvidenceForTesting(secondCopy, footerHasText: true, for: identifier, at: 2.5)
        XCTAssertEqual(
            scanner.receiveSlabLabelEvidenceForTesting(secondCopy, footerHasText: true, for: identifier, at: 3.0),
            nil,
            "two matching cert reads are not enough to switch a held slab"
        )
        XCTAssertEqual(
            scanner.receiveSlabLabelEvidenceForTesting(secondCopy, footerHasText: true, for: identifier, at: 3.5),
            secondCopy
        )
        scanner.receiveFooterOutcomeForTesting(.identified(raw), at: 3.75)
        scanner.receiveFooterOutcomeForTesting(.identified(raw), at: 4.0)

        XCTAssertEqual(scanner.latchedSubjectForTesting?.slab, secondCopy)
    }

    func testSlabModeDoesNotCommitRawFooterWithoutConfirmedLabel() {
        let scanner = CardScanner()
        let raw = subject(pokemon(223))
        scanner.setSubjectMode(.slab)
        XCTAssertEqual(scanner.subjectModeForTesting, .slab)

        scanner.receiveFooterOutcomeForTesting(.identified(raw), at: 0.25)
        scanner.receiveFooterOutcomeForTesting(.identified(raw), at: 0.5)

        XCTAssertNil(scanner.latchedSubjectForTesting)
    }

    func testSlabModeOffersRawSwitchAfterThreeSecondsWithoutLabelEvidence() async {
        let scanner = CardScanner()
        let identifier = pokemon(223)
        scanner.setSubjectMode(.slab)
        _ = scanner.subjectModeForTesting

        for step in 0...6 {
            _ = scanner.receiveSlabLabelEvidenceForTesting(
                nil,
                footerHasText: true,
                for: identifier,
                at: Double(step) * 0.5
            )
        }

        for _ in 0..<20 where scanner.slabLabelReadPrompt == nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(scanner.subjectModeForTesting, .slab)
        XCTAssertNotNil(scanner.slabLabelReadPrompt)
        XCTAssertNil(scanner.activeSlabEvidenceForTesting)
    }

    func testChangingModeDropsInFlightSlabEvidence() {
        let scanner = CardScanner()
        let identifier = pokemon(223)
        let evidence = GradedSlabEvidence(
            company: .psa,
            grade: CardGrade(value: "10", label: "Gem Mint"),
            certificationNumber: "12345678",
            labelCardText: ["CHARIZARD"]
        )
        scanner.setSubjectMode(.slab)
        _ = scanner.subjectModeForTesting

        _ = scanner.receiveSlabLabelEvidenceForTesting(
            evidence,
            footerHasText: true,
            for: identifier,
            at: 0
        )
        XCTAssertNil(scanner.activeSlabEvidenceForTesting)
        scanner.setSubjectMode(.raw)
        _ = scanner.subjectModeForTesting

        XCTAssertNil(scanner.activeSlabEvidenceForTesting)
        XCTAssertNil(scanner.slabLabelReadPrompt)
        XCTAssertEqual(scanner.subjectModeForTesting, .raw)
    }

    func testRawFooterConfirmsWithoutReadingSlabLabel() {
        let scanner = CardScanner()
        let raw = subject(pokemon(223))

        scanner.receiveFooterOutcomeForTesting(.identified(raw), at: 0)
        scanner.receiveFooterOutcomeForTesting(.identified(raw), at: 0.25)

        XCTAssertEqual(scanner.latchedSubjectForTesting, raw)
        XCTAssertEqual(scanner.labelOCRReadCountForTesting, 0)
    }

    func testPostCommitLabelWatchConfirmsOnlyTheLatchedRawCollectionEncounter() {
        let scanner = CardScanner()
        let start = CFAbsoluteTimeGetCurrent()
        let encounter = expectation(description: "stable post-commit slab evidence")
        let expectedEvidence = GradedSlabEvidence(
            company: .psa,
            grade: CardGrade(value: "10", label: "Gem Mint"),
            certificationNumber: "12345678",
            labelCardText: ["CHARIZARD"]
        )
        scanner.updateConfirmationContext(
            ScannerConfirmationToken(
                sessionID: UUID(),
                generation: 0,
                purpose: .collection,
                subjectMode: .raw,
                visibilityEpoch: UUID()
            )
        )
        scanner.drainVisionQueueForTesting()
        scanner.onPostCommitSlabEvidence = { _, evidence in
            XCTAssertEqual(evidence, expectedEvidence)
            encounter.fulfill()
        }

        let raw = subject(pokemon(223))
        scanner.receiveFooterOutcomeForTesting(.identified(raw), at: start)
        scanner.receiveFooterOutcomeForTesting(.identified(raw), at: start + 0.25)
        XCTAssertEqual(scanner.latchedSubjectForTesting, raw)
        XCTAssertFalse(scanner.isPostCommitLabelWatchArmedForTesting)
        armPostCommitLabelWatch(scanner)
        XCTAssertTrue(scanner.isPostCommitLabelWatchArmedForTesting)

        XCTAssertTrue(scanner.receivePostCommitSlabEvidenceForTesting(
            expectedEvidence,
            footerIdentifier: raw.identifier,
            at: start + 0.75
        ))
        XCTAssertTrue(scanner.receivePostCommitSlabEvidenceForTesting(
            expectedEvidence,
            footerIdentifier: raw.identifier,
            at: start + 1.5
        ))
        wait(for: [encounter], timeout: 1)
        XCTAssertFalse(scanner.isPostCommitLabelWatchArmedForTesting)
    }

    func testPostCommitLabelWatchStopsAfterTwoMissedReads() {
        let scanner = CardScanner()
        let start = CFAbsoluteTimeGetCurrent()
        scanner.updateConfirmationContext(
            ScannerConfirmationToken(
                sessionID: UUID(),
                generation: 0,
                purpose: .collection,
                subjectMode: .raw,
                visibilityEpoch: UUID()
            )
        )
        scanner.drainVisionQueueForTesting()

        let raw = subject(pokemon(223))
        scanner.receiveFooterOutcomeForTesting(.identified(raw), at: start)
        scanner.receiveFooterOutcomeForTesting(.identified(raw), at: start + 0.25)
        armPostCommitLabelWatch(scanner)
        XCTAssertTrue(scanner.isPostCommitLabelWatchArmedForTesting)

        for read in 0..<2 {
            XCTAssertTrue(scanner.receivePostCommitSlabEvidenceForTesting(
                nil,
                footerIdentifier: raw.identifier,
                at: start + 0.75 + Double(read) * 0.75
            ))
        }
        XCTAssertFalse(scanner.receivePostCommitSlabEvidenceForTesting(
            nil,
            footerIdentifier: raw.identifier,
            at: start + 2.25
        ))
        XCTAssertEqual(scanner.labelOCRReadCountForTesting, 2)
        XCTAssertFalse(scanner.isPostCommitLabelWatchArmedForTesting)
    }

    func testPostCommitLabelWatchSkipsOCRWhenFooterHasMovedToAnotherCard() {
        let scanner = CardScanner()
        let start = CFAbsoluteTimeGetCurrent()
        scanner.updateConfirmationContext(
            ScannerConfirmationToken(
                sessionID: UUID(),
                generation: 0,
                purpose: .collection,
                subjectMode: .raw,
                visibilityEpoch: UUID()
            )
        )
        scanner.drainVisionQueueForTesting()
        let saved = subject(pokemon(223))
        let next = subject(pokemon(222))
        scanner.receiveFooterOutcomeForTesting(.identified(saved), at: start)
        scanner.receiveFooterOutcomeForTesting(.identified(saved), at: start + 0.25)
        armPostCommitLabelWatch(scanner)

        XCTAssertFalse(scanner.receivePostCommitSlabEvidenceForTesting(
            slabEvidence(certificate: "12345678"),
            footerIdentifier: next.identifier,
            at: start + 0.75
        ))
        XCTAssertEqual(scanner.labelOCRReadCountForTesting, 0)
        XCTAssertTrue(scanner.receivePostCommitSlabEvidenceForTesting(
            slabEvidence(certificate: "12345678"),
            footerIdentifier: saved.identifier,
            at: start + 0.75
        ))
        XCTAssertEqual(scanner.labelOCRReadCountForTesting, 1)
    }
#endif

    func testDepartureSummaryUsesAddedFormatWhenEveryCardHasAValue() {
        let summary = ScanSessionSummary(
            addedCount: 14,
            knownValue: Money(rounding: 186.42)!,
            unpricedCount: 0,
            unresolvedCount: 0
        )

        XCTAssertEqual(summary.message, "14 cards · \(summary.knownValue.formatted()) added")
    }

    func testDepartureSummaryKeepsPartialPricingHonest() {
        let summary = ScanSessionSummary(
            addedCount: 14,
            knownValue: Money(rounding: 186.42)!,
            unpricedCount: 2,
            unresolvedCount: 0
        )

        XCTAssertEqual(
            summary.message,
            "14 cards · \(summary.knownValue.formatted()) known value · 2 unpriced"
        )
    }

    func testQualifyingExitCompletesOnceAfterTwoObservations() {
        var accumulator = SpatialExitObservationAccumulator()
        let outsideGuide = CGRect(x: 0.01, y: 0.01, width: 0.05, height: 0.05)

        XCTAssertFalse(accumulator.observe(box: outsideGuide, confidence: 0.9))
        XCTAssertTrue(accumulator.observe(box: outsideGuide, confidence: 0.9))
        XCTAssertFalse(
            accumulator.observe(box: outsideGuide, confidence: 0.9),
            "the tracker is torn down at the threshold, so no second proof event is possible"
        )
    }

    func testInsideObservationOrTrackerLossCannotCompleteSpatialExit() {
        var accumulator = SpatialExitObservationAccumulator()
        let insideGuide = CardFramingRegion.cardVisionRect.insetBy(dx: 0.01, dy: 0.01)
        let outsideGuide = CGRect(x: 0.01, y: 0.01, width: 0.05, height: 0.05)

        XCTAssertFalse(accumulator.observe(box: insideGuide, confidence: 0.9))
        XCTAssertFalse(
            accumulator.observe(box: outsideGuide, confidence: 0.49),
            "low confidence is not exit evidence"
        )
        // No observation is supplied for a tracker-loss event; it cannot move
        // the proof counter forward.
        XCTAssertEqual(accumulator.consecutiveQualifiedObservations, 0)
    }

    func testSpatialTrackerSeedGateRejectsSameIdentityAfterLoss() {
        var gate = SpatialTrackerSeedGate()
        let first = pokemon(223)
        let different = pokemon(204, code: "PAL")

        gate.markLost(subject(first))
        XCTAssertFalse(gate.canSeed(subject(first)))
        gate.markLost(nil)
        XCTAssertFalse(gate.canSeed(subject(first)), "a repeated invalidation cannot clear a lost lineage")
        XCTAssertTrue(gate.canSeed(subject(different)))
        XCTAssertTrue(
            gate.canSeed(subject(first)),
            "a different encounter may establish a new lineage and clear the old marker"
        )
    }

    func testHeldRepeatAuthorizationIsOneShotAndDoesNotMarkSpatialExit() {
        var latch = CardLatch()
        let card = pokemon(223)
        latch.engage(on: subject(card), at: 0)

        latch.authorizeHeldRepeat(for: card.suppressionKey)
        XCTAssertEqual(latch.latched, subject(card))
        XCTAssertFalse(latch.admits(subject(card)), "authorization is not spatial exit evidence")
        XCTAssertEqual(latch.observeSubject(subject(card), at: 0.25), .forwardAuthorizedSubject(subject(card)))
        XCTAssertEqual(latch.heldMatchCount, 0, "the authorized frame is not a held presentation")
        XCTAssertTrue(latch.consumeHeldRepeatAuthorization(for: card.suppressionKey))
        XCTAssertFalse(latch.consumeHeldRepeatAuthorization(for: card.suppressionKey))

        XCTAssertEqual(latch.observeSubject(subject(card), at: 0.5), .holdingLatch)

        latch.engage(on: subject(card), at: 1)
        XCTAssertFalse(latch.admits(subject(card)), "the newly authorized copy remains suppressed after its one use")
    }

    func testCancellingHeldRepeatRequiresFreshHeldObservationsBeforeAnotherOffer() {
        var latch = CardLatch()
        let card = pokemon(223)
        latch.engage(on: subject(card), at: 0)
        latch.authorizeHeldRepeat(for: card.suppressionKey)
        latch.cancelHeldRepeatAuthorization()

        for pass in 1..<8 {
            XCTAssertEqual(latch.observeSubject(subject(card), at: Double(pass) * 0.25), .holdingLatch)
        }
        XCTAssertEqual(latch.heldMatchCount, 7)
        XCTAssertEqual(latch.observeSubject(subject(card), at: 2.0), .holdingLatch)
        XCTAssertEqual(latch.heldMatchCount, 8)
    }

    func testHeldRepeatAuthorizationDoesNotAdmitAnotherIdentity() {
        var latch = CardLatch()
        let first = pokemon(223)
        let different = pokemon(204, code: "PAL")
        latch.engage(on: subject(first), at: 0)
        latch.authorizeHeldRepeat(for: first.suppressionKey)

        XCTAssertFalse(latch.consumeHeldRepeatAuthorization(for: different.suppressionKey))
        latch.cancelHeldRepeatAuthorization()
        XCTAssertTrue(latch.admits(subject(different)))
    }

    func testHeldRepeatAuthorizationCanReopenOnlyTheLostSeedGate() {
        var gate = SpatialTrackerSeedGate()
        let card = pokemon(223)
        gate.markLost(subject(card))
        XCTAssertFalse(gate.canSeed(subject(card)))

        gate.allowAuthorizedReseed(for: card.suppressionKey)
        XCTAssertTrue(gate.canSeed(subject(card)))
    }

    func testHeldRepeatAuthorizationExpiryIsFakeClockable() {
        let authorization = HeldRepeatAuthorization(
            expectedSuppressionKey: pokemon(223).suppressionKey,
            expiresAt: 2.0
        )

        XCTAssertFalse(authorization.isExpired(at: 1.999))
        XCTAssertTrue(authorization.isExpired(at: 2.0))
    }

    func testScanRequestCarriesHeldRepeatAuthorizationThroughResolution() {
        let authorizationID = UUID()
        let request = ScanRequest(
            subject: subject(pokemon(223)),
            purpose: .collection,
            generation: 7,
            heldRepeatAuthorizationID: authorizationID
        )

        XCTAssertEqual(request.heldRepeatAuthorizationID, authorizationID)
    }

    func testSpatialConfigurationUsesStrictExperimentalDefaults() {
        let configuration = SpatialTrackingConfiguration.experimental

        XCTAssertEqual(configuration.trackingRate, 8)
        XCTAssertEqual(configuration.seedInsetFraction, 0.06)
        XCTAssertEqual(configuration.minimumConfidence, 0.50)
        XCTAssertEqual(configuration.requiredExitObservations, 2)
        XCTAssertEqual(configuration.maximumGuideOverlap, 0.25)
    }

    func testOnlyPositiveSpatialExitMakesAConsumedPrintingReadmit() {
        var latch = CardLatch()
        let card = pokemon(223)
        latch.engage(on: subject(card), at: 0)

        XCTAssertFalse(latch.admits(subject(card)))
        latch.confirmSpatialExit(for: subject(card))
        XCTAssertTrue(latch.admits(subject(card)))
    }

    func testExitRequiresLowGuideOverlapEvenWhenCenterIsOutside() {
        let configuration = SpatialTrackingConfiguration.experimental
        let guide = CardFramingRegion.cardVisionRect
        let mostlyOverlappingBox = CGRect(
            x: guide.maxX - guide.width * 0.20,
            y: guide.minY,
            width: guide.width * 0.50,
            height: guide.height * 0.50
        )

        XCTAssertFalse(
            configuration.isQualifyingExit(box: mostlyOverlappingBox, confidence: 0.9)
        )
    }

    func testCollectionRoutingUsesProofAndCommittedIdentity() {
        let prior = committedSessionScan(identity: "pokemon:obf-223")
        let proof = SpatialResetProof(
            encounterID: prior.encounterID,
            presentationToken: prior.presentationToken
        )
        let sameIdentity = ConsecutiveScanIdentity(canonicalID: "pokemon:obf-223")
        let differentIdentity = ConsecutiveScanIdentity(canonicalID: "pokemon:pal-204")

        XCTAssertEqual(
            CollectionCandidateRoutingPolicy.decision(
                for: sameIdentity,
                previous: prior,
                proofs: []
            ),
            .suppress
        )
        XCTAssertEqual(
            CollectionCandidateRoutingPolicy.decision(
                for: sameIdentity,
                previous: prior,
                proofs: [proof]
            ),
            .duplicate(.spatialExit(proof))
        )
        XCTAssertEqual(
            CollectionCandidateRoutingPolicy.decision(
                for: differentIdentity,
                previous: prior,
                proofs: []
            ),
            .automatic
        )
    }

    func testCollectionRoutingAddsNonconsecutiveCopiesWithOrWithoutOldProof() {
        let older = committedSessionScan(identity: "pokemon:obf-223")
        let latest = committedSessionScan(identity: "pokemon:pal-204")
        let sameAsOlder = ConsecutiveScanIdentity(canonicalID: older.identity.canonicalID)

        // A different committed card ends consecutive duplicate protection.
        XCTAssertEqual(
            CollectionCandidateRoutingPolicy.decision(
                for: sameAsOlder,
                previous: latest,
                history: [older, latest],
                proofs: []
            ),
            .automatic
        )

        XCTAssertEqual(
            CollectionCandidateRoutingPolicy.decision(
                for: sameAsOlder,
                previous: latest,
                history: [older],
                proofs: []
            ),
            .suppress,
            "an uncommitted replacing card is not evidence"
        )

        let proof = SpatialResetProof(
            encounterID: older.encounterID,
            presentationToken: older.presentationToken
        )
        XCTAssertEqual(
            CollectionCandidateRoutingPolicy.decision(
                for: sameAsOlder,
                previous: latest,
                history: [older, latest],
                proofs: [proof]
            ),
            .automatic
        )

    }

    func testNonconsecutiveMagicAndDifferentSlabIdentityAddAutomatically() {
        let magicVariantEvidence = VariantEvidence(
            game: .magic,
            setID: "neo",
            cardNumber: "042",
            catalogVariants: [.nonfoil, .foil]
        )
        guard case .needsChoice = VariantResolver.resolve(magicVariantEvidence) else {
            return XCTFail("Magic without a finish lock should keep the finish picker")
        }
        guard case let .resolved(lockedMagicFinish) = VariantResolver.resolve(
            magicVariantEvidence,
            finishLock: MagicFinishLock(finish: .foil)
        ) else {
            return XCTFail("a matching Magic finish lock should resolve without a picker")
        }
        XCTAssertEqual(lockedMagicFinish.variant, .foil)

        // Both picker and finish-lock scans use consecutive identity routing.
        let magicA = committedSessionScan(identity: "magic:neo-042")
        let magicB = committedSessionScan(identity: "magic:neo-043")
        XCTAssertEqual(
            CollectionCandidateRoutingPolicy.decision(
                for: ConsecutiveScanIdentity(canonicalID: "magic:neo-042"),
                previous: magicB,
                history: [magicA, magicB],
                proofs: []
            ),
            .automatic
        )

        let rawA = committedSessionScan(identity: "pokemon:obf-223")
        let gradedA = CommittedSessionScan(
            id: UUID(),
            identity: ConsecutiveScanIdentity(
                canonicalID: rawA.identity.canonicalID,
                slabSuppressionFragment: "psa:10"
            ),
            presentationToken: UUID(),
            encounterID: UUID()
        )
        XCTAssertEqual(
            CollectionCandidateRoutingPolicy.decision(
                for: ConsecutiveScanIdentity(canonicalID: rawA.identity.canonicalID),
                previous: gradedA,
                history: [rawA, gradedA],
                proofs: []
            ),
            .automatic,
            "a different slab identity is a distinct presentation"
        )
    }

    func testHeldOfferDefersUntilItsEncounterIsCommitted() {
        let card = pokemon(223)
        let encounterID = UUID()
        let olderCard = heldPublicationEntry(
            identity: "pokemon:pal-204",
            suppressionKey: pokemon(204, code: "PAL").suppressionKey
        )

        XCTAssertEqual(
            HeldDuplicateOfferPublicationPolicy.decision(
                for: card.suppressionKey,
                encounterID: encounterID,
                history: [olderCard]
            ),
            .deferUntilCommit
        )

        let acknowledged = heldPublicationEntry(
            identity: "pokemon:obf-223",
            suppressionKey: card.suppressionKey,
            encounterID: encounterID
        )
        XCTAssertEqual(
            HeldDuplicateOfferPublicationPolicy.decision(
                for: card.suppressionKey,
                encounterID: encounterID,
                history: [olderCard, acknowledged]
            ),
            .publish(previous: acknowledged)
        )
    }

    func testHeldOfferDefersEvenWhenAnOlderSameKeyPresentationExists() {
        let card = pokemon(223)
        let olderPresentation = heldPublicationEntry(
            identity: "pokemon:obf-223",
            suppressionKey: card.suppressionKey,
            encounterID: UUID()
        )
        let unrelatedLatest = heldPublicationEntry(
            identity: "pokemon:pal-204",
            suppressionKey: pokemon(204, code: "PAL").suppressionKey,
            encounterID: UUID()
        )

        XCTAssertEqual(
            HeldDuplicateOfferPublicationPolicy.decision(
                for: card.suppressionKey,
                encounterID: UUID(),
                history: [olderPresentation, unrelatedLatest]
            ),
            .deferUntilCommit
        )
    }

    func testFinishAndPokemonPrintRunDifferencesStillUseSameDuplicateIdentity() {
        let prior = committedSessionScan(identity: "pokemon:obf-223")
        let proof = SpatialResetProof(
            encounterID: prior.encounterID,
            presentationToken: prior.presentationToken
        )

        // Finish and Pokémon print-run live on the candidate, not on the
        // canonical IdentifiedCard.id key. The same key therefore still takes
        // the duplicate-confirmation route after full resolution.
        let alternateResolvedPhysicalObject = ConsecutiveScanIdentity(
            canonicalID: "pokemon:obf-223"
        )
        XCTAssertEqual(
            CollectionCandidateRoutingPolicy.decision(
                for: alternateResolvedPhysicalObject,
                previous: prior,
                proofs: [proof]
            ),
            .duplicate(.spatialExit(proof))
        )
    }

    func testStrayResolutionDoesNotChangeCommittedHistory() {
        let first = committedSessionScan(identity: "pokemon:obf-223")
        let stray = ConsecutiveScanIdentity(canonicalID: "pokemon:pal-204")
        let proof = SpatialResetProof(
            encounterID: first.encounterID,
            presentationToken: first.presentationToken
        )

        // A stray B that never commits leaves A as the only committed
        // identity. A is consequently still protected by its proof.
        XCTAssertEqual(
            CollectionCandidateRoutingPolicy.decision(
                for: stray,
                previous: first,
                proofs: []
            ),
            .automatic
        )
        XCTAssertEqual(
            CollectionCandidateRoutingPolicy.decision(
                for: ConsecutiveScanIdentity(canonicalID: "pokemon:obf-223"),
                previous: first,
                proofs: [proof]
            ),
            .duplicate(.spatialExit(proof))
        )

        let committedB = committedSessionScan(identity: "pokemon:pal-204")
        XCTAssertEqual(
            CollectionCandidateRoutingPolicy.decision(
                for: ConsecutiveScanIdentity(canonicalID: "pokemon:obf-223"),
                previous: first,
                history: [first],
                proofs: []
            ),
            .suppress
        )

        XCTAssertEqual(
            CollectionCandidateRoutingPolicy.decision(
                for: ConsecutiveScanIdentity(canonicalID: "pokemon:obf-223"),
                previous: committedB,
                history: [first, committedB],
                proofs: []
            ),
            .automatic
        )
    }

    func testReengageSuppressedPreservesDuplicateGuardAndEnablesHeldRepeat() {
        var latch = CardLatch()
        let card = subject(pokemon(223))
        latch.engage(on: card, at: 0)

        for step in 1...4 {
            XCTAssertEqual(
                latch.observeSubject(nil, cardPresent: false, at: Double(step) * 0.25),
                .forwardSubject(nil)
            )
        }
        XCTAssertNil(latch.latched)
        XCTAssertFalse(latch.admits(card))

        let reengaged = latch.reengageSuppressed(matching: card)
        XCTAssertEqual(reengaged, card)
        XCTAssertEqual(latch.latched, card)
        XCTAssertFalse(latch.admits(card))
        XCTAssertGreaterThanOrEqual(latch.heldMatchCount, 1)

        latch.authorizeHeldRepeat(for: card.suppressionKey)
        XCTAssertEqual(
            latch.observeSubject(card, at: 1.25),
            .forwardAuthorizedSubject(card)
        )
    }

    func testBriefAbsenceReentryReengagesLatchAndAnnouncesHoldWithOriginalEncounterID() async {
        let scanner = CardScanner()
        let card = subject(pokemon(223))
        var confirmedEncounters: [UUID] = []
        var heldAnnouncements: [(ScanSubject, UUID?)] = []
        scanner.onConfirmedSubjectCandidate = { _, encounterID, _, _ in
            confirmedEncounters.append(encounterID)
        }
        scanner.onLatchHolding = { subject, encounterID in
            heldAnnouncements.append((subject, encounterID))
        }

        scanner.receiveFooterOutcomeForTesting(.identified(card), at: 0)
        scanner.receiveFooterOutcomeForTesting(.identified(card), at: 0.25)
        await flushCameraCallbacks(scanner)
        XCTAssertEqual(confirmedEncounters.count, 1)
        let originalEncounterID = confirmedEncounters[0]

        for offset in [0.5, 0.75, 1.0, 1.25] {
            scanner.receiveFooterOutcomeForTesting(.nothing, footerHasText: false, at: offset)
        }
        await flushCameraCallbacks(scanner)
        XCTAssertNil(scanner.latchedSubjectForTesting)

        scanner.receiveFooterOutcomeForTesting(.identified(card), at: 1.5)
        scanner.receiveFooterOutcomeForTesting(.identified(card), at: 1.75)
        await flushCameraCallbacks(scanner)

        XCTAssertEqual(confirmedEncounters.count, 1, "brief absence must not admit as a new scan")
        XCTAssertEqual(scanner.latchedSubjectForTesting, card)
        XCTAssertEqual(scanner.latchEncounterIDForTesting, originalEncounterID)
        XCTAssertEqual(scanner.uiState.bandActivity, .duplicateHeld)
        XCTAssertEqual(heldAnnouncements.count, 1)
        XCTAssertEqual(heldAnnouncements.first?.0, card)
        XCTAssertEqual(heldAnnouncements.first?.1, originalEncounterID)
    }

    func testSuppressedCertifiedSlabDoesNotOfferAddAnotherOnCertificateLessRead() async {
        let scanner = CardScanner()
        scanner.setSubjectMode(.slab)
        scanner.drainVisionQueueForTesting()
        let cardID = pokemon(223)
        let certified = ScanSubject(identifier: cardID, slab: slabEvidence(certificate: "12345678"))
        let withoutCert = ScanSubject(identifier: cardID, slab: slabEvidence(certificate: nil))
        var confirmedEncounters: [UUID] = []
        var heldAnnouncements: [(ScanSubject, UUID?)] = []
        scanner.onConfirmedSubjectCandidate = { _, encounterID, _, _ in
            confirmedEncounters.append(encounterID)
        }
        scanner.onLatchHolding = { subject, encounterID in
            heldAnnouncements.append((subject, encounterID))
        }

        scanner.receiveFooterOutcomeForTesting(.identified(certified), at: 0)
        scanner.receiveFooterOutcomeForTesting(.identified(certified), at: 0.25)
        await flushCameraCallbacks(scanner)
        XCTAssertEqual(confirmedEncounters.count, 1)

        // Release latch cleanly within duplicate suppression window without leaving band.
        for offset in [0.5, 0.75, 1.0, 1.25] {
            scanner.receiveFooterOutcomeForTesting(.nothing, footerHasText: false, at: offset)
        }
        await flushCameraCallbacks(scanner)
        XCTAssertNil(scanner.latchedSubjectForTesting)

        // Re-read the same slab without reading the certificate: keeps suppression active,
        // does not emit an unsatisfiable "Add another" hold offer.
        scanner.receiveFooterOutcomeForTesting(.identified(withoutCert), at: 1.5)
        scanner.receiveFooterOutcomeForTesting(.identified(withoutCert), at: 1.75)
        await flushCameraCallbacks(scanner)

        XCTAssertEqual(confirmedEncounters.count, 1)
        XCTAssertEqual(scanner.latchedSubjectForTesting, certified)
        XCTAssertEqual(scanner.uiState.bandActivity, .duplicateHeld)
        XCTAssertTrue(heldAnnouncements.isEmpty,
                      "Certificate-less read cannot satisfy the certified slab held-repeat permit")
    }

    func testVisibleCertifiedSlabOfferIsWithdrawnWhenCertificateIsLost() async {
        let scanner = CardScanner()
        scanner.setSubjectMode(.slab)
        scanner.drainVisionQueueForTesting()
        let cardID = pokemon(223)
        let certified = ScanSubject(identifier: cardID, slab: slabEvidence(certificate: "12345678"))
        let partial = ScanSubject(identifier: cardID, slab: slabEvidence(certificate: nil))
        var offerKey: ScanSuppressionKey?
        scanner.onLatchHolding = { subject, _ in offerKey = subject.suppressionKey }
        scanner.onLatchReleased = { _, key in
            if offerKey == key { offerKey = nil }
        }
        for frame in 0..<5 {
            scanner.receiveFooterOutcomeForTesting(.identified(certified), at: Double(frame) * 0.25)
        }
        await flushCameraCallbacks(scanner)
        XCTAssertEqual(offerKey, certified.suppressionKey)

        scanner.receiveFooterOutcomeForTesting(.identified(partial), at: 1.25)
        scanner.receiveFooterOutcomeForTesting(.identified(partial), at: 1.50)
        await flushCameraCallbacks(scanner)
        XCTAssertNil(offerKey)
        XCTAssertEqual(scanner.latchedSubjectForTesting, certified)

        for frame in 0..<3 {
            scanner.receiveFooterOutcomeForTesting(.identified(certified), at: 1.75 + Double(frame) * 0.25)
        }
        await flushCameraCallbacks(scanner)
        XCTAssertEqual(offerKey, certified.suppressionKey)
    }

    func testInterveningCardWithinSixSecondsReengagesSuppressedCardAndReleasesPrevious() async {
        let scanner = CardScanner()
        let cardA = subject(pokemon(223))
        let cardB = subject(pokemon(204, code: "PAL"))
        var confirmedEncounters: [UUID] = []
        var releasedKeys: [ScanSuppressionKey] = []
        var heldAnnouncements: [(ScanSubject, UUID?)] = []
        scanner.onConfirmedSubjectCandidate = { _, encounterID, _, _ in
            confirmedEncounters.append(encounterID)
        }
        scanner.onLatchReleased = { _, key in
            releasedKeys.append(key)
        }
        scanner.onLatchHolding = { subject, encounterID in
            heldAnnouncements.append((subject, encounterID))
        }

        scanner.receiveFooterOutcomeForTesting(.identified(cardA), at: 0)
        scanner.receiveFooterOutcomeForTesting(.identified(cardA), at: 0.25)
        await flushCameraCallbacks(scanner)
        let encounterA = confirmedEncounters[0]

        scanner.receiveFooterOutcomeForTesting(.identified(cardB), at: 0.5)
        scanner.receiveFooterOutcomeForTesting(.identified(cardB), at: 0.75)
        await flushCameraCallbacks(scanner)
        XCTAssertEqual(scanner.latchedSubjectForTesting, cardB)

        scanner.receiveFooterOutcomeForTesting(.identified(cardA), at: 1.0)
        scanner.receiveFooterOutcomeForTesting(.identified(cardA), at: 1.25)
        await flushCameraCallbacks(scanner)

        XCTAssertEqual(confirmedEncounters.count, 2)
        XCTAssertTrue(releasedKeys.contains(cardB.suppressionKey))
        XCTAssertEqual(scanner.latchedSubjectForTesting, cardA)
        XCTAssertEqual(scanner.latchEncounterIDForTesting, encounterA)
        XCTAssertEqual(scanner.uiState.bandActivity, .duplicateHeld)
        XCTAssertEqual(heldAnnouncements.last?.0, cardA)
        XCTAssertEqual(heldAnnouncements.last?.1, encounterA)
    }

    func testHeldDuplicateHintFiresAfterThreeMatchesAndSkipsCatalogMiss() async {
        let scanner = CardScanner()
        let cardA = subject(pokemon(223))
        let cardB = subject(pokemon(204, code: "PAL"))
        var heldAnnouncements: [ScanSubject] = []
        scanner.onLatchHolding = { subject, _ in
            heldAnnouncements.append(subject)
        }

        scanner.receiveFooterOutcomeForTesting(.identified(cardA), at: 0)
        scanner.receiveFooterOutcomeForTesting(.identified(cardA), at: 0.25)
        scanner.receiveFooterOutcomeForTesting(.identified(cardA), at: 0.5)
        scanner.receiveFooterOutcomeForTesting(.identified(cardA), at: 0.75)
        await flushCameraCallbacks(scanner)
        XCTAssertTrue(heldAnnouncements.isEmpty, "2 held matches must not fire yet")

        scanner.receiveFooterOutcomeForTesting(.identified(cardA), at: 1.0)
        await flushCameraCallbacks(scanner)
        XCTAssertEqual(heldAnnouncements, [cardA], "3rd held match must fire hold offer")

        scanner.receiveFooterOutcomeForTesting(.identified(cardB), at: 2.0)
        scanner.receiveFooterOutcomeForTesting(.identified(cardB), at: 2.25)
        scanner.updateCatalogMissSuppressionKey(cardB.suppressionKey)
        scanner.drainVisionQueueForTesting()

        for offset in [2.5, 2.75, 3.0, 3.25] {
            scanner.receiveFooterOutcomeForTesting(.identified(cardB), at: offset)
        }
        await flushCameraCallbacks(scanner)

        XCTAssertEqual(heldAnnouncements, [cardA], "catalog miss must never publish duplicate offer")
        XCTAssertEqual(scanner.uiState.bandActivity, .ready)
    }

    func testBandActivityTransitionsAndEmptyFrameHysteresis() async {
        let scanner = CardScanner()
        let card = subject(pokemon(223))
        await flushCameraCallbacks(scanner)
        XCTAssertEqual(scanner.uiState.bandActivity, .ready)

        scanner.receiveFooterOutcomeForTesting(.nothing, footerHasText: true, at: 0)
        await flushCameraCallbacks(scanner)
        XCTAssertEqual(scanner.uiState.bandActivity, .reading)

        scanner.receiveFooterOutcomeForTesting(.nothing, footerHasText: false, at: 0.25)
        await flushCameraCallbacks(scanner)
        XCTAssertEqual(scanner.uiState.bandActivity, .reading, "1 empty frame keeps reading via hysteresis")

        scanner.receiveFooterOutcomeForTesting(.nothing, footerHasText: false, at: 0.5)
        await flushCameraCallbacks(scanner)
        XCTAssertEqual(scanner.uiState.bandActivity, .ready)

        scanner.receiveFooterOutcomeForTesting(.identified(card), at: 0.75)
        scanner.receiveFooterOutcomeForTesting(.identified(card), at: 1.0)
        await flushCameraCallbacks(scanner)
        XCTAssertEqual(scanner.uiState.bandActivity, .reading)

        scanner.receiveFooterOutcomeForTesting(.identified(card), at: 1.25)
        await flushCameraCallbacks(scanner)
        XCTAssertEqual(scanner.uiState.bandActivity, .duplicateHeld)

        scanner.pauseRecognition()
        await flushCameraCallbacks(scanner)
        XCTAssertEqual(scanner.uiState.bandActivity, .ready)
    }

    private func committedSessionScan(identity: String) -> CommittedSessionScan {
        CommittedSessionScan(
            id: UUID(),
            identity: ConsecutiveScanIdentity(canonicalID: identity),
            presentationToken: UUID(),
            encounterID: UUID()
        )
    }

    private func heldPublicationEntry(
        identity: String,
        suppressionKey: ScanSuppressionKey,
        encounterID: UUID = UUID()
    ) -> HeldDuplicatePublicationHistoryEntry {
        HeldDuplicatePublicationHistoryEntry(
            committed: CommittedSessionScan(
                id: UUID(),
                identity: ConsecutiveScanIdentity(canonicalID: identity),
                presentationToken: UUID(),
                encounterID: encounterID
            ),
            suppressionKey: suppressionKey
        )
    }
}
