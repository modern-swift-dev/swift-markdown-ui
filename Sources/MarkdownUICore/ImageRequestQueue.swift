import Foundation

/// The image requests waiting for a slot, and a choice of which one runs next that is fair to every server.
///
/// A server whose requests stall must not hold up images from other servers. The server with the fewest
/// running requests goes first, and one with none running may use as many slots again as all servers share,
/// up to ``ImageHTTP/maximumRunningRequests`` in total.
package struct ImageRequestQueue<ID: Hashable> {
    private struct Server {
        var running: Set<ID> = []
        var waiting: [(id: ID, position: Int)] = []
    }

    private let sharedSlots: Int
    /// Servers with requests, by host. URLs without a host, such as `data:` URLs, count as one server.
    private var servers: [String?: Server] = [:]
    private var hosts: [ID: String?] = [:]
    private var nextPosition = 0
    private var runningCount = 0

    package var waitingCount: Int {
        hosts.count - runningCount
    }

    package init(sharedSlots: Int) {
        precondition(sharedSlots > 0)
        self.sharedSlots = sharedSlots
    }

    package mutating func add(_ id: ID, url: URL) {
        let host = url.host()?.lowercased()
        hosts[id] = .some(host)
        servers[host, default: Server()].waiting.append((id, nextPosition))
        nextPosition += 1
    }

    /// Starts the next request, or returns `nil` when none may start yet.
    package mutating func startNext() -> ID? {
        guard runningCount < min(2 * sharedSlots, ImageHTTP.maximumRunningRequests) else {
            return nil
        }
        // Requests of equally busy servers start in the order they were added.
        let next = servers.compactMap { host, server in
            server.waiting.first.map { (host: host, runningCount: server.running.count, position: $0.position) }
        }.min { ($0.runningCount, $0.position) < ($1.runningCount, $1.position) }
        guard let next, next.runningCount == 0 || runningCount < sharedSlots,
              let id = servers[next.host]?.waiting.removeFirst().id else {
            return nil
        }
        servers[next.host]?.running.insert(id)
        runningCount += 1
        return id
    }

    /// Removes a request that ended or is no longer needed. Does nothing when it was removed before.
    package mutating func remove(_ id: ID) {
        guard let host = hosts.removeValue(forKey: id), var server = servers.removeValue(forKey: host) else {
            return
        }
        if server.running.remove(id) != nil {
            runningCount -= 1
        } else if let index = server.waiting.firstIndex(where: { $0.id == id }) {
            server.waiting.remove(at: index)
        }
        if !server.running.isEmpty || !server.waiting.isEmpty {
            servers[host] = server
        }
    }
}
