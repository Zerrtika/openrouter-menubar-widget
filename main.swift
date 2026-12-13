import AppKit
import Foundation
import LocalAuthentication
import Security
import SwiftUI

// MARK: - Constants

private let creditsURL = URL(string: "https://openrouter.ai/api/v1/credits")!
private let dashboardURL = URL(string: "https://openrouter.ai/")!
private let repoURL = URL(string: "https://github.com/Zerrtika/openrouter-menubar-widget")!

// MARK: - Keychain

/// Outcome of a Keychain read. `noAccess` means the item exists but macOS has not granted this
/// build access yet, so the app can report it instead of surfacing a password dialog.
enum KeychainResult {
    case key(String)
    case missing
    case noAccess
    case failed(OSStatus)
}

/// Minimal Keychain helper: one generic-password item per account, holding that account's API key.
enum Keychain {
    private static let service = "com.zerrtika.openrouter-credits"
    /// Name of the single item written by versions before multi-account support.
    private static let legacyAccount = "openrouter-api-key"

    private static func accountName(for id: UUID) -> String {
        "account-\(id.uuidString)"
    }

    private static func baseQuery(_ account: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ]
    }

    static func load(_ id: UUID, interactive: Bool = false) -> KeychainResult {
        var query = baseQuery(accountName(for: id))
        query[kSecReturnData] = kCFBooleanTrue
        query[kSecMatchLimit] = kSecMatchLimitOne
        if !interactive {
            // With UI disabled, a missing grant fails at once instead of showing the macOS
            // password dialog during a background refresh. Settings offers an explicit grant.
            let context = LAContext()
            context.interactionNotAllowed = true
            query[kSecUseAuthenticationContext] = context
        }

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data,
                  let key = String(data: data, encoding: .utf8) else { return .failed(status) }
            return .key(key)
        case errSecItemNotFound:
            return .missing
        case errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled:
            return .noAccess
        default:
            return .failed(status)
        }
    }

    private static func loadItem(_ account: String) -> String? {
        var query = baseQuery(account)
        query[kSecReturnData] = kCFBooleanTrue
        query[kSecMatchLimit] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let key = String(data: data, encoding: .utf8) else { return nil }
        return key
    }

    @discardableResult
    static func save(_ key: String, for id: UUID) -> Bool {
        saveItem(key, account: accountName(for: id))
    }

    private static func saveItem(_ key: String, account: String) -> Bool {
        var query = baseQuery(account)
        query[kSecValueData] = Data(key.utf8)
        query[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly

        let added = SecItemAdd(query as CFDictionary, nil)
        if added == errSecSuccess { return true }
        guard added == errSecDuplicateItem else { return false }

        // Already stored: replace the data in place.
        let attributes: [CFString: Any] = [kSecValueData: Data(key.utf8)]
        return SecItemUpdate(baseQuery(account) as CFDictionary, attributes as CFDictionary) == errSecSuccess
    }

    @discardableResult
    static func delete(_ id: UUID) -> Bool {
        deleteItem(accountName(for: id))
    }

    private static func deleteItem(_ account: String) -> Bool {
        let status = SecItemDelete(baseQuery(account) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    /// Key saved by an older single-account build, if any.
    static func legacyKey() -> String? {
        guard let key = loadItem(legacyAccount), !key.isEmpty else { return nil }
        return key
    }

    static func deleteLegacyKey() {
        _ = deleteItem(legacyAccount)
    }
}

// MARK: - API types

private struct CreditsResponse: Decodable {
    let data: Credits
}

private struct Credits: Decodable {
    let totalCredits: Double
    let totalUsage: Double

    enum CodingKeys: String, CodingKey {
        case totalCredits = "total_credits"
        case totalUsage = "total_usage"
    }
}

private enum APIError: LocalizedError {
    case unauthorized
    case badStatus(Int)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .unauthorized:
            return "Unauthorized (401/403). Check the API key — a management key may be required."
        case .badStatus(let code):
            return "OpenRouter returned HTTP \(code)."
        case .invalidResponse:
            return "Unexpected response from OpenRouter."
        }
    }
}

