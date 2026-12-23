import SwiftUI

struct MuseLinkGuide: View {
    let link: MuseLink
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase

    var body: some View {
        List {
            Section {
                step(1, "Get a token", "On your Mac, open gadgets.muse.ai/settings/sdk-tokens and create a token. Treat it like a password.")
                step(2, "Allow community devices", "In the Muse app on this iPhone, open Settings, Devices, Developer mode, and turn on Allow community devices.")
                step(3, "Run the linking script", "With this iPhone unlocked and on the same Wi-Fi as your Mac, run Scripts/link-muse.sh on the Mac. Paste the token when it asks.")
                step(4, "Add the device", "In the Muse app, tap Add Device and choose MG-mac. If it asks for Wi-Fi, choose Use current connection.")
            } footer: {
                Text("The link is kept in this iPhone’s Keychain. This connection is unofficial and not made by Meta.")
            }
            if link.linked { Label("Linked", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
        }
        .navigationTitle("Link Muse").navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Done") { dismiss() } }
        .task {
            // The script delivers the link while this page is open.
            while !Task.isCancelled && !link.linked {
                link.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func step(_ number: Int, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "\(number).circle.fill").font(.title2).foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }.padding(.vertical, 4).accessibilityElement(children: .combine)
    }
}

struct MuseSettings: View {
    let model: ProbeModel
    let link: MuseLink
    @Environment(\.dismiss) private var dismiss
    @State private var confirm = false

    var body: some View {
        Form {
            Section("Phone") {
                NavigationLink { PhoneSetup(model: model) } label: { Label("Phone control", systemImage: "iphone") }
            }
            Section {
                if link.linked {
                    Label("Muse is linked", systemImage: "checkmark.circle")
                    Button("Unlink Muse", role: .destructive) { confirm = true }
                } else {
                    NavigationLink { MuseLinkGuide(link: link) } label: { Label("Link Muse", systemImage: "link") }
                }
            } header: { Text("Muse") } footer: {
                Text("Unlinking removes the link from this iPhone. Remove “\(MuseCatalog.displayName)” in the Muse app as well.")
            }
            Section("Safety") {
                Text("Skydive refuses banking, payment and password apps, and screens that ask for a passcode or card.")
                Text("Buttons such as Send, Buy and Delete need your OK in Muse. Skydive can’t recognize buttons that are only an icon, so Muse is told to ask you about those.")
            }.font(.subheadline)
        }
        .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Done") { dismiss() } }
        .confirmationDialog("Unlink Muse from this iPhone?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Unlink", role: .destructive) { link.forget() }
        }
    }
}
