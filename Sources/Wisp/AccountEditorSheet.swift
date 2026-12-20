import SwiftUI
import WispCore

struct AccountEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let appModel: AppModel
    let existingAccount: Account?
    private let accountId: UUID

    @ViewState private var displayName: String
    @ViewState private var email: String
    @ViewState private var username: String
    @ViewState private var password: String = ""
    @ViewState private var imapHost: String
    @ViewState private var imapPortText: String
    @ViewState private var imapSecurity: ConnectionSecurity
    @ViewState private var smtpHost: String
    @ViewState private var smtpPortText: String
    @ViewState private var smtpSecurity: ConnectionSecurity
    @ViewState private var appendToSent: Bool

    @ViewState private var usernameEditedManually: Bool
    @ViewState private var isTesting = false
    @ViewState private var isSaving = false
    @ViewState private var testProgressMessage: String?
    @ViewState private var testResultMessage: String?
    @ViewState private var testSucceeded = false
    @ViewState private var inlineError: String?
    @ViewState private var testTask: Task<Void, Never>?

    init(appModel: AppModel, existingAccount: Account? = nil) {
        self.appModel = appModel
        self.existingAccount = existingAccount
        self.accountId = existingAccount?.id ?? UUID()

        if let account = existingAccount {
            _displayName = ViewState(initialValue: account.displayName)
            _email = ViewState(initialValue: account.email)
            _username = ViewState(initialValue: account.username)
            _imapHost = ViewState(initialValue: account.imapHost)
            _imapPortText = ViewState(initialValue: String(account.imapPort))
            _imapSecurity = ViewState(initialValue: account.imapSecurity)
            _smtpHost = ViewState(initialValue: account.smtpHost)
            _smtpPortText = ViewState(initialValue: String(account.smtpPort))
            _smtpSecurity = ViewState(initialValue: account.smtpSecurity)
            _appendToSent = ViewState(initialValue: account.appendToSent)
            _usernameEditedManually = ViewState(initialValue: true)
        } else {
            _displayName = ViewState(initialValue: "")
            _email = ViewState(initialValue: "")
            _username = ViewState(initialValue: "")
            _imapHost = ViewState(initialValue: "")
            _imapPortText = ViewState(initialValue: "993")
            _imapSecurity = ViewState(initialValue: .tls)
            _smtpHost = ViewState(initialValue: "")
            _smtpPortText = ViewState(initialValue: "465")
            _smtpSecurity = ViewState(initialValue: .tls)
            _appendToSent = ViewState(initialValue: true)
            _usernameEditedManually = ViewState(initialValue: false)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            formBody
            statusStrip
            Divider()
            footer
        }
        .frame(width: 520)
        .onChange(of: email) { _, newValue in
            if !usernameEditedManually {
                username = newValue
            }
        }
        .onChange(of: imapSecurity) { oldValue, newValue in
            if oldValue == .tls && newValue == .starttls && imapPortText == "993" {
                imapPortText = "143"
            } else if oldValue == .starttls && newValue == .tls && imapPortText == "143" {
                imapPortText = "993"
            }
        }
        .onChange(of: smtpSecurity) { oldValue, newValue in
            if oldValue == .tls && newValue == .starttls && smtpPortText == "465" {
                smtpPortText = "587"
            } else if oldValue == .starttls && newValue == .tls && smtpPortText == "587" {
                smtpPortText = "465"
            }
        }
    }

    private var header: some View {
        HStack {
            Text(existingAccount == nil ? "Add Account" : "Edit Account")
                .font(.headline)
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var formBody: some View {
        Form {
            Section("Identity") {
                TextField("Display Name", text: $displayName, prompt: Text("Personal"))
                TextField("Email", text: $email, prompt: Text("you@example.com"))
                TextField("Username", text: $username, prompt: Text("you@example.com"))
                    .onChange(of: username) { _, newValue in
                        if newValue != email {
                            usernameEditedManually = true
                        }
                    }
                SecureField(
                    "Password",
                    text: $password,
                    prompt: Text(existingAccount == nil ? "App password or account password" : "Leave blank to keep saved password")
                )
            }

            Section("IMAP (Incoming)") {
                TextField("Host", text: $imapHost, prompt: Text("imap.example.com"))
                HStack {
                    TextField("Port", text: $imapPortText, prompt: Text("993"))
                        .frame(width: 100)
                    Spacer()
                    Picker("Security", selection: $imapSecurity) {
                        Text("IMAPS (993)").tag(ConnectionSecurity.tls)
                        Text("STARTTLS (143)").tag(ConnectionSecurity.starttls)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 240)
                }
                if !imapPortText.trimmingCharacters(in: .whitespaces).isEmpty && parsedImapPort == nil {
                    Text("IMAP port must be a number between 1 and 65535.")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section("SMTP (Outgoing)") {
                TextField("Host", text: $smtpHost, prompt: Text("smtp.example.com"))
                HStack {
                    TextField("Port", text: $smtpPortText, prompt: Text("465"))
                        .frame(width: 100)
                    Spacer()
                    Picker("Security", selection: $smtpSecurity) {
                        Text("SMTPS (465)").tag(ConnectionSecurity.tls)
                        Text("STARTTLS (587)").tag(ConnectionSecurity.starttls)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 240)
                }
                if !smtpPortText.trimmingCharacters(in: .whitespaces).isEmpty && parsedSmtpPort == nil {
                    Text("SMTP port must be a number between 1 and 65535.")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section("Sent Mail") {
                Toggle("Append sent messages to IMAP Sent folder", isOn: $appendToSent)
                Text("Disable this for providers like Gmail that automatically save copies of outgoing mail in Sent.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(maxHeight: 440)
    }

    @ViewBuilder
    private var statusStrip: some View {
        if testProgressMessage != nil || testResultMessage != nil || inlineError != nil {
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                if let testProgressMessage {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text(testProgressMessage)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                if let testResultMessage {
                    Label(
                        testResultMessage,
                        systemImage: testSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                    )
                    .font(.callout)
                    .foregroundStyle(testSucceeded ? .green : .red)
                }
                if let inlineError {
                    Label(inlineError, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(.bar)
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button {
                testTask?.cancel()
                testTask = Task { await runConnectionTest() }
            } label: {
                HStack(spacing: 6) {
                    if isTesting {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(isTesting ? "Testing..." : "Test Connection")
                }
            }
            .disabled(isTesting || isSaving || !canTest)

            Spacer()

            Button("Cancel") {
                testTask?.cancel()
                testTask = nil
                dismiss()
            }
            .keyboardShortcut(.cancelAction)

            Button(existingAccount == nil ? "Add Account" : "Save") {
                Task { await save() }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(isSaving || isTesting || !canSave)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var parsedImapPort: Int? {
        guard let port = Int(imapPortText.trimmingCharacters(in: .whitespaces)),
              (1...65535).contains(port) else {
            return nil
        }
        return port
    }

    private var parsedSmtpPort: Int? {
        guard let port = Int(smtpPortText.trimmingCharacters(in: .whitespaces)),
              (1...65535).contains(port) else {
            return nil
        }
        return port
    }

    private var hasRequiredFields: Bool {
        !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !imapHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !smtpHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && parsedImapPort != nil
            && parsedSmtpPort != nil
    }

    private var canSave: Bool {
        guard hasRequiredFields else { return false }
        if existingAccount == nil {
            return !password.isEmpty
        }
        return true
    }

    private var canTest: Bool {
        hasRequiredFields && (existingAccount != nil || !password.isEmpty)
    }

    private func buildAccount() -> Account? {
        guard let imapPort = parsedImapPort, let smtpPort = parsedSmtpPort else {
            return nil
        }
        return Account(
            id: accountId,
            displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines),
            email: email.trimmingCharacters(in: .whitespacesAndNewlines),
            imapHost: imapHost.trimmingCharacters(in: .whitespacesAndNewlines),
            imapPort: imapPort,
            imapSecurity: imapSecurity,
            smtpHost: smtpHost.trimmingCharacters(in: .whitespacesAndNewlines),
            smtpPort: smtpPort,
            smtpSecurity: smtpSecurity,
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            appendToSent: appendToSent
        )
    }

    private func runConnectionTest() async {
        inlineError = nil
        testResultMessage = nil
        testProgressMessage = "Preparing connection test..."
        guard let account = buildAccount() else {
            testProgressMessage = nil
            return
        }

        isTesting = true
        defer {
            isTesting = false
            testProgressMessage = nil
        }

        do {
            let effectivePassword: String
            if !password.isEmpty {
                effectivePassword = password
            } else if let existingId = existingAccount?.id,
                      let stored = try await appModel.readPassword(forAccountId: existingId),
                      !stored.isEmpty {
                effectivePassword = stored
            } else {
                testSucceeded = false
                testResultMessage = "Enter a password to test the connection."
                return
            }

            try await appModel.testConnection(account: account, password: effectivePassword) { progress in
                Task { @MainActor in
                    testProgressMessage = progress
                }
            }
            if Task.isCancelled { return }
            testSucceeded = true
            testResultMessage = "IMAP and SMTP connection succeeded."
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled { return }
            testSucceeded = false
            testResultMessage = error.localizedDescription
        }
    }

    private func save() async {
        inlineError = nil
        guard let account = buildAccount() else { return }

        isSaving = true
        defer { isSaving = false }

        do {
            let passwordToSave: String? = password.isEmpty ? nil : password
            try await appModel.saveAccount(account, password: passwordToSave)
            dismiss()
        } catch {
            inlineError = error.localizedDescription
        }
    }
}
