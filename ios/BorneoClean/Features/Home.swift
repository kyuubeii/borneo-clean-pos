import SwiftUI

/// The 2.0 home: this month's money first, then today and this week's jobs.
struct HomeView: View {
    @State private var app = AppState.shared
    @State private var brief: JSON?
    @State private var summary: JSON?
    @State private var previous: JSON?
    @State private var week: [JSON] = []
    @State private var past: [JSON] = []
    @State private var trend: [JSON] = []
    @State private var error: String?
    @State private var loaded = false
    @State private var newBooking = false
    @State private var catchUp = false
    /// The month the money card covers. Jobs below are always about now.
    @State private var month = Fmt.startOfMonth(Date())

    private var isThisMonth: Bool { Fmt.sameDay(month, Fmt.startOfMonth(Date())) }
    private var live: [JSON] { week.filter { $0["status"].str != "CANCELLED" } }
    private var today: [JSON] { live.filter { $0["scheduledAt"].date.map { Fmt.sameDay($0, Date()) } ?? false } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                LoadErrorView(error: error) { Task { await load() } }
                moneyCard
                if !past.isEmpty { catchUpBanner }
                attention
                weekStrip
                todayCard
                VStack(alignment: .leading, spacing: 10) {
                    Text(isThisMonth ? t("dash.revenueMonth") : "\(t("dash.revenue")) · \(Fmt.monthYear(month))")
                        .font(.subheadline.weight(.bold))
                    BarChart(data: trend, height: 110, showPeak: false)
                }
                .padding(16)
                .panel()
            }
            .padding(.horizontal, 18).padding(.top, 4).padding(.bottom, 24)
        }
        .backdrop()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { newBooking = true } label: { Label(t("nav.bookings"), systemImage: "plus") }
            }
            ShellToolbar()
        }
        .sheet(isPresented: $newBooking) { BookingFormView(onDone: { Task { await load() } }) }
        .sheet(isPresented: $catchUp) { CatchUpSheet(jobs: past) { Task { await load() } } }
        .loads(load)
        .onChange(of: month) { Task { await load() } }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                Text(isThisMonth ? HomeDates.long(Date()) : HomeDates.year(month))
                    .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                Text(HomeDates.month(month)).font(.system(size: 34, weight: .bold)).tracking(-0.6)
                    .contentTransition(.opacity)
            }
            Spacer()
            if !isThisMonth {
                Button(t("dash.thisMonth")) { withAnimation(.smooth) { month = Fmt.startOfMonth(Date()) } }
                    .font(.footnote.weight(.semibold)).buttonStyle(.glass)
            }
            HStack(spacing: 0) {
                Button { withAnimation(.smooth) { month = Fmt.addMonths(month, -1) } } label: {
                    Image(systemName: "chevron.left").frame(width: 44, height: 44)
                }
                .accessibilityLabel(t("x.previousMonth"))
                Button { withAnimation(.smooth) { month = Fmt.addMonths(month, 1) } } label: {
                    Image(systemName: "chevron.right").frame(width: 44, height: 44)
                }
                .accessibilityLabel(t("x.nextMonth"))
            }
            .font(.body.weight(.semibold)).foregroundStyle(.primary)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
    }

    // MARK: Money

    private var moneyCard: some View {
        let sales = summary?["salesCents"].i ?? 0
        let collected = summary?["revenueCollectedCents"].i ?? 0
        let spent = summary?["totalCostCents"].i ?? 0
        let toCollect = max(0, sales - collected)
        let fraction = sales > 0 ? min(1, Double(collected) / Double(sales)) : 0
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(isThisMonth ? t("dash.salesMonth") : t("dash.sales"))
                        .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    Text(summary == nil ? "—" : HomeMoney.rm(sales))
                        .font(.system(size: 38, weight: .bold)).tracking(-1).monospacedDigit()
                        .minimumScaleFactor(0.6).lineLimit(1)
                        .contentTransition(.numericText(value: Double(sales)))
                    if let change { change }
                }
                Spacer(minLength: 8)
                ProgressRing(fraction: fraction, label: t("dash.collected"))
            }
            Divider()
            HStack(alignment: .top) {
                stat(t("v2.statCollected"), collected, Brand.good)
                stat(t("v2.statSpent"), spent, Brand.b600)
                stat(t("v2.statToCollect"), toCollect, Brand.warn)
            }
        }
        .padding(18)
        .panel()
        .animation(.smooth(duration: 0.5), value: sales)
    }

    /// How this month's sales compare with the month before.
    private var change: AnyView? {
        guard let s = summary, let p = previous else { return nil }
        let diff = s["salesCents"].i - p["salesCents"].i
        let name = HomeDates.month(Fmt.addMonths(month, -1))
        let (text, up): (String, Bool?) = diff == 0 ? (t("v2.sameAs", name), nil)
            : diff > 0 ? (t("v2.upOn", HomeMoney.rm(diff), name), true) : (t("v2.downOn", HomeMoney.rm(-diff), name), false)
        let fg = up == false ? Color(hex: 0x8F1D13) : Color(hex: 0x075E42)
        let bg = up == false ? Color(hex: 0xFDE3E0) : Color(hex: 0xDDF5EA)
        return AnyView(
            HStack(spacing: 4) {
                if let up { Image(systemName: up ? "chevron.up" : "chevron.down").font(.system(size: 10, weight: .bold)) }
                Text(text).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(fg).padding(.horizontal, 10).padding(.vertical, 4).background(bg, in: .capsule))
    }

    private func stat(_ label: String, _ cents: Int, _ colour: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Circle().fill(colour).frame(width: 8, height: 8)
                Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Text(summary == nil ? "—" : HomeMoney.rm(cents)).font(.callout.weight(.bold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7)
                .contentTransition(.numericText(value: Double(cents)))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Catch up and attention

    private var catchUpBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "clock").font(.system(size: 17, weight: .semibold)).foregroundStyle(Color(hex: 0x7A4300))
                .frame(width: 36, height: 36).background(Color(hex: 0xFFE9C7), in: .circle)
            VStack(alignment: .leading, spacing: 1) {
                Text(past.count == 1 ? t("v2.pastJob1") : t("v2.pastJobs", past.count >= 100 ? "100+" : "\(past.count)"))
                    .font(.subheadline.weight(.semibold))
                Text(t("v2.notMarkedDone")).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Button(t("v2.markDone")) { catchUp = true }
                .font(.subheadline.weight(.semibold)).buttonStyle(.glassProminent).controlSize(.large)
        }
        .padding(.leading, 14).padding(.trailing, 10).padding(.vertical, 10)
        .glass(radius: 24)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    @ViewBuilder private var attention: some View {
        let a = brief?["needsAttention"]
        let unassigned = a?["unassignedJobs"].array.count ?? 0
        let overdue = a?["overdueInvoices"].i ?? 0
        if unassigned > 0 || overdue > 0 {
            HStack(spacing: 8) {
                if unassigned > 0 {
                    Button("\(unassigned) \(t(unassigned == 1 ? "dash.unassigned" : "dash.unassigned_plural"))") { Router.shared.tab = .jobs }
                }
                if overdue > 0 {
                    Button("\(overdue) \(t("dash.overdueInvoices")) · \(Fmt.moneyUI(a?["overdueAmountCents"].i ?? 0))") { Router.shared.push(.invoices) }
                }
            }
            .font(.footnote.weight(.semibold)).buttonStyle(.glass).tint(Color.adaptive(light: Color(hex: 0xB45309), dark: Color(hex: 0xFDBA74)))
        }
    }

    // MARK: Week and today

    private var weekStrip: some View {
        let start = Fmt.startOfWeek(Date())
        return HStack(spacing: 0) {
            ForEach(0..<7, id: \.self) { i in
                let day = Fmt.addDays(start, i)
                let isToday = Fmt.sameDay(day, Date())
                let count = live.filter { $0["scheduledAt"].date.map { Fmt.sameDay($0, day) } ?? false }.count
                Button { Router.shared.tab = .jobs } label: {
                    VStack(spacing: 5) {
                        Text(dayShort(Fmt.cal.component(.weekday, from: day) - 1))
                            .font(.system(size: 11, weight: isToday ? .bold : .semibold))
                            .foregroundStyle(isToday ? AnyShapeStyle(Brand.b600) : AnyShapeStyle(.secondary))
                        Text("\(Fmt.cal.component(.day, from: day))")
                            .font(.system(size: 15, weight: isToday ? .bold : .semibold))
                            .foregroundStyle(isToday ? .white : .primary)
                            .frame(width: 34, height: 34)
                            .background(isToday ? Brand.b600 : .clear, in: .circle)
                        Text(loaded ? "\(count)" : " ")
                            .font(.system(size: 11, weight: isToday ? .bold : .regular)).monospacedDigit()
                            .foregroundStyle(isToday ? AnyShapeStyle(Brand.b600) : AnyShapeStyle(count == 0 ? .tertiary : .secondary))
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.row)
                .accessibilityLabel("\(HomeDates.long(day)), \(count == 1 ? t("v2.job1") : t("v2.jobsN", "\(count)"))")
            }
        }
        .padding(.vertical, 12).padding(.horizontal, 8)
        .panel(radius: 24)
    }

    private var todayCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(t("common.today")).font(.headline)
                Spacer()
                if loaded && !today.isEmpty {
                    Text("\(today.count == 1 ? t("v2.job1") : t("v2.jobsN", "\(today.count)")) · \(HomeMoney.rm(today.reduce(0) { $0 + $1["revenueCents"].i }))")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.bottom, 4)
            if !loaded { LoadingRow() }
            else if today.isEmpty { EmptyState(text: t("dash.noJobsToday"), icon: "sun.max") }
            else {
                ForEach(Array(today.rows().enumerated()), id: \.element.id) { n, j in
                    if n > 0 { Divider() }
                    jobRow(j)
                }
            }
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)
        .panel()
    }

    private func jobRow(_ j: Row) -> some View {
        HStack(spacing: 12) {
            NavigationLink(value: Route.job(j.id)) {
                HStack(spacing: 12) {
                    Text(j["scheduledAt"].date.map(Fmt.time) ?? "").font(.footnote.weight(.bold)).monospacedDigit()
                        .frame(width: 58, alignment: .leading)
                    InitialsBadge(name: j["customer"].str)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(j["customer"].str).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                        if let a = j["address"].nonEmpty {
                            Text(a).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.row)
            if let a = j["address"].nonEmpty {
                AddressMenu(address: a, mapUrl: j["mapUrl"].nonEmpty) { roundIcon("mappin.and.ellipse") }
                    .accessibilityLabel(a)
            }
            if let p = j["customerPhone"].nonEmpty {
                PhoneMenu(phone: p) { roundIcon("phone") }
                    .accessibilityLabel(t("v2.callOrMessage", j["customer"].str))
            }
        }
        .padding(.vertical, 10)
    }

    private func roundIcon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 16, weight: .semibold)).foregroundStyle(Brand.b600)
            .frame(width: 44, height: 44).background(Brand.b50, in: .circle)
    }

    // MARK: Loading

    func load() async {
        let from = Fmt.isoDate(Fmt.startOfMonth(month)), to = Fmt.isoDate(Fmt.endOfMonth(month))
        let before = Fmt.addMonths(month, -1)
        let weekStart = Fmt.startOfWeek(Date())
        let r = await API.shared.batch([
            ("reports.dailyBriefing", [:]),
            ("reports.summary", ["from": .string(from), "to": .string(to)]),
            ("reports.summary", ["from": .string(Fmt.isoDate(Fmt.startOfMonth(before))), "to": .string(Fmt.isoDate(Fmt.endOfMonth(before)))]),
            ("jobs.list", ["from": .string(Fmt.isoDate(weekStart)), "to": .string(Fmt.isoDate(Fmt.addDays(weekStart, 6))), "limit": 100]),
            ("jobs.list", ["status": "SCHEDULED", "to": .string(Fmt.isoDate(Fmt.addDays(Date(), -1))), "limit": 100]),
            ("reports.revenueTrend", ["from": .string(from), "to": .string(to), "granularity": "day"]),
        ])
        if case .success(let v) = r[0] { brief = v }
        switch r[1] { case .success(let v): withAnimation(.smooth) { summary = v }; error = nil; case .failure(let e): error = e.localizedDescription }
        if case .success(let v) = r[2] { previous = v } else { previous = nil }
        if case .success(let v) = r[3] { week = v.array }
        if case .success(let v) = r[4] { withAnimation(.smooth) { past = v.array } }
        if case .success(let v) = r[5] { trend = v.array }
        loaded = true
    }
}

