import Foundation
import Furkcore
import Network

/** Swift facade over the gomobile binding of core/furkcore (the same Go code as in the Android app). */
enum Core {
    struct Key: Decodable, Equatable {
        var url: String
        var host: String
        var path: String
        var shortId: String
    }

    enum KeyResult {
        case ok(Key)
        case empty
        case notALink
        case foreign
    }

    struct ParseError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static var version: String { FurkcoreCoreVersion() }

    private static func json(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }

    private static func object(_ text: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
    }

    /** A bare key, an import link or a message with a link → a normalized FurkVPN subscription key. */
    static func parseKey(_ input: String?, allowedHosts: [String]) -> KeyResult {
        let text = FurkcoreParseKey(input ?? "", json(allowedHosts))
        struct Answer: Decodable {
            var result: String
            var url: String?
            var host: String?
            var path: String?
            var shortId: String?
        }
        guard let a = try? JSONDecoder().decode(Answer.self, from: Data(text.utf8)) else { return .notALink }
        switch a.result {
        case "ok":
            guard let url = a.url else { return .notALink }
            return .ok(Key(url: url, host: a.host ?? "", path: a.path ?? "", shortId: a.shortId ?? ""))
        case "empty": return .empty
        case "foreign": return .foreign
        default: return .notALink
        }
    }

    static func hostAllowed(_ host: String, allowedHosts: [String]) -> Bool {
        FurkcoreHostAllowed(host, json(allowedHosts))
    }

    /** The Remnawave Xray JSON subscription → server entries and their raw configs (same order). */
    static func parseSubscription(_ body: String) throws -> (servers: [ServerEntry], configs: [String]) {
        var error: NSError?
        let text = FurkcoreParseSubscription(body, &error)
        if let error { throw ParseError(message: error.localizedDescription) }
        struct Answer: Decodable {
            var servers: [ServerEntry]
            var configs: [String]
        }
        let answer = try JSONDecoder().decode(Answer.self, from: Data(text.utf8))
        return (answer.servers, answer.configs)
    }

    /** Remnawave header values may be prefixed with "base64:". */
    static func decodeHeader(_ value: String?) -> String? {
        guard let value else { return nil }
        let decoded = FurkcoreDecodeHeader(value)
        return decoded.isEmpty ? nil : decoded
    }

    /** "upload=1; download=2; total=3; expire=4" → dictionary. */
    static func parseUserInfo(_ value: String?) -> [String: Int64] {
        object(FurkcoreParseUserInfo(value ?? "")).compactMapValues { ($0 as? NSNumber)?.int64Value }
    }

    /** Routing entries from what people type; the rejected ones are returned as typed. */
    static func parseRouteList(_ text: String) -> (valid: [String], invalid: [String]) {
        let o = object(FurkcoreParseRouteList(text))
        return (o["valid"] as? [String] ?? [], o["invalid"] as? [String] ?? [])
    }

    /** "youtube.com" for "domain:youtube.com", "yandex" for "keyword:yandex". */
    static func routeDisplay(_ entry: String) -> String { FurkcoreRouteDisplay(entry) }

    /** The entry as one would type it, for editing: ".com", "keyword:yandex", "1.2.3.4". */
    static func routeEditable(_ entry: String) -> String { FurkcoreRouteEditable(entry) }

    struct TunnelOptions: Encodable {
        var logLevel = "error"
        var routing: RoutingSettings
        var fallback: String?
        /** The phone's own interface: the core's connections are bound to it, never into its own tunnel. */
        var interface: String?
        /** Compatibility mode of the extension: nothing goes direct, rules that would send traffic direct send it through the server. */
        var noDirect = false
        /** The tunnel takes every connection: the app's pings come in through this bridge. */
        var bridge: PingBridge?
        /**
         * Settings → Routing → «Через VPN»: the configs of the servers some of its addresses go through, by key
         * (RoutingSettings.proxyServers says which address through which).
         */
        var routeServers: [String: String]?
    }

    // MARK: Servers through other servers (core/furkcore/chain.go)

    /** Something of the server's config can be sent through another server: it has TCP servers the phone connects to itself. */
    static func chainable(_ raw: String) -> Bool { FurkcoreChainable(raw) }

    /**
     * [raw] with its servers reached through [via], another server of the subscription (a bypass server, an
     * auto-select for white lists); everything else of it stays. Nil when nothing of it can be sent that way.
     */
    static func chain(_ raw: String, via: String) -> String? {
        let chained = FurkcoreChainConfig(raw, via)
        return chained.isEmpty ? nil : chained
    }

    /**
     * Asks [url] through the connected server of the running core (the extension only): [direct] — the way the
     * server connects by itself, whatever the core sends its traffic through now; otherwise the way the core
     * runs it. Milliseconds, nil when it didn't answer in time. Blocks for up to [timeoutMs].
     */
    static func chainProbe(direct: Bool, url: String, timeoutMs: Int32) -> Int64? {
        let ms = FurkcoreChainProbe(direct, url, timeoutMs)
        return ms >= 0 ? ms : nil
    }

    /**
     * The server config with its servers' names resolved and written in, and the addresses to keep out
     * of the tunnel's routes (the servers and the name servers listed for their names).
     */
    static func pinTunnelServers(_ raw: String) -> (config: String, exclude: [String]) {
        struct Answer: Decodable {
            var config: String
            var exclude: [String]
        }
        guard let a = try? JSONDecoder().decode(Answer.self, from: Data(FurkcorePinTunnelServers(raw).utf8)) else { return (raw, []) }
        return (a.config, a.exclude)
    }

