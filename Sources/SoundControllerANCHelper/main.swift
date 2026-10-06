import Foundation
import SoundControllerANC

@main
struct ANCHelper {
    static func main() {
        AVListeningModeBridge.prepare()

        let args = CommandLine.arguments.dropFirst()
        guard let command = args.first else {
            fputs("usage: SoundControllerANCHelper get|list|set <mode>\n", stderr)
            exit(2)
        }

        switch command {
        case "get":
            let mode = AVListeningModeBridge.currentListeningMode() ?? ""
            print(mode)
            exit(0)
        case "list":
            let modes = AVListeningModeBridge.availableListeningModes()
            print(modes.joined(separator: "\n"))
            exit(0)
        case "set":
            guard let mode = args.dropFirst().first, !mode.isEmpty else {
                fputs("missing mode\n", stderr)
                exit(2)
            }
            do {
                try AVListeningModeBridge.setListeningMode(mode)
                print("ok")
                exit(0)
            } catch {
                fputs(error.localizedDescription, stderr)
                fputs("\n", stderr)
                exit(1)
            }
        case "name":
            print(AVListeningModeBridge.currentDeviceName() ?? "")
            exit(0)
        default:
            fputs("unknown command\n", stderr)
            exit(2)
        }
    }
}
