import SwiftUI

/// Asked before a plugin is taken out whose settings could not go into the song (`PluginHost.takingOut`).
struct PluginLossQuestion {
    let text: String
    let goOn: @MainActor () -> Void
}

extension View {
    func asking(_ question: Binding<PluginLossQuestion?>) -> some View {
        confirmationDialog("Go On Without the Plugin's Settings?",
                           isPresented: Binding(get: { question.wrappedValue != nil },
                                                set: { if !$0 { question.wrappedValue = nil } }),
                           titleVisibility: .visible, presenting: question.wrappedValue) { asked in
            Button("Go On Without Them", role: .destructive) { asked.goOn() }
            Button("Keep the Plugin", role: .cancel) {}
        } message: { asked in
            Text(asked.text)
        }
    }
}
