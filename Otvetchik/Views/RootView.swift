import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            if model.isLoggedIn {
                MainTabs()
                    .transition(.opacity)
            } else {
                LoginView()
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.35), value: model.isLoggedIn)
        .task { await model.bootstrap() }
        .onChange(of: scenePhase) { _, phase in
            model.scenePhaseChanged(phase)
        }
    }
}

struct MainTabs: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.tab) {
            Tab("Диалоги", systemImage: "bubble.left.and.bubble.right.fill", value: AppTab.dialogs) {
                DialogsScreen()
            }
            .badge(model.unreadDialogs)

            Tab("Шаблоны", systemImage: "text.bubble.fill", value: AppTab.templates) {
                TemplatesScreen()
            }

            Tab("Настройки", systemImage: "gearshape.fill", value: AppTab.settings) {
                SettingsScreen()
            }

            Tab(value: AppTab.search, role: .search) {
                SearchScreen(query: query)
            }
        }
        .searchable(text: $query, prompt: "Имя или текст сообщения")
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory {
            LiveAccessory()
        }
        .alert(model.noticeTitle, isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.notice ?? "")
        }
    }
}
