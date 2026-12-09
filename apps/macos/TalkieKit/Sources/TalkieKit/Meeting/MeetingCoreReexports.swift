// TLK-039: capture, durability, finalize, and the manifest contract moved to
// the dependency-free TalkieMeetingCore module so the detached meeting recorder
// can link them without the rest of TalkieKit (GRDB, UI, environment plumbing).
//
// These aliases re-export every public type of that module under its old
// TalkieKit name, so no use site inside TalkieKit, the apps, or the tests
// changes. TalkieMeetingCore's own `Log` is deliberately NOT aliased —
// TalkieKit keeps its unified logger, and installs it as the module's sink in
// `TalkieLogger.configure`.

import TalkieMeetingCore

// MARK: Contract (MeetingTypes / MeetingManifest / MeetingPipeline)

public typealias MeetingFeedRole = TalkieMeetingCore.MeetingFeedRole
public typealias MeetingSessionState = TalkieMeetingCore.MeetingSessionState
public typealias MeetingFinalizationPhase = TalkieMeetingCore.MeetingFinalizationPhase
public typealias MeetingCaptureOutcome = TalkieMeetingCore.MeetingCaptureOutcome
public typealias MeetingPauseRange = TalkieMeetingCore.MeetingPauseRange
public typealias MeetingFeedEvent = TalkieMeetingCore.MeetingFeedEvent
public typealias MeetingStorageLayout = TalkieMeetingCore.MeetingStorageLayout
public typealias MeetingSessionLease = TalkieMeetingCore.MeetingSessionLease
public typealias MeetingClockRun = TalkieMeetingCore.MeetingClockRun
public typealias MeetingCommittedSegment = TalkieMeetingCore.MeetingCommittedSegment
public typealias MeetingTapScopeKind = TalkieMeetingCore.MeetingTapScopeKind
public typealias MeetingFeedConfig = TalkieMeetingCore.MeetingFeedConfig
public typealias MeetingManifest = TalkieMeetingCore.MeetingManifest
public typealias MeetingUserNote = TalkieMeetingCore.MeetingUserNote
public typealias MeetingProcessingNode = TalkieMeetingCore.MeetingProcessingNode
public typealias MeetingNodeState = TalkieMeetingCore.MeetingNodeState
public typealias MeetingAnnotationChildJob = TalkieMeetingCore.MeetingAnnotationChildJob
public typealias MeetingProcessingRun = TalkieMeetingCore.MeetingProcessingRun
public typealias MeetingFinalizedTrack = TalkieMeetingCore.MeetingFinalizedTrack

// MARK: Durability

public typealias MeetingSegmentSink = TalkieMeetingCore.MeetingSegmentSink
public typealias MeetingWriterGap = TalkieMeetingCore.MeetingWriterGap
public typealias CommittedSegmentWriterConfiguration = TalkieMeetingCore.CommittedSegmentWriterConfiguration
public typealias CommittedSegmentWriterCallbacks = TalkieMeetingCore.CommittedSegmentWriterCallbacks
public typealias MeetingWriterSummary = TalkieMeetingCore.MeetingWriterSummary
public typealias CommittedSegmentWriter = TalkieMeetingCore.CommittedSegmentWriter
public typealias DurableFileError = TalkieMeetingCore.DurableFileError
public typealias DurableFile = TalkieMeetingCore.DurableFile
public typealias MeetingManifestStoreError = TalkieMeetingCore.MeetingManifestStoreError
public typealias MeetingManifestLoad = TalkieMeetingCore.MeetingManifestLoad
public typealias MeetingManifestStore = TalkieMeetingCore.MeetingManifestStore
public typealias MeetingObjectProbe = TalkieMeetingCore.MeetingObjectProbe
public typealias ReconciliationAction = TalkieMeetingCore.ReconciliationAction
public typealias MeetingReconciliationPlan = TalkieMeetingCore.MeetingReconciliationPlan
public typealias MeetingReconciliationInput = TalkieMeetingCore.MeetingReconciliationInput
public typealias MeetingReconciler = TalkieMeetingCore.MeetingReconciler
public typealias MeetingSegmentJournal = TalkieMeetingCore.MeetingSegmentJournal
public typealias MeetingSegmentValidation = TalkieMeetingCore.MeetingSegmentValidation
public typealias MeetingSegmentValidationError = TalkieMeetingCore.MeetingSegmentValidationError
public typealias MeetingSegmentValidator = TalkieMeetingCore.MeetingSegmentValidator
public typealias MeetingSegmentFile = TalkieMeetingCore.MeetingSegmentFile
public typealias MeetingSessionArtifacts = TalkieMeetingCore.MeetingSessionArtifacts
public typealias MeetingSessionLockError = TalkieMeetingCore.MeetingSessionLockError
public typealias MeetingSessionLock = TalkieMeetingCore.MeetingSessionLock
public typealias MeetingWAVFormat = TalkieMeetingCore.MeetingWAVFormat
public typealias MeetingWAVInfo = TalkieMeetingCore.MeetingWAVInfo
public typealias MeetingWAVError = TalkieMeetingCore.MeetingWAVError
public typealias MeetingWAVInspector = TalkieMeetingCore.MeetingWAVInspector
public typealias MeetingWAVWriter = TalkieMeetingCore.MeetingWAVWriter
public typealias MeetingCaptureSource = TalkieMeetingCore.MeetingCaptureSource
public typealias MeetingWriterPacket = TalkieMeetingCore.MeetingWriterPacket
public typealias MeetingWriterTelemetry = TalkieMeetingCore.MeetingWriterTelemetry