    /** The server names and addresses of all the configs, without repeats: the extension resolves them (resolveServers). */
    static func subscriptionServers(_ configs: [String]) -> [String] {
        guard !configs.isEmpty, let json = try? JSONEncoder().encode(configs) else { return [] }
        return FurkcoreSubscriptionServers(String(decoding: json, as: UTF8.self)).split(separator: ",").map(String.init)
    }

    /**
     * Resolves the server names among [hosts] while this process still reaches the network (at most ~3 s):
     * the addresses by name, and every address to leave out of the tunnel's routes.
     */
    static func resolveServers(_ hosts: [String]) -> (addresses: [String: String], exclude: [String]) {
        struct Answer: Decodable {
            var addresses: [String: String]
            var exclude: [String]
        }
        guard !hosts.isEmpty,
              let a = try? JSONDecoder().decode(Answer.self, from: Data(FurkcoreResolveServers(hosts.joined(separator: ",")).utf8))
        else { return ([:], []) }
        return (a.addresses, a.exclude)
    }

    /**
     * What a start of the tunnel looks up, at once: pinTunnelServers for [raw] and resolveServers for [hosts].
     * A name of [hosts] that answers later than the connected server's (and 300 ms) doesn't hold the start up
     * when [remembered] — the `remembered` of the last answer, "" at first — has an address of it not older
     * than a day. [note] says how it went, for the log.
     */
    static func prepareTunnel(_ raw: String, hosts: [String], remembered: String)
        -> (pinned: (config: String, exclude: [String]), subscription: (addresses: [String: String], exclude: [String]),
            remembered: String, note: String) {
        struct Answer: Decodable {
            var config: String
            var exclude: [String]
            var addresses: [String: String]
            var subscriptionExclude: [String]
            var remembered: String
            var note: String
        }
        let text = FurkcorePrepareTunnel(raw, hosts.joined(separator: ","), remembered)
        guard let a = try? JSONDecoder().decode(Answer.self, from: Data(text.utf8)) else {
            return ((raw, []), ([:], []), remembered, "no answer")
        }
        return ((a.config, a.exclude), (a.addresses, a.subscriptionExclude), a.remembered, a.note)
    }

    /** Pings connect to these addresses ({name: address}, from the extension) instead of looking the names up; [:] forgets them. */
    static func setServerAddresses(_ addresses: [String: String]) {
        let json = (try? JSONEncoder().encode(addresses)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        FurkcoreSetServerAddresses(json)
    }

    /** The server's config with Xray's TUN inbound, the user's rules and traffic counters. */
    static func buildTunnelConfig(raw: String, options: TunnelOptions) throws -> String {
        let optionsJSON = String(decoding: try JSONEncoder().encode(options), as: UTF8.self)
        var error: NSError?
        let config = FurkcoreBuildTunnelConfig(raw, optionsJSON, &error)
        if let error { throw ParseError(message: error.localizedDescription) }
        return config
    }

    struct Route: Decodable {
        var address: String
        var prefix: Int
    }

    /** Routes of the tunnel: everything, or without the local network and multicast when [lanDirect]. */
    static func tunnelRoutes(lanDirect: Bool) -> (ipv4: [Route], ipv6: [Route]) {
        struct Answer: Decodable {
            var ipv4: [Route]
            var ipv6: [Route]
        }
        guard let a = try? JSONDecoder().decode(Answer.self, from: Data(FurkcoreTunnelRoutes(lanDirect).utf8)) else {
            return ([Route(address: "0.0.0.0", prefix: 0)], [Route(address: "::", prefix: 0)])
        }
        return (a.ipv4, a.ipv6)
    }

    /** The TV's QR code "https://furkapp.net/tv/ABC123" → "ABC123"; nil for anything else. */
    static func tvCode(_ text: String?) -> String? {
        let code = FurkcoreTvCodeFromLink(text ?? "")
        return code.isEmpty ? nil : code
    }

    /**
     * Real delay through the server in milliseconds, or nil when it is unreachable. [interface]
     * ("en0", "pdp_ip0") binds the test's connections to the phone's own network, past the VPN.
     */
    static func ping(config: String, url: String, timeoutMs: Int32 = 5000, interface: String? = nil) -> Int64? {
        let ms = FurkcorePingVia(config, url, timeoutMs, interface ?? "")
        return ms >= 0 ? ms : nil
    }

    /** [ping] while the tunnel takes every connection: the test dials the server through the extension's [bridge]. */
    static func ping(config: String, url: String, timeoutMs: Int32 = 5000, bridge: PingBridge) -> Int64? {
        let json = (try? JSONEncoder().encode(bridge)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        let ms = FurkcorePingBridged(config, url, timeoutMs, json)
        return ms >= 0 ? ms : nil
    }

    /**
     * The phone's own interfaces ("en0", "pdp_ip0") for connections past the tunnel, best first: those
     * the path goes through, then the rest, and only ones with an address — Wi-Fi that is on but joined
     * to nothing is listed too, and a socket bound to it gets "network is unreachable".
     */
    static func physicalInterfaces(_ path: Network.NWPath) -> [String] {
        let physical: [NWInterface.InterfaceType] = [.wifi, .cellular, .wiredEthernet]
        // The tunnel itself is an "other" interface; the list is in the order of preference.
        let listed = path.availableInterfaces.filter { physical.contains($0.type) }
        let ordered = listed.filter { path.usesInterfaceType($0.type) } + listed.filter { !path.usesInterfaceType($0.type) }
        let names = ordered.map(\.name)
        let usable = FurkcoreUsableInterfaces(names.joined(separator: ",")).split(separator: ",").map(String.init)
        return usable.isEmpty ? names : usable
    }

    /** The interfaces that are up with their addresses, for the debug report. */
    static var interfaceSummary: String { FurkcoreInterfaceSummary() }
}
