import Combine
import Foundation
import SwiftUI
import UIKit
import UserNotifications

enum Ping: Equatable {
    case testing
    case ok(Int64)
    case failed
}

/** The consent to the processing of data (ConsentView.swift). */
enum Consent: Equatable {
    /** Not asked yet, or a new version of the text: the card is over the screen. */
    case ask
    case declined
    case given
}

/** State of the app's screens: subscription, account, servers and their pings, settings. */
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var config: RemoteConfig
    @Published private(set) var subscription: SubscriptionInfo?
    @Published private(set) var account: AccountStatus?
    @Published private(set) var selectedKey: String?
    @Published private(set) var pings: [String: Ping] = [:]
    @Published private(set) var pinging = false
    @Published private(set) var importing = false
    @Published private(set) var refreshing = false
    @Published var toast: String?
    @Published var routing: RoutingSettings {
        didSet {
            guard routing != oldValue else { return }
            Store.routing = routing
            scheduleReload()
        }
    }
    @Published var subscriptionUpdateHours: Int {
        didSet { Store.subscriptionUpdateHours = subscriptionUpdateHours }
    }
    @Published var serversOnLeft: Bool {
        didSet { Store.serversOnLeft = serversOnLeft }
    }
    /** Settings → «Проверять пинг при открытии»: the server list checks the servers when it is first shown. */
    @Published var pingOnOpen: Bool {
        didSet { Store.pingOnOpen = pingOnOpen }
    }
    /** The settings sheet; also opened from the menu (⌘, on a Mac or an iPad with a keyboard). */
    @Published var settingsOpen = false
    /** The latest white list check (the card on the main screen), by the app or by the extension. */
    @Published private(set) var whitelistCheck: WhitelistCheck?
    @Published private(set) var whitelistChecking = false
    /** Another app's VPN is on (ours is off): the app's check would go through it, so there is none. */
    @Published private(set) var otherVPN = false
    /** Settings → «Определять белые списки». */
    @Published var whitelistDetect: Bool {
        didSet {
            guard whitelistDetect != oldValue else { return }
            Store.whitelistDetect = whitelistDetect
            if whitelistDetect { checkWhitelist() }
            // The check's sites go in or out of the tunnel's routes.
            scheduleReload()
        }
    }
    /** Settings → «Уведомлять об отключении VPN» (the permission is asked when it is turned on). */
    @Published private(set) var notifyStops: Bool
    /** Settings → «Переподключаться автоматически». */
    @Published var autoReconnect: Bool {
        didSet {
            guard autoReconnect != oldValue else { return }
            let on = autoReconnect
            Task { await vpn.setAutoReconnect(on) }
        }
    }
    /** Settings → «Уведомления через VPN»: a running tunnel starts again with it. */
    @Published var pushThroughVPN: Bool {
        didSet {
            guard pushThroughVPN != oldValue else { return }
            Store.pushThroughVPN = pushThroughVPN
            Task { await vpn.profileSettingsChanged() }
        }
    }
    /** Settings → «Kill switch»: the extension reads it from the shared settings (a build without them gets it with the server). */
    @Published var killSwitch: Bool {
        didSet {
            guard killSwitch != oldValue else { return }
            Store.killSwitch = killSwitch
            if Store.groupId == nil { scheduleReload() }
        }
    }
    /** Settings → «Проксировать сервера»: the switch and the user's own choices of servers (Shared/Chain.swift). */
    @Published var chain: ChainSettings {
        didSet {
            guard chain != oldValue else { return }
            Store.chain = chain
            // What no bypass reached is tried again with the new choices.
            Store.chainFailed = []
            scheduleReload()
        }
    }
    /** Until it is given nothing is sent anywhere: no config, subscription or account requests, no connecting. */
    @Published private(set) var consent: Consent
    /** The account of the key as the site sees it, and whether a plan can be bought in the App Store now. */
    @Published private(set) var offer: AppOffer?
    /** The plan sheet of the main screen: the plan, who pays for it, the account. */
    @Published var planOpen = false
    #if PURCHASES
    let shop = Shop()
    #endif
    /** The plan sheet opens once the key of an account made by a purchase is in: it offers to link an email. */
    private var planAfterImport = false

    let vpn = VPNController()
    private var configFetchedAt = Date.distantPast
    private var resumedBefore = false
    private var lastResume = Date.distantPast
    private var reloadTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    /** Imports and refreshes of the subscription, one after another: a refresh never overwrites a new key. */
    private var subscriptionQueue: Task<Void, Never>?
    private var whitelistTask: Task<Void, Never>?
    /** An update the user asked for is queued or running: the next request waits for it to end. */
    private var refreshRequested = false
    /** The newest white list switch already told about. */
    private var toldSwitchAt = Date()
    private var sharedObserver: NSObjectProtocol?
    /** Keeps the widgets up to date (watchWidgets). */
    private var widgetWatch: AnyCancellable?
    /** A key opened from a link (furkvpn://import) before the consent: added once it is given. */
    private var keyAfterConsent: String?
    /** The extension's ping bridge while the tunnel takes every connection, asked for before the pings. */
    private var pingBridge: PingBridge?

    init() {
        config = Store.loadRemoteConfig()?.sanitized() ?? RemoteConfig()
        subscription = Store.loadSubscription()
        account = Store.loadAccount()
        selectedKey = Store.selectedServer
        routing = Store.routing
        subscriptionUpdateHours = Store.subscriptionUpdateHours
        serversOnLeft = Store.serversOnLeft
        pingOnOpen = Store.pingOnOpen
        whitelistDetect = Store.whitelistDetect
        whitelistCheck = Store.whitelistCheck
        notifyStops = Store.notifyStops
        autoReconnect = Store.autoReconnect
        pushThroughVPN = Store.pushThroughVPN
        killSwitch = Store.killSwitch
        chain = Store.chain
        consent = Store.consentVersion >= Store.consentCurrent ? .given : Store.consentDeclined ? .declined : .ask
        // Every stored property has its value by now: the rest may read them.
        AppApi.host = config.site.apiDomain
        offer = subscription == nil ? nil : Self.loadOffer()
        vpn.onError = { [weak self] message in self?.show("Ошибка подключения: \(message)") }
        _ = PhysicalNetwork.shared // starts watching the network before the first ping
        // Operators turn white lists on for mobile data: a new network is worth a check.
        PhysicalNetwork.shared.onChange = { [weak self] in
            Task { @MainActor in self?.networkChanged() }
        }
        watchWidgets()
        // The extension checked for white lists and maybe moved the server.
        SharedChange.observe()
        sharedObserver = NotificationCenter.default.addObserver(forName: SharedChange.local, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.syncShared() }
        }
        #if DEMO
        if Demo.on {
            config = Demo.config
            configFetchedAt = Date()
            resumedBefore = true
            lastResume = Date().addingTimeInterval(3600)
            subscription = Demo.welcome ? nil : Demo.subscription
            account = Demo.welcome ? nil : Demo.account
            pings = Demo.pings
            selectedKey = Demo.selected?.key
            serversOnLeft = Demo.serversLeft
            Store.defaults.set(Demo.glass, forKey: GlassStyle.key)
            // No scroll bars on the screenshots (a Mac with a mouse shows them all the time).
            UIScrollView.appearance().showsVerticalScrollIndicator = false
            UIScrollView.appearance().showsHorizontalScrollIndicator = false
            consent = .given
            whitelistCheck = Demo.whitelistCheck
            // As show() says it when a check has moved the server; here it stays for the screenshot.
            if Demo.whitelist, let server = Demo.selected { toast = "Включены белые списки — переключили на \(server.displayName)" }
            offer = Demo.offer
        }
        #endif
    }

    // MARK: Consent

    func acceptConsent() {
        Store.consentVersion = Store.consentCurrent
        Store.consentDeclined = false
        consent = .given
        // What the start would have done.
        onResume()
        if let key = keyAfterConsent {
            keyAfterConsent = nil
            submitKey(key)
        }
    }

    /** Nothing more is sent, and the VPN goes off (with auto-reconnect, which would bring it back). */
    func declineConsent() {
        Store.consentDeclined = true
        consent = .declined
        keyAfterConsent = nil
        if vpn.state != .idle { vpn.disconnect() }
    }

    /** The screen of the declined consent: the card again. */
    func reviewConsent() {
        consent = .ask
    }

    var selectedServer: ServerEntry? {
        guard let list = subscription?.selectable else { return nil }
        return list.first { $0.key == selectedKey } ?? list.first
    }

    // MARK: Widgets

    /**
     * What the widgets show (Shared/WidgetSnapshot.swift), from the key, the plan, the server and the VPN's
     * state — once the VPN profile has been read: before that the state is idle whatever the VPN does. The
     * tunnel extension writes its own changes too (on, off, another server), for when the app isn't running.
     */
    /** One change of the widgets' state at a time, in the order they were made. */
    private static let widgetQueue = DispatchQueue(label: "com.furkvpn.widgets", qos: .utility)

    private func watchWidgets() {
        #if DEMO
        if Demo.on { return }
        #endif
        widgetWatch = Publishers.CombineLatest4($subscription, $account, $selectedKey, vpn.$state.dropFirst())
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { subscription, account, selectedKey, state in
                let server = subscription?.selectable.first { $0.key == selectedKey } ?? subscription?.selectable.first
                let found = account?.found == true
                let isFree = found && account?.isFree == true
                let expiresAt = (found ? account?.expiresAt : subscription?.expire).flatMap { $0 > 0 ? $0 : nil }
                // As on the plan card of the main screen.
                var plan: String?
                if subscription != nil {
                    if isFree {
                        plan = "Бесплатный тариф"
                    } else if found, let name = account?.planName {
                        plan = "Тариф «\(name)»"
                    } else {
                        plan = "Ваша подписка"
                    }
                }
                let hasKey = subscription != nil
                let serverName = server?.displayName
                let expires = expiresAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }
                let planName = plan
                // Not on the main thread: the state is kept in the keychain, and the keychain's calls wait for
                // another process — the screen stood still for as long as that one took to answer.
                AppModel.widgetQueue.async {
                    WidgetState.change { s in
                        s.hasKey = hasKey
                        s.server = serverName
                        s.plan = planName
                        s.expires = expires
                        s.endless = hasKey && expires == nil && !isFree
                        switch state {
                        case .connected(let since):
                            s.vpn = .on
                            s.since = since
                        case .connecting: s.vpn = .connecting
                        case .idle, .stopping: s.vpn = .off
                        }
                    }
                }
            }
    }

    func show(_ message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if !Task.isCancelled { toast = nil }
        }
    }

    // MARK: Refreshing

    /** Called whenever the app comes to the foreground, the first time right after start. */
    func onResume() {
        guard consent == .given else { return }
        // The start and the first "active" come together: once is enough.
        guard Date().timeIntervalSince(lastResume) > 2 else { return }
        lastResume = Date()
        let coldStart = !resumedBefore
        resumedBefore = true
        // The VPN may have gone down while the app was not running (a Mac asleep), without a word to it.
        vpn.resync()
        syncShared()
        #if PURCHASES
        shop.start(self)
        #endif
        if Date().timeIntervalSince(whitelistCheck?.time ?? .distantPast) > 60 { checkWhitelist() }
        Task {
            // On start the config is always fetched again; later only when older than an hour.
            if coldStart || Date().timeIntervalSince(configFetchedAt) > 3600 { await refreshConfig() }
            guard let info = subscription else { return }
            await refreshAccount(info.url)
            await refreshOffer()
            try? await enqueue { [weak self] in
                guard let self, let current = self.subscription, self.isStale(current) else { return }
                try await self.refreshNow()
            }
        }
    }

    func refreshConfig() async {
        guard let url = URL(string: Http.apiBase + "/api/v1/config"),
              let answer = try? await Http.get(url), (200..<300).contains(answer.1.statusCode),
              let decoded = try? JSONDecoder().decode(RemoteConfig.self, from: answer.0) else { return }
        let whitelistBefore = config.whitelist
        config = decoded.sanitized()
        AppApi.host = config.site.apiDomain
        configFetchedAt = Date()
        Store.saveRemoteConfig(config)
        // The API's say about «Проксировать сервера» (and the sites of the white list check) reaches a running tunnel.
        if config.whitelist != whitelistBefore { scheduleReload() }
    }

    private func refreshAccount(_ subscriptionUrl: String, force: Bool = false) async {
        if !force, let fetched = account?.fetchedAt, Date().timeIntervalSince(fetched) < 600 { return }
        guard let url = URL(string: Http.apiBase + "/api/v1/subscription/status"),
              let data = try? await Http.postJSON(url, body: ["url": subscriptionUrl]),
              var status = try? JSONDecoder().decode(AccountStatus.self, from: data),
              subscription?.url == subscriptionUrl else { return }
        status.fetchedAt = Date()
        account = status
        Store.saveAccount(status)
    }

    private func isStale(_ info: SubscriptionInfo) -> Bool {
        let setting = subscriptionUpdateHours
        if setting == UpdateInterval.manual { return false }
        let hours = setting == UpdateInterval.fromSubscription ? (info.updateIntervalHours ?? 6) : setting
        return Date().timeIntervalSince(info.fetchedAt) > Double(min(max(hours, 1), 48)) * 3600
    }

    /** Runs [operation] after the imports and refreshes queued before it; rethrows its error. */
    private func enqueue(_ operation: @escaping @MainActor () async throws -> Void) async throws {
        let previous = subscriptionQueue
        let task = Task { @MainActor () -> Error? in
            await previous?.value
            do {
                try await operation()
                return nil
            } catch {
                return error
            }
        }
        subscriptionQueue = Task { _ = await task.value }
        if let error = await task.value { throw error }
    }

    // MARK: Keys

    // MARK: The account behind the key

    private static let offerFile = Store.container.appendingPathComponent("offer.json")

    private static func loadOffer() -> AppOffer? {
        guard let data = try? Data(contentsOf: offerFile) else { return nil }
        return try? JSONDecoder().decode(AppOffer.self, from: data)
    }

    private func setOffer(_ value: AppOffer?) {
        offer = value
        if let value, let data = try? JSONEncoder().encode(value) {
            try? data.write(to: Self.offerFile, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: Self.offerFile)
        }
    }

    /** Asked with the plan and after anything that changes the account; otherwise not more often than every ten minutes. */
    func refreshOffer(force: Bool = false) async {
        #if DEMO
        if Demo.on { return }
        #endif
        guard consent == .given, let url = subscription?.url else { return }
        if !force, let fetched = offer?.fetchedAt, Date().timeIntervalSince(fetched) < 600 { return }
        guard let fresh = try? await AppApi.offer(key: url), subscription?.url == url else { return }
        setOffer(fresh)
    }

    /** After a purchase or a link: the servers, the plan and the account again. */
    func accountChanged() async {
        await refreshSubscriptionNow(showMessage: false)
        await refreshOffer(force: true)
    }

    /** The same account whatever domain its link is on: the last part of the key. */
    func isCurrentKey(_ key: String) -> Bool {
        guard let mine = subscription?.shortId, let theirs = URL(string: key)?.pathComponents.last(where: { $0 != "/" }) else { return false }
        return mine == theirs
    }

    /**
     * A key that the server gave for a sign-in: taken as it is when the app has none, nothing new when it is
     * ours already, offered instead of ours when it is another account's.
     */
    func signedIn(_ key: String) {
        if subscription == nil {
            submitKey(key)
        } else if isCurrentKey(key) {
            Task { await accountChanged() }
        } else {
            keyAlert(.otherAccount(key))
        }
    }

    /** What the app asks or says about a key, in an alert. */
    private enum KeyAlert {
        /** «Ключ не добавлен», and why. */
        case error(String)
        /** «Заменить ключ?»: another key was given to an app that has one. */
        case replace(Core.Key)
        /** «Отправить ключ на телевизор?»: the code from the TV's screen. */
        case tv(String)
        /** «Найден другой аккаунт»: this Apple ID's subscription or sign-in belongs to it; its key, offered instead of ours. */
        case otherAccount(String)
    }

    /**
     * Brings an alert about a key up, over whatever is on the screen (TopAlert), once nothing there is on its
     * way in or out. What asks for one is often a sheet or the scanner closing in the same step — "the code is
     * read: close, and send it" — and an alert can't come up over what is leaving. At least a tenth of a second
     * later than asked (waitUntilSettled); then another alert or a sheet still in the way gets a minute to be
     * gone, and after that the alert is dropped.
     */
    private func keyAlert(_ alert: KeyAlert) {
        Task { @MainActor in
            await waitUntilSettled { Transitions.underWay }
            for _ in 0..<200 {
                if present(alert) { return }
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
        }
    }

    /** False when the alert can't come up now (TopAlert.show). */
    private func present(_ alert: KeyAlert) -> Bool {
        switch alert {
        case let .error(message):
            return TopAlert.show(title: "Ключ не добавлен", message: message, choices: [
                TopAlert.Choice("Открыть бота") { [weak self] in openLink(self?.config.telegramBotUrl) },
                TopAlert.Choice("Закрыть", style: .cancel),
            ])
        case let .replace(key):
            return TopAlert.show(title: "Заменить ключ?", message: "Текущий ключ будет заменён новым.", choices: [
                TopAlert.Choice("Заменить", style: .destructive) { [weak self] in self?.importKey(key) },
                TopAlert.Choice("Отмена", style: .cancel),
            ])
        case let .tv(code):
            // "ABC123" → "ABC 123": easier to compare with the TV's screen.
            let shown = code.count == 6 ? String(code.prefix(3)) + " " + String(code.suffix(3)) : code
            return TopAlert.show(title: "Отправить ключ на телевизор?",
                                 message: "Телевизор с кодом \(shown) подключится к вашей подписке FurkVPN.", choices: [
                TopAlert.Choice("Отправить") { [weak self] in self?.sendToTv(code) },
                TopAlert.Choice("Отмена", style: .cancel),
            ])
        case let .otherAccount(key):
            return TopAlert.show(title: "Найден другой аккаунт",
                                 message: "Подписка App Store или вход через Apple привязаны к другому аккаунту FurkVPN. Перейти на него? Ключ в приложении заменится.", choices: [
                TopAlert.Choice("Перейти на него") { [weak self] in self?.switchToOtherAccount(key) },
                TopAlert.Choice("Остаться", style: .cancel),
            ])
        }
    }

    /** A purchase reached the server, which answered with the key of the account the subscription belongs to. */
    func purchaseArrived(_ answer: AppApi.PurchaseAnswer) {
        guard answer.status == "active", let key = answer.key else { return }
        if subscription == nil {
            planAfterImport = answer.newAccount == true
            submitKey(key)
        } else if answer.sameAccount == false {
            keyAlert(.otherAccount(key))
        } else {
            Task { await accountChanged() }
        }
    }

    /** The person agreed to move to the other account: its key. */
    private func switchToOtherAccount(_ text: String) {
        if case let .ok(key) = Core.parseKey(text, allowedHosts: config.allowedSubscriptionHosts) {
            importKey(key)
        } else {
            keyAlert(.error("Это не ключ FurkVPN. В приложение можно добавить только ключ FurkVPN."))
        }
    }

    /** The server has deleted the account: its key is of no use any more. */
    func accountDeleted() {
        planOpen = false
        logout()
        show("Аккаунт удалён")
    }

    func submitKey(_ text: String?) {
        guard consent == .given else {
            keyAfterConsent = text
            return
        }
        guard !importing else { return }
        // The QR code of a TV (scanned here or opened from the camera app): send it our key.
        if let code = Core.tvCode(text) {
            if subscription == nil {
                keyAlert(.error("Это QR-код телевизора. Сначала добавьте ключ на этом телефоне, а потом отсканируйте код ещё раз"))
            } else {
                keyAlert(.tv(code))
            }
            return
        }
        switch Core.parseKey(text, allowedHosts: config.allowedSubscriptionHosts) {
        case .empty: keyAlert(.error("В буфере обмена пусто. Скопируйте ключ и попробуйте снова."))
        case .notALink: keyAlert(.error("Это не похоже на ключ. Скопируйте ссылку целиком — она начинается с https://"))
        case .foreign: keyAlert(.error("Это не ключ FurkVPN. В приложение можно добавить только ключ FurkVPN."))
        case let .ok(key):
            if let current = subscription {
                if current.url == key.url {
                    refreshSubscription(showMessage: true)
                } else {
                    keyAlert(.replace(key))
                }
            } else {
                importKey(key)
            }
        }
    }

    private func importKey(_ key: Core.Key) {
        importing = true
        Task {
            defer { importing = false }
            do {
                try await enqueue { [weak self] in
                    guard let self else { return }
                    let wasActive = self.vpn.isActive
                    let downloaded = try await SubscriptionLoader.download(key, config: self.config)
                    let info = SubscriptionLoader.info(for: key, downloaded)
                    Store.saveSubscription(info, configs: downloaded.configs)
                    Store.clearAccount()
                    self.subscription = info
                    self.account = nil
                    self.setOffer(nil)
                    self.pings = [:]
                    self.select(info.selectable.first?.key, reconnect: false)
                    // White lists are looked for afresh: a check made before this key had no server to move,
                    // and "on already" never moves one.
                    Store.whitelistCheck = nil
                    Store.whitelistAutoSwitched = nil
                    Store.whitelistPrevious = nil
                    self.whitelistCheck = nil
                    self.show("Ключ добавлен")
                    if wasActive { await self.vpn.reload() }
                }
                checkWhitelist()
                await refreshAccount(key.url, force: true)
                await refreshOffer(force: true)
                if planAfterImport {
                    planAfterImport = false
                    planOpen = true
                }
            } catch {
                planAfterImport = false
                let message = (error as? LocalizedError)?.errorDescription ?? SubscriptionError.network(error).errorDescription
                if let message = message { keyAlert(.error(message)) }
            }
        }
    }

    /** Re-downloads the current subscription; keeps the old copy on failure. Run it through [enqueue]. */
    private func refreshNow() async throws {
        // Read in the queue: an import or logout queued before may have replaced the key.
        guard let current = subscription else { return }
        // The key's domain is no longer allowed: an error, not a silent "updated".
        guard case let .ok(key) = Core.parseKey(current.url, allowedHosts: config.allowedSubscriptionHosts) else {
            throw SubscriptionError.foreign
        }
        // An update the user asked for keeps the button busy until its account refresh is done too.
        let requested = refreshing
        refreshing = true
        defer { refreshing = requested }
        let downloaded = try await SubscriptionLoader.download(key, config: config)
        let info = SubscriptionLoader.info(for: key, downloaded)
        let oldConfig = selectedServer.flatMap { Store.config(for: $0.key) }
        let borrowed = vpn.isActive ? borrowedServers : []
        let oldBorrowed = borrowed.map { Store.config(for: $0) }
        Store.saveSubscription(info, configs: downloaded.configs)
        subscription = info
        // The tunnel is rebuilt when the selected server's config changed, or that of a server it borrows.
        if vpn.isActive, let server = selectedServer,
           Store.config(for: server.key) != oldConfig || borrowed.map({ Store.config(for: $0) }) != oldBorrowed {
            await vpn.reload()
        }
    }

    // MARK: Servers borrowed by the tunnel

    private var chainListsCache: (fetchedAt: Date, whitelist: WhitelistConfig, lists: ChainLists)?

    /** What the core says about «Проксировать сервера» for this subscription and the API's lists. */
    var chainLists: ChainLists {
        guard let info = subscription else { return .none }
        if let cache = chainListsCache, cache.fetchedAt == info.fetchedAt, cache.whitelist == config.whitelist { return cache.lists }
        let lists = Chain.lists(info.servers, config: config.whitelist)
        chainListsCache = (info.fetchedAt, config.whitelist, lists)
        return lists
    }

    /** The row of the settings: for how many servers it is on, or why it is not. */
    var chainCaption: String {
        let lists = chainLists
        if lists.vias.isEmpty { return "Экспериментально. В вашей подписке нет серверов-обходов" }
        let count = Chain.enabled(chain, lists).count
        if count == 0 { return "Экспериментально. Если домашний сервер не отвечает, а обходы работают, подключаемся к нему через обход" }
        let one = count % 10 == 1 && count % 100 != 11
        return "Экспериментально. Включено для \(count) \(one ? "сервера" : "серверов")"
    }

    /** The servers the tunnel borrows next to the selected one: those of «Через VPN» and the bypasses the selected one may go through. */
    private var borrowedServers: [String] {
        var keys = Set((routing.proxyServers ?? [:]).values)
        if Chain.available, let server = selectedServer {
            let lists = chainLists
            if Chain.enabled(chain, lists).contains(server.key) { keys.formUnion(lists.vias[server.key] ?? []) }
        }
        return keys.sorted()
    }

    func refreshSubscription(showMessage: Bool) {
        Task { await refreshSubscriptionNow(showMessage: showMessage) }
    }

    /**
     * The update the user asked for (button, pull to refresh, menu); returns when it is done. Pressed again
     * meanwhile it does nothing: every update queued after another one rebuilt the tunnel again, and a pile
     * of them left it stuck "reconnecting".
     */
    func refreshSubscriptionNow(showMessage: Bool) async {
        guard !refreshRequested else { return }
        refreshRequested = true
        refreshing = true
        defer {
            refreshRequested = false
            refreshing = false
        }
        do {
            try await enqueue { [weak self] in try await self?.refreshNow() }
            if let url = subscription?.url { await refreshAccount(url, force: true) }
            await refreshOffer(force: true)
            if showMessage { show("Подписка обновлена") }
        } catch {
            show((error as? LocalizedError)?.errorDescription ?? "Не удалось загрузить подписку.")
        }
    }

    func logout() {
        vpn.disconnect()
        Task {
            try? await enqueue { [weak self] in
                guard let self else { return }
                Store.clearSubscription()
                self.subscription = nil
                self.account = nil
                self.setOffer(nil)
                self.selectedKey = nil
                self.pings = [:]
                self.whitelistCheck = nil
            }
        }
    }

    // MARK: TV

    /** The person agreed to send this phone's key to the TV that shows [code]. */
    private func sendToTv(_ code: String) {
        guard let key = subscription?.url else { return }
        Task {
            var status = 0
            if let url = URL(string: Http.apiBase + "/api/v1/tv/send") {
                status = (try? await Http.post(url, body: ["code": code, "key": key])) ?? 0
            }
            switch status {
            case 200: show("Ключ отправлен — телевизор подключится сам")
            case 404: show("Код устарел. Отсканируйте новый QR-код с экрана телевизора")
            case 400: show("Это не ключ FurkVPN. В приложение можно добавить только ключ FurkVPN.")
            case 429: show("Слишком много попыток. Подождите минуту")
            default: show("Не удалось отправить ключ. Проверьте интернет")
            }
        }
    }

    // MARK: White lists

    /**
     * Checks for white lists now: without the VPN the app asks the sites itself; with it the extension does
     * (only it gets past its tunnel to them) and moves the server if it has to. Nothing while connecting.
     */
    func checkWhitelist() {
        guard whitelistDetect, whitelistTask == nil else { return }
        #if DEMO
        if Demo.on { return }
        #endif
        whitelistChecking = true
        whitelistTask = Task {
            defer {
                whitelistChecking = false
                whitelistTask = nil
            }
            // On a cold start the VPN's state is not known yet: ours, already on, would pass for somebody else's.
            await vpn.loaded()
            otherVPN = false
            if vpn.isConnected {
                guard let data = await vpn.send(.whitelist), let check = try? JSONDecoder().decode(WhitelistCheck.self, from: data) else { return }
                whitelistCheck = check
                syncShared()
            } else if vpn.state == .idle {
                // Sites through someone else's VPN all answer: no check, and no server switched on it.
                if !OtherVPN.interfaces().isEmpty {
                    otherVPN = true
                    return
                }
                let config = self.config.whitelist
                let network = PhysicalNetwork.shared.kind
                // White lists just found are asked about once more before the server is moved.
                var check = await Task.detached(priority: .userInitiated) {
                    Whitelist.confirmed(Whitelist.check(config, network: network)) { Whitelist.check(config, network: network) }
                }.value
                // The VPN came up meanwhile: the extension checks from now on.
                guard vpn.state == .idle else { return }
                if let target = Whitelist.apply(&check) {
                    selectedKey = target.key
                    toldSwitchAt = check.time
                    show(check.status == .whitelist ? "Включены белые списки — переключили на \(target.displayName)"
                        : "Белые списки выключены — вернули \(target.displayName)")
                }
                whitelistCheck = check
                // "Nothing works" a moment after a new network or a wake-up is often just too early: asked again
                // soon, not left on the card until the app is opened next.
                if check.status == .noInternet, whitelistRetries < 2 {
                    whitelistRetries += 1
                    Task {
                        try? await Task.sleep(nanoseconds: 10_000_000_000)
                        checkWhitelist()
                    }
                } else if check.status != .noInternet {
                    whitelistRetries = 0
                }
            }
        }
    }

    /** Checks made again in a row after "nothing works". */
    private var whitelistRetries = 0

    private var networkTask: Task<Void, Never>?

    private func networkChanged() {
        networkTask?.cancel()
        networkTask = Task {
            // Let the new network settle. With the VPN on the extension checks by itself once the tunnel is on
            // the new network: asked now, it would answer from the old one ("nothing works").
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if !Task.isCancelled, !vpn.isConnected { checkWhitelist() }
        }
    }

    /** What the extension may have changed: the selected server and the latest white list check. */
    func syncShared() {
        let saved = Store.selectedServer
        if saved != selectedKey, saved != nil { selectedKey = saved }
        guard let check = Store.whitelistCheck else { return }
        if whitelistCheck.map({ check.time >= $0.time }) ?? true { whitelistCheck = check }
        if let name = check.switchedTo, check.time > toldSwitchAt, Date().timeIntervalSince(check.time) < 600 {
            toldSwitchAt = check.time
            show(check.status == .whitelist ? "Включены белые списки — переключили на \(name)" : "Белые списки выключены — вернули \(name)")
        }
    }

    /** While white lists are on, the ping button checks only the servers made for them (when there are any). */
    var pingWhitelistOnly: Bool {
        guard whitelistDetect, whitelistCheck?.status == .whitelist, let info = subscription else { return false }
        return !Whitelist.pingKeys(info.servers, config: config.whitelist).isEmpty
    }

    // MARK: Notifications

    /** Turns «Уведомлять об отключении VPN» on (asking iOS for permission) or off. */
    func setNotifyStops(_ on: Bool) {
        guard on else {
            notifyStops = false
            Store.notifyStops = false
            return
        }
        Task {
            let center = UNUserNotificationCenter.current()
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            notifyStops = granted
            Store.notifyStops = granted
            if !granted { show("Разрешите уведомления FurkVPN в настройках iOS") }
        }
    }

    // MARK: Servers

    /** A server picked by hand: white lists going off leave it where it is (Store.selectByHand). */
    func select(_ key: String?, reconnect: Bool = true) {
        selectedKey = key
        Store.selectByHand(key)
        if reconnect, vpn.isActive { Task { await vpn.reload() } }
    }

    /** Settings changed while connected: rebuild the tunnel once they settle. */
    private func scheduleReload() {
        reloadTask?.cancel()
        reloadTask = Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            // «Локальная сеть напрямую» is in the profile too while the tunnel takes every connection.
            guard vpn.isActive else { return await vpn.profileSettingsChanged() }
            await vpn.reload()
        }
    }

    private var pingTask: Task<Void, Never>?
    private var pingRun = 0
    /** Shared by restarted runs: a cancelled run's measurements keep their place until they finish. */
    private let pingSlots = PingSlots()
    /**
     * Places to wait in [pingSlots]: 10, as on Android. Fewer through the tunnel's ping bridge: there every
     * connection of a ping is one more of the extension, which iOS ends at about 50 MB. A stand-in for it on
     * Linux (the bridge alone in a process, servers of three routes that never answer) held 1.5–3 MB more
     * with 6 pings at once, 3.5–7 with 10 and 5.5–9.5 with 16; on a phone it has not been measured (the
     * extension notes its memory during such pings, see watchMemory there). 4 until it is: 10 at once.
     */
    private var pingWaits: Int { vpn.isActive && pingBridge != nil ? 4 : 10 }
    /** Servers whose ping is being measured right now. Queued ones aren't here. */
    private var measuring = Set<String>()

    /**
     * Pressed again while pinging: starts over, like Happ. [only]: just these servers, whatever the white
     * lists say (a section's button: asked for by name, as a long press on one server is).
     */
    func testPings(only: [ServerEntry]? = nil) {
        guard let info = subscription else { return }
        pingTask?.cancel()
        pingRun += 1
        let run = pingRun
        var servers = (only ?? info.servers).filter(\.pingable)
        if only == nil, pingWhitelistOnly {
            let keys = Whitelist.pingKeys(info.servers, config: config.whitelist)
            servers = servers.filter { keys.contains($0.key) }
        }
        // What the run before left in its queue has nobody to measure it now.
        for (key, ping) in pings where ping == .testing && !measuring.contains(key) { pings[key] = nil }
        pinging = true
        for s in servers { pings[s.key] = .testing }
        pingTask = Task {
            await self.useServerAddresses()
            await withTaskGroup(of: Void.self) { group in
                for entry in servers {
                    group.addTask { @MainActor in
                        await self.pingSlots.run(waits: self.pingWaits) {
                            // Already pinged by a long press, or still being measured (it will report).
                            if !Task.isCancelled, self.pings[entry.key] == .testing, !self.measuring.contains(entry.key) {
                                await self.measure(entry)
                            }
                        }
                    }
                }
            }
            if run == pingRun { pinging = false }
        }
    }

    /** Long press on a server or auto-select: ping just this one, also when it waits in the "ping all" queue. */
    func pingServer(_ entry: ServerEntry) {
        guard entry.pingable, !measuring.contains(entry.key) else { return }
        pings[entry.key] = .testing
        Task {
            await useServerAddresses()
            await measure(entry)
        }
    }

    /**
     * With the VPN on, a ping gets past the tunnel only to an address out of its routes: the tests connect to
     * the addresses the extension resolved the servers to and left out (and don't look the names up through
     * the tunnel). Without the VPN, or from an older extension that doesn't answer, the names are looked up.
     * While the tunnel takes every connection («Уведомления через VPN») iOS keeps nothing out of it: the tests
     * go through the extension's ping bridge instead.
     */
    private func useServerAddresses() async {
        var addresses: [String: String] = [:]
        var bridge: PingBridge?
        if vpn.isConnected {
            if let data = await vpn.send(.addresses) {
                addresses = (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
            }
            if let data = await vpn.send(.bridge, timeout: 5) {
                bridge = try? JSONDecoder().decode(PingBridge.self, from: data)
            }
        }
        pingBridge = bridge
        Core.setServerAddresses(addresses)
    }

    /**
     * The core can't be interrupted: a started measurement reports even if its run was restarted.
     * Always measured in the app: with the VPN on, the test's connections are bound to the phone's
     * own network, past the tunnel (in the tunnel extension the tests would get it killed for memory).
     */
    private func measure(_ entry: ServerEntry) async {
        measuring.insert(entry.key)
        defer { measuring.remove(entry.key) }
        let url = config.delayTestUrl
        let bridge = vpn.isActive ? pingBridge : nil
        let interface = vpn.isActive && bridge == nil ? PhysicalNetwork.shared.interfaceName : nil
        var ms: Int64?
        if let raw = Store.config(for: entry.key) {
            // On a thread of its own: up to sixteen of these wait at once, more than Swift has threads for tasks.
            ms = await OwnThread.run {
                if let bridge { return Core.ping(config: raw, url: url, bridge: bridge) }
                return Core.ping(config: raw, url: url, interface: interface)
            }
        }
        pings[entry.key] = ms.map(Ping.ok) ?? .failed
    }

    // MARK: Routing

    func addRoutingRules(_ entries: [String], to action: RouteAction) {
        routing.add(entries, to: action)
    }

    func removeRoutingRule(_ entry: String, from action: RouteAction) {
        routing.setRules(action, routing.rules(action).filter { $0 != entry })
    }

    func clearRoutingRules(_ action: RouteAction) {
        routing.setRules(action, [])
    }

    /** An entry edited: [entries] in the place of [old], with the server it went through. */
    func replaceRoutingRule(_ old: String, with entries: [String], in action: RouteAction) {
        routing.replace(old, with: entries, in: action)
    }

    /** «Через VPN»: [entry] goes through the server with this key from now on; nil — through the connected one. */
    func setRoutingServer(_ key: String?, for entry: String) {
        routing.setServer(key, for: entry)
    }
}
