import SwiftUI

private enum FixtureRoute: Hashable {
    case details
    case textInput
    case gesture
    case permissions
    case appearance
    case deepLink
    case confirmation
    case unlabeled
    case signIn
    case searchGrid
    case accessibility(String)
}

@main
struct CompanionHostApp: App {
    @State private var path: [FixtureRoute] = []
    @State private var textValue = "Hello from the fixture app"
    @State private var tapCount = 0
    @State private var doubleTapCount = 0
    @State private var longPressState = "idle"
    @State private var deepLinkValue = "No URL opened yet"
    @State private var unlabeledDismissCount = 0

    var body: some Scene {
        WindowGroup {
            NavigationStack(path: $path) {
                FixtureHomeView(
                    tapCount: $tapCount,
                    doubleTapCount: $doubleTapCount,
                    longPressState: $longPressState
                )
                .navigationDestination(for: FixtureRoute.self) { route in
                    switch route {
                    case .details:
                        FixtureDetailsView()
                    case .textInput:
                        FixtureTextInputView(textValue: $textValue)
                    case .gesture:
                        FixtureGestureView(
                            tapCount: $tapCount,
                            doubleTapCount: $doubleTapCount,
                            longPressState: $longPressState
                        )
                    case .permissions:
                        FixturePermissionsView()
                    case .appearance:
                        FixtureAppearanceView()
                    case .deepLink:
                        FixtureDeepLinkView(deepLinkValue: $deepLinkValue)
                    case .confirmation:
                        FixtureConfirmationView()
                    case let .accessibility(seed):
                        FixtureAccessibilityView(seed: seed)
                    case .unlabeled:
                        FixtureUnlabeledView(dismissCount: $unlabeledDismissCount)
                    case .signIn:
                        FixtureSignInView()
                    case .searchGrid:
                        FixtureSearchGridView()
                    }
                }
                .toolbar {
                    ToolbarItemGroup(placement: .bottomBar) {
                        Button("Details") { path = [.details] }
                            .accessibilityIdentifier("fixture-toolbar-details")
                        Button("Text") { path = [.textInput] }
                            .accessibilityIdentifier("fixture-toolbar-text")
                        Button("Gesture") { path = [.gesture] }
                            .accessibilityIdentifier("fixture-toolbar-gesture")
                    }
                }
            }
            .onOpenURL { url in
                handle(url: url)
            }
        }
    }

    private func handle(url: URL) {
        guard url.scheme == "amoo" else { return }

        switch url.host {
        case "details":
            path = [.details]
        case "text":
            path = [.textInput]
        case "gesture":
            path = [.gesture]
        case "permissions":
            path = [.permissions]
        case "appearance":
            path = [.appearance]
        case "confirm":
            path = [.confirmation]
        case "accessibility":
            let seed = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "seed" }?.value ?? "clean"
            path = [.accessibility(seed)]
        case "unlabeled":
            path = [.unlabeled]
        default:
            deepLinkValue = url.absoluteString
            path = [.deepLink]
        }
    }
}

private struct FixtureHomeView: View {
    @Binding var tapCount: Int
    @Binding var doubleTapCount: Int
    @Binding var longPressState: String

    /// Clear space between the list and the bottom toolbar. The floating toolbar takes touches a little
    /// above what it draws, so a row resting there would look tappable but never get the tap.
    private static let toolbarClearance: CGFloat = 16

    var body: some View {
        // The list stops above the toolbar instead of scrolling under it, so no row rests in the
        // toolbar's touch area on any screen size.
        VStack(spacing: 0) {
            FixtureHomeList(tapCount: tapCount, doubleTapCount: doubleTapCount, longPressState: longPressState)
            Color.clear
                .frame(height: Self.toolbarClearance)
                .accessibilityHidden(true)
        }
        .navigationTitle("Fixture")
    }
}

private struct FixtureHomeList: View {
    let tapCount: Int
    let doubleTapCount: Int
    let longPressState: String

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Fixture Home")
                        .font(.largeTitle.bold())
                        .accessibilityIdentifier("fixture-home-title")

