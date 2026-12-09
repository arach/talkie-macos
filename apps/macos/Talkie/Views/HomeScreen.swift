//
//  HomeScreen.swift
//  Talkie
//
//  Main home dashboard showing stats, recent activity, and quick actions
//

import SwiftUI
import Combine
import AppKit
import TalkieKit

// MARK: - Unified Activity Item

enum ActivityItemType {
    case memo
    case dictation
}

struct UnifiedActivityItem: Identifiable {
    let id: String
    let type: ActivityItemType
    let title: String
    let preview: String?
    let date: Date
    let appName: String?
    let appBundleID: String?
    let isSuccess: Bool

    // Original reference (for dictations only - memos navigate by ID)
    var dictation: Dictation?
}

// MARK: - Home Screen

struct HomeScreen: View {
    @Environment(\.navigationState) private var navigationState
    @Binding var selectedSection: NavigationSection?

    init(selectedSection: Binding<NavigationSection?> = .constant(.home)) {
        _selectedSection = selectedSection
    }

    var body: some View {
        HomeView(
            selectedSection: $selectedSection,
            onStartRecording: {
                navigationState.navigate(to: .recordings)
                NotificationCenter.default.post(name: .init("ShowRecordingView"), object: nil)
            }
        )
        .overlay {
            HomeContentSearchOverlay()
        }
    }
}

/// Home stays mounted while other pages are selected. Keep its search visibility
/// observation here so hidden searches cannot claim focus or refresh Home's graph.
private struct HomeContentSearchOverlay: View {
    @Environment(\.navigationState) private var navigationState

    var body: some View {
        @Bindable var presentation = navigationState.presentation
        let isHomeSelected = navigationState.selectedSection == .home
        let shouldDismissSearch = !isHomeSelected && presentation.isContentSearchPresented

        return ZStack {
            if isHomeSelected {
                ContentSearchOverlay(isPresented: $presentation.isContentSearchPresented)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .showContentSearch)) { _ in
            guard NavigationState.active === navigationState,
                  navigationState.selectedSection == .home else { return }
            presentation.isContentSearchPresented = true
        }
        .onChange(of: shouldDismissSearch, initial: true) { _, shouldDismiss in
            if shouldDismiss {
                presentation.isContentSearchPresented = false
            }
        }
    }
}

// MARK: - Preview

#Preview {
    HomeScreen()
        .frame(width: 800, height: 700)
}

// MARK: - Backwards Compatibility Alias
typealias UnifiedDashboard = HomeScreen
