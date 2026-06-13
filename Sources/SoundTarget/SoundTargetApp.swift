import SwiftUI
import SoundTargetKit

@main
struct SoundTargetApp: App {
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
