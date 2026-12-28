import SwiftUI

extension Color {
    static let wrAccent = Color("AccentColor")
    static let wrCanvas = Color("Canvas")
    static let wrCard = Color("Card")
    static let wrRaised = Color("Raised")
    static let wrInk = Color("Ink")
    static let wrMuted = Color("Muted")
    static let wrHairline = Color("Hairline")
    static let wrOnAccent = Color("OnAccent")
    static let wrOverdue = Color("Overdue")
    static let wrSoon = Color("Soon")
    static let wrSuccess = Color("Success")
}

extension View {
    func wrCardSurface(
        colorScheme: ColorScheme,
        shape: RoundedRectangle = RoundedRectangle(cornerRadius: 22, style: .continuous)
    ) -> some View {
        self
            .background {
                shape
                    .fill(Color.wrCard)
                    .shadow(
                        color: colorScheme == .light ? Color.black.opacity(0.05) : .clear,
                        radius: 12,
                        x: 0,
                        y: 4
                    )
            }
            .overlay {
                shape
                    .strokeBorder(
                        colorScheme == .dark ? Color.wrHairline : .clear,
                        lineWidth: 0.5
                    )
            }
    }
}
