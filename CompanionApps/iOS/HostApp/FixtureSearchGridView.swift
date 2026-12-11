import SwiftUI

/// A search field above a grid of tall tiles in one plain `ScrollView`, with SwiftUI's default
/// keyboard avoidance: with the keyboard up, most tiles lie below the screen while the hierarchy
/// still holds them, which is what `scroll_to_element` must scroll to above the keyboard.
struct FixtureSearchGridView: View {
    @State private var query = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                TextField("Search tiles", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("fixture-grid-search")

                LazyVGrid(columns: [GridItem(.flexible())], spacing: 16) {
                    ForEach(0 ..< 16, id: \.self) { index in
                        RoundedRectangle(cornerRadius: 12)
                            .fill(.blue.opacity(0.15))
                            .frame(height: 282)
                            .overlay(Text("Tile \(index)"))
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("fixture-grid-tile-\(index)")
                    }
                }
            }
            .padding(.horizontal, 16)
        }
        .navigationTitle("Search Grid")
    }
}
