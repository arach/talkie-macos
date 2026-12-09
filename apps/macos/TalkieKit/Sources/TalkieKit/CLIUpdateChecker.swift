//
//  CLIUpdateChecker.swift
//  TalkieKit
//
//  Tracks the installed `talkie` CLI version against npm latest, so both
//  Talkie and TalkieAgent can nudge when the CLI goes stale.
//

import Foundation
import SwiftUI

// MARK: - CLI Update Checker

@MainActor @Observable
public final class CLIUpdateChecker {
    public static let shared = CLIUpdateChecker()

    private static let registryURL = URL(
        string: "https://registry.npmjs.org/@talkie%2fcli/latest"
    )!

    /// Command that updates a globally installed CLI.
    public let updateCommand = "npm i -g @talkie/cli"

    // State
    public private(set) var installedVersion: String?
    public private(set) var installedPath: String?
    public private(set) var latestVersion: String?
    public private(set) var isChecking = false
    public private(set) var lastChecked: Date?

    @ObservationIgnored @AppStorage("cliUpdateChecker.lastCheckTime") private var lastCheckTimeInterval: Double = 0
    @ObservationIgnored @AppStorage("cliUpdateChecker.latestVersion") private var cachedLatestVersion: String = ""

    private let log = Log(.system)
    private let checkInterval: TimeInterval = 24 * 60 * 60

    public var updateAvailable: Bool {
        guard let installedVersion, let latestVersion else { return false }
        return latestVersion.compare(installedVersion, options: .numeric) == .orderedDescending
    }

    private init() {
        latestVersion = cachedLatestVersion.isEmpty ? nil : cachedLatestVersion
    }

    // MARK: - Public API

    /// Check for CLI updates (respects the 24h interval). Always refreshes
    /// the detected install, which is just a filesystem read.
    public func checkIfNeeded() async {
        detectInstall()

        let lastCheck = Date(timeIntervalSince1970: lastCheckTimeInterval)
        if Date().timeIntervalSince(lastCheck) < checkInterval {
            return
        }

        await check()
    }

    /// Force check (ignores interval).
    public func check() async {
        guard !isChecking else { return }
        isChecking = true
        defer {
            isChecking = false
            lastChecked = Date()
            lastCheckTimeInterval = Date().timeIntervalSince1970
        }

        detectInstall()

        do {
            var request = URLRequest(url: Self.registryURL)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.timeoutInterval = 5

            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw URLError(.badServerResponse)
            }

            struct Latest: Decodable { let version: String }
            let latest = try JSONDecoder().decode(Latest.self, from: data).version
            latestVersion = latest
            cachedLatestVersion = latest

            if updateAvailable {
                log.info("CLI update available: \(installedVersion ?? "?") → \(latest)")
            }
        } catch {
            log.debug("CLI update check failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Install Detection

    /// Finds the installed CLI by resolving `talkie` bin symlinks back to
    /// their package.json. Covers npm (`~/.local`), bun (`~/.bun`), and
    /// Homebrew prefix layouts without spawning a process.
    private func detectInstall() {
        let home = NSHomeDirectory()
        let candidates = [
            "\(home)/.local/bin/talkie",
            "\(home)/.bun/bin/talkie",
            "/opt/homebrew/bin/talkie",
            "/usr/local/bin/talkie",
        ]

        for binPath in candidates {
            guard let version = Self.versionForBin(at: binPath) else { continue }
            installedVersion = version
            installedPath = binPath
            return
        }

        installedVersion = nil
        installedPath = nil
    }

    private static func versionForBin(at binPath: String) -> String? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: binPath) else { return nil }

        // bin/talkie is typically a symlink into .../node_modules/@talkie/cli/dist/index.js
        let resolved = URL(fileURLWithPath: binPath).resolvingSymlinksInPath()
        let packageJSON = resolved
            .deletingLastPathComponent()
            .appending(path: "../package.json")
            .standardized
            .path

        guard let data = fm.contents(atPath: packageJSON),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = object["version"] as? String else {
            return nil
        }
        return version
    }
}
