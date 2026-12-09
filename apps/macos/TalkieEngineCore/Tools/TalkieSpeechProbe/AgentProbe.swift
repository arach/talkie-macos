import Foundation
import TalkieKit

@MainActor final class AgentProbe {
    private let connection: NSXPCConnection
    init(voxTest: Bool = false) {
        connection = NSXPCConnection(machServiceName: TalkieHelper.agent.xpcServiceName(for: .dev, voxTest: voxTest))
        connection.remoteObjectInterface = NSXPCInterface(with: TalkieAgentXPCServiceProtocol.self)
        connection.resume()
    }
    deinit { connection.invalidate() }
    func status() async throws -> [String: Any] {
        let data: Data = try await request { proxy, done in proxy.getStatus { done($0, $0 == nil ? "Agent returned no status" : nil) } }
        guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ProbeError.message("Invalid Agent status") }
        return result
    }
    func request<Value: Sendable>(timeout: Duration = .seconds(150), _ body: (TalkieAgentXPCServiceProtocol, @escaping @Sendable (Value?, String?) -> Void) -> Void) async throws -> Value {
        guard let value = try await optionalRequest(timeout: timeout, body) else { throw ProbeError.message("Agent returned no value") }
        return value
    }
    func optionalRequest<Value: Sendable>(timeout: Duration = .seconds(150), _ body: (TalkieAgentXPCServiceProtocol, @escaping @Sendable (Value?, String?) -> Void) -> Void) async throws -> Value? {
        try await withCheckedThrowingContinuation { continuation in
            let gate = ProbeReplyGate<Value>(continuation)
            let deadlineTask = Task {
                do { try await Task.sleep(for: timeout); gate.finish(nil, "Agent request timed out") } catch { }
            }
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ error in
                deadlineTask.cancel(); gate.finish(nil, error.localizedDescription)
            }) as? TalkieAgentXPCServiceProtocol else { deadlineTask.cancel(); gate.finish(nil, "Dev Agent XPC is unavailable"); return }
            body(proxy) { value, error in deadlineTask.cancel(); gate.finish(value, error) }
        }
    }
}
