import SwiftUI

struct BadView: View {
    var body: some View {
        VStack {
            Image(systemName: "sparkles")
            LinearGradient(colors: [.red, .blue], startPoint: .leading, endPoint: .trailing)
            Circle().shadow(color: .purple, radius: 8)
            Image(systemName: "dot.radiowaves.left.and.right")
                .symbolEffect(.pulse, options: .repeating)
            Button("Submit") { }
            Text("Fast · Simple")
            Text("01")
            Text("Trusted by 10,000+ happy customers")
            Text("Seamless workflows that supercharge your team")
            Text("Oops! Something went wrong.")
            Text("Good morning, Alex")
        }
    }
}
