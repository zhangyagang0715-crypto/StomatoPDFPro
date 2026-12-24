import SwiftUI

@main
struct StomatoPDFProApp: App {
    @StateObject private var library = LibraryStore()
    @StateObject private var settings = AppSettings()

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(library)
                .environmentObject(settings)
                .tint(AppPalette.teal)
                .preferredColorScheme(.light)
        }
    }
}

enum AppPalette {
    static let navy = Color(red: 0.035, green: 0.15, blue: 0.23)
    static let teal = Color(red: 0.02, green: 0.49, blue: 0.52)
    static let pale = Color(red: 0.93, green: 0.97, blue: 0.97)
    static let canvas = Color(uiColor: .systemGroupedBackground)
}

struct RootTabView: View {
    var body: some View {
        TabView {
            SearchScreen()
                .tabItem { Label("文献检索", systemImage: "magnifyingglass") }
            LibraryScreen()
                .tabItem { Label("文献库", systemImage: "books.vertical") }
            GlossaryScreen()
                .tabItem { Label("术语库", systemImage: "text.book.closed") }
            SettingsScreen()
                .tabItem { Label("设置", systemImage: "slider.horizontal.3") }
        }
    }
}
