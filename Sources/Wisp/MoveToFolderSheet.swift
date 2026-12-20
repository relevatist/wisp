import SwiftUI
import WispCore

struct MoveToFolderSheet: View {
    let appModel: AppModel

    @ViewState private var query = ""
    @ViewState private var selectedIndex = 0
    @FocusState private var isQueryFocused: Bool

    private var filteredFolders: [Mailbox] {
        let targets = appModel.moveTargetsForSelectedMessage()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return targets
        }
        return targets.filter { mailbox in
            appModel.mailboxDisplayName(mailbox).localizedCaseInsensitiveContains(trimmed)
                || mailbox.imapName.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "folder")
                    .foregroundStyle(.secondary)
                TextField("Move message to folder...", text: $query)
                    .textFieldStyle(.plain)
                    .font(.body)
                    .focused($isQueryFocused)
                    .onSubmit {
                        moveToSelected()
                    }
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Divider()

            let folders = filteredFolders
            if folders.isEmpty {
                VStack {
                    Spacer()
                    Text("No matching folders")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(folders.enumerated()), id: \.element.imapName) { index, mailbox in
                                folderRow(mailbox, isSelected: index == selectedIndex)
                                    .id(mailbox.imapName)
                                    .onTapGesture {
                                        move(to: mailbox)
                                    }
                            }
                        }
                        .padding(6)
                    }
                    .onChange(of: selectedIndex) { _, newIndex in
                        if folders.indices.contains(newIndex) {
                            proxy.scrollTo(folders[newIndex].imapName, anchor: .center)
                        }
                    }
                }
            }

            Divider()
            HStack {
                Text("Up/Down to select, Return to move, Esc to cancel")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.bar)
        }
        .frame(width: 420, height: 320)
        .onAppear {
            selectedIndex = 0
            isQueryFocused = true
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
        .onKeyPress(.upArrow) {
            moveSelection(by: -1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            moveSelection(by: 1)
            return .handled
        }
        .onKeyPress(.escape) {
            appModel.dismissActiveSheet()
            return .handled
        }
    }

    private func folderRow(_ mailbox: Mailbox, isSelected: Bool) -> some View {
        let displayName = appModel.mailboxDisplayName(mailbox)
        return HStack(spacing: 8) {
            Image(systemName: mailbox.role.systemImageName)
                .foregroundStyle(.secondary)
                .frame(width: 16)
            Text(displayName)
                .font(.callout.weight(isSelected ? .medium : .regular))
            if displayName != mailbox.imapName {
                Text(mailbox.imapName)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isSelected ? Color.accentColor.opacity(0.16) : Color.clear,
            in: RoundedRectangle(cornerRadius: 6)
        )
        .contentShape(Rectangle())
    }

    private func moveSelection(by delta: Int) {
        let count = filteredFolders.count
        guard count > 0 else {
            selectedIndex = 0
            return
        }
        selectedIndex = (selectedIndex + delta + count) % count
    }

    private func moveToSelected() {
        let folders = filteredFolders
        guard folders.indices.contains(selectedIndex) else { return }
        move(to: folders[selectedIndex])
    }

    private func move(to mailbox: Mailbox) {
        appModel.dismissActiveSheet()
        appModel.moveSelectedMessage(to: mailbox)
    }
}
