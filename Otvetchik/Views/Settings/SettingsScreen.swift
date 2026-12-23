import SwiftUI
import UserNotifications

struct SettingsScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    @AppStorage(Prefs.keepAliveKey) private var keepAlive = true
    @AppStorage(Prefs.notificationsKey) private var notifications = true
    @AppStorage(Prefs.showTextKey) private var showText = true
    @AppStorage(Prefs.autoReadKey) private var autoRead = true
    @AppStorage(Prefs.templateSendsKey) private var templateSends = false

    @State private var permission: UNAuthorizationStatus = .notDetermined
    @State private var checking = false
    @State private var checkResult: String?
    @State private var confirmLogout = false
    @State private var confirmDisconnect = false
    @State private var aiStatus: AIServerStatus?
    @State private var aiStatusError: String?

    var body: some View {
        NavigationStack {
            Form {
                if let group = model.group {
                    Section {
                        HStack(spacing: 14) {
                            AvatarView(url: group.photoURL, name: group.name, seed: group.id, size: 56)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(group.name).font(.headline)
                                Text(group.screenName.map { "vk.com/\($0)" } ?? "ID \(group.id)")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                        Link(destination: group.link) {
                            Label("Открыть сообщество", systemImage: "safari")
                        }
                        Link(destination: group.inboxLink) {
                            Label("Сообщения в веб-версии", systemImage: "bubble.left.and.text.bubble.right")
                        }
                    }
                }

                Section {
                    LabeledContent("Связь") {
                        HStack(spacing: 6) {
                            Circle().fill(model.live.color).frame(width: 8, height: 8)
                            Text(model.live.title).multilineTextAlignment(.trailing)
                        }
                    }
                    if let last = model.lastEventAt {
                        LabeledContent("Последнее событие", value: last.formatted(date: .omitted, time: .standard))
                    }
                    Button {
                        checking = true
                        Task {
                            checkResult = await model.checkLongPoll()
                            checking = false
                        }
                    } label: {
                        HStack {
                            Text("Проверить Long Poll")
                            Spacer()
                            if checking { ProgressView() }
                        }
                    }
                    .disabled(checking)
                } header: {
                    Text("Сообщения в реальном времени")
                } footer: {
                    Text("Приложение слушает Bots Long Poll API сообщества и при необходимости само включает его и события сообщений.")
                }

                aiSection

                Section {
                    LabeledContent("Разрешение", value: permissionText)
                    if permission == .denied {
                        Button("Открыть настройки iOS") {
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                        }
                    } else if permission == .notDetermined {
                        Button("Разрешить уведомления") {
                            Task {
                                _ = await Notifier.requestAuthorization()
                                await loadPermission()
                            }
                        }
                    }
                    Toggle("Уведомлять о новых сообщениях", isOn: $notifications)
                    Toggle("Показывать текст сообщения", isOn: $showText)
                        .disabled(!notifications)
                    Toggle("Работать в фоне", isOn: $keepAlive)
                        .onChange(of: keepAlive) { _, _ in KeepAlive.shared.update() }
                } header: {
                    Text("Уведомления")
                } footer: {
                    Text("iOS усыпляет свёрнутые приложения, поэтому надёжные фоновые уведомления приходят через Telegram-бота на сервере: в нём те же шаблоны и подсказки, ответить можно прямо из уведомления. Чтобы не было дублей, уведомления приложения можно выключить. «Работать в фоне» старается держать связь, пока приложение свёрнуто, но iOS может его остановить.")
                }

                Section("Диалоги") {
                    Toggle("Отмечать прочитанным при открытии", isOn: $autoRead)
                    Toggle("Шаблон отправляется сразу", isOn: $templateSends)
                }

                Section {
                    Button("Выйти", role: .destructive) { confirmLogout = true }
                } footer: {
                    Text("Ответчик \(Bundle.main.appVersion) · ключ сообщества хранится только на этом iPhone.")
                }
            }
            .navigationTitle("Настройки")
            .task { await loadPermission() }
            .task(id: model.aiConnected) { await loadAIStatus() }
            .confirmationDialog("Отключить ИИ-помощника?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
                Button("Отключить", role: .destructive) { model.disconnectAI() }
            } message: {
                Text("Шаблоны останутся на iPhone. Подключить снова — /app в Telegram-боте.")
            }
            .alert("Long Poll", isPresented: Binding(get: { checkResult != nil }, set: { if !$0 { checkResult = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(checkResult ?? "")
            }
            .confirmationDialog("Выйти из сообщества?", isPresented: $confirmLogout, titleVisibility: .visible) {
                Button("Выйти", role: .destructive) { model.logout() }
            } message: {
                Text("Ключ доступа будет удалён с устройства. Шаблоны останутся.")
            }
        }
    }

    @ViewBuilder
    private var aiSection: some View {
        Section {
            if model.aiConnected {
                LabeledContent("Сервер", value: AIServer.current?.base.host() ?? "—")
                if let s = aiStatus {
                    LabeledContent("Модель") {
                        Text(s.ai.configured ? s.ai.lines.joined(separator: "\n") : "не настроена")
                            .multilineTextAlignment(.trailing)
                    }
                    if let v = s.templates.version {
                        LabeledContent("Набор шаблонов", value: "версия \(v) · \(s.templates.count ?? 0) шт.")
                    }
                    if s.learn.running {
                        LabeledContent("Обучение", value: s.learn.progress ?? "идёт…")
                    }
                } else if let e = aiStatusError {
                    Text(e)
                        .font(.footnote)
                        .foregroundStyle(.red)
                } else {
                    ProgressView()
                }
                Button {
                    Task {
                        await TemplateStore.shared.sync(force: true)
                        await loadAIStatus()
                    }
                } label: {
                    Label("Обновить шаблоны", systemImage: "arrow.triangle.2.circlepath")
                }
                Button("Отключить", role: .destructive) { confirmDisconnect = true }
            } else {
                Link(destination: URL(string: "https://t.me/furkvk_gay")!) {
                    Label("Открыть бота в Telegram", systemImage: "paperplane")
                }
            }
        } header: {
            Text("ИИ-помощник")
        } footer: {
            if model.aiConnected {
                Text("В чате над полем ввода появляется черновик ответа и подходящие шаблоны. ИИ видит последние сообщения диалога; почты, ключи и телефоны скрываются до отправки.")
            } else {
                Text("Отправьте боту команду /app и нажмите кнопку «Подключить приложение» на этом iPhone. После этого ИИ будет предлагать черновики ответов и собирать шаблоны из переписки.")
            }
        }
    }

    private func loadAIStatus() async {
        aiStatus = nil
        aiStatusError = nil
        guard let server = AIServer.current else { return }
        do {
            aiStatus = try await server.status()
        } catch is CancellationError {
        } catch {
            aiStatusError = error.localizedDescription
        }
    }

    private var permissionText: String {
        switch permission {
        case .authorized, .provisional, .ephemeral: return "Есть"
        case .denied: return "Запрещены"
        case .notDetermined: return "Не спрашивали"
        @unknown default: return "—"
        }
    }

    private func loadPermission() async {
        permission = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }
}

extension Bundle {
    var appVersion: String {
        let v = object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let b = object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(v) (\(b))"
    }
}
