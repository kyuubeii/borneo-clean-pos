import SwiftUI

/**
 Bulk entry: paste WhatsApp messages or typed notes, have them read into
 entries (`bulk.read`, which saves nothing), review every one, then save the
 ones left ticked (`bulk.apply`).
 */
struct PasteNotesView: View {
    enum Phase { case write, reading, review }
    @State private var notes = ""
    @State private var phase = Phase.write
    @State private var entries: [BulkEntry] = []
    @State private var lines = 0
    @State private var error: String?
    @State private var saving = false
    @State private var reading: Task<Void, Never>?
    @State private var editing: BulkEntry?
    @FocusState private var typing: Bool

    private var ready: [BulkEntry] { entries.filter { $0.ready } }
    private var chosen: [BulkEntry] { ready.filter { $0.on } }
    private var asking: [BulkEntry] { entries.filter { $0.needsAnswer } }
    private var skipped: [BulkEntry] { entries.filter { $0.problem != nil } }

    private var title: String {
        switch phase {
        case .write: return t("v2.pasteTitle")
        case .reading: return t("v2.reading")
        case .review:
            let n = ready.count + asking.count
            return n == 1 ? t("v2.review1") : t("v2.reviewN", "\(n)")
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                switch phase {
                case .write: write
                case .reading: ReadingNotes(notes: notes) { cancelReading() }
                case .review: review
                }
            }
            .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .backdrop(lively: phase == .reading)
        .navigationTitle(title)
        .toolbar {
            // The keyboard covers the Read button, so this is the way out of typing.
            if phase == .write && typing {
                ToolbarItem(placement: .topBarLeading) {
                    Button(t("x.done")) { typing = false }.fontWeight(.semibold)
                }
            }
            if phase == .review {
                ToolbarItem(placement: .topBarLeading) {
                    Button(t("v2.editNotes")) { withAnimation(.smooth) { phase = .write } }.disabled(saving)
                }
            }
            ShellToolbar()
        }
        .safeAreaInset(edge: .bottom) { if phase == .review { saveBar } }
        .sheet(item: $editing) { e in
            BulkEditSheet(entry: e) { changed in
                if let n = entries.firstIndex(where: { $0.id == changed.id }) { withAnimation(.smooth) { entries[n] = changed } }
            }
        }
    }

    // MARK: Write

    @ViewBuilder private var write: some View {
        Text(t("v2.pasteHint")).font(.subheadline).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

        ZStack(alignment: .topLeading) {
            TextEditor(text: $notes)
                .focused($typing)
                .autocorrectionDisabled()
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
                Button(t("x.clearAll")) { withAnimation(.smooth) { notes = ""; error = nil } }.buttonStyle(.glass)
            }
        }

