// Adapted from swift-winui (BSD-3-Clause, The Browser Company of New York).
import Foundation
import UWP
import WinAppSDK
import WindowsFoundation
import WinSDK
@_spi(WinRTInternal) @_spi(WinRTImplements) import WinUI

/// A WinUI application that also runs the main dispatch queue, so `MainActor` tasks and
/// timers work. Subclass it and override `launched`.
open class SwiftApplication: Application, IXamlMetadataProvider {
    public required override init() {
        super.init()
        // The Fluent styles and brushes, as App.xaml would load them, before any control is made.
        resources.mergedDictionaries.append(XamlControlsResources())
    }

    override open func onLaunched(_ args: WinUI.LaunchActivatedEventArgs!) throws {
        try launched(args)
    }

    /// The app's entry point: create and activate the first window here.
    open func launched(_ args: WinUI.LaunchActivatedEventArgs!) throws {}

    /// Called after the message loop ends.
    open func shutDown() {}

    /// Runs the main run loop and dispatch queue from WinUI's message loop, so `MainActor`
    /// tasks, `DispatchQueue.main` and Foundation timers work.
    private lazy var mainQueuePump: DispatcherTimer = {
        let timer = DispatcherTimer()
        timer.interval = TimeSpan(duration: 100_000) // 10 ms, in 100 ns units
        timer.tick.addHandler { _, _ in _ = Foundation.RunLoop.main.limitDate(forMode: .default) }
        return timer
    }()

    public static func main() {
        do {
            try withExtendedLifetime(WindowsAppRuntime()) {
                var application: SwiftApplication?
                try Application.start { _ in
                    let app = Self.init()
                    try app.mainQueuePump.start()
                    application = app
                }
                application?.shutDown()
            }
        } catch {
            fatalError("Kaiku couldn't start the Windows App SDK: \(error)")
        }
    }

    override open func queryInterface(_ iid: WindowsFoundation.IID) -> IUnknownRef? {
        switch iid {
        case __ABI_Microsoft_UI_Xaml_Markup.IXamlMetadataProviderWrapper.IID:
            return __ABI_Microsoft_UI_Xaml_Markup.IXamlMetadataProviderWrapper(self)?.queryInterface(iid)
        default:
            return super.queryInterface(iid)
        }
    }

    private lazy var metadataProvider = XamlControlsXamlMetaDataProvider()

    public func getXamlType(_ type: WinUI.TypeName) throws -> WinUI.AnyIXamlType! {
        try metadataProvider.getXamlType(type)
    }

    public func getXamlType(_ fullName: String) throws -> WinUI.AnyIXamlType! {
        try metadataProvider.getXamlType(fullName)
    }

    public func getXmlnsDefinitions() throws -> [WinUI.XmlnsDefinition] {
        try metadataProvider.getXmlnsDefinitions()
    }
}