// MARK: - Updates

/// Asks GitHub for the latest release tag so Settings can say whether this build is current.
@MainActor
final class UpdateChecker: ObservableObject {
    private static let latestReleaseURL = URL(string: "https://api.github.com/repos/Zerrtika/openrouter-menubar-widget/releases/latest")!

    private struct Release: Decodable {
        let tagName: String
        let htmlURL: URL

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlURL = "html_url"
        }
    }

    @Published private(set) var latestTag: String?
    @Published private(set) var releasePage: URL?
    @Published private(set) var isChecking = false
    @Published private(set) var checkFailed = false

    static var currentVersion: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    var updateAvailable: Bool {
        guard let latestTag, let current = Self.currentVersion else { return false }
        return Self.isNewer(latestTag, than: current)
    }

    func check() async {
        guard !isChecking, Self.currentVersion != nil else { return }
        isChecking = true
        defer { isChecking = false }

        do {
            var request = URLRequest(url: Self.latestReleaseURL, timeoutInterval: 15)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                checkFailed = true
                return
            }
            let release = try JSONDecoder().decode(Release.self, from: data)
            latestTag = release.tagName
            releasePage = release.htmlURL
            checkFailed = false
        } catch {
            checkFailed = true
        }
    }

    static func isNewer(_ candidate: String, than current: String) -> Bool {
        let candidateParts = versionComponents(candidate)
        let currentParts = versionComponents(current)
        for index in 0..<max(candidateParts.count, currentParts.count) {
            let left = index < candidateParts.count ? candidateParts[index] : 0
            let right = index < currentParts.count ? currentParts[index] : 0
            if left != right { return left > right }
        }
        return false
    }

    private static func versionComponents(_ raw: String) -> [Int] {
        raw.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
    }
}

// MARK: - Model

/// One OpenRouter account. The name is stored in UserDefaults; the key lives in the Keychain
/// under the account's id.
struct Account: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String

    init(id: UUID = UUID(), name: String) {
        self.id = id
        self.name = name
    }

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Account \(id.uuidString.prefix(4))" : trimmed
    }
}

/// The last fetch result for one account.
struct AccountCredits: Equatable {
    var remaining: Double? = nil
    var used: Double? = nil
    var total: Double? = nil
    var status: String = "Not fetched"
    var errorDetail: String? = nil
    var lastUpdated: Date? = nil

    var hasValues: Bool { remaining != nil }
}

