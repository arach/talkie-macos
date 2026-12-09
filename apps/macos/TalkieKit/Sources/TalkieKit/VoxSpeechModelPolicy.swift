import Foundation

public enum VoxSpeechModelPolicy {
    /// Live PCM default. Apple's on-device SpeechAnalyzer streams the preview.
    public static let defaultModelId = "apple:speech-transcriber"

    /// Default file ASR retains Vox's pinned Parakeet v3 conversion.
    public static let batchModelId = "parakeet:v3"

    public static let cohereNanoModelId = "cohere:transcribe-2-nano"

    /// Optional local file ASR. Granite does not accept live PCM sessions.
    public static let graniteModelId = "granite:speech-5.0-470m-q8"

    public static func isFinalTranscriptModel(_ id: String) -> Bool {
        id == batchModelId || id == graniteModelId || id == cohereNanoModelId
    }

    /// Keep the persisted final-model choice separate from the live preview.
    public static func resolveStreaming(_ modelId: String) -> String {
        let selected = resolve(modelId)
        return isFinalTranscriptModel(selected) ? defaultModelId : selected
    }

    /// Batch calls must not inherit a persisted live/streaming selection.
    public static func resolveBatch(_ modelId: String) -> String {
        let live = resolve(modelId)
        if live == defaultModelId || live.hasPrefix("nemotron:") || live.hasPrefix("parakeet:eou-") {
            return batchModelId
        }
        return modelId
    }

    /// Migrate older selections while retaining explicit supported choices.
    /// Call resolveStreaming only when opening a live preview, not when saving.
    public static func resolve(_ modelId: String) -> String {
        if modelId == "vox:default" || modelId == "nemotron:unified-560ms" || modelId.hasPrefix("whisper:") || ["parakeet:v3", "parakeet:v2", "parakeet:110m", "parakeet:ja", "parakeet:zh", "parakeet:ja-ctc"].contains(modelId) || ["v3", "v2", "110m", "ja", "openai_whisper-tiny", "openai_whisper-base", "openai_whisper-small", "distil-whisper_distil-large-v3"].contains(modelId) {
            return defaultModelId
        }
        return modelId
    }

    /// Match the persisted Apple preview choice to its Parakeet catalog row.
    public static func selectionModelId(_ modelId: String) -> String {
        let selected = resolve(modelId)
        return selected == defaultModelId ? batchModelId : selected
    }

    /// The Apple preview is paired with the default Parakeet final model,
    /// rather than exposed as a second final-transcript choice.
    public static func isSelectable(modelId: String, backend: String) -> Bool {
        isFinalTranscriptModel(modelId) || backend == "coreml-streaming"
    }

    public static func selectionName(_ modelId: String, fallback: String) -> String {
        if modelId == defaultModelId || modelId == batchModelId { return "Parakeet v3" }
        if modelId == cohereNanoModelId { return "Cohere Nano" }
        if modelId == graniteModelId { return "Granite Speech 470M Q8 (Experimental)" }
        return fallback
    }

    public static func selectionDetail(_ modelId: String) -> String {
        if modelId == cohereNanoModelId { return "Apple live preview; Cohere Nano final transcript" }
        if modelId == graniteModelId { return "Apple live preview; Granite final transcript (segmented for long recordings)" }
        if modelId == defaultModelId || modelId == batchModelId { return "Apple live preview; Parakeet final transcript" }
        return "Live preview; Parakeet final transcript"
    }
}
