import SwiftUI

@main struct PhoneProbeApp: App {
    init() {
        MuseActivity.clearPrevious()
        MuseVault.removeChatGPTSignIn()
    }
    var body: some Scene {
        WindowGroup { MuseHome() }
    }
}