@MainActor
final class CreditsModel: ObservableObject {
    private static let intervalKey = "refreshIntervalMinutes"
    private static let accountsKey = "accounts"
    private static let currency: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = "USD"
        formatter.locale = Locale(identifier: "en_US") // always "$", not a localized symbol
        formatter.maximumFractionDigits = 2
        return formatter
    }()

    /// Persisted in UserDefaults; changing it re-schedules the timer via didSet.
    @Published var refreshInterval: Int {
        didSet {
            UserDefaults.standard.set(refreshInterval, forKey: Self.intervalKey)
            scheduleTimer()
        }
    }

    @Published private(set) var accounts: [Account] = []
    @Published private(set) var credits: [UUID: AccountCredits] = [:]
    /// Accounts whose Keychain item this copy of the app may not read yet.
    @Published private(set) var lockedAccountIDs: Set<UUID> = []
    @Published private(set) var isRefreshing = false

    private var timer: Timer?

    init() {
        let saved = UserDefaults.standard.integer(forKey: Self.intervalKey)
        refreshInterval = [1, 5, 30].contains(saved) ? saved : 5
        accounts = Self.loadAccounts()

        // Swift does not call property observers for a property set during
        // initialization, so `refreshInterval`'s didSet never runs here and
        // the periodic timer would otherwise never be created on startup.
        // Schedule it explicitly; didSet still re-schedules later changes.
        scheduleTimer()

        Task { @MainActor in await refresh() }
    }

    // MARK: Formatting

    static func format(_ value: Double?) -> String {
        guard let value else { return "—" }
        return currency.string(from: NSNumber(value: value)) ?? String(format: "$%.2f", value)
    }

    private func sum(_ keyPath: KeyPath<AccountCredits, Double?>) -> Double? {
        let values = accounts.compactMap { credits[$0.id]?[keyPath: keyPath] }
        return values.isEmpty ? nil : values.reduce(0, +)
    }

    var totalRemaining: Double? { sum(\.remaining) }
    var totalUsed: Double? { sum(\.used) }
    var totalCredits: Double? { sum(\.total) }

    var menuTitle: String {
        if let totalRemaining { return Self.format(totalRemaining) }
        if accounts.isEmpty { return "No key set" }
        if isRefreshing { return "…" }
        return firstErrorStatus ?? "—"
    }

    var totalText: String { Self.format(totalRemaining) }
    var usedText: String { Self.format(totalUsed) }
    var totalCreditsText: String { Self.format(totalCredits) }

    /// Status of the first account that reported a problem, if any.
    var firstErrorStatus: String? {
        accounts.compactMap { credits[$0.id] }
            .first { !$0.hasValues && $0.status != "Not fetched" }?
            .status
    }

    var errorDetail: String? {
        accounts.compactMap { credits[$0.id]?.errorDetail }.first
    }

    var updatedText: String? {
        let dates = credits.values.compactMap(\.lastUpdated)
        guard let latest = dates.max() else { return nil }
        return "Updated \(DateFormatter.localizedString(from: latest, dateStyle: .short, timeStyle: .short))"
    }

    // MARK: Accounts

    private static func loadAccounts() -> [Account] {
        if let data = UserDefaults.standard.data(forKey: accountsKey),
           let decoded = try? JSONDecoder().decode([Account].self, from: data) {
            return decoded
        }

        // First launch after upgrading: move the single stored key into an account.
        if let legacy = Keychain.legacyKey() {
            let account = Account(name: "Account 1")
            if Keychain.save(legacy, for: account.id) {
                Keychain.deleteLegacyKey()
                return [account]
            }
        }
        return []
    }

    private func persistAccounts() {
        guard let data = try? JSONEncoder().encode(accounts) else { return }
        UserDefaults.standard.set(data, forKey: Self.accountsKey)
    }

    /// The add form and the model both enforce this so a huge list cannot break the menu.
    static let maxAccounts = 5
    var canAddAccount: Bool { accounts.count < Self.maxAccounts }

    /// Adds an account and stores its key. Returns false when the limit is reached or the key
    /// could not be saved.
    @discardableResult
    func addAccount(name: String, key: String) -> Bool {
        guard canAddAccount else { return false }
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { return false }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let account = Account(name: trimmedName.isEmpty ? "Account \(accounts.count + 1)" : trimmedName)
        guard Keychain.save(trimmedKey, for: account.id) else { return false }

        accounts.append(account)
        persistAccounts()
        Task { @MainActor in await refresh() }
        return true
    }

    /// Reads each key with the macOS dialog enabled, so one grant per item fixes a locked item.
    func grantKeychainAccess() {
        for account in accounts {
            _ = Keychain.load(account.id, interactive: true)
        }
        Task { @MainActor in await refresh() }
    }

    /// Replaces the stored key of an existing account.
    @discardableResult
    func updateKey(_ key: String, for id: UUID) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, Keychain.save(trimmed, for: id) else { return false }
        Task { @MainActor in await refresh() }
        return true
    }

    func rename(_ id: UUID, to newName: String) {
        guard let index = accounts.firstIndex(where: { $0.id == id }) else { return }
        accounts[index].name = newName
        persistAccounts()
    }

    func removeAccount(_ id: UUID) {
        Keychain.delete(id)
        accounts.removeAll { $0.id == id }
        credits[id] = nil
        lockedAccountIDs.remove(id)
        persistAccounts()
    }

    // MARK: Timer

    private func scheduleTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: TimeInterval(refreshInterval * 60),
                                     repeats: true) { _ in
            // The timer block is @Sendable: hop to the main actor to touch the model.
            Task { @MainActor [weak self] in
                await self?.refresh()
            }
        }
    }

    // MARK: Fetching

    /// Refreshes every account. Ignores overlapping refreshes. API keys are never logged or printed.
    func refresh() async {
        guard !isRefreshing else { return }
        guard !accounts.isEmpty else {
            credits = [:]
            lockedAccountIDs = []
            return
        }

        isRefreshing = true
        defer { isRefreshing = false }

        // Adding an account while a refresh is running should not wait for the next interval.
        var repeatFetch = true
        while repeatFetch {
            let snapshot = accounts
            var keys: [UUID: KeychainResult] = [:]
            for account in snapshot {
                keys[account.id] = Keychain.load(account.id)
            }

            var results: [UUID: AccountCredits] = [:]
            var locked: Set<UUID> = []
            await withTaskGroup(of: (UUID, AccountCredits).self) { group in
                for account in snapshot {
                    switch keys[account.id] ?? .missing {
                    case .key(let key):
                        group.addTask { (account.id, await Self.fetch(key: key)) }
                    case .noAccess:
                        locked.insert(account.id)
                        results[account.id] = AccountCredits(
                            status: "Keychain locked",
                            errorDetail: "macOS has not allowed this build to read the key yet. Use Grant Keychain Access in Settings once."
                        )
                    case .missing:
                        group.addTask { (account.id, await Self.fetch(key: nil)) }
                    case .failed(let status):
                        results[account.id] = AccountCredits(
                            status: "Keychain error \(status)",
                            errorDetail: "The Keychain returned error \(status). Re-save the key in Settings."
                        )
                    }
                }
                for await (id, result) in group { results[id] = result }
            }

            credits = results
            lockedAccountIDs = locked
            repeatFetch = accounts.map(\.id) != snapshot.map(\.id)
        }
    }

    private nonisolated static func fetch(key: String?) async -> AccountCredits {
        guard let key, !key.isEmpty else {
            return AccountCredits(status: "No key")
        }

        do {
            var request = URLRequest(url: creditsURL, timeoutInterval: 15)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")

            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }

            switch http.statusCode {
            case 200:
                let credits = try JSONDecoder().decode(CreditsResponse.self, from: data).data
                return AccountCredits(remaining: credits.totalCredits - credits.totalUsage,
                                      used: credits.totalUsage,
                                      total: credits.totalCredits,
                                      status: "Updated",
                                      errorDetail: nil,
                                      lastUpdated: Date())
            case 401, 403:
                return AccountCredits(status: "Unauthorized",
                                      errorDetail: "Check the API key — a management key may be required.")
            default:
                return AccountCredits(status: "HTTP \(http.statusCode)",
                                      errorDetail: APIError.badStatus(http.statusCode).errorDescription)
            }
        } catch let error as URLError {
            return AccountCredits(status: "Offline", errorDetail: error.localizedDescription)
        } catch {
            return AccountCredits(status: "Error", errorDetail: error.localizedDescription)
        }
    }
}

