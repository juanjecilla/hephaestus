import SwiftUI

struct GoodView: View {
    var body: some View {
        VStack {
            Text("Workspace")
            Text("Assign an owner before publishing.")
            Button("Create task") { }
            Image(systemName: "checkmark")
                .accessibilityLabel("Saved")
        }
    }
}