        if let error {
            Text(humanError(error)).font(.subheadline).foregroundStyle(Color(hex: 0x9F1239))
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(hex: 0xFFF1F2), in: .rect(cornerRadius: 16))
        }

        Button { read() } label: {
            Text(t("v2.readNotes")).font(.headline).frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassProminent).controlSize(.large)
        .disabled(notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        Text(t("v2.nothingSaved")).font(.footnote).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .center)
    }

    private func read() {
        typing = false
        error = nil
        withAnimation(.smooth) { phase = .reading }
        reading = Task {
            do {
                let r = try await API.shared.call("bulk.read", ["text": .string(notes), "lang": .string(AppState.shared.locale == .zh ? "zh" : "en")])
                guard !Task.isCancelled else { return }
                entries = r["items"].array.map(BulkEntry.init)
                lines = r["lines"].i
                if entries.isEmpty { error = t("v2.nothingFound"); withAnimation(.smooth) { phase = .write } }
                else {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    withAnimation(.smooth) { phase = .review }
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
                withAnimation(.smooth) { phase = .write }
            }
        }
    }

    private func cancelReading() {
        reading?.cancel()
        withAnimation(.smooth) { phase = .write }
    }

    // MARK: Review

    @ViewBuilder private var review: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(t("v2.fromNotes", "\(lines)")).font(.subheadline).foregroundStyle(.secondary)
            FlowLayout(spacing: 6) {
                ForEach(BulkEntry.kinds, id: \.self) { k in
                    let n = ready.filter { $0.kind == k }.count
                    if n > 0 { chip("\(t(BulkEntry.title(k))) \(n)", tint: nil) }
                }
                if !asking.isEmpty { chip("\(t("v2.needsAnswer")) \(asking.count)", tint: Color(hex: 0xFFE9C7)) }
            }
        }

        ForEach(BulkEntry.kinds, id: \.self) { k in
            let group = ready.filter { $0.kind == k }
            if !group.isEmpty {
                section(t(BulkEntry.title(k)), icon: BulkEntry.icon(k)) {
                    ForEach(Array(group.enumerated()), id: \.element.id) { n, e in
                        if n > 0 { Divider() }
                        entryRow(e)
                    }
                }
            }
        }

        if !asking.isEmpty {
            section(t("v2.needsAnswer"), icon: "questionmark.circle.fill") {
                ForEach(Array(asking.enumerated()), id: \.element.id) { n, e in
                    if n > 0 { Divider() }
                    question(e)
                }
            }
        }

        if !skipped.isEmpty {
            section(t("v2.notEntered"), icon: "minus.circle") {
                ForEach(Array(skipped.enumerated()), id: \.element.id) { n, e in
                    if n > 0 { Divider() }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("“\(e.line)”").font(.subheadline.weight(.semibold))
                        Text(e.problem ?? "").font(.footnote).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 10)
                }
            }
        }

        if !ready.isEmpty {
            Text(t("v2.leaveOutHint")).font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private func chip(_ text: String, tint: Color?) -> some View {
        Text(text).font(.caption.weight(.semibold))
            .foregroundStyle(tint == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(Color(hex: 0x7A4300)))
            .padding(.horizontal, 11).frame(height: 28)
            .background(tint ?? Color(.tertiarySystemFill), in: .capsule)
    }

    private func section<C: View>(_ title: String, icon: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Label(title, systemImage: icon).font(.footnote.weight(.bold)).foregroundStyle(.secondary)
                .padding(.bottom, 2)
            content()
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 6)
        .panel(radius: 24)
    }

    private func entryRow(_ e: BulkEntry) -> some View {
        HStack(alignment: .top, spacing: 4) {
            Button {
                guard let n = entries.firstIndex(where: { $0.id == e.id }) else { return }
                withAnimation(.snappy) { entries[n].on.toggle() }
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: e.on ? "checkmark.circle.fill" : "circle")
                        .font(.title3).foregroundStyle(e.on ? AnyShapeStyle(Brand.b600) : AnyShapeStyle(.tertiary))
                        .contentTransition(.symbolEffect(.replace))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(e.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
                        Text(e.subtitle).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                        if e.duplicate {
                            Text(t("v2.dupTag")).font(.caption.weight(.bold)).foregroundStyle(Color(hex: 0x7A4300))
                                .padding(.horizontal, 9).padding(.vertical, 3).background(Color(hex: 0xFFE9C7), in: .capsule)
                        }
                        if e.edited {
                            Text(t("v2.edited")).font(.caption.weight(.semibold)).foregroundStyle(Color.adaptive(light: Brand.b700, dark: Brand.b500))
                        } else {
                            ForEach(e.warnings, id: \.self) { w in
                                Text(w).font(.caption).foregroundStyle(Brand.warn).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        if let f = e.failed {
                            Text(humanError(f)).font(.caption.weight(.semibold)).foregroundStyle(Color.adaptive(light: Color(hex: 0x9F1239), dark: Color(hex: 0xFF8A80)))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 4)
                    if let a = e.amountCents {
                        Text(HomeMoney.rm(a)).font(.subheadline.weight(.bold)).monospacedDigit().foregroundStyle(.primary)
                    }
                }
                .opacity(e.on ? 1 : 0.5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.row)
            .accessibilityAddTraits(e.on ? .isSelected : [])
            if e.kind != "jobDone" {
                Button { editing = e } label: {
                    Image(systemName: "pencil").font(.footnote.weight(.semibold)).foregroundStyle(Brand.b600)
                        .frame(width: 32, height: 32).background(Brand.b600.opacity(0.1), in: .circle)
                }
                .buttonStyle(.row)
                .accessibilityLabel(t("v2.editEntry"))
            }
        }
        .padding(.vertical, 10)
        .disabled(saving)
    }

    private func question(_ e: BulkEntry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("“\(e.line)”").font(.subheadline.weight(.semibold))
                Spacer(minLength: 4)
                if let a = e.amountCents { Text(HomeMoney.rm(a)).font(.subheadline.weight(.bold)).monospacedDigit() }
            }
            Text(e.json["question"].nonEmpty ?? "").font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            FlowLayout(spacing: 8) {
                ForEach(e.json["options"].array.rows(key: "jobId")) { o in
                    Button(o["label"].str) { answer(e, option: o.json) }
                        .buttonStyle(.glass)
                }
                Button(t("v2.skip")) { withAnimation(.smooth) { entries.removeAll { $0.id == e.id } } }
                    .buttonStyle(.borderless).padding(.horizontal, 6).frame(minHeight: 34)
            }
            .font(.footnote.weight(.semibold))
        }
        .padding(.vertical, 10)
        .disabled(saving)
    }

    private func answer(_ e: BulkEntry, option: JSON) {
        guard let n = entries.firstIndex(where: { $0.id == e.id }) else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(.smooth) { entries[n].jobId = option["jobId"].str; entries[n].picked = option }
    }

    private var saveBar: some View {
        VStack(spacing: 8) {
            Text(t("v2.nothingSaved")).font(.caption).foregroundStyle(.secondary)
            Button { Task { await save() } } label: {
                Text(saving ? t("common.saving") : chosen.count == 1 ? t("v2.save1") : t("v2.saveN", "\(chosen.count)"))
                    .font(.headline).frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent).controlSize(.large)
            .disabled(saving || chosen.isEmpty)
        }
        .padding(12)
        .glass(radius: 32)
        .padding(.horizontal, 12).padding(.bottom, 8)
    }

    private func save() async {
        saving = true
        let sent = chosen
        do {
            let r = try await API.shared.call("bulk.apply", ["items": .array(sent.map { $0.payload })])
            var saved: Set<String> = []
            for res in r["results"].array {
                guard let n = res["index"].int, sent.indices.contains(n) else { continue }
                if res["ok"].bool == true { saved.insert(sent[n].id) }
                else if let at = entries.firstIndex(where: { $0.id == sent[n].id }) { entries[at].failed = res["error"].str }
            }
            let failed = sent.count - saved.count
            withAnimation(.smooth) { entries.removeAll { saved.contains($0.id) } }
            if !saved.isEmpty {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                toast(saved.count == 1 ? t("v2.saved1") : t("v2.savedN", "\(saved.count)"))
            }
            if failed > 0 { toast(t("v2.failedN", "\(failed)"), error: true) }
            // Nothing left to decide: back to an empty page for the next batch.
            if failed == 0 && asking.isEmpty && ready.isEmpty {
                notes = ""
                withAnimation(.smooth) { entries = []; phase = .write }
            }
        } catch {
            toast(humanError(error.localizedDescription), error: true)
        }
        saving = false
    }
}