// MARK: - Menu

struct CreditsMenu: View {
    @ObservedObject var model: CreditsModel

    var body: some View {
        if model.accounts.isEmpty {
            Text("No key set")
                .font(.headline)
            Text("Add an account in Settings…")
                .font(.caption)
        } else {
            Text("Total \(model.totalText)")
                .font(.headline)
            if model.totalCredits != nil {
                Text("Used \(model.usedText) of \(model.totalCreditsText)")
                    .font(.caption)
            }

            Divider()

            ForEach(model.accounts) { account in
                AccountMenuRow(account: account, credits: model.credits[account.id])
            }
        }

        if let detail = model.errorDetail {
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        if let updated = model.updatedText {
            Text(updated)
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        Divider()

        Button("Refresh now") {
            Task { await model.refresh() }
        }
        .disabled(model.isRefreshing || model.accounts.isEmpty)

        Link("Open Dashboard", destination: dashboardURL)

        Picker("Refresh interval", selection: $model.refreshInterval) {
            Text("1 min").tag(1)
            Text("5 min").tag(5)
            Text("30 min").tag(30)
        }

        Divider()

        SettingsLink { Text("Settings…") }
        Button("Quit") { NSApplication.shared.terminate(nil) }

        Divider()

        Text("Made by Zerrtika")
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}

struct AccountMenuRow: View {
    let account: Account
    let credits: AccountCredits?

    var body: some View {
        if let credits, credits.hasValues {
            Text("\(account.displayName) — \(CreditsModel.format(credits.remaining))")
            Text("Used \(CreditsModel.format(credits.used)) of \(CreditsModel.format(credits.total))")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            Text("\(account.displayName) — \(credits?.status ?? "Not fetched")")
        }
    }
}

// MARK: - Settings

/// Outline used to keep the per-account editor and the add form visually separate inside the form.
private struct CardOutline: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.secondary.opacity(0.45), lineWidth: 1)
            )
    }
}

