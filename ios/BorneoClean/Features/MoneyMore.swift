import SwiftUI

extension View {
    /// The 2.0 backdrop for the office's screens. A cleaner's screens keep the plain look.
    @ViewBuilder func officeBackdrop(plain: Color? = nil) -> some View {
        if AppState.shared.user?.isStaff == true {
            if let plain { background(plain) } else { self }
        } else { backdrop() }
    }
}

/// The Money tab: the month's figures, each one the way into its own list.
struct MoneyHub: View {
    @State private var app = AppState.shared
    @State private var month = Date()
    @State private var summary: JSON?
    @State private var error: String?

    private var isThisMonth: Bool { Fmt.cal.isDate(month, equalTo: Date(), toGranularity: .month) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .bottom) {
                    Button { withAnimation(.smooth) { month = Date() } } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(HomeDates.monthYear(month)).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                            Text(t("nav.group.money")).font(.system(size: 30, weight: .bold)).tracking(-0.5).foregroundStyle(.primary)
                        }
                    }
                    .buttonStyle(.row)
                    .accessibilityHint(t("dash.thisMonth"))
                    Spacer()
                    HStack(spacing: 0) {
                        Button { withAnimation(.smooth) { month = Fmt.addMonths(month, -1) } } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                            .accessibilityLabel(t("x.previousMonth"))
                        Button { withAnimation(.smooth) { month = Fmt.addMonths(month, 1) } } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                            .accessibilityLabel(t("x.nextMonth")).disabled(isThisMonth)
                    }
                    .font(.body.weight(.semibold)).foregroundStyle(.primary)
                    .glassEffect(.regular.interactive(), in: .capsule)
                }

                LoadErrorView(error: error) { Task { await load() } }

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    tile(.payments, "nav.payments", "arrow.down.circle.fill", Brand.good, "revenueCollectedCents", "v2.statCollected")
                    tile(.invoices, "nav.invoices", "doc.text.fill", Brand.warn, "outstandingCents", "dash.outstanding")
                    tile(.expenses, "nav.expenses", "arrow.up.circle.fill", Brand.b600, "expenseCents", "v2.statSpent")
                    tile(.payroll, "nav.payroll", "person.2.fill", Color(hex: 0x7C3AED), "labourCents", "job.labour")
                }
                tile(.reports, "nav.reports", "chart.xyaxis.line", Brand.b700, "profitCents", "dash.profit")
            }
            .padding(.horizontal, 18).padding(.top, 4).padding(.bottom, 24)
        }
        .backdrop()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ShellToolbar() }
        .task(id: Fmt.isoDate(Fmt.startOfMonth(month))) { await load() }
        .refreshable { await load() }
        .onChange(of: app.refreshTick) { Task { await load() } }
    }

    private func tile(_ route: Route, _ title: String, _ icon: String, _ colour: Color, _ field: String, _ caption: String) -> some View {
        let cents = summary?[field].i ?? 0
        return NavigationLink(value: route) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Image(systemName: icon).font(.system(size: 17, weight: .semibold)).foregroundStyle(colour)
                        .frame(width: 38, height: 38).background(colour.opacity(0.14), in: .circle)
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .padding(.bottom, 6)
                Text(t(title)).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                Text(summary == nil ? "—" : HomeMoney.rm(cents)).font(.system(size: 22, weight: .bold)).monospacedDigit()
                    .foregroundStyle(.primary).lineLimit(1).minimumScaleFactor(0.6)
                    .contentTransition(.numericText(value: Double(cents)))
                Text(t(caption)).font(.caption).foregroundStyle(.secondary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .panel(radius: 24)
        }
        .buttonStyle(.row)
    }

    private func load() async {
        let from = Fmt.isoDate(Fmt.startOfMonth(month)), to = Fmt.isoDate(Fmt.endOfMonth(month))
        do {
            let v = try await API.shared.call("reports.summary", ["from": .string(from), "to": .string(to)])
            withAnimation(.smooth) { summary = v }
            error = nil
        } catch is CancellationError {
        } catch { self.error = error.localizedDescription }
    }
}

