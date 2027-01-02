import OpenScreensUI
import SwiftUI

@main
struct OpenScreensApp: App {
    @UIApplicationDelegateAdaptor(OpenScreensMobileAppDelegate.self) private var appDelegate
    @State private var model = AppModel.shared

    var body: some Scene {
        WindowGroup {
            OpenScreensMobileRoot(model: model)
        }
    }
}
