import SwiftUI

/// The system's own bar takes neither the state's colour nor a track that shows in the
/// dark, and it forgets its colour when the Mac changes between light and dark.
struct WorkshopBar: View {
    let fraction: Double
    let color: Color
    private let height: CGFloat = 7

    var body: some View {
        GeometryReader { space in
            ZStack(alignment: .leading) {
                Capsule().fill(Workshop.quiet.opacity(0.32))
                if fraction > 0 { Capsule().fill(color).frame(width: max(height, space.size.width * min(1, fraction))) }
            }
        }.frame(height: height)
    }
}

/// The system's spinner keeps the ink of the appearance it was made in, so another one is made for the new one.
/// It is read aloud only with a name, for a place with no text beside it.
struct WorkshopSpinner: View {
    var name = ""
    @Environment(\.colorScheme) private var scheme
    var body: some View { ProgressView().controlSize(.small).id(scheme).accessibilityLabel(name).accessibilityHidden(name.isEmpty) }
}

/// The placeholder is gone once something is written, so the field keeps its name for VoiceOver.
struct WorkshopField: View {
    let name: String
    @Binding var text: String
    var arabic = false
    var axis = Axis.horizontal

    init(_ name: String, text: Binding<String>, arabic: Bool = false, axis: Axis = .horizontal) {
        self.name = name; _text = text; self.arabic = arabic; self.axis = axis
    }

    var body: some View { TextField(name, text: $text, axis: axis).writes(arabic: arabic).accessibilityLabel(name) }
}

extension View {
    /// For a field the user writes sentences in. It does not follow the direction of its window by itself.
    func writes(arabic: Bool) -> some View { multilineTextAlignment(arabic ? .trailing : .leading).environment(\.layoutDirection, .leftToRight) }
}

extension Array {
    /// A segmented control keeps its left-to-right order in Arabic.
    func segments(arabic: Bool) -> [Element] { arabic ? reversed() : self }
}
