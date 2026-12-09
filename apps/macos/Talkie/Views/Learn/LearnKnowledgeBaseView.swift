//
//  LearnKnowledgeBaseView.swift
//  Talkie macOS
//
//  Native shell for the Learn KB: search, article index, and app
//  actions stay in SwiftUI while each article renders in WKWebView.
//

import SwiftUI
import TalkieKit

struct LearnKnowledgeBaseView: View {
    let onBridgeAction: (URL) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.navigationState) private var navigationState
    @State private var articles = LearnArticleStore.load()
    @State private var query = ""
    @State private var selectedArticleID: String?

    private var selectedArticle: LearnArticle {
        if let selectedArticleID,
           let article = articles.first(where: { $0.id == selectedArticleID }) {
            return article
        }
        return filteredArticles.first ?? articles.first!
    }

    private var filteredArticles: [LearnArticle] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return articles }

        let terms = trimmed.localizedLowercase
            .split(separator: " ")
            .map(String.init)

        return articles.filter { article in
            terms.allSatisfy { article.searchableText.localizedStandardContains($0) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            TopBand(title: "Learn", titleWeight: .light)
            HStack(spacing: 0) {
                articleList
                    .frame(width: 220)
                LearnKnowledgeWebView(
                    article: selectedArticle,
                    colorScheme: colorScheme,
                    onBridgeAction: onBridgeAction
                )
                .id(selectedArticle.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(webBackground)
            }
            .frame(maxHeight: .infinity)
        }
        .background(Surface.pane)
        .onAppear {
            selectRequestedArticleIfNeeded()
        }
        .onChange(of: query) {
            keepSelectionVisible()
        }
        .onChange(of: navigationState.params) { _, _ in
            selectRequestedArticleIfNeeded()
        }
    }

    // Same column as Workflows and Settings: a search field, then plain rows.
    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(Ink.dim)
            TextField("Search Learn", text: $query)
                .textFieldStyle(.plain)
                .onSubmit {
                    if let first = filteredArticles.first { selectedArticleID = first.id }
                }
                .onExitCommand { query = "" }
            if !query.isEmpty {
                Button("Clear search", systemImage: "xmark.circle.fill") { query = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
            }
        }
        .font(.callout)
        .padding(8)
        .background(Surface.canvasOverlay)
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
    }

    private var articleList: some View {
        VStack(spacing: 0) {
            searchField
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 2) {
                    ForEach(filteredArticles) { article in
                        SettingsSidebarItem(
                            icon: Self.icon(for: article),
                            title: article.title,
                            isSelected: article.id == selectedArticle.id
                        ) {
                            selectedArticleID = article.id
                        }
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(article.summary)
                    }
                    if filteredArticles.isEmpty {
                        Text("No matches")
                            .font(.system(size: 12))
                            .foregroundStyle(Ink.faint)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, 6)
                    }
                }
                .padding(.horizontal, Spacing.sm)
                .padding(.bottom, Spacing.sm)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Surface.canvasAlt)
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(Stroke.faint)
                .frame(width: 1)
        }
    }

    private static func icon(for article: LearnArticle) -> String {
        switch article.eyebrow.localizedLowercase {
        case "ai": "sparkles"
        case "automation": "point.3.connected.trianglepath.dotted"
        case "capture": "mic"
        case "compose": "square.and.pencil"
        case "console": "terminal"
        case "context": "character.book.closed"
        case "privacy": "lock"
        case "shortcuts": "command"
        default: "doc.text"
        }
    }

    private var webBackground: Color {
        Surface.pane
    }

    private func keepSelectionVisible() {
        let visibleIDs = Set(filteredArticles.map(\.id))
        if let selectedArticleID, visibleIDs.contains(selectedArticleID) {
            return
        }
        selectedArticleID = filteredArticles.first?.id
    }

    private func selectRequestedArticleIfNeeded() {
        guard let requestedArticleID = navigationState.params["learnArticleId"] as? String,
              articles.contains(where: { $0.id == requestedArticleID }) else {
            if selectedArticleID == nil {
                selectedArticleID = articles.first?.id
            }
            return
        }

        query = ""
        selectedArticleID = requestedArticleID
    }
}
