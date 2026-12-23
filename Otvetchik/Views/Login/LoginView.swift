import SwiftUI

enum WebLogin: Identifiable {
    /// Страница ключей доступа сообщества (или список своих сообществ, если ссылку не дали).
    case communityKeys(path: String?)
    /// OAuth-подтверждение ключа сообщества через своё приложение VK ID.
    case oauth(appId: Int, groupId: Int)

    var id: String {
        switch self {
        case .communityKeys(let path): return "keys-\(path ?? "")"
        case .oauth(let appId, let groupId): return "oauth-\(appId)-\(groupId)"
        }
    }

    var startURL: URL {
        switch self {
        case .communityKeys(let path?):
            return URL(string: "https://vk.com/\(path)?act=tokens")!
        case .communityKeys(nil):
            return URL(string: "https://vk.com/groups?tab=admin")!
        case .oauth(let appId, let groupId):
            var c = URLComponents(string: "https://oauth.vk.com/authorize")!
            c.queryItems = [
                URLQueryItem(name: "client_id", value: "\(appId)"),
                URLQueryItem(name: "group_ids", value: "\(groupId)"),
                URLQueryItem(name: "display", value: "mobile"),
                URLQueryItem(name: "redirect_uri", value: "https://oauth.vk.com/blank.html"),
                URLQueryItem(name: "scope", value: "messages,manage,photos,docs"),
                URLQueryItem(name: "response_type", value: "token"),
                URLQueryItem(name: "v", value: VKAPI.version),
            ]
            return c.url!
        }
    }
}

struct LoginView: View {
    @State private var groupLink = ""
    @State private var web: WebLogin?
    @State private var showPaste = false
    @State private var showAppId = false