/// One proposed entry from `bulk.read`, with what the person has decided about it.
@MainActor struct BulkEntry: Identifiable {
    static let kinds = ["collected", "spent", "labour", "jobDone"]
    static func title(_ kind: String) -> String {
        switch kind { case "collected": "v2.grpCollected"; case "spent": "v2.grpSpent"; case "labour": "v2.grpLabour"; default: "v2.grpDone" }
    }
    static func icon(_ kind: String) -> String {
        switch kind { case "collected": "arrow.down.circle.fill"; case "spent": "arrow.up.circle.fill"; case "labour": "person.2.fill"; default: "checkmark.seal.fill" }
    }

    let json: JSON
    var jobId: String?
    /// The job chosen from the options.
    var picked: JSON?
    var on: Bool
    var failed: String?
    /// Changed by the person on the review screen; these win over what was read.
    var amountEdit: Int?
    var dateEdit: String?
    var methodEdit: String?
    /// The person took the date off; the job's date is used.
    var dateRemoved = false
    var edited: Bool { amountEdit != nil || dateEdit != nil || methodEdit != nil || dateRemoved }

    init(_ json: JSON) {
        self.json = json
        jobId = json["jobId"].nonEmpty
        // A likely duplicate starts left out; entering it twice is the worse mistake.
        on = json["duplicate"].bool != true
    }