// MARK: Session

public typealias MeetingFeedActivityTracker = TalkieMeetingCore.MeetingFeedActivityTracker

#if os(macOS)
public typealias MeetingStopReason = TalkieMeetingCore.MeetingStopReason
public typealias MeetingCaptureSessionError = TalkieMeetingCore.MeetingCaptureSessionError
public typealias MeetingCaptureStatus = TalkieMeetingCore.MeetingCaptureStatus
public typealias MeetingCaptureStopResult = TalkieMeetingCore.MeetingCaptureStopResult
public typealias MeetingMicPacket = TalkieMeetingCore.MeetingMicPacket
public typealias MeetingMicSourceHealth = TalkieMeetingCore.MeetingMicSourceHealth
public typealias MeetingMicSource = TalkieMeetingCore.MeetingMicSource
public typealias MeetingMicRouteDeliveryGate = TalkieMeetingCore.MeetingMicRouteDeliveryGate
public typealias MeetingMicInputRoutePolicy = TalkieMeetingCore.MeetingMicInputRoutePolicy
public typealias MeetingMicRouteObservationGate = TalkieMeetingCore.MeetingMicRouteObservationGate
public typealias MeetingMicRestartGate = TalkieMeetingCore.MeetingMicRestartGate
@available(macOS 14.4, *)
public typealias MeetingCaptureSession = TalkieMeetingCore.MeetingCaptureSession
public typealias MeetingRecorderFiles = TalkieMeetingCore.MeetingRecorderFiles
public typealias MeetingRecorderWire = TalkieMeetingCore.MeetingRecorderWire
public typealias MeetingRecorderSessionConfig = TalkieMeetingCore.MeetingRecorderSessionConfig
public typealias MeetingRecorderStatusFile = TalkieMeetingCore.MeetingRecorderStatusFile
public typealias MeetingRecorderCommand = TalkieMeetingCore.MeetingRecorderCommand
public typealias MeetingRecorderRequest = TalkieMeetingCore.MeetingRecorderRequest
public typealias MeetingRecorderResponse = TalkieMeetingCore.MeetingRecorderResponse
public typealias MeetingRecorderStartupTransaction = TalkieMeetingCore.MeetingRecorderStartupTransaction
public typealias MeetingRecorderLifecycleGate = TalkieMeetingCore.MeetingRecorderLifecycleGate
public typealias MeetingBootSession = TalkieMeetingCore.MeetingBootSession
public typealias MeetingRecorderResumeFence = TalkieMeetingCore.MeetingRecorderResumeFence
#endif

// MARK: Finalize

public typealias ClockMapper = TalkieMeetingCore.ClockMapper
public typealias MeetingFinalizer = TalkieMeetingCore.MeetingFinalizer
public typealias MeetingFinalizeDiskBudget = TalkieMeetingCore.MeetingFinalizeDiskBudget
public typealias MeetingDiskSpaceShortfall = TalkieMeetingCore.MeetingDiskSpaceShortfall

// MARK: Capture (macOS only)

#if os(macOS)
public typealias AudioProcessInfo = TalkieMeetingCore.AudioProcessInfo
public typealias AudioProcessRegistry = TalkieMeetingCore.AudioProcessRegistry
public typealias MeetingCaptureHealthMonitor = TalkieMeetingCore.MeetingCaptureHealthMonitor
public typealias MeetingHostClock = TalkieMeetingCore.MeetingHostClock
public typealias MeetingCapturePacket = TalkieMeetingCore.MeetingCapturePacket
public typealias MeetingCaptureRunTracker = TalkieMeetingCore.MeetingCaptureRunTracker
public typealias MeetingTapBinding = TalkieMeetingCore.MeetingTapBinding
public typealias SystemAudioTapError = TalkieMeetingCore.SystemAudioTapError
@available(macOS 14.4, *)
public typealias SystemAudioTapService = TalkieMeetingCore.SystemAudioTapService
#endif
