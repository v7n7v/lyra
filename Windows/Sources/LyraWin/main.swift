import Foundation
import LyraWinUI
import LyraWinAppModel
import LyraWinConsole

// Lyra for Windows: the app executable. Builds the model, the console window, and runs the Win32 loop.
MainActor.assumeIsolated {
    let app = Application.shared
    let model = StudioViewModel()
    let lifecycle = StudioAppLifecycle(viewModel: model)
    guard let window = Window(graphics: app.graphics, title: "Lyra", size: Size(1440, 900)) else {
        print("Lyra: could not create the window"); exit(1)
    }
    let console = ConsoleRootView(model: model)
    window.rootView.addSubview(console)
    console.frame = window.rootView.bounds
    window.onClose = {
        lifecycle.lastWindowClosed()
        return true
    }
    lifecycle.applicationDidFinishLaunching()
    window.show()
    app.run()
    lifecycle.applicationWillTerminate()
}