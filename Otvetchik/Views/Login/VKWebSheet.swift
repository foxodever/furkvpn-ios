import SwiftUI
import WebKit

/// Вход через ВКонтакте во встроенном браузере. Пользователь входит в свой аккаунт и создаёт
/// ключ доступа сообщества (или подтверждает OAuth) — ключ подхватывается со страницы сам.
struct VKWebSheet: View {
    let login: WebLogin

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var handle = WebHandle()
    @State private var state: CaptureState = .waiting
    @State private var lastToken: String?
    @State private var helpExpanded = true
    @State private var desktop = true

    enum CaptureState: Equatable {
        case waiting, checking, failed(String)
    }

    var body: some View {
        NavigationStack {
            VKWebView(url: login.startURL, desktop: desktop, handle: handle,
                      onToken: { capture($0) },
                      onOAuthError: { state = .failed("ВКонтакте ответил: \($0)") })
                .ignoresSafeArea(edges: .bottom)
                .overlay(alignment: .bottom) { card }
                .navigationTitle("ВКонтакте")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Закрыть") { dismiss() }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button {
                                handle.load(login.startURL)
                            } label: {
                                Label(isKeys ? "К ключам доступа" : "Начать заново", systemImage: "key")
                            }
                            Button {
                                handle.reload()
                            } label: {
                                Label("Обновить страницу", systemImage: "arrow.clockwise")
                            }
                            Toggle(isOn: $desktop) {
                                Label("Полная версия сайта", systemImage: "desktopcomputer")
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                        }
                    }
                }
                .onChange(of: desktop) { _, on in handle.setDesktop(on) }
        }
        .interactiveDismissDisabled(state == .checking)
    }

    private var isKeys: Bool {
        if case .communityKeys = login { return true }
        return false
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch state {
            case .waiting:
                Button {
                    withAnimation(.smooth) { helpExpanded.toggle() }
                } label: {
                    HStack {
                        Label(isKeys ? "Создайте ключ сообщества" : "Подтвердите доступ", systemImage: "key.viewfinder")
                            .font(.headline)
                        Spacer()
                        Image(systemName: helpExpanded ? "chevron.down" : "chevron.up")
                            .font(.footnote.weight(.semibold))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if helpExpanded {
                    if isKeys {
                        StepRow(n: 1, text: "Войдите в аккаунт администратора сообщества.")
                        StepRow(n: 2, text: "Сообщество → «Управление» → «Работа с API» → «Ключи доступа».")
                        StepRow(n: 3, text: "«Создать ключ»: отметьте «Управление сообществом» и «Сообщения сообщества», подтвердите.")
                        StepRow(n: 4, text: "Когда ключ появится на странице (кнопка «Показать»), приложение подхватит его само.")
                    } else {
                        StepRow(n: 1, text: "Войдите в аккаунт ВКонтакте.")
                        StepRow(n: 2, text: "Разрешите приложению доступ к сообществу — ключ придёт сам.")
                    }
                }
            case .checking:
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Ключ найден, проверяю…")
                        .font(.headline)
                }
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    if let lastToken {
                        Button("Проверить ещё раз") { capture(lastToken, force: true) }
                            .buttonStyle(.glassProminent)
                    }
                    Button("Понятно") { state = .waiting }
                        .buttonStyle(.glass)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .animation(.smooth, value: state)
    }

    private func capture(_ token: String, force: Bool = false) {
        guard state != .checking, force || token != lastToken else { return }
        lastToken = token
        state = .checking
        Task {
            do {
                let warnings = try await model.login(token: token)
                model.noticeTitle = "Вход выполнен"
                model.notice = warnings.isEmpty ? nil : warnings.joined(separator: "\n\n")
                dismiss()
            } catch LoginError.notCommunityToken {
                // На странице попался не ключ сообщества (например, служебный ключ самого сайта) — ждём дальше.
                state = .waiting
            } catch {
                state = .failed(error.localizedDescription)
            }
        }
    }
}

@MainActor
final class WebHandle {
    weak var webView: WKWebView?

    func load(_ url: URL) { webView?.load(URLRequest(url: url)) }
    func reload() { webView?.reload() }

    func setDesktop(_ on: Bool) {
        webView?.customUserAgent = on ? VKWebView.desktopAgent : nil
        webView?.reload()
    }
}

struct VKWebView: UIViewRepresentable {
    static let desktopAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Safari/605.1.15"

    let url: URL
    let desktop: Bool
    let handle: WebHandle
    let onToken: (String) -> Void
    let onOAuthError: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onToken: onToken, onOAuthError: onOAuthError)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let controller = WKUserContentController()
        controller.addUserScript(WKUserScript(source: Self.scanner, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
        controller.add(context.coordinator, name: "otv")
        config.userContentController = controller
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = true
        if desktop { view.customUserAgent = Self.desktopAgent }
        handle.webView = view
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.onToken = onToken
        context.coordinator.onOAuthError = onOAuthError
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "otv")
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var onToken: (String) -> Void
        var onOAuthError: (String) -> Void
        private var reported = Set<String>()

        init(onToken: @escaping (String) -> Void, onOAuthError: @escaping (String) -> Void) {
            self.onToken = onToken
            self.onOAuthError = onOAuthError
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? String, let token = TokenScanner.find(in: body) else { return }
            report(token)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            if let url = navigationAction.request.url, handleRedirect(url) { return .cancel }
            return .allow
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            if let url = webView.url { _ = handleRedirect(url) }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if let url = webView.url { _ = handleRedirect(url) }
        }

        /// https://oauth.vk.com/blank.html#access_token_<group_id>=…
        private func handleRedirect(_ url: URL) -> Bool {
            guard let host = url.host, host.hasPrefix("oauth.vk."), url.path.hasPrefix("/blank.html") else { return false }
            var parts = URLComponents()
            parts.query = url.fragment ?? url.query
            let items = parts.queryItems ?? []
            if let token = items.first(where: { $0.name.hasPrefix("access_token") })?.value, !token.isEmpty {
                report(token)
                return true
            }
            if let error = items.first(where: { $0.name == "error_description" })?.value
                ?? items.first(where: { $0.name == "error" })?.value {
                onOAuthError(error)
                return true
            }
            return false
        }

        private func report(_ token: String) {
            guard reported.insert(token).inserted else { return }
            onToken(token)
        }
    }

    /// Ищет ключ сообщества на странице: в тексте, полях ввода и в том, что копируется в буфер.
    static let scanner = #"""
    (function () {
      if (window.__otvScanner) { return; }
      window.__otvScanner = true;
      var patterns = [/vk1\.a\.[A-Za-z0-9_\-]{40,}/, /(^|[^0-9a-f])([0-9a-f]{85})(?![0-9a-f])/];
      var sent = {};
      function report(text) {
        if (!text) { return; }
        text = String(text);
        for (var i = 0; i < patterns.length; i++) {
          var m = text.match(patterns[i]);
          if (m) {
            var token = m[2] || m[0];
            if (!sent[token]) {
              sent[token] = true;
              try { window.webkit.messageHandlers.otv.postMessage(token); } catch (e) {}
            }
          }
        }
      }
      function scan() {
        try {
          if (document.body) { report(document.body.innerText); }
          var fields = document.querySelectorAll('input:not([type=hidden]), textarea');
          for (var i = 0; i < fields.length; i++) { report(fields[i].value); }
        } catch (e) {}
      }
      try {
        if (navigator.clipboard && navigator.clipboard.writeText) {
          var original = navigator.clipboard.writeText.bind(navigator.clipboard);
          navigator.clipboard.writeText = function (t) { report(t); return original(t); };
        }
      } catch (e) {}
      document.addEventListener('copy', function () {
        try { report(String(window.getSelection())); } catch (e) {}
      }, true);
      setInterval(scan, 1200);
      scan();
    })();
    """#
}
