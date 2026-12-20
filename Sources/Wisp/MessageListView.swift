import SwiftUI
import WispCore

struct MessageListView: View {
    let appModel: AppModel

    @FocusState private var isSearchFocused: Bool

    private var searchQueryBinding: Binding<String> {
        Binding(
            get: { appModel.searchQuery },
            set: { appModel.searchQuery = $0 }
        )
    }

    private var selectedMessageBinding: Binding<Int64?> {
        Binding(
            get: { appModel.selectedMessageId },
            set: { appModel.selectedMessageId = $0 }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            Divider()
            content
        }
        .navigationTitle(appModel.currentListTitle)
        .onChange(of: isSearchFocused) { _, focused in
            appModel.isSearchFieldFocused = focused
        }
        .onChange(of: appModel.searchFocusTrigger) { _, _ in
            isSearchFocused = true
        }
        .onChange(of: appModel.searchUnfocusTrigger) { _, _ in
            isSearchFocused = false
        }
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .font(.callout)

            TextField("Search messages", text: searchQueryBinding)
                .textFieldStyle(.plain)
                .font(.callout)
                .focused($isSearchFocused)

            if appModel.isSearching {
                ProgressView()
                    .controlSize(.small)
            } else if !appModel.searchQuery.isEmpty {
                Button {
                    appModel.clearSearch()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .font(.callout)
                }
                .buttonStyle(.plain)
                .help("Clear search")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 7))
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var content: some View {
        let messages = appModel.displayedMessages
        if let searchError = appModel.searchError, appModel.isSearchActive {
            VStack(spacing: 8) {
                Spacer()
                Text(searchError)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if messages.isEmpty {
            VStack(spacing: 8) {
                Spacer()
                if appModel.isSearchActive {
                    Text(appModel.isSearching ? "Searching..." : "No matching messages")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Text(appModel.syncStatus.isSyncing ? "Syncing messages..." : "No messages")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                List(selection: selectedMessageBinding) {
                    ForEach(messages.compactMap { msg -> (Int64, Message)? in
                        guard let id = msg.id else { return nil }
                        return (id, msg)
                    }, id: \.0) { id, message in
                        MessageRowView(message: message)
                            .tag(id)
                            .id(id)
                    }
                }
                .listStyle(.inset)
                .onChange(of: appModel.selectedMessageId) { _, newId in
                    if let newId {
                        proxy.scrollTo(newId)
                    }
                }
            }
        }
    }
}

private struct MessageRowView: View {
    let message: Message

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Circle()
                    .fill(message.isRead ? Color.clear : Color.accentColor)
                    .frame(width: 6, height: 6)

                Text(Self.senderDisplayName(from: message.from))
                    .font(.callout.weight(message.isRead ? .regular : .semibold))
                    .lineLimit(1)

                Spacer(minLength: 6)

                if message.isStarred {
                    Image(systemName: "star.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }

                if message.hasAttachments {
                    Image(systemName: "paperclip")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Text(Self.shortDate(message.date))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            HStack(spacing: 6) {
                Color.clear
                    .frame(width: 6, height: 1)

                lineTwoText
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.vertical, 3)
    }

    private var lineTwoText: Text {
        let subjectText = message.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedSubject = subjectText.isEmpty ? "(No Subject)" : subjectText
        let snippetText = Self.resolvedSnippet(for: message)

        if snippetText.isEmpty {
            return Text(resolvedSubject)
                .foregroundStyle(message.isRead ? .secondary : .primary)
        }
        return Text(resolvedSubject)
            .foregroundStyle(message.isRead ? .secondary : .primary)
            + Text(" - \(snippetText)")
            .foregroundStyle(.tertiary)
    }

    private static func resolvedSnippet(for message: Message) -> String {
        let trimmedSnippet = message.snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSnippet.isEmpty {
            return trimmedSnippet
        }
        guard let plain = message.plainBody else { return "" }
        let collapsed = plain
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if collapsed.count <= 120 {
            return collapsed
        }
        return String(collapsed.prefix(120))
    }

    private static func senderDisplayName(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Unknown" }

        if let angleStart = trimmed.firstIndex(of: "<") {
            let namePart = trimmed[..<angleStart]
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
            if !namePart.isEmpty {
                return namePart
            }
            if let angleEnd = trimmed.firstIndex(of: ">"), angleEnd > angleStart {
                let inner = trimmed[trimmed.index(after: angleStart)..<angleEnd]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !inner.isEmpty {
                    return inner
                }
            }
        }
        return trimmed
    }

    private static func shortDate(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if calendar.component(.year, from: date) == calendar.component(.year, from: Date()) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(date: .numeric, time: .omitted)
    }
}
