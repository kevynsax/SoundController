import SwiftUI
import SoundTargetKit

@main
struct SoundTargetApp: App {
    @StateObject private var controller = AudioController()

    var body: some Scene {
        MenuBarExtra("SoundTarget", systemImage: controller.menuBarSymbolName) {
            ContentView()
                .environmentObject(controller)
        }
        .menuBarExtraStyle(.window)
    }
}
