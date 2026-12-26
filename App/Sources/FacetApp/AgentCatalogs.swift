import FacetCore
import Foundation
import Observation

@Observable @MainActor
final class AgentCatalogs {
    fileprivate struct Cache: Codable {
        let options: [ModelOption]
        var updated: Date
    }

    struct Listing {
        fileprivate var cache: Cache?
        fileprivate var request: UUID?
        fileprivate(set) var error: String?
        var options: [ModelOption]? { cache?.options }
        var loading: Bool { request != nil }
    }

    private let defaults: UserDefaults
    private var listings = [RecordAgent: Listing]()
    private(set) var installed: Set<RecordAgent>?

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    subscript(_ agent: RecordAgent) -> Listing { listings[agent] ?? Listing() }

    func findAgents() async {
        installed = await Task.detached(priority: .utility) { Set(RecordAgent.local.filter { $0.executable != nil }) }.value
    }

    private func key(_ agent: RecordAgent) -> String {
        (agent.isLocal ? "modelCatalog." : "availableModels.") + agent.rawValue
    }

    private func cached(_ agent: RecordAgent) -> Cache? {
        if let listing = listings[agent] { return listing.cache }
        guard let data = defaults.data(forKey: key(agent)) else { return nil }
        return try? JSONDecoder().decode(Cache.self, from: data)
    }

    private func replace(_ cache: Cache?, for agent: RecordAgent, error: String? = nil) {
        var listing = Listing(cache: cache, error: error)
        do {
            defaults.set(try cache.map { try JSONEncoder().encode($0) }, forKey: key(agent))
        } catch {
            defaults.removeObject(forKey: key(agent))
            listing.error = "无法保存模型列表。" + error.localizedDescription
        }
        listings[agent] = listing
    }

    func connectionsChanged(from previous: AgentConfiguration, to current: AgentConfiguration) {
        for agent in RecordAgent.api {
            let old = previous.connection(for: agent), new = current.connection(for: agent)
            guard old.baseURL != new.baseURL || old.key != new.key else { continue }
            // 同一地址更换 Key 时保留断网可用的列表，未打开过的磁盘缓存也要过期。
            var cache = old.baseURL == new.baseURL && new.missingAPI == nil ? cached(agent) : nil
            cache?.updated = .distantPast
            replace(cache, for: agent)
        }
    }

    func refresh(_ agent: RecordAgent, force: Bool,
                 load: @escaping @Sendable () async throws -> [ModelOption]) async {
        if !force, self[agent].loading { return }
        var listing = Listing(cache: cached(agent))
        if !force, let cache = listing.cache, cache.updated.timeIntervalSinceNow > -3600 {
            if listings[agent] == nil { listings[agent] = listing }
            return
        }
        let id = UUID()
        listing.request = id
        listings[agent] = listing
        let result = await Task.detached(priority: .utility, operation: load).result
        guard listings[agent]?.request == id else { return }
        do {
            replace(Cache(options: try result.get(), updated: .now), for: agent)
        } catch {
            if agent.isLocal {
                listing.error = listing.cache == nil ? "暂时无法读取模型列表。" : "更新失败，显示上次的模型列表。"
            } else if error is URLError {
                listing.error = "无法连接，请检查网络。"
            } else {
                return replace(nil, for: agent, error: error.localizedDescription)
            }
            listing.request = nil
            listings[agent] = listing
        }
    }
}
