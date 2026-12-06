import Foundation

/// The macOS login keychain misbehaves when tests write to it at the same time: tests that use the
/// Keychain take turns through this lock.
enum KeychainTestLock {
    static let lock = NSLock()
}
