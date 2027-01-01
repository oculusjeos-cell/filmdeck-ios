import SwiftUI

// Profile is the one sheet behind the profile button: the account, the three
// looks, reports and the version. Nothing here loads a web page.
struct ProfileSheet: View {
    @Environment(Deck.self) private var deck
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ProfileView()
        }
        .tint(Palette.text)
        .overlay(alignment: .bottom) { NoticeBar().padding(.bottom, 12) }
        .environment(\.theme, deck.theme)
        .environment(\.shut, { dismiss() })
        .preferredColorScheme(deck.theme.scheme)
        // Profile opens at its full height every time, on every tab.
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}

// Done closes the whole sheet from the page that shows it.
struct DoneButton: ViewModifier {
    @Environment(\.shut) private var shut

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") { shut?() }
                    .font(.deck(16, .semibold))
                    .accessibilityIdentifier("profile-done")
            }
        }
    }
}

enum AccountWords {
    static let unavailable = "Accounts are being connected. You can keep watching as a guest."

    static let limitTitle = "This account is signed in on as many devices as it can be"
    static let limitDetail = "You can sign in here by signing out the device that has been signed in the longest. "
        + "Nothing is signed out unless you choose to."
    static let limitConfirm = "Sign in and sign out the oldest device"
    static let limitCancel = "Not now"

    static func text(_ error: Error) -> String {
        if let failure = error as? APIError {
            switch failure.code {
            case "invalid_login":
                return failure.message.isEmpty ? "That username or password is not right." : failure.message
            case "account_exists":
                return failure.message.isEmpty ? "That username is taken." : failure.message
            case "wrong_password":
                return failure.message.isEmpty ? "That password is not right." : failure.message
            case "accounts_unavailable":
                return unavailable
            default:
                if failure.sessionEnded { return "Your session ended. Sign in again." }
                return failure.summary
            }
        }
        if error is URLError { return "Check your connection and try again." }
        return "Something went wrong. Try again."
    }

    // The mark for an account: its first letter or number.
    static func initial(_ name: String) -> String {
        guard let mark = name.first(where: { $0.isLetter || $0.isNumber }) ?? name.first else { return "" }
        return String(mark).uppercased()
    }

    static func usernameProblem(_ name: String) -> String? {
        name.range(of: #"^[A-Za-z0-9_.-]{1,32}\z"#, options: .regularExpression) == nil
            ? "Usernames use 1 to 32 letters, numbers, dots, dashes or underscores." : nil
    }

    static func passwordProblem(_ password: String) -> String? {
        (4...128).contains(password.utf16.count) ? nil : "Passwords need 4 to 128 characters."
    }

    static func emailProblem(_ email: String) -> String? {
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
        if address.isEmpty { return nil }
        let valid = address.range(of: #"^[^@\s]+@[^@\s]+\.[^@\s]+\z"#, options: .regularExpression) != nil
        return valid && address.count <= 254 ? nil : "Enter a valid email, or leave it empty."
    }
}

private struct FieldBox<Content: View>: View {
    let focused: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .font(.deckBody)
            .foregroundStyle(Palette.text)
            .padding(.horizontal, 14)
            .frame(minHeight: 52)
            .background(Palette.tile, in: .rect(cornerRadius: Palette.corner))
            .overlay(RoundedRectangle(cornerRadius: Palette.corner)
                .strokeBorder(focused ? Palette.text : Palette.strongLine, lineWidth: focused ? 1.5 : 1))
    }
}

private struct Problem: View {
    let text: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill").accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.deck(14, .medium, relativeTo: .subheadline))
        .foregroundStyle(Palette.alert)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct Confirmation: View {
    let text: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.text).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.deck(14, .medium, relativeTo: .subheadline))
        .foregroundStyle(Palette.text)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// Fixture runs leave AutoFill out, so no system password sheet covers a test.
private func autofill(_ type: UITextContentType, _ deck: Deck) -> UITextContentType? {
    deck.mode == .fixture ? nil : type
}

private func hint(_ text: String) -> Text {
    Text(text).foregroundStyle(Palette.mute)
}

struct AccountView: View {
    @Environment(Deck.self) private var deck
    @Environment(\.grow) private var grow