/// Jobs whose date has passed and are still "Scheduled": tick the ones that took
/// place and mark them done together.
struct CatchUpSheet: View {
    let jobs: [JSON]
    var onDone: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var off: Set<String> = []
    @State private var saving = false

    private var chosen: [Row] { jobs.rows().filter { !off.contains($0.id) } }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(jobs.rows()) { j in
                        Button {
                            if off.contains(j.id) { off.remove(j.id) } else { off.insert(j.id) }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: off.contains(j.id) ? "circle" : "checkmark.circle.fill")
                                    .font(.title3).foregroundStyle(off.contains(j.id) ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Brand.b600))
                                    .contentTransition(.symbolEffect(.replace))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(j["customer"].str).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                    Text("\(j["scheduledAt"].date.map(Fmt.dateTime) ?? "") · \(j["ref"].str)")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(HomeMoney.rm(j["revenueCents"].i)).font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(.primary)
                            }
                        }
                        .buttonStyle(.row)
                        .accessibilityAddTraits(off.contains(j.id) ? [] : .isSelected)
                    }
                } footer: { Text(t("v2.catchUpHint")) }
            }
            .navigationTitle(t("v2.catchUpTitle"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(t("common.cancel")) { dismiss() }.disabled(saving) }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    Task { await save() }
                } label: {
                    Text(saving ? t("common.saving") : t("v2.markNDone", "\(chosen.count)")).font(.headline).frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent).controlSize(.large)
                .disabled(saving || chosen.isEmpty)
                .padding(.horizontal, 18).padding(.bottom, 8)
            }
        }
    }

    private func save() async {
        saving = true
        let picked = chosen
        let results = await API.shared.batch(picked.map { ("jobs.updateStatus", ["jobId": .string($0.id), "status": "COMPLETED"]) })
        let failed = results.filter { if case .failure = $0 { return true } else { return false } }.count
        saving = false
        if failed > 0 { toast(t("v2.someFailed", "\(failed)"), error: true) }
        if failed < picked.count {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            toast(t("v2.markedDone", "\(picked.count - failed)"))
        }
        AppState.shared.refreshAll()
        onDone()
        dismiss()
    }
}

/// "RM 3,670" when the amount is whole ringgit, "RM 3,670.50" when it is not.
enum HomeMoney {
    static func rm(_ cents: Int) -> String {
        let s = Fmt.moneyUI(cents)
        return s.hasSuffix(".00") ? String(s.dropLast(3)) : s
    }
}

/// Dates for headings, in the app's language.
@MainActor enum HomeDates {
    private static func make(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: AppState.shared.locale == .zh ? "zh_Hans" : "en_GB")
        f.timeZone = .current
        f.setLocalizedDateFormatFromTemplate(format)
        return f
    }
    static func long(_ d: Date) -> String { make("EEEEdMMMM").string(from: d) }
    static func month(_ d: Date) -> String { make("MMMM").string(from: d) }
    static func year(_ d: Date) -> String { make("yyyy").string(from: d) }
    static func monthYear(_ d: Date) -> String { make("MMMMyyyy").string(from: d) }
    static func weekday(_ d: Date) -> String { make("EEEE").string(from: d) }
    static func dayMonth(_ d: Date) -> String { make("dMMMM").string(from: d) }
    static func dayMonthShort(_ d: Date) -> String { make("dMMM").string(from: d) }
}
