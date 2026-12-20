import AppKit
import SwiftUI
import WispCore

struct CheatsheetView: View {
    let appModel: AppModel
    @ViewState private var openConfigError: String?

    private func openKeybindingsConfig(at url: URL) {
        openConfigError = nil
        do {
            try KeymapLoader.ensureConfigFileExists(at: url)
            if !NSWorkspace.shared.open(url) {
                openConfigError = "Could not open \(url.lastPathComponent)."
            }
        } catch {
            openConfigError = "Could not open \(url.lastPathComponent): \(error.localizedDescription)"
        }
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

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("Custom overrides:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                    Text(appModel.keymapConfigURL.path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(appModel.keymapConfigURL.path)
                    Spacer(minLength: 4)
                    Button("Open Config") {
                        openKeybindingsConfig(at: appModel.keymapConfigURL)
                    }
                    .controlSize(.small)
                    .fixedSize()
                }
                if let openConfigError {
                    Text(openConfigError)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(2)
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
