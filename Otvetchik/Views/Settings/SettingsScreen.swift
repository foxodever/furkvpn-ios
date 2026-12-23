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