                    Text("Home screen ready for contract tests")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("fixture-home-screen")
                }
            }

            Section("Launch Targets") {
                NavigationLink("Open Details", value: FixtureRoute.details)
                    .accessibilityIdentifier("fixture-open-details")
                NavigationLink("Open Text Input", value: FixtureRoute.textInput)
                    .accessibilityIdentifier("fixture-open-text")
                NavigationLink("Open Gesture Lab", value: FixtureRoute.gesture)
                    .accessibilityIdentifier("fixture-open-gesture")
                NavigationLink("Open Permissions", value: FixtureRoute.permissions)
                    .accessibilityIdentifier("fixture-open-permissions")
                NavigationLink("Open Appearance", value: FixtureRoute.appearance)
                    .accessibilityIdentifier("fixture-open-appearance")
                NavigationLink("Open Deep Link", value: FixtureRoute.deepLink)
                    .accessibilityIdentifier("fixture-open-deeplink")
                NavigationLink("Open Confirmation", value: FixtureRoute.confirmation)
                    .accessibilityIdentifier("fixture-open-confirmation")
                NavigationLink("Open Unlabeled", value: FixtureRoute.unlabeled)
                    .accessibilityIdentifier("fixture-open-unlabeled")
                NavigationLink("Open Sign In", value: FixtureRoute.signIn)
                    .accessibilityIdentifier("fixture-open-sign-in")
                NavigationLink("Open Search Grid", value: FixtureRoute.searchGrid)
                    .accessibilityIdentifier("fixture-open-search-grid")
            }

            Section("Gesture Summary") {
                Text("Tap count: \(tapCount)")
                    .accessibilityIdentifier("fixture-tap-count")
                Text("Double tap count: \(doubleTapCount)")
                    .accessibilityIdentifier("fixture-double-tap-count")
                Text("Long press: \(longPressState)")
                    .accessibilityIdentifier("fixture-long-press-status")
            }
        }
    }
}

private struct FixtureDetailsView: View {
    var body: some View {
        List(0 ..< 30, id: \.self) { index in
            Text("Fixture row \(index)")
                .accessibilityIdentifier("fixture-detail-row-\(index)")
        }
        .overlay(alignment: .bottom) {
            Text("Details tail marker")
                .font(.footnote.bold())
                .padding(.vertical, 8)
                .padding(.horizontal, 12)
                .background(.regularMaterial, in: Capsule())
                .accessibilityIdentifier("fixture-details-tail")
                .padding()
        }
        .navigationTitle("Details")
    }
}

private struct FixtureTextInputView: View {
    @Binding var textValue: String
    @State private var switchOn = false

    var body: some View {
        Form {
            Section("Input") {
                TextField("Fixture Input", text: $textValue)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("fixture-text-input")

                Text(textValue)
                    .accessibilityIdentifier("fixture-text-value")
            }

            // A Form Toggle's switch element spans the whole row; tapping its centre lands on the
            // label, so this checks that a tap reaches the control.
            Section("Switch") {
                Toggle("Fixture Switch", isOn: $switchOn)
                    .accessibilityIdentifier("fixture-switch")

                Text(switchOn ? "Switch on" : "Switch off")
                    .accessibilityIdentifier("fixture-switch-state")
            }
        }
        .navigationTitle("Text Input")
    }
}

private struct FixtureGestureView: View {
    @Binding var tapCount: Int
    @Binding var doubleTapCount: Int
    @Binding var longPressState: String

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Text("Gesture Pad")
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 220)
                    .background(Color.orange.gradient, in: RoundedRectangle(cornerRadius: 24))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        tapCount += 1
                    }
                    .onTapGesture(count: 2) {
                        doubleTapCount += 1
                    }
                    .onLongPressGesture {
                        longPressState = "completed"
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Gesture Pad")
                    .accessibilityIdentifier("fixture-gesture-pad")

                FixtureDragDropRow()
                FixturePinchTarget()

                Text("Scroll target")
                    .font(.headline)
                    .accessibilityIdentifier("fixture-gesture-scroll-target")

                ForEach(0 ..< 10, id: \.self) { index in
                    Text("Gesture item \(index)")
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityIdentifier("fixture-gesture-item-\(index)")
                }
            }
            .padding()
        }
        .navigationTitle("Gesture Lab")
    }
}

/// A system drag-and-drop source and drop zone: the card lifts only after a long press, so a swipe
/// across it never counts as a drop.
private struct FixtureDragDropRow: View {
    @State private var dropState = "empty"

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 16) {
                Text("Drag Card")
                    .frame(maxWidth: .infinity)
                    .frame(height: 100)
                    .background(Color.purple.opacity(0.2), in: RoundedRectangle(cornerRadius: 16))
                    .draggable("fixture-card")
                    .accessibilityIdentifier("fixture-drag-source")
                Text(dropState == "dropped" ? "Dropped" : "Drop Zone")
                    .frame(maxWidth: .infinity)
                    .frame(height: 100)
                    .background(Color.green.opacity(0.2), in: RoundedRectangle(cornerRadius: 16))
                    .dropDestination(for: String.self) { items, _ in
                        guard items.contains("fixture-card") else { return false }
                        dropState = "dropped"
                        return true
                    }
                    .accessibilityIdentifier("fixture-drop-zone")
            }
            Text("Drop state: \(dropState)")
                .accessibilityIdentifier("fixture-drop-state")
        }
    }
}