private extension View {
    func cardOutline() -> some View { modifier(CardOutline()) }
}

struct SettingsView: View {
    @ObservedObject var model: CreditsModel
    @StateObject private var updates = UpdateChecker()

    var body: some View {
        Form {
            Section("Current keys") {
                if model.accounts.isEmpty {
                    Text("No accounts yet. Add one below.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.accounts) { account in
                    AccountEditor(account: account, model: model)
                }
            }

            Section {
                AddAccountForm(model: model)
            } header: {
                Text("Add a new key")
                    .padding(.top, 8)
            }

            Section {
                Picker("Refresh Interval", selection: $model.refreshInterval) {
                    Text("1 min").tag(1)
                    Text("5 min").tag(5)
                    Text("30 min").tag(30)
                }
                .labelsHidden()
                Text("Saved in UserDefaults and applied immediately.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Refresh Interval")
                    .padding(.top, 8)
            }

            Section {
                Text(keychainNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Grant Keychain Access") { model.grantKeychainAccess() }
                    .disabled(model.lockedAccountIDs.isEmpty)
            } header: {
                Text("Keychain access")
                    .padding(.top, 8)
            }

            Section {
                Text("A management key may be required to read credits. Each key stays in the macOS Keychain and is only sent to OpenRouter — it is never logged.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                Divider()
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Made by Zerrtika")
                        if let version = Self.appVersion {
                            Text("Version \(version)")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    Spacer()

                    VStack(alignment: .trailing, spacing: 2) {
                        Link("GitHub", destination: repoURL)
                        updateStatus
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .padding(20)
        .frame(width: 500)
        .background(SettingsWindowPresenter())
        .onAppear {
            Task { await updates.check() }
        }
    }

    private static var appVersion: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    /// Explains the Grant button and why it is disabled when nothing is locked.
    private var keychainNote: String {
        let locked = model.lockedAccountIDs
        guard !locked.isEmpty else {
            return "All saved keys are readable by this copy of the app. Nothing needs a grant right now."
        }
        let names = model.accounts
            .filter { locked.contains($0.id) }
            .map(\.displayName)
            .joined(separator: ", ")
        return "macOS has not allowed this copy of the app to read the key for \(names). Grant access once, and the same copy keeps it."
    }

    @ViewBuilder
    private var updateStatus: some View {
        if updates.isChecking {
            Text("Checking for updates…")
        } else if updates.updateAvailable, let tag = updates.latestTag, let page = updates.releasePage {
            Link("\(tag) is available", destination: page)
        } else if updates.checkFailed {
            Text("Update check failed")
        } else if updates.latestTag != nil {
            Text("Up to date")
        }
    }
}

/// Form for saving an additional account and its key.
struct AddAccountForm: View {
    @ObservedObject var model: CreditsModel
    @State private var name = ""
    @State private var key = ""
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.canAddAccount {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
                    GridRow {
                        Text("Name")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("Optional", text: $name)
                            .labelsHidden()
                    }
                    GridRow {
                        Text("API key")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        SecureField("sk-or-v1-…", text: $key)
                            .labelsHidden()
                    }
                }

                HStack(spacing: 8) {
                    Button("Add Account") { add() }
                    if !message.isEmpty {
                        Text(message).font(.caption)
                    }
                }
            } else {
                Text("\(CreditsModel.maxAccounts) accounts saved, which is the limit. Remove one to add another.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .cardOutline()
    }

    private func add() {
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            message = "Enter a key first."
            return
        }
        guard model.addAccount(name: name, key: key) else {
            message = "Keychain save failed."
            return
        }
        name = ""
        key = ""
        message = "Account added."
    }
}

/// Editor for one saved account: rename it, replace its key, or remove it.
struct AccountEditor: View {
    let account: Account
    @ObservedObject var model: CreditsModel
    @State private var keyInput = ""
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("Name")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("Name", text: nameBinding)
                        .labelsHidden()
                    Button("Remove", role: .destructive) {
                        model.removeAccount(account.id)
                    }
                    .controlSize(.small)
                }
                GridRow {
                    Text("New key")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    SecureField("Leave empty to keep the current key", text: $keyInput)
                        .labelsHidden()
                    Button("Save Key") { saveKey() }
                        .controlSize(.small)
                }
            }

            if let credits = model.credits[account.id] {
                Text(statusLine(credits))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !message.isEmpty {
                Text(message)
                    .font(.caption)
            }
        }
        .cardOutline()
    }

    private var nameBinding: Binding<String> {
        Binding(get: { model.accounts.first { $0.id == account.id }?.name ?? account.name },
                set: { model.rename(account.id, to: $0) })
    }

    private func statusLine(_ credits: AccountCredits) -> String {
        if credits.hasValues {
            return "\(CreditsModel.format(credits.remaining)) left · used \(CreditsModel.format(credits.used)) of \(CreditsModel.format(credits.total))"
        }
        return "Status: \(credits.status)"
    }

    private func saveKey() {
        guard !keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            message = "Enter a key first."
            return
        }
        guard model.updateKey(keyInput, for: account.id) else {
            message = "Keychain save failed."
            return
        }
        keyInput = ""
        message = "Key saved to the Keychain."
    }
}

// MARK: - Settings window behavior

/// A menu-bar-only app (`LSUIElement`) is hidden from Cmd-Tab, and its Settings window can open
/// behind the front app. While Settings is on screen, switch to a regular activation policy so the
/// app joins the app switcher, and bring the window to the front. Everything reverts when it closes.
private struct SettingsWindowPresenter: NSViewRepresentable {
    final class Coordinator {
        private var observers: [NSObjectProtocol] = []
        private var isPresenting = false

        func attach(to window: NSWindow) {
            let center = NotificationCenter.default

            // Both fire when SwiftUI re-shows the kept-alive Settings window.
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification] {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self, weak window] _ in
                    guard let self, let window else { return }
                    self.present(window)
                })
            }

