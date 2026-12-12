import SwiftUI

/// Bulk entry, step one: paste WhatsApp messages or typed notes. Reading them
/// into jobs, collections and expenses for review is the next piece to build.
struct PasteNotesView: View {
    @State private var notes = ""
    @FocusState private var typing: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(t("v2.pasteHint")).font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                ZStack(alignment: .topLeading) {
                    TextEditor(text: $notes)
                        .focused($typing)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 220)
                        .accessibilityLabel(t("v2.pasteTitle"))
                    if notes.isEmpty {
                        Text(t("v2.pastePlaceholder")).foregroundStyle(.tertiary)
                            .padding(.top, 8).padding(.leading, 5).allowsHitTesting(false)
                    }
                }
                .padding(12)
                .panel(radius: 26)

                HStack {
                    PasteButton(payloadType: String.self) { strings in
                        let text = strings.joined(separator: "\n")
                        Task { @MainActor in notes = notes.isEmpty ? text : notes + "\n" + text }
                    }
                    .labelStyle(.titleAndIcon)
                    Spacer()
                    if !notes.isEmpty {
                        Button(t("x.clearAll")) { withAnimation(.smooth) { notes = "" } }.buttonStyle(.glass)
                    }
                }

                Button {} label: {
                    Text(t("v2.readNotes")).font(.headline).frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent).controlSize(.large)
                .disabled(true)

                Text(t("v2.pasteSoon")).font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .backdrop()
        .navigationTitle(t("v2.pasteTitle"))
        .toolbar { ShellToolbar() }
    }
}