    var body: some View {
        Group {
            if let account = deck.library.account {
                SignedInView(account: account)
            } else {
                AuthForm()
            }
        }
        .navigationTitle("Account")
        .navigationBarTitleDisplayMode(.inline)
        .modifier(DoneButton())
        // Typing and the account's own pages need the tall size.
        .onAppear { grow?() }
    }
}

private struct AuthForm: View {
    enum Mode { case signIn, register, reset }
    enum Field: Hashable { case username, password, email, identifier }

    @Environment(Deck.self) private var deck
    @Environment(\.shut) private var shut
    @State private var mode = Mode.signIn
    @State private var username = ""
    @State private var password = ""
    @State private var email = ""
    @State private var identifier = ""
    @State private var busy = false
    @State private var problem: String?
    @State private var sent: String?
    // The service refused the sign-in because the account is signed in on as
    // many devices as it can be. It signed nothing out.
    @State private var full = false
    @FocusState private var focus: Field?

    private var available: Bool { deck.library.accountsAvailable }
    private var heading: String {
        switch mode {
        case .signIn: return "Your films, on every device"
        case .register: return "Make an account"
        case .reset: return "Reset your password"
        }
    }
    private var detail: String {
        switch mode {
        case .signIn: return "Sign in to sync your list, watch history and progress."
        case .register: return "Save your list and pick up where you left off."
        case .reset: return "Enter your username or email. If your account has an email, we will send a reset link."
        }
    }
    private var action: String {
        switch mode {
        case .signIn: return "Sign in"
        case .register: return "Create account"
        case .reset: return "Send reset link"
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(heading)
                    .font(.deck(28, .bold, relativeTo: .title))
                    .foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("auth-heading")
                Text(detail)
                    .font(.deck(15, relativeTo: .subheadline))
                    .foregroundStyle(Palette.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 6)
                if !available {
                    Text(AccountWords.unavailable)
                        .font(.deck(14, .medium, relativeTo: .subheadline))
                        .foregroundStyle(Palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Palette.tile, in: .rect(cornerRadius: Palette.corner))
                        .accessibilityIdentifier("auth-unavailable")
                }
                fields
                if let problem { Problem(text: problem).accessibilityIdentifier("auth-error") }
                if let sent { Confirmation(text: sent).accessibilityIdentifier("auth-sent") }
                if full {
                    limit
                } else {
                    Button { submit() } label: {
                        if busy { ProgressView().tint(Palette.onLamp) } else { Text(action) }
                    }
                    .buttonStyle(LampButtonStyle())
                    .disabled(busy || !available)
                    .padding(.top, 4)
                    .accessibilityLabel(action)
                    .accessibilityIdentifier("auth-submit")
                    links
                }
            }
            .padding(.horizontal, Palette.gutter)
            .padding(.top, 12)
            .padding(.bottom, 40)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    @ViewBuilder private var fields: some View {
        if mode == .reset {
            FieldBox(focused: focus == .identifier) {
                TextField("Username or email", text: $identifier, prompt: hint("Username or email"))
                    .textContentType(autofill(.username, deck))
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.send)
                    .focused($focus, equals: .identifier)
                    .onSubmit { submit() }
                    .accessibilityIdentifier("auth-identifier")
            }
        } else {
            FieldBox(focused: focus == .username) {
                TextField("Username", text: $username, prompt: hint("Username"))
                    .textContentType(autofill(.username, deck))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
                    .focused($focus, equals: .username)
                    .onSubmit { focus = .password }
                    .accessibilityIdentifier("auth-username")
                    .disabled(full)
            }
            FieldBox(focused: focus == .password) {
                SecureField("Password", text: $password, prompt: hint("Password"))
                    .textContentType(autofill(mode == .register ? .newPassword : .password, deck))
                    .submitLabel(mode == .register ? .next : .go)
                    .focused($focus, equals: .password)
                    .onSubmit {
                        if mode == .register { focus = .email } else { submit() }
                    }
                    .accessibilityIdentifier("auth-password")
                    .disabled(full)
            }
            if mode == .register {
                FieldBox(focused: focus == .email) {
                    TextField("Email", text: $email, prompt: hint("Email, optional, for password resets"))
                        .textContentType(.emailAddress)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .focused($focus, equals: .email)
                        .onSubmit { submit() }
                        .accessibilityIdentifier("auth-email")
                }
            }
        }
    }

