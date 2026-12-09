import AVFoundation
import Observation
import TalkieKit

private let logger = Log(.audio)

/// Vox generates audio; Talkie owns only playback and persistence.
@MainActor @Observable
final class SpeechSynthesisService: NSObject, AVAudioPlayerDelegate {
    static let shared = SpeechSynthesisService()
    var isSpeaking = false
    var selectedVoiceIdentifier: String?
    var speechRate: Float = AVSpeechUtteranceDefaultSpeechRate
    var speechPitch: Float = 1
    var speechVolume: Float = 1
    private(set) var lastError: String?
    private var player: AVAudioPlayer?
    private var generationTask: Task<Void, Never>?
    private var completionHandler: (() -> Void)?
    private var generation = UUID()
    private let client = VoxSpeechClient(clientId: "talkie-readout")

    override init() {
        super.init()
        let saved = SettingsManager.shared.selectedTTSVoiceId
        selectedVoiceIdentifier = saved.hasPrefix("com.apple.voice") ? saved : nil
    }

    func speak(_ text: String, completion: (() -> Void)? = nil) {
        stop()
        guard !text.isEmpty else { completion?(); return }
        completionHandler = completion
        isSpeaking = true
        lastError = nil
        let token = generation
        generationTask = Task { [weak self] in
            guard let self else { return }
            do {
                let data = try await self.systemAudio(text)
                try Task.checkCancellation()
                guard token == self.generation else { return }
                let player = try AVAudioPlayer(data: data)
                player.delegate = self
                player.volume = self.speechVolume
                self.player = player
                guard player.play() else { throw SpeechError.generationFailed }
            } catch {
                guard token == self.generation else { return }
                self.lastError = error.localizedDescription
                logger.error("Vox readout failed", error: error)
                self.finish()
            }
        }
    }
    func speakAsync(_ text: String) async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in speak(text) { continuation.resume() } }
        } onCancel: { Task { @MainActor in self.stop() } }
    }
    func stop() {
        generation = UUID()
        generationTask?.cancel()
        generationTask = nil
        player?.stop()
        player = nil
        finish()
    }
    func pause() { player?.pause() }
    func resume() { player?.play() }
    private func finish() {
        isSpeaking = false
        let completion = completionHandler
        completionHandler = nil
        completion?()
    }
    private func systemAudio(_ text: String) async throws -> Data {
        guard speechPitch == 1 else { throw CloudTTSError.requestFailed("Vox does not support pitch adjustment. Set speech pitch to 1.") }
        return try await client.synthesize(text: text, modelId: "avspeech:system", voiceId: selectedVoiceIdentifier, speed: Double(speechRate / AVSpeechUtteranceDefaultSpeechRate))
    }
    func generateAudioFile(from text: String, to url: URL) async throws {
        let data = try await systemAudio(text)
        try Task.checkCancellation()
        try data.write(to: url, options: .atomic)
    }
    func estimatedDuration(for text: String) -> TimeInterval {
        Double(text.split(separator: " ").count) / (150 * Double(speechRate / AVSpeechUtteranceDefaultSpeechRate)) * 60
    }
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            guard self.player === player else { return }
            self.player = nil
            self.finish()
        }
    }
}

enum SpeechError: LocalizedError {
    case generationFailed
    case noAudioData
    case bufferCreationFailed

    var errorDescription: String? {
        switch self {
        case .generationFailed: return "Failed to generate speech audio"
        case .noAudioData: return "No audio data was generated"
        case .bufferCreationFailed: return "Failed to create audio buffer"
        }
    }
}


enum CloudTTSError: LocalizedError {
    case missingElevenLabsKey
    case missingOpenAIKey
    case requestFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingElevenLabsKey:
            return "Add an ElevenLabs API key in Settings to use that voice."
        case .missingOpenAIKey:
            return "Add an OpenAI API key in Settings to use that voice."
        case .requestFailed(let message):
            return message
        }
    }
}

enum TTSService {
    static func synthesizeElevenLabs(text: String, voiceId: String, apiKey: String?) async throws -> URL {
        guard let apiKey, !apiKey.isEmpty else { throw CloudTTSError.missingElevenLabsKey }
        return try await synthesize(text: text, modelId: "eleven_flash_v2_5", voiceId: voiceId, credentials: ["ELEVENLABS_API_KEY": apiKey])
    }
    static func synthesizeOpenAI(text: String, voice: String, apiKey: String?) async throws -> URL {
        guard let apiKey, !apiKey.isEmpty else { throw CloudTTSError.missingOpenAIKey }
        return try await synthesize(text: text, modelId: "gpt-4o-mini-tts", voiceId: voice, credentials: ["OPENAI_API_KEY": apiKey])
    }
    private static func synthesize(text: String, modelId: String, voiceId: String, credentials: [String: String]) async throws -> URL {
        let data = try await VoxSpeechClient(clientId: "talkie-tts").synthesize(text: text, modelId: modelId, voiceId: voiceId, credentials: credentials)
        try Task.checkCancellation()
        let url = URL.temporaryDirectory.appending(path: "talkie-tts-\(UUID().uuidString).wav")
        try data.write(to: url, options: .atomic)
        return url
    }
}
