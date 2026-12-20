import SwiftUI
import WispCore

struct CheatsheetView: View {
    let appModel: AppModel

    private var displayConfigPath: String {
        let path = appModel.keymapConfigURL.path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Keyboard Shortcuts")
                    .font(.headline)
                Spacer()
                Button("Done") {
                    appModel.dismissActiveSheet()
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(CommandCategory.allCases, id: \.self) { category in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(category.rawValue)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .textCase(.uppercase)

                            VStack(spacing: 4) {
                                ForEach(CommandRegistry.metadata(in: category)) { item in
                                    HStack {
                                        Text(item.title)
                                            .font(.callout)
                                        Spacer()
                                        Text(appModel.keymap.displayBinding(for: item.command))
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
                                    }
                                    .padding(.vertical, 2)
                                }
                            }
                        }
                    }
                }
                .padding(18)
            }

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("Custom overrides:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(displayConfigPath)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                }
                if !appModel.keymapWarnings.isEmpty {
                    Text(appModel.keymapWarnings.joined(separator: " "))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(.bar)
        }
        .frame(width: 460, height: 500)
        .onKeyPress(.escape) {
            appModel.dismissActiveSheet()
            return .handled
        }
    }
}
