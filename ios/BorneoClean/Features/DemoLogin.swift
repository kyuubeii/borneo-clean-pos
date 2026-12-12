import SwiftUI

/// The App Review account works on sample data (the server's demo copy), never
/// the real books. This shows what it did there and puts fresh sample data back.
struct DemoLoginView: View {
    @State private var data: JSON?
    @State private var error: String?
    @State private var confirming = false
    @State private var busy = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                LoadErrorView(error: error) { Task { await load() } }
                if let d = data {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(d["enabled"].truthy ? t("demo.about", d["emails"].array.map(\.str).joined(separator: ", ")) : t("demo.off"),
                              systemImage: d["enabled"].truthy ? "checkmark.shield.fill" : "shield.slash")
                            .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                        if let at = d["lastResetAt"].date {
                            Text(t("demo.lastReset", Fmt.shortStamp(at))).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16).panel(radius: 24)

                    if d["enabled"].truthy {
                        section(t("demo.signIns")) {
                            if d["signIns"].array.isEmpty { Text("—").foregroundStyle(.secondary) }
                            ForEach(d["signIns"].array.prefix(8).map { $0 }.rows()) { s in
                                Text(s["createdAt"].date.map(Fmt.shortStamp) ?? "").font(.subheadline).padding(.vertical, 3)
                            }
                        }
                        section(t("demo.changes")) {
                            if d["changes"].array.isEmpty { Text(t("demo.noChanges")).font(.subheadline).foregroundStyle(.secondary) }
                            ForEach(d["changes"].array.prefix(40).map { $0 }.rows()) { c in
                                HStack(spacing: 8) {
                                    Circle().fill(c["ok"].truthy ? Color.green : Color.red).frame(width: 6, height: 6)
                                    Text(c["action"].str).font(.system(.footnote, design: .monospaced))
                                    Spacer()
                                    Text(c["createdAt"].date.map(Fmt.shortStamp) ?? "").font(.caption).foregroundStyle(.secondary)
                                }
                                .padding(.vertical, 3)
                            }
                        }
                        Button { confirming = true } label: {
                            Text(busy ? t("demo.resetting") : t("demo.reset")).font(.headline).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassProminent).controlSize(.large).disabled(busy)
                    }
                } else if error == nil { LoadingRow() }
            }
            .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 24)
        }
        .navigationTitle(t("demo.title"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .confirmationDialog(t("demo.resetConfirm"), isPresented: $confirming, titleVisibility: .visible) {
            Button(t("demo.reset"), role: .destructive) { Task { await reset() } }
        }
    }

    private func section<C: View>(_ title: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.footnote.weight(.bold)).foregroundStyle(.secondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16).panel(radius: 24)
    }

    private func load() async {
        do { data = try await API.shared.call("demo.status"); error = nil }
        catch is CancellationError {}
        catch { self.error = error.localizedDescription }
    }

    private func reset() async {
        busy = true
        do {
            try await API.shared.call("demo.reset")
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            toast(t("demo.resetDone"))
            await load()
        } catch { toast(humanError(error.localizedDescription), error: true) }
        busy = false
    }
}
