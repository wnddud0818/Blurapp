import SwiftUI

@main
struct GarimApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

enum Palette {
    static let paper = Color(red: 1, green: 0.975, blue: 0.95)
    static let ink = Color(red: 0.13, green: 0.14, blue: 0.16)
    static let secondary = Color(white: 0.34)
    static let accent = Color(red: 0.71, green: 0.265, blue: 0.01)
    static let marker = Color(red: 1, green: 0.56, blue: 0.16)
    static let line = Color(white: 0.79)
}

struct PrimaryLabel: View {
    let title: String
    let symbol: String
    var body: some View {
        Label(title, systemImage: symbol)
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 50)
            .padding(.horizontal, 8)
            .foregroundStyle(.white)
            .background(Palette.accent, in: RoundedRectangle(cornerRadius: 8))
    }
}