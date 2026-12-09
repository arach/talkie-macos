import Foundation

/// Talkie's existing meeting workflow contract over the shared private Vox host.
/// Uploads, vendor parsing, credential scope and cancellation belong to Vox.
public actor VoxAnnotationProvider: TranscriptAnnotationProvider {
    public nonisolated let id: String
    public nonisolated let capabilities: AnnotationCapabilities
    private let kind: AnnotationProviderKind
    private let apiKey: String
    private let client: VoxSpeechClient
    private var results: [String: AnnotationResult] = [:]

    public init(kind: AnnotationProviderKind, apiKey: String,
                client: VoxSpeechClient = VoxSpeechClient(clientId: "talkie-meeting-annotation")) {
        self.kind = kind
        self.apiKey = apiKey
        self.client = client
        self.id = kind.runProviderID
        self.capabilities = AnnotationCapabilities(
            supportsDiarization: true, supportsAudioEvents: kind == .elevenlabs,
            maxDuration: 10 * 60 * 60, maxFileBytes: 2_000_000_000,
            costPerAudioHourUSD: kind.costPerAudioHourUSD, supportsIdempotencyKey: false)
    }

    public func submit(_ request: AnnotationRequest) async throws -> AnnotationJob {
        try Task.checkCancellation()
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.missingAPIKey }
        guard request.trackURL.isFileURL,
              !request.tagAudioEvents || capabilities.supportsAudioEvents,
              request.speakerCountHint == nil || (kind == .elevenlabs && request.diarize && (1...32).contains(request.speakerCountHint ?? 0)) else {
            throw Failure.unsupportedRequest
        }
        let data = try await client.annotate(path: request.trackURL.path, modelId: kind.voxModelID,
            credentials: [kind.voxCredentialName: apiKey], diarize: request.diarize,
            tagAudioEvents: request.tagAudioEvents, languageCode: request.languageHint, numSpeakers: request.speakerCountHint)
        try Task.checkCancellation()
        let response = try JSONDecoder().decode(VoxAnnotationResponse.self, from: data)
        guard response.modelId == kind.voxModelID else { throw Failure.invalidResponse }
        let result = try response.meetingResult(feed: request.feed, diarize: request.diarize, evidence: data)
        let localID = UUID().uuidString
        results[localID] = result
        return AnnotationJob(providerRequestID: response.providerRequestId, feed: request.feed, submittedAt: Date(), localID: localID)
    }

    public func result(for job: AnnotationJob) async throws -> AnnotationResult? {
        guard let localID = job.localID else { return nil }
        // The ingest owner persists each returned result. Do not retain completed
        // meeting transcripts for the lifetime of a shared provider instance.
        return results.removeValue(forKey: localID)
    }

    public enum Failure: Error, LocalizedError, Sendable {
        case missingAPIKey, unsupportedRequest, invalidResponse
        public var errorDescription: String? {
            switch self {
            case .missingAPIKey: "The selected meeting annotation provider requires an API key."
            case .unsupportedRequest: "The selected Vox annotation model does not support this request."
            case .invalidResponse: "Vox returned invalid meeting annotation evidence."
            }
        }
    }
}