    // The one choice that signs another device out, and only when it is made.
    @ViewBuilder private var limit: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(AccountWords.limitTitle)
                .font(.deck(16, .semibold, relativeTo: .headline))
                .foregroundStyle(Palette.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(AccountWords.limitDetail)
                .font(.deck(14, relativeTo: .subheadline))
                .foregroundStyle(Palette.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.tile, in: .rect(cornerRadius: Palette.corner))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("auth-limit")
        Button { submit(replacing: true) } label: {
            if busy { ProgressView().tint(Palette.onLamp) } else { Text(AccountWords.limitConfirm) }
        }
        .buttonStyle(LampButtonStyle())
        .disabled(busy || !available)
        .accessibilityLabel(AccountWords.limitConfirm)
        .accessibilityIdentifier("auth-limit-confirm")
        Button(AccountWords.limitCancel) {
            full = false
            password = ""
        }
        .buttonStyle(QuietButtonStyle())
        .disabled(busy)
        .accessibilityIdentifier("auth-limit-cancel")
    }

    @ViewBuilder private var links: some View {
        VStack(spacing: 0) {
            switch mode {
            case .signIn:
                link("Create an account", id: "auth-register") { change(.register) }
                if deck.library.emailDelivery {
                    link("Forgot password?", id: "auth-forgot") { change(.reset) }
                }
            case .register:
                link("I already have an account", id: "auth-signin") { change(.signIn) }
            case .reset:
                link("Back to sign in", id: "auth-signin") { change(.signIn) }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func link(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.deck(15, .semibold, relativeTo: .subheadline))
                .foregroundStyle(Palette.text)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .accessibilityIdentifier(id)
    }

    private func change(_ next: Mode) {
        if next == .reset && identifier.isEmpty { identifier = username }
        mode = next
        problem = nil
        sent = nil
        full = false
        password = ""
    }

    private func check() -> String? {
        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
        switch mode {
        case .signIn:
            return name.isEmpty || password.isEmpty ? "Enter your username and password." : nil
        case .register:
            return AccountWords.usernameProblem(name) ?? AccountWords.passwordProblem(password)
                ?? AccountWords.emailProblem(email)
        case .reset:
            return identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Enter your username or email." : nil
        }
    }

    // `replacing` is true only from the button that says it signs the oldest device out.
    private func submit(replacing: Bool = false) {
        guard !busy, available else { return }
        guard !full || replacing else { return }
        problem = nil
        sent = nil
        if let issue = check() {
            full = false
            problem = issue
            return
        }
        busy = true
        focus = nil
        let owner = deck
        let library = owner.library
        let current = mode
        Task {
            do {
                switch current {
                case .signIn:
                    try await library.signIn(username: username, password: password, replaceOldest: replacing)
                    full = false
                    finish(owner)
                case .register:
                    try await library.register(username: username, password: password, email: email)
                    finish(owner)
                case .reset:
                    sent = try await library.requestReset(identifier)
                }
            } catch let error as APIError where error.sessionLimit && current == .signIn {
                // Nothing was signed out. The viewer is asked, and may say no.
                full = true
            } catch {
                full = false
                problem = AccountWords.text(error)
            }
            busy = false
        }
    }

    // With nothing left to decide, the sheet steps away and the app shows who is signed in.
    private func finish(_ owner: Deck) {
        password = ""
        let library = owner.library
        guard !library.guestOffer, let name = library.account?.username else { return }
        library.notice = Notice(text: "Signed in as \(name).")
        shut?()
    }
}

private struct SignedInView: View {
    @Environment(Deck.self) private var deck
    let account: Account
    @State private var leaving = false

    var body: some View {
        let library = deck.library
        let working = library.syncing || library.restoring
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 14) {
                    Text(AccountWords.initial(account.username))
                        .font(.deck(22, .bold, relativeTo: .title2))
                        .foregroundStyle(Palette.onLamp)
                        .frame(width: 56, height: 56)
                        .background(Palette.lamp, in: Circle())
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(account.username)
                            .font(.deck(20, .bold, relativeTo: .title3))
                            .foregroundStyle(Palette.text)
                            .lineLimit(1)
                            .accessibilityIdentifier("account-name")
                        Text(account.email ?? "No email added")
                            .font(.deck(14, relativeTo: .subheadline))
                            .foregroundStyle(Palette.dim)
                            .lineLimit(1)
                            .accessibilityIdentifier("account-email")
                    }
                }
                HStack(spacing: 10) {
                    if working {
                        ProgressView().tint(Palette.dim)
                    } else {
                        Image(systemName: "checkmark.icloud").foregroundStyle(Palette.text).accessibilityHidden(true)
                    }
                    Text(working ? "Opening your library" : "Your library is synced.")
                        .font(.deck(14, .medium, relativeTo: .subheadline))
                        .foregroundStyle(Palette.text)
                        .accessibilityIdentifier("account-sync")
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 52)
                .background(Palette.tile, in: .rect(cornerRadius: Palette.corner))
                if library.guestOffer { GuestOfferCard() }
                SharingCard(account: account)
                VStack(spacing: 0) {
                    NavigationLink { EmailForm(current: account.email ?? "") } label: {
                        SettingRow(symbol: "envelope", title: "Email", value: account.email == nil ? "Add" : "Change")
                    }
                    .accessibilityIdentifier("account-edit-email")
                    Rectangle().fill(Palette.line).frame(height: 1).padding(.leading, 50)
                    NavigationLink { PasswordForm() } label: {
                        SettingRow(symbol: "key", title: "Change password", value: nil)
                    }
                    .accessibilityIdentifier("account-edit-password")
                }
                .buttonStyle(.plain)
                .background(Palette.tile, in: .rect(cornerRadius: Palette.corner))
                Button {
                    leaving = true
                    Task {
                        await library.signOut()
                        leaving = false
                    }
                } label: {
                    if leaving { ProgressView().tint(Palette.text) } else { Text("Sign out") }
                }
                .buttonStyle(QuietButtonStyle())
                .disabled(leaving)
                .accessibilityLabel("Sign out")
                .accessibilityIdentifier("account-signout")
                NavigationLink { DeleteForm() } label: {
                    Text("Delete account")
                        .font(.deck(15, .semibold, relativeTo: .subheadline))
                        .foregroundStyle(Palette.alert)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("account-delete")
            }
            .padding(.horizontal, Palette.gutter)
            .padding(.top, 16)
            .padding(.bottom, 40)
        }
    }
}

