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
    }

    override open func onLaunched(_ args: WinUI.LaunchActivatedEventArgs!) throws {
        Self.trace("launched")
        do {
            try loadFluentResources()
            Self.trace("fluent resources loaded")
        } catch {
            Self.trace("fluent resources failed: \(error)")
        }
        do {
            try launched(args)
            Self.trace("first window ready")
        } catch {
            Self.trace("launch failed: \(error)")
            throw error
        }
    }

    /// The Fluent styles and brushes, before any control is made. Parsed from markup like
    /// App.xaml would be: created in code, XamlControlsResources can't find its theme resources
    /// in an app built without the XAML compiler.
    private func loadFluentResources() throws {
        // What the XAML compiler's generated type info does first: register the controls' types.
        try XamlControlsXamlMetaDataProvider.initialize()
        let markup = """
        <ResourceDictionary xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                            xmlns:controls="using:Microsoft.UI.Xaml.Controls">
            <ResourceDictionary.MergedDictionaries>
                <controls:XamlControlsResources />
            </ResourceDictionary.MergedDictionaries>
        </ResourceDictionary>
        """
        if let fluent = try XamlReader.load(markup) as? ResourceDictionary {
            resources.mergedDictionaries.append(fluent)
        }
    }

    /// A startup step on stderr, for diagnosing launches without a debugger.
    static func trace(_ step: String) {
        FileHandle.standardError.write(Data("kaiku: \(step)\n".utf8))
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
                trace("starting WinUI")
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