            observers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
                NSApp.setActivationPolicy(.accessory)
            })

            // Closing a Settings scene may only order the window out, which posts no close
            // notification; check once the key state has settled.
            observers.append(center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak window] _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    guard let window, !window.isVisible else { return }
                    NSApp.setActivationPolicy(.accessory)
                }
            })

            present(window)
        }

        func present(_ window: NSWindow) {
            guard !isPresenting else { return }
            isPresenting = true
            defer { isPresenting = false }

            // Older builds saved a 420×232 Settings window; that frame is too small for the cards.
            window.contentMinSize = NSSize(width: 500, height: 420)

            NSApp.setActivationPolicy(.regular)
            // Raise the window even while another app is frontmost: `activate()` alone can be
            // ignored for an app that was only accessory a moment ago.
            window.orderFrontRegardless()
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        }

        deinit {
            let center = NotificationCenter.default
            for observer in observers {
                center.removeObserver(observer)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            context.coordinator.attach(to: window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

// MARK: - App

@main
struct OpenRouterCreditsApp: App {
    @StateObject private var model = CreditsModel()

    var body: some Scene {
        MenuBarExtra {
            CreditsMenu(model: model)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: model.isRefreshing ? "arrow.triangle.2.circlepath" : "creditcard")
                Text(model.menuTitle)
            }
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView(model: model)
        }
    }
}