    nonisolated var id: String { json["key"].str }
    var kind: String { json["kind"].str }
    var line: String { json["line"].str }
    var amountCents: Int? { amountEdit ?? json["amountCents"].int }
    /// The day the money moved, YYYY-MM-DD, when the note or the person gave one.
    var date: String? { dateRemoved ? nil : dateEdit ?? json["date"].nonEmpty }
    var method: String { methodEdit ?? json["method"].nonEmpty ?? "CASH" }
    var duplicate: Bool { json["duplicate"].bool == true }
    var warnings: [String] { json["warnings"].array.map(\.str) }
    var problem: String? { json["problem"].nonEmpty }
    var needsAnswer: Bool { problem == nil && kind != "spent" && jobId == nil }
    var ready: Bool { problem == nil && !needsAnswer }

    private func day(_ ymd: String?) -> String? {
        ymd.flatMap(Fmt.localDate).map { HomeDates.dayMonthShort($0) }
    }
    private var customer: String { json["job"]["customer"].nonEmpty ?? picked?["customer"].str ?? "" }
    private var jobDate: String? { json["job"]["date"].nonEmpty ?? picked?["date"].nonEmpty }

    var title: String {
        switch kind {
        case "spent":
            let v = json["vendor"].nonEmpty ?? json["category"].str
            return v.prefix(1).uppercased() + v.dropFirst()
        case "labour": return json["staffName"].str
        default: return customer
        }
    }

    var subtitle: String {
        var parts: [String] = []
        switch kind {
        case "collected":
            if let d = day(date) { parts.append(d) }
            else if let d = day(jobDate) { parts.append(t("v2.jobOn", d)) }
            let how = t("v2.method.\(method)")
            parts.append(json["staffName"].nonEmpty.map { t("v2.toStaff", how, $0) } ?? t("v2.cashToYou", how))
        case "spent":
            if let d = day(date) { parts.append(d) }
            if json["vendor"].nonEmpty != nil, let c = json["category"].nonEmpty { parts.append(c) }
            if let s = json["staffName"].nonEmpty { parts.append(t("v2.paidBy", s)) }
        case "labour":
            parts.append(t("v2.labourFor", customer))
            if let d = day(jobDate) { parts.append(d) }
        default:
            if let d = day(jobDate) { parts.append(d) }
            parts.append(t("v2.markDoneSub"))
        }
        return parts.joined(separator: " · ")
    }

    /// What `bulk.apply` takes for this entry.
    var payload: JSON {
        var o: JSON = ["kind": .string(kind), "line": .string(line)]
        o.set("jobId", jobId.map { .string($0) })
        o.set("amountCents", amountCents.map { JSON($0) })
        o.set("date", date.map { .string($0) })
        o.set("staffId", json["staffId"].nonEmpty.map { .string($0) })
        if kind == "collected" { o.set("method", .string(method)) }
        if kind == "spent" {
            o.set("category", json["category"].nonEmpty.map { .string($0) })
            o.set("vendor", json["vendor"].nonEmpty.map { .string($0) })
        }
        return o
    }
}

/// Shown while the notes are with the model: the lines themselves, lit one after another.
private struct ReadingNotes: View {
    let notes: String
    var cancel: () -> Void
    @Environment(\.accessibilityReduceMotion) private var still

