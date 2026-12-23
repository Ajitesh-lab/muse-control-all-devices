import PhoneProbeCore
import SwiftUI
import UIKit

@main
struct PhoneProbeApp: App {
    init() {
        MuseActivity.clearPrevious()
        MuseVault.removeChatGPTSignIn()
        ContinuedWork.shared.prepareConfiguration()
    }
    var body: some Scene {
        WindowGroup { MuseHome() }
    }
}
