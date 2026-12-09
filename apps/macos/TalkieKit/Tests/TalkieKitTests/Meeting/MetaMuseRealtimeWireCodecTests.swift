import Foundation
import Testing
@testable import TalkieKit

@Suite("Meta Muse realtime wire codec")
struct MetaMuseRealtimeWireCodecTests {
    @Test("handshake matches Meta's documented realtime schema")
    func handshakeSchema() throws {
        var codec = MetaMuseRealtimeWireCodec()
        let message = try codec.handshakeMessage(
            apiKey: "secret-key",
            configuration: MetaMuseRealtimeConfiguration(
                audioEncoding: .pcm24kHz,
                mode: .diarization,
                partialMode: .cumulative,
                emitAudioProgress: true,
                keywords: ["Talkie", "Arach"],
                languageBias: ["English", "French"],
                zeroDataRetentionOverride: true
            )
        )

        let object = try #require(
            JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: Any]
        )
        let authorization = try #require(object["authorization"] as? [String: Any])

        #expect(authorization["accessToken"] as? String == "Bearer secret-key")
        #expect(object["audioEncoding"] as? String == "PCM_24KHZ")
        #expect(object["model"] as? String == "muse-voice-transcribe-1.0")
        #expect(object["mode"] as? String == "DIARIZATION")
        #expect(object["partialMode"] as? String == "CUMULATIVE")
        #expect(object["emitAudioProgress"] as? Bool == true)
        #expect(object["keywords"] as? [String] == ["Talkie", "Arach"])
        #expect(object["languageBias"] as? [String] == ["English", "French"])
        #expect(object["zdrOverride"] as? Bool == true)
    }

    @Test("endpoint puts the requested id in a query item")
    func endpointSessionID() throws {
        let url = try MetaMuseRealtimeEndpoint.url(requestedSessionID: "meeting/remote mix")
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))

        #expect(components.scheme == "wss")
        #expect(components.host == "api.meta.ai")
        #expect(components.path == "/v1/asr/realtime")
        #expect(components.queryItems == [URLQueryItem(name: "sessionId", value: "meeting/remote mix")])
    }

    @Test("handshake acknowledgement must have a session id and no event type")
    func handshakeAcknowledgement() throws {
        let codec = MetaMuseRealtimeWireCodec()

        #expect(try codec.decodeHandshake(#"{"sessionId":"meta-session"}"#) == "meta-session")
        #expect(throws: MetaMuseRealtimeError.invalidHandshake) {
            try codec.decodeHandshake(#"{"type":"speechStart","sessionId":"meta-session"}"#)
        }
    }

    @Test("handshake rejection preserves Meta's error and session id")
    func handshakeRejection() {
        let codec = MetaMuseRealtimeWireCodec()

        #expect(throws: MetaMuseRealtimeError.server(
            message: "invalid access token",
            sessionID: "meta-session"
        )) {
            try codec.decodeHandshake(
                #"{"type":"error","message":"invalid access token","sessionId":"meta-session"}"#
            )
        }
    }

    @Test("handshake does not duplicate Bearer or encode absent options as null")
    func handshakeOptionalFields() throws {
        var codec = MetaMuseRealtimeWireCodec()
        let message = try codec.handshakeMessage(
            apiKey: "Bearer secret-key",
            configuration: .init(
                keywords: nil,
                languageBias: nil,
                zeroDataRetentionOverride: nil
            )
        )
        let object = try #require(
            JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: Any]
        )
        let authorization = try #require(object["authorization"] as? [String: Any])

        #expect(authorization["accessToken"] as? String == "Bearer secret-key")
        #expect(!object.keys.contains("keywords"))
        #expect(!object.keys.contains("languageBias"))
        #expect(!object.keys.contains("zdrOverride"))
    }

    @Test("partials follow the most recently opened turn when turns overlap")
    func overlappingTurnPartials() throws {
        var codec = MetaMuseRealtimeWireCodec()

        #expect(try codec.decodeServerMessage(
            #"{"type":"speechStart","turnId":1,"audioProcessedMs":1200}"#
        ) == .speechStarted(turnID: 1, audioProcessedMilliseconds: 1_200))
        #expect(try codec.decodeServerMessage(
            #"{"type":"transcript","transcript":"first","final":false,"audioProcessedMs":1500}"#
        ) == .transcript(
            turnID: 1,
            text: "first",
            isFinal: false,
            audioProcessedMilliseconds: 1_500
        ))

        _ = try codec.decodeServerMessage(
            #"{"type":"speechStart","turnId":2,"audioProcessedMs":1600}"#
        )
        _ = try codec.decodeServerMessage(
            #"{"type":"speechComplete","turnId":1,"transcript":"First.","audioProcessedMs":1700}"#
        )

        #expect(try codec.decodeServerMessage(
            #"{"type":"transcript","transcript":"second","final":false,"audioProcessedMs":1800}"#
        ) == .transcript(
            turnID: 2,
            text: "second",
            isFinal: false,
            audioProcessedMilliseconds: 1_800
        ))

        _ = try codec.decodeServerMessage(
            #"{"type":"speechComplete","turnId":2,"transcript":"Second.","audioProcessedMs":1900}"#
        )

        #expect(try codec.decodeServerMessage(
            #"{"type":"transcript","transcript":"first continued","final":false,"audioProcessedMs":2000}"#
        ) == .transcript(
            turnID: nil,
            text: "first continued",
            isFinal: false,
            audioProcessedMilliseconds: 2_000
        ))
    }

    @Test("completion of a newer overlapping turn restores the older active turn")
    func overlappingTurnFallback() throws {
        var codec = MetaMuseRealtimeWireCodec()

        _ = try codec.decodeServerMessage(
            #"{"type":"speechStart","turnId":1,"audioProcessedMs":1200}"#
        )
        _ = try codec.decodeServerMessage(
            #"{"type":"speechStart","turnId":2,"audioProcessedMs":1600}"#
        )
        _ = try codec.decodeServerMessage(
            #"{"type":"speechComplete","turnId":2,"transcript":"Second.","audioProcessedMs":1900}"#
        )

        #expect(try codec.decodeServerMessage(
            #"{"type":"transcript","transcript":"first continued","final":false,"audioProcessedMs":2000}"#
        ) == .transcript(
            turnID: 1,
            text: "first continued",
            isFinal: false,
            audioProcessedMilliseconds: 2_000
        ))
    }

    @Test("partials are unassigned while multiple turns remain active")
    func ambiguousOverlappingPartials() throws {
        var codec = MetaMuseRealtimeWireCodec()

        _ = try codec.decodeServerMessage(
            #"{"type":"speechStart","turnId":1,"audioProcessedMs":1200}"#
        )
        _ = try codec.decodeServerMessage(
            #"{"type":"speechStart","turnId":2,"audioProcessedMs":1600}"#
        )

        #expect(try codec.decodeServerMessage(
            #"{"type":"transcript","transcript":"ambiguous","final":false,"audioProcessedMs":1800}"#
        ) == .transcript(
            turnID: nil,
            text: "ambiguous",
            isFinal: false,
            audioProcessedMilliseconds: 1_800
        ))
    }

    @Test("speech end keeps a turn active until speech complete")
    func partialAfterSpeechEnd() throws {
        var codec = MetaMuseRealtimeWireCodec()

        _ = try codec.decodeServerMessage(
            #"{"type":"speechStart","turnId":4,"audioProcessedMs":1200}"#
        )
        _ = try codec.decodeServerMessage(
            #"{"type":"speechEnd","turnId":4,"audioProcessedMs":1600}"#
        )

        #expect(try codec.decodeServerMessage(
            #"{"type":"transcript","transcript":"finalizing","final":true,"audioProcessedMs":1800}"#
        ) == .transcript(
            turnID: 4,
            text: "finalizing",
            isFinal: true,
            audioProcessedMilliseconds: 1_800
        ))
    }

    @Test("diarization, completion, and progress events preserve turn-level data")
    func diarizationEvents() throws {
        var codec = MetaMuseRealtimeWireCodec()

        #expect(try codec.decodeServerMessage(
            #"{"type":"speaker","label":"A","audioProcessedMs":2300}"#
        ) == .speaker(label: "A", audioProcessedMilliseconds: 2_300))
        #expect(try codec.decodeServerMessage(
            #"{"type":"speechComplete","turnId":7,"transcript":"Ship it.","audioProcessedMs":2600}"#
        ) == .turnCompleted(
            turnID: 7,
            text: "Ship it.",
            audioProcessedMilliseconds: 2_600
        ))
        #expect(try codec.decodeServerMessage(
            #"{"type":"audioProgress","audioProcessedMs":3000}"#
        ) == .audioProgress(milliseconds: 3_000))
    }

    @Test("unknown additive events are ignored")
    func unknownEvents() throws {
        var codec = MetaMuseRealtimeWireCodec()
        #expect(try codec.decodeServerMessage(#"{"type":"futureEvent","value":42}"#) == nil)
    }

    @Test("server errors retain the provider session id")
    func serverError() {
        var codec = MetaMuseRealtimeWireCodec()
        #expect(throws: MetaMuseRealtimeError.server(
            message: "rate limit reached",
            sessionID: "meta-session"
        )) {
            try codec.decodeServerMessage(
                #"{"type":"error","message":"rate limit reached","sessionId":"meta-session"}"#
            )
        }
    }

    @Test("client end marker half-closes input")
    func endStreamMarker() throws {
        let codec = MetaMuseRealtimeWireCodec()
        let message = try codec.endStreamMessage()
        let object = try #require(
            JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: String]
        )
        #expect(object == ["type": "endStream"])
    }

    @Test("only Meta retryable close codes and transport failures retry")
    func retryClassification() {
        #expect(MetaMuseRealtimeError.abnormalClosure(code: 1011, reason: nil).isRetryable)
        #expect(MetaMuseRealtimeError.abnormalClosure(code: 1013, reason: nil).isRetryable)
        #expect(!MetaMuseRealtimeError.abnormalClosure(code: 1008, reason: nil).isRetryable)
        #expect(MetaMuseRealtimeError.transport("offline").isRetryable)
        #expect(!MetaMuseRealtimeError.closedBeforeEndInput.isRetryable)
        #expect(!MetaMuseRealtimeError.server(message: "bad key", sessionID: nil).isRetryable)
    }

    @Test("session rejects empty and incomplete Int16 PCM before connecting")
    func invalidPCMByteCount() async {
        let session = MetaMuseRealtimeSession(apiKey: "unused")

        await #expect(throws: MetaMuseRealtimeError.invalidPCMByteCount(0)) {
            try await session.sendPCM(Data())
        }
        await #expect(throws: MetaMuseRealtimeError.invalidPCMByteCount(3)) {
            try await session.sendPCM(Data(repeating: 0, count: 3))
        }

        await session.cancel()
    }
}
