import Foundation

/// Persisted list of phrases the user chose to ignore so false positives are never flagged again.
public final class IgnoreList: @unchecked Sendable {
    public static let shared = IgnoreList()

    private static let defaultsKey = "deslopify.ignoredPhrases"
    private let lock = NSLock()
    private var cached: Set<String>

    private init() {
        let saved = UserDefaults.standard.stringArray(forKey: Self.defaultsKey) ?? []
        cached = Set(saved.map(Self.normalize))
    }

    public static func normalize(_ phrase: String) -> String {
        phrase
            .replacingOccurrences(of: "’", with: "'")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .lowercased()
    }

    public var phrases: [String] {
        lock.lock()
        defer { lock.unlock() }
        return cached.sorted()
    }

    public func contains(_ phrase: String) -> Bool {
        let key = Self.normalize(phrase)
        lock.lock()
        defer { lock.unlock() }
        return cached.contains(key)
    }

    public func add(_ phrase: String) {
        let key = Self.normalize(phrase)
        guard !key.isEmpty else { return }
        lock.lock()
        let inserted = cached.insert(key).inserted
        let list = cached.sorted()
        lock.unlock()
        if inserted {
            UserDefaults.standard.set(list, forKey: Self.defaultsKey)
        }
    }

    public func remove(_ phrase: String) {
        let key = Self.normalize(phrase)
        lock.lock()
        let removed = cached.remove(key) != nil
        let list = cached.sorted()
        lock.unlock()
        if removed {
            UserDefaults.standard.set(list, forKey: Self.defaultsKey)
        }
    }

    public func clearAll() {
        lock.lock()
        cached.removeAll()
        lock.unlock()
        UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
    }
}