struct SettingRow: View {
    let symbol: String
    let title: String
    var value: String?
    var chevron = true

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Palette.dim)
                .frame(width: 24)
                .accessibilityHidden(true)
            Text(title).font(.deckBody).foregroundStyle(Palette.text).lineLimit(1)
            Spacer(minLength: 8)
            if let value {
                Text(value).font(.deck(15, relativeTo: .subheadline)).foregroundStyle(Palette.mute).lineLimit(1)
            }
            if chevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.mute)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }
}

private struct EmailForm: View {
    @Environment(Deck.self) private var deck
    @State private var email: String
    @State private var busy = false
    @State private var problem: String?
    @State private var saved = false
    @FocusState private var focused: Bool

    init(current: String) { _email = State(initialValue: current) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                FieldBox(focused: focused) {
                    TextField("Email", text: $email, prompt: hint("Email, optional, for password resets"))
                        .textContentType(.emailAddress)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .focused($focused)
                        .onSubmit { save() }
                        .accessibilityIdentifier("email-field")
                }
                if let problem { Problem(text: problem).accessibilityIdentifier("email-error") }
                if saved { Confirmation(text: "Email saved.").accessibilityIdentifier("email-saved") }
                Button(action: save) {
                    if busy { ProgressView().tint(Palette.onLamp) } else { Text("Save email") }
                }
                .buttonStyle(LampButtonStyle())
                .disabled(busy)
                .accessibilityLabel("Save email")
                .accessibilityIdentifier("email-save")
            }
            .padding(.horizontal, Palette.gutter)
            .padding(.top, 16)
        }
        .navigationTitle("Email")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func save() {
        guard !busy else { return }
        saved = false
        problem = AccountWords.emailProblem(email)
        guard problem == nil else { return }
        busy = true
        focused = false
        let library = deck.library
        Task {
            do {
                try await library.updateEmail(email)
                saved = true
            } catch {
                problem = AccountWords.text(error)
            }
            busy = false
        }
    }
}

