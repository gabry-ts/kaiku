// Adapted from swift-windowsappsdk (BSD-3-Clause, The Browser Company of New York).
import CWinAppSDK
import Foundation
import WindowsFoundation
import WinSDK

/// Starts the Windows Runtime and binds the app to the installed Windows App SDK runtime
/// for as long as it lives.
final class WindowsAppRuntime {
    private typealias Initialize2 = @convention(c) (UInt32, PCWSTR?, PACKAGE_VERSION, MddBootstrapInitializeOptions) -> HRESULT
    private typealias Shutdown = @convention(c) () -> Void

    private let bootstrap: HMODULE?

    init() throws {
        try CHECKED(RoInitialize(RO_INIT_SINGLETHREADED))
        // A packaged app gets the runtime from its package dependencies instead.
        var length: UInt32 = 0
        guard GetCurrentPackageFullName(&length, nil) == APPMODEL_ERROR_NO_PACKAGE else {
            bootstrap = nil
            return
        }
        let dll = Bundle.main.executableURL!.deletingLastPathComponent()
            .appendingPathComponent("Microsoft.WindowsAppRuntime.Bootstrap.dll").path
        guard let module = dll.withCString(encodedAs: UTF16.self, LoadLibraryW) else {
            throw WindowsAppRuntimeError("Microsoft.WindowsAppRuntime.Bootstrap.dll is missing next to Kaiku")
        }
        bootstrap = module
        let initialize = unsafeBitCast(GetProcAddress(module, "MddBootstrapInitialize2"), to: Initialize2.self)
        try CHECKED(initialize(UInt32(WINDOWSAPPSDK_RELEASE_MAJORMINOR), WINDOWSAPPSDK_RELEASE_VERSION_TAG_SWIFT, .init(),
                               MddBootstrapInitializeOptions(MddBootstrapInitializeOptions_OnNoMatch_ShowUI.rawValue)))
    }

    deinit {
        if let bootstrap {
            unsafeBitCast(GetProcAddress(bootstrap, "MddBootstrapShutdown"), to: Shutdown.self)()
            FreeLibrary(bootstrap)
        }
        RoUninitialize()
    }
}

struct WindowsAppRuntimeError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
