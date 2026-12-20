import AppKit
import SwiftUI
import WispCore

struct ComposeView: View {
    let appModel: AppModel

    @ViewState private var accountId: UUID
    @ViewState private var to: String
    @ViewState private var cc: String
    @ViewState private var bcc: String
    @ViewState private var subject: String
    @ViewState private var plainBody: String
    @ViewState private var attachmentPaths: [String]
    @ViewState private var showCcBcc: Bool

    private let inReplyTo: String?

    init(appModel: AppModel, initialDraft: Draft) {
        self.appModel = appModel
        self._accountId = ViewState(initialValue: initialDraft.accountId)
        self._to = ViewState(initialValue: initialDraft.to)
        self._cc = ViewState(initialValue: initialDraft.cc ?? "")
        self._bcc = ViewState(initialValue: initialDraft.bcc ?? "")
        self._subject = ViewState(initialValue: initialDraft.subject)
        self._plainBody = ViewState(initialValue: initialDraft.plainBody)
        self._attachmentPaths = ViewState(initialValue: initialDraft.attachmentPaths)
        let hasCcOrBcc = !(initialDraft.cc?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            || !(initialDraft.bcc?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        self._showCcBcc = ViewState(initialValue: hasCcOrBcc)
        self.inReplyTo = initialDraft.inReplyTo
    }

    private var hasAnyRecipient: Bool {
        !to.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !cc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !bcc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func buildCurrentDraft() -> Draft {
        let trimmedCc = cc.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBcc = bcc.trimmingCharacters(in: .whitespacesAndNewlines)
        return Draft(
            id: appModel.activeDraft?.id,
            accountId: accountId,
            to: to,
            cc: trimmedCc.isEmpty ? nil : trimmedCc,
            bcc: trimmedBcc.isEmpty ? nil : trimmedBcc,
            subject: subject,
            plainBody: plainBody,
            attachmentPaths: attachmentPaths,
            inReplyTo: inReplyTo,
            updatedAt: Date()
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            if let error = appModel.composeError {
                errorBanner(error)
                Divider()
            }

            headerFields
            Divider()

            TextEditor(text: $plainBody)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .disabled(appModel.isSendingDraft)

            Divider()
            attachmentsStrip
            Divider()
            footerBar
        }
        .frame(minWidth: 620, idealWidth: 680, minHeight: 480, idealHeight: 540)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle")
                .foregroundStyle(.secondary)
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var headerFields: some View {
        VStack(spacing: 0) {
            if appModel.accounts.count > 1 {
                fieldRow(label: "From") {
                    Picker("", selection: $accountId) {
                        ForEach(appModel.accounts) { account in
                            Text("\(account.displayName) <\(account.email)>")
                                .tag(account.id)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .disabled(appModel.isSendingDraft)
                    Spacer()
                }
                Divider()
            } else if let account = appModel.accounts.first(where: { $0.id == accountId }) ?? appModel.accounts.first {
                fieldRow(label: "From") {
                    Text("\(account.displayName) <\(account.email)>")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                Divider()
            }

            fieldRow(label: "To") {
                TextField("recipient@example.com", text: $to)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .disabled(appModel.isSendingDraft)

                if !showCcBcc {
                    Button("Cc/Bcc") {
                        showCcBcc = true
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            Divider()

            if showCcBcc {
                fieldRow(label: "Cc") {
                    TextField("Optional", text: $cc)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .disabled(appModel.isSendingDraft)
                }
                Divider()

                fieldRow(label: "Bcc") {
                    TextField("Optional", text: $bcc)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .disabled(appModel.isSendingDraft)
                }
                Divider()
            }

            fieldRow(label: "Subject") {
                TextField("Subject", text: $subject)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .disabled(appModel.isSendingDraft)
            }
        }
    }

    private func fieldRow<Content: View>(
        label: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: 8) {
            Text("\(label):")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .trailing)
            content()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var attachmentsStrip: some View {
        HStack(spacing: 10) {
            Button {
                chooseAttachments()
            } label: {
                Label("Attach File...", systemImage: "paperclip")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(appModel.isSendingDraft)

            if attachmentPaths.isEmpty {
                Text("No attachments")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Spacer()
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(attachmentPaths, id: \.self) { path in
                            attachmentChip(path: path)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func attachmentChip(path: String) -> some View {
        let filename = URL(fileURLWithPath: path).lastPathComponent
        return HStack(spacing: 6) {
            Image(systemName: "doc")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(filename)
                .font(.caption)
                .lineLimit(1)
            Button {
                attachmentPaths.removeAll { $0 == path }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .disabled(appModel.isSendingDraft)
            .help("Remove \(filename)")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
    }

    private var footerBar: some View {
        HStack(spacing: 10) {
            Button("Discard") {
                appModel.discardActiveDraft()
            }
            .disabled(appModel.isSendingDraft)

            Button("Save Draft") {
                let draft = buildCurrentDraft()
                Task {
                    await appModel.saveActiveDraft(draft)
                }
            }
            .disabled(appModel.isSendingDraft)

            Spacer()

            if appModel.isSendingDraft {
                ProgressView()
                    .controlSize(.small)
                Text("Sending...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Button("Send") {
                let draft = buildCurrentDraft()
                Task {
                    await appModel.sendActiveDraft(draft)
                }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(appModel.isSendingDraft || !hasAnyRecipient)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func chooseAttachments() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.prompt = "Attach"

        let response = panel.runModal()
        guard response == .OK else { return }

        for url in panel.urls {
            let path = url.path
            if !attachmentPaths.contains(path) {
                attachmentPaths.append(path)
            }
        }
    }
}
