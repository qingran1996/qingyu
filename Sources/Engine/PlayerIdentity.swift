import Foundation

public struct PlayerIdentity: Codable, Equatable, Sendable {
    public let number: Int
    public private(set) var title: String?

    init(number: Int) { self.number = number }

    public var badge: String { String(format: "%02ld", number) }
    public func label(for name: String) -> String { "\(badge) · \(title ?? name)" }

    public static func normalized(_ input: String) throws -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count <= 32, text.utf8.count <= 128,
              text.rangeOfCharacter(from: .controlCharacters) == nil,
              !text.contains("/"), !text.contains(":") else {
            throw Issue("标题限 32 个字符，请勿使用换行、斜杠或冒号。")
        }
        return text.isEmpty ? nil : text
    }

    mutating func setTitle(_ text: String) throws { title = try Self.normalized(text) }
}

extension Library {
    // Keep offline devices' numbers reserved. Discovery order may change between refreshes.
    public mutating func assignPlayerNumbers(_ names: [String]) {
        var used = Set<Int>()
        for key in players.keys.sorted() {
            guard let player = players[key] else { continue }
            if player.number <= 0 || !used.insert(player.number).inserted { players[key] = nil }
        }
        var next = 1
        for name in names.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) where players[name] == nil {
            while used.contains(next) { next += 1 }
            players[name] = PlayerIdentity(number: next)
            used.insert(next)
        }
    }

    public mutating func setPlayerTitle(_ title: String, for name: String) throws {
        guard var identity = players[name] else { throw Issue("设备列表已变化，请刷新后重试。") }
        try identity.setTitle(title)
        players[name] = identity
    }
}
