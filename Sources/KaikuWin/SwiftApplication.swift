// Adapted from swift-winui (BSD-3-Clause, The Browser Company of New York).
import Foundation
import UWP
import WinAppSDK
import WindowsFoundation
import WinSDK
@_spi(WinRTInternal) @_spi(WinRTImplements) import WinUI

/// A WinUI application whose message loop also runs the main dispatch queue, so `MainActor`
/// tasks and timers work. Subclass it and override `launched`.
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
    open func shutDown(exitCode: Int32) {}

    private typealias PreTranslate = @convention(c) (UnsafePointer<MSG>?) -> Bool
    private static let contentPreTranslateMessage: PreTranslate = {
        let windowing = LoadLibraryA("Microsoft.UI.Windowing.Core.dll")
        return unsafeBitCast(GetProcAddress(windowing, "ContentPreTranslateMessage")!, to: PreTranslate.self)
    }()

    /// Window messages first, then the main run loop and dispatch queue, then sleep until either has work.
    private static func runLoop() -> Int32 {
        var msg = MSG()
        while true {
            while PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) {
                if msg.message == UINT(WM_QUIT) { return Int32(msg.wParam) }
                if !contentPreTranslateMessage(&msg) {
                    TranslateMessage(&msg)
                    DispatchMessageW(&msg)
                }
            }
            var next: Date?
            repeat {
                next = Foundation.RunLoop.main.limitDate(forMode: .default)
            } while (next?.timeIntervalSinceNow ?? -1) <= 0
            let wait = DWORD(exactly: (next?.timeIntervalSinceNow ?? 0) * 1000) ?? DWORD(INFINITE)
            _ = MsgWaitForMultipleObjects(0, nil, false, wait, QS_ALLINPUT)
        }
    }

    public static func main() {
        do {
            try withExtendedLifetime(WindowsAppRuntime()) {
                try MainActor.assumeIsolated {
                    // WindowsXamlManager needs a DispatcherQueue on this thread.
                    let queue = try DispatcherQueueController.createOnCurrentThread()
                    let application = Self.init()
                    let xaml = try WindowsXamlManager.initializeForCurrentThread()
                    application.dispatcherShutdownMode = .onExplicitShutdown
                    let code = withExtendedLifetime([queue as AnyObject, xaml as AnyObject, application]) { runLoop() }
                    application.shutDown(exitCode: code)
                }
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
