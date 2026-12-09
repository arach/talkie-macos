import Foundation

private let log = Log(.transcription)

/// One Meta Muse realtime WebSocket session for one meeting feed.
///
/// The caller must send signed 16-bit little-endian mono PCM at approximately
/// real-time pace. This transport intentionally does not buffer or pace audio:
/// that policy belongs to the coordinator beside the bounded capture fan-out.
public actor MetaMuseRealtimeSession: MeetingStreamingTranscriptionSession {
    public nonisolated let events: AsyncThrowingStream<MeetingStreamingTranscriptionEvent, Error>

    private enum State {
        case idle
        case connecting
        case streaming
        case finishingInput
        case resolvingClosure
        case finished
    }

    private let continuation: AsyncThrowingStream<MeetingStreamingTranscriptionEvent, Error>.Continuation
    private var apiKey: String?
    private let configuration: MetaMuseRealtimeConfiguration
    private let requestedSessionID: String?
    private let webSocketDelegate: MetaMuseRealtimeWebSocketDelegate
    private let urlSession: URLSession

    private var codec = MetaMuseRealtimeWireCodec()
    private var state = State.idle
    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?

    public init(
        apiKey: String,
        configuration: MetaMuseRealtimeConfiguration = .init(),
        requestedSessionID: String? = nil
    ) {
        let pair = AsyncThrowingStream<MeetingStreamingTranscriptionEvent, Error>.makeStream()
        let webSocketDelegate = MetaMuseRealtimeWebSocketDelegate()
        self.events = pair.stream
        self.continuation = pair.continuation
        self.apiKey = apiKey
        self.configuration = configuration
        self.requestedSessionID = requestedSessionID
        self.webSocketDelegate = webSocketDelegate
        self.urlSession = URLSession(
            configuration: .default,
            delegate: webSocketDelegate,
            delegateQueue: nil
        )

        pair.continuation.onTermination = { [weak self] _ in
            Task { await self?.cancel() }
        }
    }

    deinit {
        receiveTask?.cancel()
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        urlSession.invalidateAndCancel()
    }

    public func connect() async throws {
        guard state == .idle else {
            throw MetaMuseRealtimeError.alreadyConnected
        }
        state = .connecting

        let endpoint: URL
        let handshake: String
        do {
            endpoint = try MetaMuseRealtimeEndpoint.url(requestedSessionID: requestedSessionID)
            guard let apiKey else {
                throw MetaMuseRealtimeError.invalidAPIKey
            }
            handshake = try codec.handshakeMessage(apiKey: apiKey, configuration: configuration)
            self.apiKey = nil
        } catch {
            let failure = Self.normalized(error)
            fail(failure)
            throw failure
        }

        let socket = urlSession.webSocketTask(with: endpoint)
        webSocketTask = socket
        socket.resume()

        do {
            try await socket.send(.string(handshake))
            let response = try await socket.receive()
            guard case .string(let acknowledgement) = response else {
                throw MetaMuseRealtimeError.invalidHandshake
            }

            let providerSessionID = try codec.decodeHandshake(acknowledgement)
            state = .streaming
            continuation.yield(.connected(providerSessionID: providerSessionID))
            log.info("Meta meeting transcription connected", detail: providerSessionID)

            receiveTask = Task { [weak self] in
                await self?.receiveMessages()
            }
        } catch {
            let failure = await failureAfterSocketError(error, task: socket)
                ?? .closedBeforeEndInput
            fail(failure)
            throw failure
        }
    }

    public func sendPCM(_ data: Data) async throws {
        guard !data.isEmpty, data.count.isMultiple(of: MemoryLayout<Int16>.size) else {
            throw MetaMuseRealtimeError.invalidPCMByteCount(data.count)
        }
        guard state == .streaming, let webSocketTask else {
            if state == .finishingInput || state == .finished {
                throw MetaMuseRealtimeError.inputFinished
            }
            throw MetaMuseRealtimeError.notConnected
        }

        do {
            try await webSocketTask.send(.data(data))
        } catch {
            let failure = await failureAfterSocketError(error, task: webSocketTask)
                ?? .closedBeforeEndInput
            fail(failure)
            throw failure
        }
    }

    public func finishInput() async throws {
        guard state == .streaming, let webSocketTask else {
            if state == .finishingInput || state == .finished {
                throw MetaMuseRealtimeError.inputFinished
            }
            throw MetaMuseRealtimeError.notConnected
        }

        state = .finishingInput
        do {
            try await webSocketTask.send(.string(try codec.endStreamMessage()))
        } catch {
            let failure = await failureAfterSocketError(error, task: webSocketTask)
                ?? .closedBeforeEndInput
            fail(failure)
            throw failure
        }
    }

    public func cancel() async {
        guard state != .finished else { return }
        state = .finished
        receiveTask?.cancel()
        receiveTask = nil
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
        urlSession.invalidateAndCancel()
        continuation.finish()
    }

    private func receiveMessages() async {
        guard let webSocketTask else { return }

        while !Task.isCancelled {
            do {
                let message = try await webSocketTask.receive()
                guard case .string(let text) = message else {
                    // Meta currently sends only JSON text frames after the ack.
                    // A binary server frame is additive and safe to ignore.
                    continue
                }
                if let event = try codec.decodeServerMessage(text) {
                    continuation.yield(event)
                }
            } catch {
                if Task.isCancelled { return }
                await finishAfterSocketError(error, task: webSocketTask)
                return
            }
        }
    }

    private func finishAfterSocketError(
        _ error: Error,
        task webSocketTask: URLSessionWebSocketTask
    ) async {
        guard state != .finished else { return }
        if let providerError = error as? MetaMuseRealtimeError {
            webSocketTask.cancel(with: .goingAway, reason: nil)
            fail(providerError)
            return
        }

        let wasFinishingInput = state == .finishingInput
        state = .resolvingClosure
        let failure = await failureAfterSocketError(
            error,
            task: webSocketTask,
            wasFinishingInput: wasFinishingInput
        )
        guard state != .finished else { return }

        if failure == nil {
            finishSuccessfully()
        } else if let failure {
            fail(failure)
        }
    }

    private func failureAfterSocketError(
        _ error: Error,
        task webSocketTask: URLSessionWebSocketTask,
        wasFinishingInput: Bool = false
    ) async -> MetaMuseRealtimeError? {
        if let providerError = error as? MetaMuseRealtimeError {
            return providerError
        }

        guard let closure = await webSocketDelegate.observation(
            for: webSocketTask.taskIdentifier
        ) else {
            return Self.normalized(error)
        }

        if closure.code == URLSessionWebSocketTask.CloseCode.normalClosure.rawValue {
            return wasFinishingInput ? nil : .closedBeforeEndInput
        }
        return .abnormalClosure(code: closure.code, reason: closure.reason)
    }

    private func finishSuccessfully() {
        state = .finished
        receiveTask = nil
        webSocketTask = nil
        urlSession.finishTasksAndInvalidate()
        continuation.finish()
    }

    private func fail(_ error: MetaMuseRealtimeError) {
        state = .finished
        receiveTask?.cancel()
        receiveTask = nil
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
        urlSession.invalidateAndCancel()
        continuation.finish(throwing: error)
        log.error("Meta meeting transcription disconnected", error: error)
    }

    private static func normalized(_ error: Error) -> MetaMuseRealtimeError {
        if let error = error as? MetaMuseRealtimeError {
            return error
        }
        return .transport(error.localizedDescription)
    }
}
