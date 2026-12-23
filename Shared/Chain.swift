import Foundation
import Furkcore

/** What the core says about «Проксировать сервера» for a subscription (core/furkcore/chainlist.go). */
struct ChainLists: Decodable {
    /** What the API's switch says, for those who haven't touched theirs. */
    var on: Bool
    /** The servers that could go through a bypass, each section's header before them. Empty: nothing to go through. */
    var candidates: [String]
    /** On unless the user says otherwise. */
    var defaults: [String]
    /** What each of those servers is tried through, in order (the headers aren't here). */
    var vias: [String: [String]]

    static let none = ChainLists(on: true, candidates: [], defaults: [], vias: [:])
}

/**
 * Settings → «Проксировать сервера» (experimental), as in the Android app: a home server the phone's network
 * doesn't let through (white lists, a blocked address) is reached through a bypass server that works there —
 * the phone connects to the bypass and the bypass to the home server, so the sites see the home server's
 * address. Only while the server doesn't answer by itself: the tunnel's extension looks and decides
 * (PacketTunnelProvider.swift). Which servers, and through which ones, is the core's to say (the same rules
 * as on Android): the API's lists in the "whitelist" block of the app's config, or the defaults.
 */
enum Chain {
    /** The extension reads the bypass's config and the settings from the shared files: not in a build without an App Group. */
    static var available: Bool { Store.groupId != nil }

    static func lists(_ servers: [ServerEntry], config: WhitelistConfig) -> ChainLists {
        guard let data = try? JSONEncoder().encode(servers) else { return .none }
        let text = FurkcoreChainLists(String(decoding: data, as: UTF8.self), config.json)
        return (try? JSONDecoder().decode(ChainLists.self, from: Data(text.utf8))) ?? .none
    }

    /** The switch as it stands: the user's own choice, or what the API says until they make one. */
    static func on(_ settings: ChainSettings, _ lists: ChainLists) -> Bool {
        settings.chosen ?? lists.on
    }

    /** Keys of the servers that go through a bypass when they don't answer by themselves. */
    static func enabled(_ settings: ChainSettings, _ lists: ChainLists) -> Set<String> {
        guard on(settings, lists) else { return [] }
        return Set(lists.defaults).subtracting(settings.off).union(settings.on).intersection(lists.vias.keys)
    }

    /**
     * [server] is reached through a bypass when it doesn't answer by itself: it is one of those chosen for it,
     * something of it can be sent through another server, and no bypass has failed to reach it under these
     * white lists ([Store.chainFailed]). White lists then leave it where it is.
     */
    static func proxied(_ server: ServerEntry, in info: SubscriptionInfo, config: WhitelistConfig) -> Bool {
        guard available, !Store.chainFailed.contains(server.key) else { return false }
        guard enabled(Store.chain, lists(info.servers, config: config)).contains(server.key),
              let raw = Store.config(for: server.key) else { return false }
        return Core.chainable(raw)
    }
}
