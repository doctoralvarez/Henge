import Foundation

/// Asks GitHub, once a day, whether this fork has a newer build and whether the official Henge has moved on since the
/// commit this one is based on (HengeUpstreamCommit in Info.plist). It only tells: nothing is downloaded.
@MainActor
final class UpdateCheck: ObservableObject {
    static let shared = UpdateCheck()
    nonisolated static let key = "henge.updateCheck"
    nonisolated static let fork = "doctoralvarez/Henge", official = "Leviidev/Henge"
    /// What SideStore is given to offer updates by itself.
    nonisolated static let source = "https://raw.githubusercontent.com/doctoralvarez/Henge/sidestore/source.json"
    nonisolated static var enabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    struct Finding: Equatable { let text: String, url: URL }
    @Published private(set) var build: Finding?
    @Published private(set) var upstream: Finding?
    @Published private(set) var checking = false
    @Published private(set) var lastError: String?
    private static let lastKey = "henge.updateCheck.last"

    func checkIfDue() {
        let last = UserDefaults.standard.double(forKey: Self.lastKey)
        guard Self.enabled, build == nil, upstream == nil, Date().timeIntervalSince1970 - last > 86400 else { return }
        check()
    }

    func check() {
        guard !checking else { return }
        checking = true
        lastError = nil
        Task {
            do {
                build = try await newerBuild()
                upstream = try await newerOfficial()
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastKey)
            } catch {
                lastError = error.localizedDescription
            }
            checking = false
        }
    }

    private struct Release: Decodable { let tag_name: String, html_url: String }
    private struct Comparison: Decodable { let ahead_by: Int, html_url: String }

    /// Releases are tagged v<version>-<build>.
    private func newerBuild() async throws -> Finding? {
        guard let release: Release = try await get("repos/\(Self.fork)/releases/latest"),
              let there = release.tag_name.split(separator: "-").last.flatMap({ Int($0) }),
              let here = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap({ Int($0) }),
              there > here, let url = URL(string: release.html_url) else { return nil }
        return Finding(text: L("Henge %@ is available", release.tag_name), url: url)
    }

    private func newerOfficial() async throws -> Finding? {
        guard let base = Bundle.main.object(forInfoDictionaryKey: "HengeUpstreamCommit") as? String,
              let diff: Comparison = try await get("repos/\(Self.official)/compare/\(base)...main"),
              diff.ahead_by > 0, let url = URL(string: diff.html_url) else { return nil }
        return Finding(text: L("The official Henge has %lld new changes", diff.ahead_by), url: url)
    }

    /// nil when there is no such thing yet.
    private func get<T: Decodable>(_ path: String) async throws -> T? {
        guard let url = URL(string: "https://api.github.com/" + path) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return nil }
        guard status == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(T.self, from: data)
    }
}
