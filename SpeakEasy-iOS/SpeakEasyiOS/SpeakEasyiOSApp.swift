import SwiftUI

@main
struct SpeakEasyiOSApp: App {
    @StateObject private var controller = iOSAppController.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView(recorder: controller.recorder, storage: controller.storage, macSync: controller.macSync)
                .environmentObject(controller)
                .onOpenURL { url in
                    controller.handleDeepLink(url)
                }
                .onChange(of: scenePhase) { _, newPhase in
                    controller.handleScenePhaseChanged(newPhase)
                }
        }
    }
}
