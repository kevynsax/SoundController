import SwiftUI
import SoundControllerKit

@main
struct SoundControllerApp: App {
    @StateObject private var controller = AudioController()

    var body: some Scene {
        MenuBarExtra{
            ContentView()
                .environmentObject(controller)
        } label: {
            Image(systemName: controller.menuBarSymbolName)
                .font(.system(size: 24))
        }
        .menuBarExtraStyle(.window)
    }
}
