import SwiftUI

/**
 calendar/page.tsx for a phone, in the 2.0 look.

 The web's week board is a wide grid of cleaners by days with drag-and-drop.
 On a phone the same data reads as a day grouped by cleaner, a week grouped by
 day, and a month grid; dragging becomes a Move sheet that sends the same
 `jobs.move` (date, time and the complete team in one operation).
 */
struct CalendarView: View {
    /// On the Jobs tab the calendar is the way in, so it carries a link to the plain list.
    var showsListLink = false
    enum Mode: String { case day, week, month }
    @State private var app = AppState.shared
    @State private var view = Mode.month
    @State private var anchor = Date()
    @State private var jobs: [JSON] = []
    @State private var staff: [JSON] = []
    @State private var error: String?
    @State private var loading = true
    @State private var move: JSON?
    @State private var newAt: Date?

    private var isStaff: Bool { app.user?.isStaff == true }

    /// The day view loads its whole week, so the strip above it can show each day's count.
    private var range: (from: Date, to: Date) {
        switch view {
        case .day, .week: let s = Fmt.startOfWeek(anchor); return (s, Fmt.addDays(s, 6))
        case .month: let s = Fmt.startOfWeek(Fmt.startOfMonth(anchor)); return (s, Fmt.addDays(s, 41))
        }
    }

