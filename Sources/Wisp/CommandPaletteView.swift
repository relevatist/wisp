import SwiftUI
import WispCore

struct CommandPaletteView: View {
    let appModel: AppModel

    @ViewState private var query = ""
    @ViewState private var selectedIndex = 0
    @FocusState private var isQueryFocused: Bool

    private var filteredCommands: [CommandMetadata] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return CommandRegistry.allMetadata
        }
        return CommandRegistry.allMetadata.filter { item in
            item.title.localizedCaseInsensitiveContains(trimmed)
                || item.category.rawValue.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Type a command...", text: $query)
                    .textFieldStyle(.plain)
                    .font(.body)
                    .focused($isQueryFocused)
                    .onSubmit {
                        executeSelected()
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

            let commands = filteredCommands
            if commands.isEmpty {
                VStack {
                    Spacer()
                    Text("No matching commands")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(commands.enumerated()), id: \.element.id) { index, item in
                                commandRow(item, isSelected: index == selectedIndex)
                                    .id(item.id)
                                    .onTapGesture {
                                        execute(item.command)
                                    }
                            }
                        }
                        .padding(6)
                    }
                    .onChange(of: selectedIndex) { _, newIndex in
                        if commands.indices.contains(newIndex) {
                            proxy.scrollTo(commands[newIndex].id, anchor: .center)
                        }
                    }
                }
            }

            Divider()
            HStack {
                Text("Up/Down to select, Return to run, Esc to close")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.bar)
        }
        .frame(width: 480, height: 380)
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

    private func commandRow(_ item: CommandMetadata, isSelected: Bool) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.callout.weight(isSelected ? .medium : .regular))
                Text(item.category.rawValue)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(appModel.keymap.displayBinding(for: item.command))
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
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
        let count = filteredCommands.count
        guard count > 0 else {
            selectedIndex = 0
            return
        }
        selectedIndex = (selectedIndex + delta + count) % count
    }

    private func executeSelected() {
        let commands = filteredCommands
        guard commands.indices.contains(selectedIndex) else { return }
        execute(commands[selectedIndex].command)
    }

    private func execute(_ command: AppCommand) {
        switch command {
        case .openCommandPalette, .dismiss:
            appModel.dismissActiveSheet()
        case .compose, .reply, .replyAll, .forward, .showCheatsheet, .moveToFolder:
            appModel.perform(command: command)
            if appModel.isCommandPalettePresented {
                appModel.dismissActiveSheet()
            }
        default:
            appModel.dismissActiveSheet()
            appModel.perform(command: command)
        }
    }
}
