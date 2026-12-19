import SwiftUI
import WispCore

struct AccountsView: View {
    let appModel: AppModel

    @ViewState private var isAddingAccount = false
    @ViewState private var editingAccount: Account?
    @ViewState private var pendingDeleteId: UUID?
    @ViewState private var inlineError: String?

    var body: some View {
        VStack(spacing: 0) {
            if appModel.accounts.isEmpty {
                emptyState
            } else {
                accountsList
            }

            if let inlineError {
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(inlineError)
                        .font(.callout)
                        .foregroundStyle(.red)
                    Spacer()
                    Button("Dismiss") {
                        self.inlineError = nil
                    }
                    .buttonStyle(.borderless)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
        .frame(minWidth: 480, minHeight: 320)
        .sheet(isPresented: $isAddingAccount) {
            AccountEditorSheet(appModel: appModel)
        }
        .sheet(item: $editingAccount) { account in
            AccountEditorSheet(appModel: appModel, existingAccount: account)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "envelope.open")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(.secondary)
            Text("No Accounts Yet")
                .font(.title3.weight(.medium))
            Text("Add an IMAP/SMTP account to start syncing your mail. Passwords are stored securely in your macOS Keychain.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
            Button("Add Account") {
                isAddingAccount = true
            }
            .buttonStyle(.borderedProminent)
            Spacer()
        }
        .padding(24)
    }

    private var accountsList: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Accounts")
                    .font(.headline)
                Spacer()
                Button {
                    isAddingAccount = true
                } label: {
                    Label("Add Account", systemImage: "plus")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            List {
                ForEach(appModel.accounts) { account in
                    accountRow(account)
                }
            }
            .listStyle(.inset)
        }
    }

    private func accountRow(_ account: Account) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(account.displayName)
                    .font(.body.weight(.medium))
                Text(account.email)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("IMAP \(account.imapHost):\(account.imapPort) | SMTP \(account.smtpHost):\(account.smtpPort)")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            Spacer()

            if pendingDeleteId == account.id {
                HStack(spacing: 8) {
                    Button("Cancel") {
                        pendingDeleteId = nil
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("Remove", role: .destructive) {
                        Task { await remove(account) }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.small)
                }
            } else {
                HStack(spacing: 8) {
                    Button("Edit") {
                        editingAccount = account
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("Remove") {
                        pendingDeleteId = account.id
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func remove(_ account: Account) async {
        inlineError = nil
        do {
            try await appModel.deleteAccount(account)
            pendingDeleteId = nil
        } catch {
            inlineError = "Could not remove \(account.displayName): \(error.localizedDescription)"
        }
    }
}