    var body: some View {
        ZStack {
            LoginBackground()
                .ignoresSafeArea()
            ScrollView {
                VStack(spacing: 28) {
                    Spacer(minLength: 36)
                    hero
                    actions
                    Button("Вход через своё приложение VK ID") { showAppId = true }
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text("Ключ сообщества даёт доступ только к сообщениям и настройкам Long Poll этого сообщества и хранится только на этом iPhone.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.bottom, 24)
                }
                .padding(.horizontal, 24)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .sheet(item: $web) { login in
            VKWebSheet(login: login)
        }
        .sheet(isPresented: $showPaste) {
            PasteTokenView {
                showPaste = false
                present(.communityKeys(path: GroupRef.path(from: groupLink)))
            }
        }
        .sheet(isPresented: $showAppId) {
            AppIdLoginView(groupLink: groupLink) { appId, groupId in
                showAppId = false
                present(.oauth(appId: appId, groupId: groupId))
            }
        }
    }

    private var hero: some View {
        VStack(spacing: 16) {
            Image(systemName: "bubble.left.and.text.bubble.right.fill")
                .font(.system(size: 50, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 112, height: 112)
                .glassEffect(.regular.tint(Color.accentColor.opacity(0.65)), in: .circle)
            Text("Ответчик")
                .font(.largeTitle.bold())
            Text("Сообщения вашего сообщества ВКонтакте на iPhone: уведомления и ответы шаблонами в одно касание.")
                .font(.body)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
    }

    private var actions: some View {
        GlassEffectContainer(spacing: 14) {
            VStack(spacing: 14) {
                TextField("Сообщество, например vk.com/club123", text: $groupLink)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .onSubmit(startWeb)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 15)
                    .glassEffect(.regular.interactive(), in: .capsule)
                Button(action: startWeb) {
                    Label("Войти через ВКонтакте", systemImage: "person.crop.circle.badge.checkmark")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.glassProminent)
                Button {
                    showPaste = true
                } label: {
                    Label("У меня есть ключ сообщества", systemImage: "key.fill")
                        .font(.body.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.glass)
            }
        }
    }

    private func startWeb() {
        web = .communityKeys(path: GroupRef.path(from: groupLink))
    }

    /// Новый лист — после того, как закрылся предыдущий.
    private func present(_ login: WebLogin) {
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            web = login
        }
    }
}

private struct LoginBackground: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let t = Float(context.date.timeIntervalSinceReferenceDate)
            let dx = sin(t * 0.35) * 0.12
            let dy = cos(t * 0.27) * 0.12
            let points: [SIMD2<Float>] = [
                SIMD2(0, 0), SIMD2(0.5, 0), SIMD2(1, 0),
                SIMD2(0, 0.5), SIMD2(0.5 + dx, 0.5 + dy), SIMD2(1, 0.5),
                SIMD2(0, 1), SIMD2(0.5, 1), SIMD2(1, 1),
            ]
            MeshGradient(width: 3, height: 3, points: points, colors: colors)
        }
    }

    private var colors: [Color] {
        if scheme == .dark {
            return [
                Color(red: 0.05, green: 0.10, blue: 0.30), Color(red: 0.18, green: 0.10, blue: 0.40), Color(red: 0.35, green: 0.10, blue: 0.35),
                Color(red: 0.04, green: 0.20, blue: 0.40), Color(red: 0.06, green: 0.06, blue: 0.14), Color(red: 0.20, green: 0.12, blue: 0.45),
                Color(red: 0.02, green: 0.25, blue: 0.45), Color(red: 0.10, green: 0.18, blue: 0.40), Color(red: 0.25, green: 0.10, blue: 0.40),
            ]
        }
        return [
            Color(red: 0.55, green: 0.70, blue: 1.00), Color(red: 0.72, green: 0.65, blue: 1.00), Color(red: 1.00, green: 0.72, blue: 0.85),
            Color(red: 0.55, green: 0.85, blue: 1.00), Color(red: 0.97, green: 0.97, blue: 1.00), Color(red: 0.80, green: 0.72, blue: 1.00),
            Color(red: 0.45, green: 0.70, blue: 1.00), Color(red: 0.70, green: 0.88, blue: 1.00), Color(red: 0.88, green: 0.78, blue: 1.00),
        ]
    }
}

struct PasteTokenView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var token = ""
    @State private var busy = false
    @State private var error: String?
    let onOpenVK: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    StepRow(n: 1, text: "Откройте сообщество → «Управление» → «Работа с API» → «Ключи доступа».")
                    StepRow(n: 2, text: "«Создать ключ»: отметьте «Управление сообществом» и «Сообщения сообщества», подтвердите.")
                    StepRow(n: 3, text: "Скопируйте ключ и вставьте ниже.")
                    Button("Открыть ВКонтакте здесь", action: onOpenVK)
                } header: {
                    Text("Как получить ключ")
                }
                Section {
                    TextField("vk1.a.…", text: $token, axis: .vertical)
                        .font(.footnote.monospaced())
                        .lineLimit(2...5)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    PasteButton(payloadType: String.self) { strings in
                        let text = strings.first ?? ""
                        Task { @MainActor in
                            token = TokenScanner.find(in: text) ?? text.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    }
                } header: {
                    Text("Ключ доступа")
                }
                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }
                Section {
                    Button {
                        submit()
                    } label: {
                        HStack {
                            Text("Войти")
                            Spacer()
                            if busy { ProgressView() }
                        }
                    }
                    .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
                }
            }
            .navigationTitle("Ключ сообщества")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
            }
        }
    }

    private func submit() {
        busy = true
        error = nil
        Task {
            do {
                let warnings = try await model.login(token: token)
                model.noticeTitle = "Вход выполнен"
                model.notice = warnings.isEmpty ? nil : warnings.joined(separator: "\n\n")
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}

struct AppIdLoginView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("vkAppId") private var appId = ""
    @State private var group: String
    let onContinue: (Int, Int) -> Void

    init(groupLink: String, onContinue: @escaping (Int, Int) -> Void) {
        _group = State(initialValue: groupLink)
        self.onContinue = onContinue
    }

    private var groupId: Int? { GroupRef.numericId(from: group) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("ID приложения", text: $appId)
                        .keyboardType(.numberPad)
                    TextField("ID сообщества: 123 или club123", text: $group)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } footer: {
                    Text("Для тех, у кого есть своё приложение в VK ID (id.vk.com → «Для бизнеса»): войдёте в аккаунт и подтвердите доступ к сообществу — ключ придёт сам. Нужен числовой ID сообщества; короткое имя здесь не подойдёт. В приложении должен быть разрешён адрес https://oauth.vk.com/blank.html.")
                }
                Section {
                    Button("Продолжить") {
                        if let a = Int(appId.trimmingCharacters(in: .whitespaces)), let g = groupId { onContinue(a, g) }
                    }
                    .disabled(Int(appId.trimmingCharacters(in: .whitespaces)) == nil || groupId == nil)
                }
            }
            .navigationTitle("Вход через VK ID")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
            }
        }
    }
}

struct StepRow: View {
    let n: Int
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(n)")
                .font(.footnote.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Color.accentColor, in: .circle)
            Text(text)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
