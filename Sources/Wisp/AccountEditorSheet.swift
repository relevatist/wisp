import SwiftUI
import WispCore

struct AccountEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let appModel: AppModel
    let existingAccount: Account?
    private let accountId: UUID

    @ViewState private var displayName: String
    @ViewState private var password: String = ""
    @ViewState private var onboarding: AccountOnboardingState

    @ViewState private var isTesting = false
    @ViewState private var isSaving = false
    @ViewState private var testProgressMessage: String?
    @ViewState private var testResultMessage: String?
    @ViewState private var testSucceeded = false
    @ViewState private var inlineError: String?
    @ViewState private var testTask: Task<Void, Never>?
    @ViewState private var discoveryTask: Task<Void, Never>?

    init(appModel: AppModel, existingAccount: Account? = nil) {
        self.appModel = appModel
        self.existingAccount = existingAccount
        self.accountId = existingAccount?.id ?? UUID()
        _displayName = ViewState(initialValue: existingAccount?.displayName ?? "")
        _onboarding = ViewState(initialValue: AccountOnboardingState(existingAccount: existingAccount))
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
        .onDisappear {
            testTask?.cancel()
            testTask = nil
            cancelDiscovery()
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
                if existingAccount == nil {
                    Picker("Provider", selection: providerBinding) {
                        Text("Auto-detect").tag(ProviderSelection.autoDetect)
                        Divider()
                        ForEach(MailProviderPreset.all) { preset in
                            Text(preset.displayName).tag(ProviderSelection.preset(id: preset.id))
                        }
                        Divider()
                        Text("Custom").tag(ProviderSelection.custom)
                    }
                }

                TextField("Display Name", text: $displayName, prompt: Text("Personal"))
                TextField("Email", text: emailBinding, prompt: Text("you@example.com"))

                if existingAccount == nil {
                    if let status = onboarding.discoveryStatusMessage {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.mini)
                            Text(status)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if let caption = onboarding.discoverySourceCaption {
                        Text(caption)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                TextField("Username", text: usernameBinding, prompt: Text("you@example.com"))

                SecureField(
                    "Password",
                    text: $password,
                    prompt: Text(
                        existingAccount == nil
                            ? (onboarding.activePreset?.passwordPlaceholder ?? "App password or account password")
                            : "Leave blank to keep saved password"
                    )
                )

                if existingAccount == nil,
                   let preset = onboarding.activePreset,
                   let guidance = preset.passwordGuidance {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(guidance)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let helpURL = preset.helpURL {
                            Link("Setup instructions", destination: helpURL)
                                .font(.caption)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            Section {
                DisclosureGroup("Server Settings", isExpanded: $onboarding.isServerSettingsExpanded) {
                    serverSettingsFields
                }
            }
        }
        .formStyle(.grouped)
        .frame(maxHeight: 460)
    }

    @ViewBuilder
    private var serverSettingsFields: some View {
        Text("IMAP (Incoming)")
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
        TextField("IMAP Host", text: imapHostBinding, prompt: Text("imap.example.com"))
        HStack {
            TextField("Port", text: imapPortBinding, prompt: Text("993"))
                .frame(width: 120)
            Spacer()
            Picker("IMAP Security", selection: imapSecurityBinding) {
                Text("IMAPS (993)").tag(ConnectionSecurity.tls)
                Text("STARTTLS (143)").tag(ConnectionSecurity.starttls)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 240)
        }
        if !onboarding.imapPortText.trimmingCharacters(in: .whitespaces).isEmpty && parsedImapPort == nil {
            Text("IMAP port must be a number between 1 and 65535.")
                .font(.caption)
                .foregroundStyle(.red)
        }

        Divider()

        Text("SMTP (Outgoing)")
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
        TextField("SMTP Host", text: smtpHostBinding, prompt: Text("smtp.example.com"))
        HStack {
            TextField("Port", text: smtpPortBinding, prompt: Text("465"))
                .frame(width: 120)
            Spacer()
            Picker("SMTP Security", selection: smtpSecurityBinding) {
                Text("SMTPS (465)").tag(ConnectionSecurity.tls)
                Text("STARTTLS (587)").tag(ConnectionSecurity.starttls)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 240)
        }
        if !onboarding.smtpPortText.trimmingCharacters(in: .whitespaces).isEmpty && parsedSmtpPort == nil {
            Text("SMTP port must be a number between 1 and 65535.")
                .font(.caption)
                .foregroundStyle(.red)
        }

        Divider()

        Toggle("Append sent messages to IMAP Sent folder", isOn: appendToSentBinding)
        Text("Disable this for providers like Gmail that automatically save copies of outgoing mail in Sent.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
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
                cancelDiscovery()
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

    // MARK: - Bindings

    private var providerBinding: Binding<ProviderSelection> {
        Binding(
            get: { onboarding.providerSelection },
            set: { newValue in
                guard newValue != onboarding.providerSelection else { return }
                cancelDiscovery()
                onboarding.selectProvider(newValue)
                if newValue == .autoDetect {
                    handleEmailDiscovery(for: onboarding.email)
                }
            }
        )
    }

    private var emailBinding: Binding<String> {
        Binding(
            get: { onboarding.email },
            set: { newValue in
                guard newValue != onboarding.email else { return }
                cancelDiscovery()
                let previousDomain = MailAutoconfigService.normalizeEmail(onboarding.email)?.domain
                onboarding.updateEmail(newValue)
                handleEmailDiscovery(for: newValue, previousDomain: previousDomain)
            }
        )
    }

    private var usernameBinding: Binding<String> {
        Binding(
            get: { onboarding.username },
            set: { newValue in
                guard newValue != onboarding.username else { return }
                onboarding.userEditedUsername(newValue)
            }
        )
    }

    private var imapHostBinding: Binding<String> {
        Binding(
            get: { onboarding.imapHost },
            set: { newValue in
                guard newValue != onboarding.imapHost else { return }
                cancelDiscovery()
                onboarding.userEditedIMAPHost(newValue)
            }
        )
    }

    private var imapPortBinding: Binding<String> {
        Binding(
            get: { onboarding.imapPortText },
            set: { newValue in
                guard newValue != onboarding.imapPortText else { return }
                cancelDiscovery()
                onboarding.userEditedIMAPPortText(newValue)
            }
        )
    }

    private var imapSecurityBinding: Binding<ConnectionSecurity> {
        Binding(
            get: { onboarding.imapSecurity },
            set: { newValue in
                let oldValue = onboarding.imapSecurity
                guard newValue != oldValue else { return }
                cancelDiscovery()
                onboarding.userChangedIMAPSecurity(from: oldValue, to: newValue)
            }
        )
    }

    private var smtpHostBinding: Binding<String> {
        Binding(
            get: { onboarding.smtpHost },
            set: { newValue in
                guard newValue != onboarding.smtpHost else { return }
                cancelDiscovery()
                onboarding.userEditedSMTPHost(newValue)
            }
        )
    }

    private var smtpPortBinding: Binding<String> {
        Binding(
            get: { onboarding.smtpPortText },
            set: { newValue in
                guard newValue != onboarding.smtpPortText else { return }
                cancelDiscovery()
                onboarding.userEditedSMTPPortText(newValue)
            }
        )
    }

    private var smtpSecurityBinding: Binding<ConnectionSecurity> {
        Binding(
            get: { onboarding.smtpSecurity },
            set: { newValue in
                let oldValue = onboarding.smtpSecurity
                guard newValue != oldValue else { return }
                cancelDiscovery()
                onboarding.userChangedSMTPSecurity(from: oldValue, to: newValue)
            }
        )
    }

    private var appendToSentBinding: Binding<Bool> {
        Binding(
            get: { onboarding.appendToSent },
            set: { newValue in
                guard newValue != onboarding.appendToSent else { return }
                cancelDiscovery()
                onboarding.userEditedAppendToSent(newValue)
            }
        )
    }

    // MARK: - Auto-Detection

    private func cancelDiscovery() {
        discoveryTask?.cancel()
        discoveryTask = nil
        onboarding.isDiscovering = false
        onboarding.discoveryStatusMessage = nil
    }

    private func handleEmailDiscovery(for rawEmail: String, previousDomain: String? = nil) {
        guard onboarding.shouldStartDiscovery(for: rawEmail),
              let parts = MailAutoconfigService.normalizeEmail(rawEmail) else {
            return
        }

        if let preset = MailProviderPreset.match(domain: parts.domain) {
            onboarding.applyDiscoveredConfig(preset.discoveredConfig(email: parts.email))
            return
        }

        if previousDomain != parts.domain {
            onboarding.activePreset = nil
            onboarding.discoverySourceCaption = nil
        }

        let targetEmail = parts.email
        let targetDomain = parts.domain
        discoveryTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(500))
            } catch {
                return
            }

            guard !Task.isCancelled,
                  onboarding.shouldStartDiscovery(for: onboarding.email),
                  MailAutoconfigService.normalizeEmail(onboarding.email)?.email == targetEmail else {
                return
            }

            onboarding.markDiscoveryStarted(domain: targetDomain)
            let discovered = await appModel.discoverMailConfig(email: targetEmail)

            guard !Task.isCancelled,
                  onboarding.shouldStartDiscovery(for: onboarding.email),
                  MailAutoconfigService.normalizeEmail(onboarding.email)?.email == targetEmail else {
                return
            }

            if let discovered {
                onboarding.applyDiscoveredConfig(discovered)
            } else {
                onboarding.markDiscoveryMissed(domain: targetDomain)
            }
        }
    }

    // MARK: - Validation & Actions

    private var parsedImapPort: Int? {
        guard let port = Int(onboarding.imapPortText.trimmingCharacters(in: .whitespaces)),
              (1...65535).contains(port) else {
            return nil
        }
        return port
    }

    private var parsedSmtpPort: Int? {
        guard let port = Int(onboarding.smtpPortText.trimmingCharacters(in: .whitespaces)),
              (1...65535).contains(port) else {
            return nil
        }
        return port
    }

    private var hasRequiredFields: Bool {
        !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !onboarding.email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !onboarding.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !onboarding.imapHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !onboarding.smtpHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
            email: onboarding.email.trimmingCharacters(in: .whitespacesAndNewlines),
            imapHost: onboarding.imapHost.trimmingCharacters(in: .whitespacesAndNewlines),
            imapPort: imapPort,
            imapSecurity: onboarding.imapSecurity,
            smtpHost: onboarding.smtpHost.trimmingCharacters(in: .whitespacesAndNewlines),
            smtpPort: smtpPort,
            smtpSecurity: onboarding.smtpSecurity,
            username: onboarding.username.trimmingCharacters(in: .whitespacesAndNewlines),
            appendToSent: onboarding.appendToSent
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
            onboarding.markConnectionTestFailed()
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
