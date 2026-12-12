import SwiftUI

/**
 Shell.tsx for a phone: the sidebar's groups become tabs and a More list, and
 each role sees only what its navigation shows on the web.
 */
struct MainTabs: View {
    let user: CurrentUser
    @State private var router = Router.shared
    @State private var app = AppState.shared

    var body: some View {
        TabView(selection: $router.tab) {
            if user.isStaff {
                // A cleaner's own day: unchanged from 1.x.
                SwiftUI.Tab(t("common.today"), systemImage: "square.grid.2x2", value: Tab.home) { stack(.home) { StaffDashboardView() } }
                SwiftUI.Tab(t("nav.calendar"), systemImage: "calendar", value: Tab.calendar) { stack(.calendar) { CalendarView() } }
                SwiftUI.Tab(t("nav.jobs"), systemImage: "briefcase", value: Tab.jobs) { stack(.jobs) { JobsView() } }
                SwiftUI.Tab(t("nav.expenses"), systemImage: "dollarsign.circle", value: Tab.expenses) { stack(.expenses) { ExpensesView() } }
                SwiftUI.Tab(t("x.more"), systemImage: "ellipsis.circle", value: Tab.more) { stack(.more) { MoreView() } }
            } else {
                SwiftUI.Tab(t("v2.home"), systemImage: "house", value: Tab.home) { stack(.home) { HomeView() } }
                // The calendar is how jobs are looked at; the plain list is one tap in.
                SwiftUI.Tab(t("nav.jobs"), systemImage: "briefcase", value: Tab.jobs) { stack(.jobs) { CalendarView(showsListLink: true) } }
                SwiftUI.Tab(t("nav.group.money"), systemImage: "banknote", value: Tab.money) { stack(.money) { MoneyHub() } }
                SwiftUI.Tab(t("x.more"), systemImage: "ellipsis.circle", value: Tab.more) { stack(.more) { MoreView() } }
                SwiftUI.Tab(t("v2.paste"), systemImage: "doc.on.clipboard", value: Tab.paste, role: pasteRole) { stack(.paste) { PasteNotesView() } }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .sheet(isPresented: $router.showBell) { BellView() }
        .fullScreenCover(isPresented: $router.showAssistant) { AssistantView() }
        .task {
            // Shell.tsx: once, then on a slow poll.
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                await app.loadNotifications()
            }
        }
    }

    /// The role that sets Paste apart from the bar as its own round button:
    /// `prominent` where iOS has it (27 and later), the search slot before that.
    private var pasteRole: TabRole {
        if #available(iOS 27.0, *) { .prominent } else { .search }
    }

    private func stack<V: View>(_ tab: Tab, @ViewBuilder root: () -> V) -> some View {
        NavigationStack(path: router.path(tab)) {
            root().navigationDestination(for: Route.self) { destination($0) }
        }
    }
}

@MainActor @ViewBuilder
func destination(_ r: Route) -> some View {
    // Every screen reached from a list sits on the 2.0 backdrop, lists included.
    routed(r).officeBackdrop()
}

@MainActor @ViewBuilder
private func routed(_ r: Route) -> some View {
    switch r {
    case .job(let id): JobDetailView(id: id)
    case .booking(let id): BookingDetailView(id: id)
    case .customer(let id): CustomerDetailView(id: id)
    case .invoice(let id): InvoiceDetailView(id: id)
    case .staff(let id): StaffDetailView(id: id)
    case .bookings: BookingsView()
    case .customers: CustomersView()
    case .staffList: StaffView()
    case .services: ServicesView()
    case .quotes: QuotesView()
    case .invoices: InvoicesView()
    case .payments: PaymentsView()
    case .expenses: ExpensesView()
    case .payroll: PayrollView()
    case .reports: ReportsView()
    case .users: UsersView()
    case .audit: AuditView()
    case .settings: SettingsView()
    case .notificationPrefs: NotificationPrefsView()
    case .calendar: CalendarView()
    case .jobs: JobsView()
    case .demoLogin: DemoLoginView()
    }
}

/// Shell.tsx's bell menu.
struct BellView: View {
    @State private var app = AppState.shared
    @Environment(\.dismiss) private var dismiss
    /// Ids that were unread when the bell opened stay highlighted while it is open.
    @State private var fresh: Set<String> = []

    var body: some View {
        NavigationStack {
            List {
                if app.notes.isEmpty {
                    EmptyState(text: t("x.youReAllCaughtUp"), icon: "bell.slash").listRowBackground(Color.clear)
                }
                ForEach(app.notes, id: \.id) { n in
                    Button {
                        let link = n["link"].string
                        dismiss()
                        Router.shared.open(link: link)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(n["title"].str).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                            if let b = n["body"].nonEmpty { Text(b).font(.caption).foregroundStyle(.secondary) }
                            if let d = n["createdAt"].date { Text(Fmt.stamp(d)).font(.caption2).foregroundStyle(.tertiary) }
                        }
                        .padding(.vertical, 2)
                    }
                    .listRowBackground(fresh.contains(n.id) ? Brand.b50 : Color(.secondarySystemGroupedBackground))
                    .swipeActions { Button(t("x.dismiss"), role: .destructive) { app.dismiss(n.id) } }
                }
            }
            .navigationTitle(t("x.notifications"))
            .navigationBarTitleDisplayMode(.inline)
            .refreshable { await app.loadNotifications() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(t("common.close")) { dismiss() } }
                if !app.notes.isEmpty {
                    ToolbarItem(placement: .confirmationAction) { Button(t("x.clearAll")) { app.clearAll() } }
                }
            }
            .onAppear {
                fresh = Set(app.notes.filter { !$0["read"].truthy }.map(\.id))
                app.markAllRead()
            }
        }
        .presentationDetents([.medium, .large])
    }
}
