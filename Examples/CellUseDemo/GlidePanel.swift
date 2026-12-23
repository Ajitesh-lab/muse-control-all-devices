import SwiftUI
import CellUse

struct GlidePanel: View {
    let model: ProbeModel
    @State private var command = "Scroll down"
    @State private var confirm = false
    @FocusState private var editing: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("What should I do?").font(.title2.bold())
            TextField("Type or dictate a command", text: $command, axis: .vertical)
                .lineLimit(1...4).focused($editing).textFieldStyle(.roundedBorder)
            HStack {
                    ForEach(["Scroll down", "Tap General", "Type Hello"], id: \.self) { sample in
                        Button(sample) { command = sample }.buttonStyle(.bordered).controlSize(.small)
                    }
                }
                Text("Dictate Scroll up or down, Tap followed by a unique visible label, or Type followed by text. Type accepts up to 32 printable ASCII characters. Skydive keeps screen images on this phone.")
            Text("Prepare the target app first. After starting, switch to it within 4 seconds. Return here to stop.")
                .font(.callout.bold())
            if let run = model.agentRun {
                Text("\(run.report.runner.status.rawValue.capitalized) · \(run.report.runner.acceptedInputCount) inputs accepted").bold()
                if let reason = run.report.runner.stopReason { Text(reason) }
                Text(model.glideStatus)
                Text("Close this sheet and reconnect to run another task.")
            } else {
                Button {
                    editing = false
                    confirm = true
                } label: {
                    Label("Start task", systemImage: "play.fill").frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(!model.canArmControlDemo || (GlideCommand.local(command) == nil && LabelAgent.label(command) == nil))
                if !model.canArmControlDemo { Text("Return to phone setup to connect.").foregroundStyle(.secondary) }
            }
        }
        .font(.subheadline)
        .padding().background(.indigo.opacity(0.07), in: RoundedRectangle(cornerRadius: 22))
        .confirmationDialog("Allow one action in the next app?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Start and switch apps") {
                model.armGlide(goal: command, key: nil)
            }
        }
    }
}
