import AppKit
import SwiftUI
import WispCore

struct MessageDetailView: View {
    let appModel: AppModel

    var body: some View {
        if let message = appModel.selectedMessage {
            VStack(spacing: 0) {
                headerView(for: message)
                Divider()

                if let html = message.htmlBody,
                   !html.isEmpty,
                   !appModel.allowRemoteContentForSelectedMessage,
                   appModel.selectedMessageHasRemoteResources {
                    remoteContentBanner
                    Divider()
                }

                bodyView(for: message)

                if !appModel.selectedMessageAttachments.isEmpty || appModel.attachmentError != nil {
                    Divider()
                    attachmentsBar
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            emptySelectionView
        }
    }

    private var emptySelectionView: some View {
        VStack(spacing: 10) {
            Image(systemName: "envelope.open")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(.tertiary)
            Text("Select a message to read")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func headerView(for message: Message) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(message.subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "(No Subject)"
                    : message.subject)
                    .font(.title3.weight(.semibold))
                    .textSelection(.enabled)
                Spacer(minLength: 8)
                Text(message.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            headerField(label: "From", value: message.from)
            if !message.to.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                headerField(label: "To", value: message.to)
            }
            if let cc = message.cc, !cc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                headerField(label: "Cc", value: cc)
            }

            actionBar(for: message)
                .padding(.top, 4)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func actionBar(for message: Message) -> some View {
        let moveTargets = appModel.moveTargetsForSelectedMessage()

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    appModel.startReply(replyAll: false)
                } label: {
                    Label("Reply", systemImage: "arrowshape.turn.up.left")
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)

                Button {
                    appModel.startReply(replyAll: true)
                } label: {
                    Label("Reply All", systemImage: "arrowshape.turn.up.left.2")
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)

                Button {
                    appModel.startForward()
                } label: {
                    Label("Forward", systemImage: "arrowshape.turn.up.right")
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)

                Divider()
                    .frame(height: 20)
                    .padding(.horizontal, 2)

                Button {
                    appModel.archiveSelectedMessage()
                } label: {
                    Image(systemName: "archivebox")
                        .frame(minWidth: 16, minHeight: 16)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .help("Archive")

                Button {
                    appModel.trashSelectedMessage()
                } label: {
                    Image(systemName: "trash")
                        .frame(minWidth: 16, minHeight: 16)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .help("Trash")

                Button {
                    appModel.toggleReadSelectedMessage()
                } label: {
                    Image(systemName: message.isRead ? "envelope.badge" : "envelope.open")
                        .frame(minWidth: 16, minHeight: 16)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .help(message.isRead ? "Mark as Unread" : "Mark as Read")

                Button {
                    appModel.toggleStarSelectedMessage()
                } label: {
                    Image(systemName: message.isStarred ? "star.fill" : "star")
                        .foregroundStyle(message.isStarred ? .orange : .primary)
                        .frame(minWidth: 16, minHeight: 16)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .help(message.isStarred ? "Remove Star" : "Star")

                if !moveTargets.isEmpty {
                    Menu {
                        ForEach(moveTargets, id: \.imapName) { target in
                            Button(appModel.mailboxDisplayName(target)) {
                                appModel.moveSelectedMessage(to: target)
                            }
                        }
                    } label: {
                        Label("Move", systemImage: "folder")
                    }
                    .menuStyle(.button)
                    .fixedSize()
                    .controlSize(.regular)
                    .help("Move to Folder")
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func headerField(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(label):")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)
            Text(value)
                .font(.callout)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
        }
    }

    private var remoteContentBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "eye.slash")
                .font(.callout)
                .foregroundStyle(.secondary)
            Text("Remote content blocked to protect your privacy.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Load Remote Content") {
                appModel.allowRemoteContentForSelectedMessage = true
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.bar)
    }

    @ViewBuilder
    private func bodyView(for message: Message) -> some View {
        if appModel.isLoadingBody && message.plainBody == nil && message.htmlBody == nil {
            VStack(spacing: 10) {
                ProgressView()
                    .controlSize(.regular)
                Text("Loading message...")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = appModel.bodyLoadError, message.plainBody == nil && message.htmlBody == nil {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(.secondary)
                Text("Could not load message body")
                    .font(.callout.weight(.medium))
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
                Button("Retry") {
                    appModel.retryLoadSelectedMessage()
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let html = message.htmlBody, !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            HTMLMessageView(
                html: html,
                allowRemoteContent: appModel.allowRemoteContentForSelectedMessage
            )
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let plain = message.plainBody {
            ScrollView {
                Text(plain.isEmpty ? "This message has no content." : plain)
                    .font(.body)
                    .foregroundStyle(plain.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack {
                Text("This message has no content.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var attachmentsBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = appModel.attachmentError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer()
                    Button("Dismiss") {
                        appModel.dismissAttachmentError()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }
            }

            if !appModel.selectedMessageAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(appModel.selectedMessageAttachments, id: \.partId) { attachment in
                            attachmentChip(attachment)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func attachmentChip(_ attachment: Attachment) -> some View {
        let isLoading = attachment.id.map { appModel.loadingAttachmentIds.contains($0) } ?? false

        return HStack(spacing: 10) {
            Image(systemName: "paperclip")
                .font(.callout)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 2) {
                Text(attachment.filename)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                if attachment.sizeBytes > 0 {
                    Text(Self.formatByteCount(attachment.sizeBytes))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if isLoading {
                ProgressView()
                    .controlSize(.small)
            } else {
                Button("Open") {
                    Task { await openAttachment(attachment) }
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)

                Button("Save") {
                    Task { await saveAttachment(attachment) }
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
    }

    private func openAttachment(_ attachment: Attachment) async {
        guard let url = await appModel.fetchAttachmentURL(attachment) else { return }
        NSWorkspace.shared.open(url)
    }

    private func saveAttachment(_ attachment: Attachment) async {
        guard let sourceURL = await appModel.fetchAttachmentURL(attachment) else { return }

        let panel = NSSavePanel()
        panel.nameFieldStringValue = MessageContentLoader.sanitizeFilename(attachment.filename)
        panel.canCreateDirectories = true

        let response = panel.runModal()
        guard response == .OK, let destinationURL = panel.url else { return }

        if sourceURL.standardizedFileURL == destinationURL.standardizedFileURL {
            return
        }

        let tempURL = destinationURL
            .deletingLastPathComponent()
            .appendingPathComponent(".wisp-save-\(UUID().uuidString)", isDirectory: false)
        defer {
            if FileManager.default.fileExists(atPath: tempURL.path) {
                try? FileManager.default.removeItem(at: tempURL)
            }
        }

        do {
            try FileManager.default.copyItem(at: sourceURL, to: tempURL)
            _ = try FileManager.default.replaceItemAt(destinationURL, withItemAt: tempURL)
        } catch {
            appModel.reportAttachmentError("Could not save \(attachment.filename): \(error.localizedDescription)")
        }
    }

    private static func formatByteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
