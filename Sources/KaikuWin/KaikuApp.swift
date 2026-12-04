import Foundation
import KaikuCore
import WinAppSDK
import WindowsFoundation
import WinUI

@main
final class KaikuApplication: SwiftApplication {
    private var window: Window?

    override func launched(_ args: WinUI.LaunchActivatedEventArgs!) throws {
        let window = Window()
        window.title = "Kaiku"
        window.systemBackdrop = MicaBackdrop()

        let title = TextBlock()
        title.text = "Kaiku"
        title.fontSize = 28
        let subtitle = TextBlock()
        subtitle.text = "Calls in \(KaikuAgents.baseFolder(savedPath: nil).path)"
        let panel = StackPanel()
        panel.spacing = 8
        panel.margin = Thickness(left: 24, top: 24, right: 24, bottom: 24)
        panel.children.append(title)
        panel.children.append(subtitle)
        window.content = panel

        try window.activate()
        self.window = window
    }
}