    private var heading: (small: String, big: String) {
        switch view {
        case .month: return (HomeDates.year(anchor), HomeDates.month(anchor))
        case .week:
            let s = Fmt.startOfWeek(anchor), e = Fmt.addDays(s, 6)
            return (HomeDates.monthYear(anchor), "\(Fmt.cal.component(.day, from: s)) – \(HomeDates.dayMonthShort(e))")
        case .day: return ("\(HomeDates.weekday(anchor)) · \(HomeDates.monthYear(anchor))", HomeDates.dayMonth(anchor))
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header
                Picker("", selection: $view.animation(.smooth)) {
                    Text(t("cal.day")).tag(Mode.day); Text(t("cal.week")).tag(Mode.week); Text(t("cal.month")).tag(Mode.month)
                }
                .pickerStyle(.segmented)
                .controlSize(.large)

                LoadErrorView(error: error) { Task { await load() } }
                switch view {
                case .day: dayBoard
                case .week: weekList
                case .month: monthGrid
                }
            }
            .padding(.horizontal, 18).padding(.top, 4).padding(.bottom, 24)
        }
        .backdrop()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !isStaff {
                ToolbarItem(placement: .topBarLeading) {
                    Button { newAt = anchor } label: { Image(systemName: "plus") }.accessibilityLabel(t("common.new"))
                }
            }
            if showsListLink {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink(value: Route.jobs) { Image(systemName: "list.bullet") }.accessibilityLabel(t("v2.jobList"))
                }
            }
            ShellToolbar()
        }
        .task(id: "\(Fmt.isoDate(range.from))|\(Fmt.isoDate(range.to))") { await load() }
        .refreshable { await load() }
        .onChange(of: app.refreshTick) { Task { await load() } }
        .sheet(item: Binding(get: { move.map { Row($0) } }, set: { move = $0?.json })) { r in
            MoveJobSheet(job: r.json, staff: staff) { await load() }
        }
        .sheet(item: Binding(get: { newAt.map { DayItem(date: $0) } }, set: { newAt = $0?.date })) { d in
            BookingFormView(presetStart: d.date, onDone: { Task { await load() } })
        }
    }

    struct DayItem: Identifiable { let date: Date; var id: Double { date.timeIntervalSince1970 } }

    private var header: some View {
        HStack(alignment: .bottom) {
            Button { withAnimation(.smooth) { anchor = Date() } } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(heading.small).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    Text(heading.big).font(.system(size: 30, weight: .bold)).tracking(-0.5).foregroundStyle(.primary)
                        .lineLimit(1).minimumScaleFactor(0.7).contentTransition(.opacity)
                }
            }
            .buttonStyle(.row)
            .accessibilityHint(t("v2.backToToday"))
            Spacer()
            HStack(spacing: 0) {
                Button { shift(-1) } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                    .accessibilityLabel(t("x.previousMonth"))
                Button { shift(1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                    .accessibilityLabel(t("x.nextMonth"))
            }
            .font(.body.weight(.semibold)).foregroundStyle(.primary)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
    }

    private func shift(_ n: Int) {
        withAnimation(.smooth) {
            anchor = view == .month ? Fmt.addMonths(anchor, n) : Fmt.addDays(anchor, view == .week ? 7 * n : n)
        }
    }

    private func load() async {
        loading = true
        var input: JSON = ["from": .string(Fmt.isoDate(range.from)), "to": .string(Fmt.isoDate(range.to)), "limit": 100]
        if isStaff, let s = app.user?.staffId { input.set("staffId", .string(s)) }
        let r = await API.shared.batch([("jobs.list", input), ("staff.list", [:])])
        switch r[0] { case .success(let v): jobs = v.array; error = nil; case .failure(let e): error = e.localizedDescription }
        switch r[1] { case .success(let v): staff = v.array; case .failure(let e): error = error ?? e.localizedDescription }
        loading = false
    }

    private func jobsOn(_ d: Date) -> [JSON] { jobs.filter { j in j["scheduledAt"].date.map { Fmt.sameDay($0, d) } ?? false } }
    /// A cancelled job stays on the calendar but earns nothing, as in the reports.
    private func liveOn(_ d: Date) -> [JSON] { jobsOn(d).filter { $0["status"].str != "CANCELLED" } }
    private func mark(_ j: JSON) -> JobMark { JobMark(status: j["status"].str, at: j["scheduledAt"].date) }
    private func count(_ n: Int) -> String { n == 1 ? t("v2.job1") : t("v2.jobsN", "\(n)") }
    private func total(_ list: [JSON]) -> Int { list.reduce(0) { $0 + $1["revenueCents"].i } }

    private var legend: some View {
        HStack(spacing: 14) {
            HStack(spacing: 5) { JobMark.done.dot(); Text(t("v2.legendDone")) }
            HStack(spacing: 5) { JobMark.booked.dot(); Text(t("v2.legendBooked")) }
            HStack(spacing: 5) { JobMark.overdue.dot(); Text(t("v2.legendOverdue")) }
        }
        .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .accessibilityHidden(true)
    }

    // MARK: Day: a week strip, then cleaners as groups

    @ViewBuilder private var dayBoard: some View {
        let rows: [JSON] = isStaff ? staff.filter { $0.id == app.user?.staffId } : staff + [["id": "none", "name": .string(t("cal.unassigned")), "colour": "#cbd5e1"]]
        let day = jobsOn(anchor)
        WeekStrip(anchor: $anchor, counts: (0..<7).map { liveOn(Fmt.addDays(Fmt.startOfWeek(anchor), $0)).count }, loaded: !loading || !jobs.isEmpty)
        if loading && jobs.isEmpty { LoadingRow() }
        else if day.isEmpty { EmptyState(text: t("v2.noJobsDay"), icon: "calendar").frame(maxWidth: .infinity).padding(.vertical, 20).panel() }
        ForEach(rows.rows()) { s in
            let mine = day.filter { j in s.id == "none" ? j["cleaners"].array.isEmpty : j["staffIds"].array.contains(.string(s.id)) }
            if !mine.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 10) {
                        if s.id == "none" {
                            Image(systemName: "person.fill.questionmark").font(.system(size: 14, weight: .semibold)).foregroundStyle(Color(hex: 0x7A4300))
                                .frame(width: 32, height: 32).background(Color(hex: 0xFFE9C7), in: .circle)
                        } else { InitialsBadge(name: s["name"].str, size: 32) }
                        Text(s["name"].str).font(.subheadline.weight(.bold))
                        Spacer()
                        Text(count(mine.count)).font(.footnote).foregroundStyle(.secondary)
                    }
                    .padding(.bottom, 2)
                    ForEach(Array(mine.rows().enumerated()), id: \.element.id) { n, j in
                        if n > 0 { Divider() }
                        jobRow(j, team: false)
                    }
                }
                .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 4)
                .panel(radius: 24)
            }
        }
        if !isStaff && !day.isEmpty && !day.contains(where: { $0["cleaners"].array.isEmpty && $0["status"].str != "CANCELLED" }) {
            Label(t("v2.allAssigned"), systemImage: "checkmark").font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).frame(height: 48)
                .glass(radius: 24)
        }
    }

    // MARK: Week: a summary, then one row a day

    @ViewBuilder private var weekList: some View {
        let days = (0..<7).map { Fmt.addDays(Fmt.startOfWeek(anchor), $0) }
        let live = days.flatMap(liveOn)
        let overdue = live.filter { mark($0) == .overdue }.count
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(t("v2.thisWeek")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text("\(count(live.count)) · \(HomeMoney.rm(total(live)))").font(.system(size: 17, weight: .bold)).monospacedDigit()
            }
            Spacer()
            if overdue > 0 {
                Text(t("v2.notMarkedN", "\(overdue)")).font(.caption.weight(.bold)).foregroundStyle(Color(hex: 0x7A4300))
                    .padding(.horizontal, 11).padding(.vertical, 5).background(Color(hex: 0xFFE9C7), in: .capsule)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .glass(radius: 24)

        if loading && jobs.isEmpty { LoadingRow() }
        VStack(spacing: 0) {
            ForEach(Array(days.enumerated()), id: \.element) { n, d in
                let list = liveOn(d)
                let today = Fmt.sameDay(d, Date())
                if n > 0 { Divider() }
                Button { withAnimation(.smooth) { anchor = d; view = .day } } label: {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(spacing: 2) {
                            Text(dayShort(Fmt.cal.component(.weekday, from: d) - 1))
                                .font(.system(size: 11, weight: today ? .bold : .semibold))
                                .foregroundStyle(today ? AnyShapeStyle(Brand.b600) : AnyShapeStyle(.secondary))
                            Text("\(Fmt.cal.component(.day, from: d))")
                                .font(.system(size: today ? 15 : 17, weight: .bold))
                                .foregroundStyle(today ? .white : .primary)
                                .frame(width: 30, height: today ? 30 : 22)
                                .background(today ? Brand.b600 : .clear, in: .circle)
                        }
                        .frame(width: 40)
                        if list.isEmpty {
                            Text(t("v2.noJobsDay")).font(.footnote).foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                        } else {
                            FlowLayout(spacing: 6) {
                                ForEach(list.rows()) { j in
                                    HStack(spacing: 6) {
                                        mark(j.json).dot()
                                        Text("\(j["scheduledAt"].date.map(Fmt.time) ?? "") \(j["customer"].str)").lineLimit(1)
                                    }
                                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary)
                                    .padding(.horizontal, 10).frame(height: 30)
                                    .background(Color(.tertiarySystemFill), in: .capsule)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.vertical, 9).frame(minHeight: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.row)
                .accessibilityLabel("\(HomeDates.long(d)), \(count(list.count))")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 4)
        .panel()
        legend
    }

    // MARK: Month: the grid, then the day picked in it

    @ViewBuilder private var monthGrid: some View {
        let all = (0..<42).map { Fmt.addDays(range.from, $0) }
        let month = Fmt.cal.component(.month, from: anchor)
        // Six rows only when the month needs them.
        let days = Fmt.cal.component(.month, from: all[35]) == month ? all : Array(all.prefix(35))
        VStack(spacing: 6) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 0) {
                ForEach(0..<7, id: \.self) {
                    Text(dayShort($0)).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.bottom, 4)
                }
                ForEach(days, id: \.self) { d in
                    let cell = liveOn(d)
                    let inMonth = Fmt.cal.component(.month, from: d) == month
                    let today = Fmt.sameDay(d, Date())
                    let picked = Fmt.sameDay(d, anchor)
                    Button { withAnimation(.snappy) { anchor = d } } label: {
                        VStack(spacing: 3) {
                            Text("\(Fmt.cal.component(.day, from: d))")
                                .font(.system(size: 15, weight: today || picked ? .bold : inMonth ? .semibold : .medium))
                                .foregroundStyle(today ? AnyShapeStyle(.white) : inMonth ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                                .frame(width: 32, height: 32)
                                .background(today ? Brand.b600 : .clear, in: .circle)
                                .overlay { if picked && !today { Circle().strokeBorder(Brand.b600, lineWidth: 2) } }
                            HStack(spacing: 3) {
                                ForEach(0..<min(cell.count, 3), id: \.self) { i in mark(cell[i]).dot(6) }
                                if cell.count > 3 { Text("+\(cell.count - 3)").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary) }
                            }
                            .frame(height: 7)
                        }
                        .frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .buttonStyle(.row)
                    .accessibilityLabel("\(HomeDates.long(d)), \(count(cell.count))")
                }
            }
            legend
        }
        .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 12)
        .panel()

        let day = jobsOn(anchor)
        let live = liveOn(anchor)
        HStack(alignment: .firstTextBaseline) {
            Text(Fmt.sameDay(anchor, Date()) ? "\(t("common.today")), \(HomeDates.weekday(anchor)) \(Fmt.cal.component(.day, from: anchor))" : HomeDates.long(anchor))
                .font(.headline)
            Spacer()
            if !live.isEmpty { Text("\(count(live.count)) · \(HomeMoney.rm(total(live)))").font(.footnote).foregroundStyle(.secondary) }
        }
        .padding(.horizontal, 4).padding(.top, 2)

        if loading && jobs.isEmpty { LoadingRow() }
        else if day.isEmpty {
            Text(t("v2.noJobsDay")).font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 4)
        }
        ForEach(day.rows()) { j in
            jobRow(j, team: true).padding(.horizontal, 14).padding(.vertical, 2).panel(radius: 22)
        }
        if !isStaff {
            Button { newAt = anchor } label: { Label(t("x.newBookingOnThisDay"), systemImage: "plus").font(.subheadline.weight(.semibold)) }
                .buttonStyle(.glass)
        }
    }

    // MARK: A job

    @ViewBuilder private func jobRow(_ j: Row, team: Bool) -> some View {
        let s = j["status"].str
        let locked = s == "COMPLETED" || s == "CANCELLED"
        NavigationLink(value: Route.job(j.id)) {
            HStack(spacing: 12) {
                Text(j["scheduledAt"].date.map(Fmt.time) ?? "").font(.footnote.weight(.bold)).monospacedDigit()
                    .foregroundStyle(.primary).frame(width: 58, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    Text(j["customer"].str).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        .strikethrough(s == "CANCELLED").lineLimit(1)
                    if let a = j["address"].nonEmpty { Text(a).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
                    if team {
                        let cl = j["cleaners"].array.map(\.str)
                        Text(cl.isEmpty ? t("cal.unassigned") : cl.joined(separator: ", ")).font(.caption.weight(.semibold))
                            .foregroundStyle(cl.isEmpty ? AnyShapeStyle(Brand.warn) : AnyShapeStyle(.secondary)).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 5) {
                    if j["revenueCents"].i > 0 {
                        Text(HomeMoney.rm(j["revenueCents"].i)).font(.subheadline.weight(.bold)).monospacedDigit().foregroundStyle(.primary)
                    }
                    StatusBadge(status: s, label: t("job.status.\(s)"))
                }
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.row)
        .contextMenu {
            if !isStaff && !locked { Button { move = j.json } label: { Label(t("x.moveReassign"), systemImage: "arrow.left.arrow.right") } }
        }
    }
}

/// A week of days with job counts, for picking a day on the day view.
struct WeekStrip: View {
    @Binding var anchor: Date
    let counts: [Int]
    var loaded = true
    var body: some View {
        let start = Fmt.startOfWeek(anchor)
        HStack(spacing: 0) {
            ForEach(0..<7, id: \.self) { i in
                let d = Fmt.addDays(start, i)
                let on = Fmt.sameDay(d, anchor)
                let today = Fmt.sameDay(d, Date())
                Button { withAnimation(.snappy) { anchor = d } } label: {
                    VStack(spacing: 5) {
                        Text(dayShort(i)).font(.system(size: 11, weight: on ? .bold : .semibold))
                            .foregroundStyle(on || today ? AnyShapeStyle(Brand.b600) : AnyShapeStyle(.secondary))
                        Text("\(Fmt.cal.component(.day, from: d))").font(.system(size: 15, weight: on ? .bold : .semibold))
                            .foregroundStyle(on ? AnyShapeStyle(.white) : today ? AnyShapeStyle(Brand.b600) : AnyShapeStyle(.primary))
                            .frame(width: 34, height: 34)
                            .background(on ? Brand.b600 : .clear, in: .circle)
                        Text(loaded ? "\(counts[i])" : " ").font(.system(size: 11, weight: on ? .bold : .regular)).monospacedDigit()
                            .foregroundStyle(on ? AnyShapeStyle(Brand.b600) : AnyShapeStyle(counts[i] == 0 ? .tertiary : .secondary))
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.row)
            }
        }
        .padding(.vertical, 12).padding(.horizontal, 8)
        .panel(radius: 24)
    }
}

/// The web's "Review schedule change": a new date and time and the complete team.
struct MoveJobSheet: View {
    let job: JSON
    let staff: [JSON]
    let onDone: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var when = Date()
    @State private var staffIds: [String] = []
    @State private var moving = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("\(job["ref"].str) · \(job["customer"].str)").font(.headline)
                    DatePicker(t("x.newDateTime"), selection: $when)
                    Text("\(job["scheduledAt"].date.map(Fmt.date) ?? "") → \(Fmt.date(when)) · \(Fmt.time(when))").font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    ForEach(staff.rows()) { s in
                        Toggle(isOn: Binding(get: { staffIds.contains(s.id) }, set: { on in
                            if on { staffIds.append(s.id) } else { staffIds.removeAll { $0 == s.id } }
                        })) {
                            HStack { Circle().fill(Color(css: s["colour"].str)).frame(width: 9, height: 9); Text(s["name"].str) }
                        }
                    }
                } header: { Text(t("x.team")) } footer: { Text(t("x.chooseTheCompleteTeamExistingTeam")) }
            }
            .navigationTitle(t("x.reviewScheduleChange"))
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(moving)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(t("common.cancel")) { dismiss() }.disabled(moving) }
                ToolbarItem(placement: .confirmationAction) { Button(moving ? t("common.saving") : t("common.apply")) { Task { await save() } }.disabled(moving) }
            }
            .onAppear {
                when = Fmt.toMinute(job["scheduledAt"].date ?? Date())
                staffIds = job["staffIds"].array.map(\.str)
            }
        }
    }

    private func save() async {
        moving = true
        do {
            try await API.shared.call("jobs.move", ["jobId": .string(job.id), "scheduledAt": .string(Fmt.iso(Fmt.toMinute(when))), "staffIds": JSON(staffIds)])
            toast(t("x.scheduleUpdated")); await onDone(); dismiss()
        } catch { toast(error.localizedDescription, error: true) }
        moving = false
    }
}
