import SwiftUI

/// A short first-time guide for someone new on the till: four steps, shown once on this device and any time from
/// the till's menu. Training mode is offered at the end, so they can practise without recording anything.
struct CashierGuide: View {
    static let seenKey = "till.guideSeen"
    let practise: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0

    private struct Step: Identifiable {
        let id: Int
        let icon: String
        let title: LocalizedStringKey
        let text: LocalizedStringKey
    }

    private let steps: [Step] = [
        Step(id: 0, icon: "hand.tap", title: "Ring it up",
             text: "Tap an item, search for it, or scan its barcode. Tap a line in the basket to change how many or take money off."),
        Step(id: 1, icon: "creditcard", title: "Take payment",
             text: "Tap Pay, then cash, card or both. For cash, type what they gave you and the till shows the change."),
        Step(id: 2, icon: "person.badge.key", title: "Ask a manager when it says so",
             text: "Refunds, discounts, opening the drawer and other money changes need a manager's PIN. That keeps everyone safe."),
        Step(id: 3, icon: "lock.rectangle.stack", title: "End of the day",
             text: "Open the menu and choose End of day. Count the cash in the drawer and type it in; the till shows any difference.")
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                TabView(selection: $page) {
                    ForEach(steps) { step in
                        VStack(spacing: 16) {
                            Image(systemName: step.icon)
                                .font(.system(size: 52))
                                .foregroundStyle(Color.accentColor)
                                .accessibilityHidden(true)
                            Text(step.title)
                                .font(.title2.weight(.bold))
                                .multilineTextAlignment(.center)
                            Text(step.text)
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 28)
                        .tag(step.id)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .always))
                .indexViewStyle(.page(backgroundDisplayMode: .always))

                if page == steps.count - 1 {
                    VStack(spacing: 10) {
                        Button {
                            done()
                            practise()
                        } label: {
                            Text("Practise in training mode").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        Button("Start selling") { done() }
                    }
                    .padding(.horizontal)
                } else {
                    Button {
                        withAnimation { page += 1 }
                    } label: {
                        Text("Next").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .padding(.horizontal)
                }
            }
            .padding(.vertical)
            .navigationTitle("How the till works")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Skip") { done() } }
            }
        }
    }

    private func done() {
        UserDefaults.standard.set(true, forKey: Self.seenKey)
        dismiss()
    }
}