private struct PasswordForm: View {
    enum Field: Hashable { case first, second }
    @Environment(Deck.self) private var deck
    @State private var password = ""
    @State private var again = ""
    @State private var busy = false
    @State private var problem: String?
    @State private var saved = false
    @FocusState private var focus: Field?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                FieldBox(focused: focus == .first) {
                    SecureField("New password", text: $password, prompt: hint("New password"))
                        .textContentType(autofill(.newPassword, deck))
                        .submitLabel(.next)
                        .focused($focus, equals: .first)
                        .onSubmit { focus = .second }
                        .accessibilityIdentifier("password-new")
                }
                FieldBox(focused: focus == .second) {
                    SecureField("Repeat new password", text: $again, prompt: hint("Repeat new password"))
                        .textContentType(autofill(.newPassword, deck))
                        .submitLabel(.done)
                        .focused($focus, equals: .second)
                        .onSubmit { save() }
                        .accessibilityIdentifier("password-again")
                }
                if let problem { Problem(text: problem).accessibilityIdentifier("password-error") }
                if saved {
                    Confirmation(text: "Password changed. Other devices were signed out.")
                        .accessibilityIdentifier("password-saved")
                }
                Button(action: save) {
                    if busy { ProgressView().tint(Palette.onLamp) } else { Text("Change password") }
                }
                .buttonStyle(LampButtonStyle())
                .disabled(busy)
                .accessibilityLabel("Change password")
                .accessibilityIdentifier("password-save")
            }
            .padding(.horizontal, Palette.gutter)
            .padding(.top, 16)
        }
        .navigationTitle("Password")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func save() {
        guard !busy else { return }
        saved = false
        problem = AccountWords.passwordProblem(password) ?? (password == again ? nil : "The passwords do not match.")
        guard problem == nil else { return }
        busy = true
        focus = nil
        let library = deck.library
        Task {
            do {
                try await library.changePassword(password)
                saved = true
                password = ""
                again = ""
            } catch {
                problem = AccountWords.text(error)
            }
            busy = false
        }
    }
}

private struct DeleteForm: View {
    @Environment(Deck.self) private var deck
    @Environment(\.shut) private var shut
    @State private var password = ""
    @State private var busy = false
    @State private var problem: String?
    @State private var confirming = false
    @FocusState private var focused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("This deletes your account with its list, history and progress. It cannot be undone.")
                    .font(.deck(15, relativeTo: .subheadline))
                    .foregroundStyle(Palette.dim)
                    .fixedSize(horizontal: false, vertical: true)
                FieldBox(focused: focused) {
                    SecureField("Current password", text: $password, prompt: hint("Current password"))
                        .textContentType(autofill(.password, deck))
                        .submitLabel(.done)
                        .focused($focused)
                        .accessibilityIdentifier("delete-password")
                }
                if let problem { Problem(text: problem).accessibilityIdentifier("delete-error") }
                Button {
                    problem = password.isEmpty ? "Enter your current password." : nil
                    if problem == nil {
                        focused = false
                        confirming = true
                    }
                } label: {
                    if busy { ProgressView().tint(Palette.text) } else { Text("Delete account").foregroundStyle(Palette.alert) }
                }
                .buttonStyle(QuietButtonStyle())
                .disabled(busy)
                .accessibilityLabel("Delete account")
                .accessibilityIdentifier("delete-submit")
            }
            .padding(.horizontal, Palette.gutter)
            .padding(.top, 16)
        }
        .navigationTitle("Delete account")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Delete your account?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Delete account", role: .destructive, action: remove)
            Button("Cancel", role: .cancel) {}
        }
    }

    private func remove() {
        guard !busy else { return }
        busy = true
        let owner = deck
        let library = owner.library
        Task {
            do {
                try await library.deleteAccount(password: password)
                busy = false
                // The account is gone, so its sheet closes and the app says so.
                if library.account == nil { shut?() }
            } catch {
                problem = AccountWords.text(error)
                busy = false
            }
        }
    }
}

