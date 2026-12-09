//
//  LatticesClient.swift
//  TalkieAgent
//
//  Minimal client for the Lattices daemon (ws://127.0.0.1:9399): one
//  JSON-RPC call per connection, per its wire protocol. Lattices focuses a
//  window by id across Spaces, which plain AX raising cannot.
//

import Foundation
import TalkieKit

private let logger = Log(.system)

enum LatticesClient {
    private static let endpoint = URL(string: "ws://127.0.0.1:9399")!
    private static let timeout: Duration = .milliseconds(1500)

    /// Focus a window by CGWindowID, switching Spaces if needed. False when
    /// Lattices isn't running or couldn't focus it.
    static func focusWindow(_ windowID: UInt32) async -> Bool {
        await call("window.focus", params: ["wid": windowID])
    }

    /// Resolve a window by app and title substring, then focus it.
    static func focusWindow(app: String, title: String?) async -> Bool {
        var params: [String: Any] = ["app": app, "treatment": "execute", "capture": false, "source": "talkie.places"]
        if let title { params["title"] = title }
        return await call("computer.focusWindow", params: params)
    }

    private static func call(_ method: String, params: [String: Any]) async -> Bool {
        let request: [String: Any] = ["id": UUID().uuidString, "method": method, "params": params]
        guard let body = try? JSONSerialization.data(withJSONObject: request),
              let text = String(data: body, encoding: .utf8) else { return false }

        let task = URLSession.shared.webSocketTask(with: endpoint)
        task.resume()
        defer { task.cancel(with: .goingAway, reason: nil) }

        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                do {
                    try await task.send(.string(text))
                    let message = try await task.receive()
                    let data: Data? = switch message {
                    case .string(let string): string.data(using: .utf8)
                    case .data(let data): data
                    @unknown default: nil
                    }
                    guard let data,
                          let response = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
                    if let error = response["error"] as? String {
                        logger.info("Lattices \(method) failed: \(error)")
                        return false
                    }
                    if let result = response["result"] as? [String: Any], let ok = result["ok"] as? Bool {
                        return ok
                    }
                    return true
                } catch {
                    // Lattices not running: connection refused. Expected.
                    return false
                }
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }
}