    private var lines: [String] {
        notes.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    var body: some View {
        let shown = Array(lines.prefix(9))
        VStack(spacing: 18) {
            Image(systemName: "sparkles").font(.system(size: 40, weight: .semibold)).foregroundStyle(Brand.b600)
                .symbolEffect(.variableColor.iterative, options: .repeating, isActive: !still)
                .frame(width: 76, height: 76)
                .glassEffect(.regular, in: .circle)
                .padding(.top, 6)

            TimelineView(.periodic(from: .now, by: 0.55)) { ctx in
                let lit = still || shown.isEmpty ? -1 : Int(ctx.date.timeIntervalSinceReferenceDate / 0.55) % shown.count
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.offset) { n, line in
                        if n > 0 { Divider() }
                        HStack(spacing: 10) {
                            Circle().fill(n == lit ? Brand.b600 : Color(.tertiaryLabel)).frame(width: 7, height: 7)
                            Text(line).font(.subheadline).lineLimit(1)
                                .foregroundStyle(n == lit || still ? .primary : .secondary)
                        }
                        .padding(.vertical, 11)
                        .animation(.easeInOut(duration: 0.4), value: lit)
                    }
                    if lines.count > shown.count {
                        Divider()
                        Text("+\(lines.count - shown.count)").font(.footnote).foregroundStyle(.secondary).padding(.vertical, 10)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16).padding(.vertical, 4)
            .panel(radius: 24)

            HStack(spacing: 8) {
                ProgressView()
                Text(lines.count == 1 ? t("v2.reading1") : t("v2.readingN", "\(lines.count)")).font(.subheadline).foregroundStyle(.secondary)
            }
            Button(t("common.cancel"), action: cancel).buttonStyle(.glass)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Correct an entry before it is saved: the amount, the day, and how a payment was made.
struct BulkEditSheet: View {
    let entry: BulkEntry
    var onSave: (BulkEntry) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var amount = ""
    @State private var day = Date()
    @State private var hasDay = false
    @State private var method = "CASH"

    private var cents: Int { Fmt.toCents(amount) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("“\(entry.line)”").font(.subheadline).foregroundStyle(.secondary)
                }
                Section(t("v2.amount")) {
                    TextField("0", text: $amount).keyboardType(.decimalPad).font(.title3.weight(.semibold)).monospacedDigit()
                }
                if entry.kind != "labour" {
                    Section {
                        if entry.kind == "collected" { Toggle(t("v2.date"), isOn: $hasDay.animation()) }
                        if hasDay || entry.kind == "spent" {
                            DatePicker(t("v2.date"), selection: $day, in: ...Date(), displayedComponents: .date)
                        }
                    } footer: { if entry.kind == "collected" && !hasDay { Text(t("v2.jobDate")) } }
                }
                if entry.kind == "collected" {
                    Section(t("v2.howPaid")) {
                        Picker(t("v2.howPaid"), selection: $method) {
                            ForEach(["CASH", "BANK", "EWALLET", "CARD", "CHEQUE"], id: \.self) { m in
                                Text(t("v2.method.\(m)").prefix(1).uppercased() + t("v2.method.\(m)").dropFirst()).tag(m)
                            }
                        }
                        .pickerStyle(.inline).labelsHidden()
                    }
                }
            }
            .navigationTitle(t("v2.editEntry"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(t("common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(t("x.done")) { save() }.fontWeight(.semibold).disabled(cents <= 0)
                }
            }
            .onAppear {
                amount = entry.amountCents.map { Fmt.plain($0) } ?? ""
                if let d = entry.date.flatMap(Fmt.localDate) { day = d; hasDay = true }
                method = entry.method
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() {
        var e = entry
        if cents != entry.json["amountCents"].int { e.amountEdit = cents } else { e.amountEdit = nil }
        if entry.kind != "labour" {
            let ymd = hasDay || entry.kind == "spent" ? Fmt.isoDate(day) : nil
            e.dateEdit = ymd != entry.json["date"].nonEmpty ? ymd : nil
            // Taking the date off a payment falls back to the job's date on the server.
            if entry.kind == "collected" && !hasDay { e.dateEdit = nil; e.dateRemoved = entry.json["date"].nonEmpty != nil }
            else { e.dateRemoved = false }
        }
        if entry.kind == "collected" { e.methodEdit = method != (entry.json["method"].nonEmpty ?? "CASH") ? method : nil }
        e.failed = nil
        e.on = true
        onSave(e)
        dismiss()
    }
}
