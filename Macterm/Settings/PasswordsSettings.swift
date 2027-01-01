import AppKit
import SwiftUI

enum PasswordsEntries {
    static let enable = SettingsEntry("Enable password manager", words: "keychain, autofill, sudo, credentials")
    static let authentication = SettingsEntry(
        "Require authentication",
        description: """
        Asks for Touch ID, or your login password, before it fills in \
        or shows a saved password.
        """,
        words: "fingerprint, biometric, lock, security"
    )
    static let prompts = SettingsSection(nil, [enable, authentication])

    /// The pane has a search of its own for the saved passwords.
    static let saved = SettingsSection("Saved Passwords", words: "keychain, credentials, secrets, login")

    static let sections = [prompts, saved]
}

/// Passwords settings: how the password manager behaves at a prompt, and the
/// searchable list of what it has saved. Each saved password is filed under
/// the command that asked for it plus the prompt it printed
/// (`PasswordEntryID`); the secrets themselves live in the login keychain and
/// are read only to autofill or copy, behind the same authentication.
struct PasswordsSettings: View {
    private var vault: PasswordVault { .shared }

    @Bindable private var preferences = Preferences.shared
    @State private var authentication: String = Preferences.shared.passwordAutofillAuthentication.rawValue
    @State private var query = ""
    @State private var pendingRemoval: SavedPassword?
    /// The editor sheet that is up: an entry's Details (the full command,
    /// prompt and, after authentication, password, for rows the list
    /// truncates), or a new entry from the `+`.
    @State private var editor: PasswordEditorRequest?

    var body: some View {
        SettingsForm(.passwords) {
            Section {
                SettingsInfoPanel(
                    symbol: "key",
                    title: String(localized: "Password Manager", comment: "Settings pane"),
                    caption: String(
                        localized: """
                        Macterm offers to save a password that you type at a password prompt after it works, and fills it in the \
                        next time. It keeps passwords in your login keychain.
                        """
                    ),
                    docs: .passwords
                )
            }

            SettingsFileBanner()

            Section {
                Toggle(isOn: $preferences.passwordManagerEnabled) {
                    SettingsRowLabel(PasswordsEntries.enable)
                }
                .inSettingsFile()
                .settingsRow(PasswordsEntries.enable)

                Group {
                    Picker(selection: $authentication) {
                        ForEach(PasswordAutofillAuthentication.allCases) { option in
                            Text(option.displayName).tag(option.rawValue)
                        }
                    } label: {
                        SettingsRowLabel(PasswordsEntries.authentication, dims: true)
                    }
                    .onChange(of: authentication) { _, v in
                        Preferences.shared.passwordAutofillAuthentication = PasswordAutofillAuthentication(rawValue: v) ?? .untilLocked
                        PasswordAuthenticator.shared.lock()
                    }
                }
                .disabled(!preferences.passwordManagerEnabled)
                .settingsRow(PasswordsEntries.authentication)
            }

            Section {
                SettingsSearchField(text: $query, prompt: "Search saved passwords")
                    .settingsFirstPart(of: PasswordsEntries.saved)
                if vault.entries.isEmpty {
                    Text("No saved passwords.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .settingsPart(of: PasswordsEntries.saved)
                } else if filtered.isEmpty {
                    Text("No saved passwords match “\(query)”.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .settingsPart(of: PasswordsEntries.saved)
                } else {
                    ForEach(filtered) { entry in
                        SavedPasswordRow(
                            entry: entry,
                            onDetails: { editor = .edit(entry) },
                            onCopy: { copy(entry) },
                            onRemove: { pendingRemoval = entry }
                        )
                        .settingsPart(of: PasswordsEntries.saved)
                    }
                }
                if let error = vault.lastError {
                    Text(error).settingsSecondaryText()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .settingsPart(of: PasswordsEntries.saved)
                }
            } header: {
                SettingsSectionHeader(PasswordsEntries.saved, docs: .savedPasswords) {
                    Button {
                        editor = .new()
                    } label: {
                        Label("Add Password", systemImage: "plus")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.borderless)
                    .appKitHelp("Add a password")
                }
            }
        }
        .onAppear { vault.reload() }
        .sheet(item: $editor) { request in
            PasswordEditorSheet(request: request, vault: vault)
        }
        .alert(
            "Remove saved password?",
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            )
        ) {
            Button("Cancel", role: .cancel) { pendingRemoval = nil }
                .keyboardShortcut(.cancelAction)
            Button("Remove", role: .destructive) {
                if let entry = pendingRemoval { vault.remove(entry.id) }
                pendingRemoval = nil
            }
            .keyboardShortcut(.defaultAction)
        } message: {
            Text("Macterm removes the password for “\(pendingRemoval?.id.title ?? "")” from your keychain.")
        }
    }

    private var filtered: [SavedPassword] {
        vault.entries(matching: query)
    }

    /// Copy behind the same gate as Autofill.
    private func copy(_ entry: SavedPassword) {
        Task { @MainActor in
            let authorized = await PasswordAuthenticator.shared.authorize(
                reason: String(
                    localized: "copy the password for “\(entry.id.title)”",
                    comment: "Touch ID reason. It completes the system sentence “Macterm is trying to …”."
                )
            )
            guard authorized, let secret = vault.password(for: entry.id) else { return }
            PasswordClipboard.copy(secret)
        }
    }
}

/// The general pasteboard write for a password, marked concealed so clipboard
/// managers that honor the convention don't keep it.
enum PasswordClipboard {
    static func copy(_ secret: String) {
        let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.declareTypes([.string, concealed], owner: nil)
        pasteboard.setString(secret, forType: .string)
        pasteboard.setString("", forType: concealed)
    }
}

private struct SavedPasswordRow: View {
    let entry: SavedPassword
    let onDetails: () -> Void
    let onCopy: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(verbatim: entry.id.displayCommand ?? String(localized: "Any command"))
                        .font(.body.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let host = entry.id.host {
                        HostPill(host: host)
                            .frame(maxWidth: 220, alignment: .leading)
                            .layoutPriority(1)
                    }
                }
                Text(verbatim: entry.id.isOnDemandOnly ? String(localized: "Filled from the command palette only") : entry.id.prompt)
                    .font(entry.id.isOnDemandOnly ? .caption : .caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            if let modified = entry.modified {
                Text(modified, format: .dateTime.year().month().day())
                    .settingsSecondaryText()
            }

            Menu {
                menuItems
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.vertical, 2)
        .contextMenu { menuItems }
    }

    @ViewBuilder
    private var menuItems: some View {
        Button("Details…") { onDetails() }
        Button("Copy Password") { onCopy() }
        Divider()
        Button("Remove…", role: .destructive) { onRemove() }
    }
}

/// The host of a host's entry (`PasswordEntryID.host`), apart from the
/// command. The row gives it its width first, up to a limit, so a long host
/// does not hide the command. System styles, not `MactermTheme`: the Settings
/// window follows the system appearance.
private struct HostPill: View {
    let host: String

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "network")
            Text(verbatim: host)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(.caption.monospaced())
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
        .padding(.vertical, 1)
        .background(.quaternary, in: Capsule())
        .appKitHelp(verbatim: host)
    }
}