struct ProfileView: View {
    @Environment(Deck.self) private var deck

    var body: some View {
        let account = deck.library.account
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                NavigationLink { AccountView() } label: { identity(account) }
                    .buttonStyle(.plain)
                    .background(Palette.tile, in: .rect(cornerRadius: Palette.corner))
                    .accessibilityLabel(account.map { "Account, " + $0.username } ?? "Sign in")
                    .accessibilityIdentifier("profile-account")
                group("Appearance") {
                    ForEach(Theme.all) { choice in
                        themeRow(choice)
                        if choice != Theme.all.last {
                            Rectangle().fill(Palette.line).frame(height: 1).padding(.leading, 50)
                        }
                    }
                }
                group("Watch time") {
                    NavigationLink { LoserboardView() } label: {
                        SettingRow(symbol: "trophy", title: "Loserboard")
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("profile-loserboard")
                }
                group("Storage") {
                    NavigationLink { StorageView() } label: {
                        SettingRow(symbol: "internaldrive", title: "Storage",
                                   value: Bytes.text(deck.downloads.usage.downloads + deck.downloads.usage.cache))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("profile-storage")
                }
                group("Help") {
                    NavigationLink { ReportView(subject: .app) } label: {
                        SettingRow(symbol: "exclamationmark.bubble", title: "Report a problem")
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("profile-report")
                    Rectangle().fill(Palette.line).frame(height: 1).padding(.leading, 50)
                    NavigationLink { RequestView() } label: {
                        SettingRow(symbol: "plus.bubble", title: "Request a title")
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("profile-request")
                    Rectangle().fill(Palette.line).frame(height: 1).padding(.leading, 50)
                    NavigationLink { AboutView() } label: {
                        SettingRow(symbol: "questionmark.circle", title: "About FilmDeck")
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("profile-about")
                }
                group("About") {
                    SettingRow(symbol: "info.circle", title: "Version", value: Self.version, chevron: false)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("profile-version")
                }
            }
            .padding(.horizontal, Palette.gutter)
            .padding(.top, 16)
            .padding(.bottom, 40)
        }
        .navigationTitle("Profile")
        .navigationBarTitleDisplayMode(.inline)
        .modifier(DoneButton())
        .task { await deck.downloads.measure() }
    }

    // Who is signed in, or the way to sign in.
    private func identity(_ account: Account?) -> some View {
        HStack(spacing: 14) {
            Group {
                if let account {
                    Text(AccountWords.initial(account.username))
                        .font(.deck(18, .bold, relativeTo: .title3))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .foregroundStyle(Palette.onLamp)
                        .frame(width: 44, height: 44)
                        .background(Palette.lamp, in: Circle())
                } else {
                    Image(systemName: "person.fill")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(Palette.dim)
                        .frame(width: 44, height: 44)
                        .background(Palette.line, in: Circle())
                }
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(account?.username ?? "Sign in")
                    .font(.deck(17, .semibold, relativeTo: .headline))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                if account != nil {
                    Text("Signed in")
                        .font(.deck(14, relativeTo: .subheadline))
                        .foregroundStyle(Palette.dim)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.mute)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 68)
        .contentShape(Rectangle())
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? ""
        return build.isEmpty ? short : "\(short) (\(build))"
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.deck(13, .semibold, relativeTo: .footnote))
            .foregroundStyle(Palette.mute)
            .accessibilityAddTraits(.isHeader)
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            label(title)
            VStack(spacing: 0) { content() }
                .background(Palette.tile, in: .rect(cornerRadius: Palette.corner))
        }
    }

    private func themeRow(_ choice: Theme) -> some View {
        let selected = deck.theme == choice
        let symbol = choice.bright ? "sun.max" : (choice.id == "midnight" ? "moon.stars" : "moon")
        return Button { deck.choose(choice) } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Palette.dim)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                Text(choice.name).font(.deckBody).foregroundStyle(Palette.text)
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Palette.text)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(choice.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("theme-" + choice.id)
    }
}