struct MoreView: View {
    @State private var app = AppState.shared
    @State private var confirmSignOut = false

    var body: some View {
        let u = app.user
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let u {
                    HStack(spacing: 14) {
                        InitialsBadge(name: u.name, size: 50)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(u.name).font(.headline)
                            Text("\(u.email) · \(u.role.rawValue)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(16)
                    .panel(radius: 24)
                }
                if u?.adminUp == true {
                    group(t("nav.group.operations")) {
                        link(.bookings, "nav.bookings", "calendar.badge.checkmark")
                        link(.customers, "nav.customers", "person.2.fill")
                        link(.staffList, "nav.staff", "person.crop.circle.fill")
                        link(.services, "nav.services", "list.bullet")
                        link(.quotes, "nav.quotes", "doc.plaintext")
                        Button { Router.shared.showAssistant = true } label: {
                            HStack(spacing: 12) {
                                badge("sparkles")
                                Text(t("nav.assistant")).font(.body).foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 9)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.row)
                    }
                    group(t("nav.group.admin")) {
                        if u?.isOwner == true {
                            link(.users, "nav.users", "person.badge.key.fill")
                            link(.demoLogin, "demo.title", "checkmark.shield.fill")
                        }
                        link(.audit, "nav.audit", "clock.arrow.circlepath")
                        link(.settings, "nav.settings", "gearshape.fill", last: true)
                    }
                }
                group(nil) {
                    link(.notificationPrefs, "x.pushNotifications", "bell.badge.fill")
                    HStack(spacing: 12) {
                        badge("globe")
                        Text(t("x.language")).font(.body)
                        Spacer()
                        LanguagePicker().frame(maxWidth: 150)
                    }
                    .padding(.vertical, 9)
                }
                Button(role: .destructive) { confirmSignOut = true } label: {
                    Label(t("auth.signOut"), systemImage: "rectangle.portrait.and.arrow.right").font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity).frame(height: 50)
                }
                .buttonStyle(.row)
                .foregroundStyle(Color.adaptive(light: Color(hex: 0xC0271C), dark: Color(hex: 0xFF6B5E)))
                .panel(radius: 24)

                Text("Borneo Clean \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""))")
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 18).padding(.top, 4).padding(.bottom, 24)
        }
        .officeBackdrop(plain: Color(.systemGroupedBackground))
        .navigationTitle(t("x.more"))
        .toolbar { ShellToolbar() }
        .confirmationDialog(t("auth.signOut"), isPresented: $confirmSignOut) {
            Button(t("auth.signOut"), role: .destructive) { Task { await app.signOut() } }
        }
    }

    private func group<C: View>(_ title: String?, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title {
                Text(title).font(.footnote.weight(.bold)).foregroundStyle(.secondary).padding(.horizontal, 6)
            }
            VStack(spacing: 0) { content() }
                .padding(.horizontal, 16).padding(.vertical, 5)
                .panel(radius: 24)
        }
    }

    private func badge(_ icon: String) -> some View {
        Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(Brand.b600)
            .frame(width: 34, height: 34).background(Brand.b600.opacity(0.12), in: .rect(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder private func link(_ route: Route, _ title: String, _ icon: String, last: Bool = false) -> some View {
        NavigationLink(value: route) {
            HStack(spacing: 12) {
                badge(icon)
                Text(t(title)).font(.body).foregroundStyle(.primary)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.row)
        if !last { Divider().padding(.leading, 46) }
    }
}

/// " · entered by Jong" for a row someone else recorded; nothing for your own.
@MainActor func enteredByOther(_ row: JSON) -> String {
    guard let who = row["enteredBy"].nonEmpty, who != AppState.shared.user?.name else { return "" }
    return " · " + t("v2.enteredBy", who)
}