/// Reports the direction of the last completed pinch, so a test can tell zoom in from zoom out.
private struct FixturePinchTarget: View {
    @State private var lastPinch = "none"

    var body: some View {
        VStack(spacing: 8) {
            Text("Pinch Target")
                .frame(maxWidth: .infinity)
                .frame(height: 180)
                .background(Color.teal.opacity(0.2), in: RoundedRectangle(cornerRadius: 16))
                .contentShape(Rectangle())
                .gesture(
                    MagnifyGesture().onEnded { value in
                        lastPinch = value.magnification > 1 ? "in" : "out"
                    }
                )
                .accessibilityIdentifier("fixture-pinch-target")
            Text("Last pinch: \(lastPinch)")
                .accessibilityIdentifier("fixture-pinch-state")
        }
    }
}

private struct FixturePermissionsView: View {
    var body: some View {
        VStack(spacing: 12) {
            Text("Permissions Screen")
                .font(.title2.bold())
                .accessibilityIdentifier("fixture-permissions-screen")
            Text("Use host commands to grant camera, notifications, or location.")
                .multilineTextAlignment(.center)
        }
        .padding()
        .navigationTitle("Permissions")
    }
}

private struct FixtureAppearanceView: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 12) {
            Text("Appearance Screen")
                .font(.title2.bold())
                .accessibilityIdentifier("fixture-appearance-screen")
            Text(colorScheme == .dark ? "dark" : "light")
                .accessibilityIdentifier("fixture-appearance-value")
        }
        .padding()
        .navigationTitle("Appearance")
    }
}

private struct FixtureDeepLinkView: View {
    @Binding var deepLinkValue: String

    var body: some View {
        VStack(spacing: 12) {
            Text("Deep Link Screen")
                .font(.title2.bold())
                .accessibilityIdentifier("fixture-deeplink-screen")
            Text(deepLinkValue)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("fixture-deeplink-value")
        }
        .padding()
        .navigationTitle("Deep Link")
    }
}

/// A screen whose primary control carries neither an accessibility label nor an identifier, the
/// way a third-party paywall's close button does.
///
/// Deliberately hostile to every selector-based tool: no `find_elements id=`, `tap_element`, or
/// `assert_visible` can name this button. It exists so the contract tests can prove that an
/// unfiltered query still reports it by frame, that tapping that frame works, and that the
/// accessibility audit reports it as unlabeled rather than declaring the screen clean.
private struct FixtureUnlabeledView: View {
    @Binding var dismissCount: Int

    var body: some View {
        VStack(spacing: 12) {
            Text("Unlabeled Screen")
                .font(.title2.bold())
                .accessibilityIdentifier("fixture-unlabeled-screen")

            Text("Dismissed: \(dismissCount)")
                .accessibilityIdentifier("fixture-unlabeled-dismiss-count")

            Button {
                dismissCount += 1
            } label: {
                // Not Image(systemName:): SF Symbols carry a built-in accessibility label
                // ("xmark" -> "Close") that survived every attempt to override it —
                // .accessibilityHidden(true) on the image, .accessibilityLabel("") and
                // .accessibilityElement(children: .ignore) on the button, alone and combined.
                // Confirmed empirically against a live companion: the button kept reporting
                // id="xmark", label="Close" regardless, which defeated the entire fixture. A
                // plain shape has no such default, so it starts genuinely unlabeled.
                Circle()
                    .fill(Color.secondary)
                    .frame(width: 44, height: 44)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("")
            .accessibilityIdentifier("")
        }
        .padding()
        .navigationTitle("Unlabeled")
    }
}

private struct FixtureConfirmationView: View {
    var body: some View {
        VStack(spacing: 12) {
            Text("Confirmation Screen")
                .font(.title2.bold())
                .accessibilityIdentifier("fixture-confirmation-screen")
            Text("The fixture app reached its confirmation state.")
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("fixture-confirmation-message")
        }
        .padding()
        .navigationTitle("Confirmation")
    }
}
