import Foundation
import Observation
import XtreamKit

/// Saved logins. Profile metadata lives in (App Group) UserDefaults; passwords live in the Keychain.
@MainActor
@Observable
public final class ProfileStore {
    public private(set) var profiles: [Profile] = []
    public var activeProfileID: UUID? {
        didSet { defaults.set(activeProfileID?.uuidString, forKey: Keys.active) }
    }

    private let defaults: UserDefaults
    private let vault: CredentialVault

    enum Keys {
        static let profiles = "tse-s-iptv.profiles"
        static let active = "tse-s-iptv.activeProfile"
    }

    public init(defaults: UserDefaults = .standard, vault: CredentialVault = CredentialVault()) {
        self.defaults = defaults
        self.vault = vault
        if let data = defaults.data(forKey: Keys.profiles),
           let saved = try? JSONDecoder().decode([Profile].self, from: data) {
            profiles = saved
        }
        activeProfileID = defaults.string(forKey: Keys.active).flatMap(UUID.init(uuidString:)) ?? profiles.first?.id
    }

    public var activeProfile: Profile? { profiles.first { $0.id == activeProfileID } ?? profiles.first }

    public func credentials(for profile: Profile) -> XtreamCredentials? {
        guard let password = vault.password(for: profile.id) else { return nil }
        return profile.credentials(password: password)
    }

    @discardableResult
    public func add(name: String, credentials: XtreamCredentials, userAgent: String? = nil) throws -> Profile {
        let profile = Profile(name: name.isEmpty ? (credentials.server.host ?? "Provider") : name,
                              server: credentials.server, username: credentials.username, userAgent: userAgent)
        try vault.setPassword(credentials.password, for: profile.id)
        profiles.append(profile)
        persist()
        activeProfileID = profile.id
        return profile
    }

    public func update(_ profile: Profile, password: String?) throws {
        guard let i = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        if let password { try vault.setPassword(password, for: profile.id) }
        profiles[i] = profile
        persist()
    }

    public func remove(_ profile: Profile) {
        vault.removePassword(for: profile.id)
        profiles.removeAll { $0.id == profile.id }
        if activeProfileID == profile.id { activeProfileID = profiles.first?.id }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(profiles) { defaults.set(data, forKey: Keys.profiles) }
    }
}
