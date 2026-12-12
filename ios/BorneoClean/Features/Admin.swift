import SwiftUI
import PhotosUI

/// Role, then the dictionary keys for its name and what it can do. Keys rather
/// than text, so the names follow the language when it is switched.
private let ROLES: [(String, String, String)] = [
    ("OWNER", "x.roleOwner", "x.roleOwnerDesc"),
    ("ADMIN", "x.roleAdmin", "x.roleAdminDesc"),
    ("STAFF", "x.roleCleaner", "x.roleCleanerDesc"),
]

// MARK: - Users (users/page.tsx)

struct UsersView: View {
    @State private var app = AppState.shared
    @State private var data: [JSON]?
    @State private var error: String?
    @State private var creating = false
    @State private var doomed: JSON?
    @State private var pendingChange: (JSON, JSON, String)?

    var body: some View {
        let activeOwners = (data ?? []).filter { $0["role"].str == "OWNER" && $0["active"].truthy }.count
        List {
            Section(t("x.roles")) {
                ForEach(ROLES, id: \.0) { r in
                    VStack(alignment: .leading, spacing: 2) { Text(t(r.1)).font(.subheadline.weight(.semibold)); Text(t(r.2)).font(.caption).foregroundStyle(.secondary) }
                }
            }
            LoadErrorView(error: error) { Task { await load() } }
            Section {
                if data == nil && error == nil { LoadingRow() }
                ForEach((data ?? []).rows()) { u in
                    let me = u.id == app.user?.id
                    let lastOwner = u["role"].str == "OWNER" && u["active"].truthy && activeOwners <= 1
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Text(u["name"].str).font(.body.weight(.medium))
                            if u["staffName"].exists { Tag(text: t("x.cleaner")) }
                            if me { Tag(text: t("x.you"), bg: Brand.b50, fg: Brand.b600) }
                            Spacer()
                            Text(t("x.since", "\(u["createdAt"].date.map(Fmt.date) ?? "")")).font(.caption2).foregroundStyle(.secondary)
                        }
                        Text(u["email"].str).font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Menu {
                                ForEach(ROLES, id: \.0) { r in
                                    Button(t(r.1)) {
                                        if r.0 != u["role"].str { pendingChange = (u.json, ["role": .string(r.0)], t("x.changeTo", "\(u["name"].str)", "\(t(r.1))")) }
                                    }
                                }
                            } label: { Label(ROLES.first { $0.0 == u["role"].str }.map { t($0.1) } ?? u["role"].str, systemImage: "person.badge.key").font(.caption) }
                            Spacer()
                            Button(u["active"].truthy ? t("x.deactivate") : t("x.reactivate")) {
                                pendingChange = (u.json, ["active": .bool(!u["active"].truthy)], "\(u["active"].truthy ? t("x.deactivate") : t("x.reactivate")) \(u["name"].str)?")
                            }
                            .font(.caption).tint(u["active"].truthy ? .secondary : Brand.good)
                            Button(role: .destructive) { doomed = u.json } label: { Image(systemName: "trash") }
                                .disabled(me || lastOwner)
                        }
                        .buttonStyle(.borderless)
                    }
                    .opacity(u["active"].truthy ? 1 : 0.5)
                }
            }
        }
        .navigationTitle(t("nav.users"))
        .toolbar { ToolbarItem(placement: .primaryAction) { Button { creating = true } label: { Image(systemName: "plus") }.accessibilityLabel(t("common.new")) } }
        .loads(load)
        .sheet(isPresented: $creating) { NewUserView { await load() } }
        .sheet(item: rowBinding($doomed)) { r in DeleteUserView(user: r.json) { await load() } }
        .confirmationDialog(pendingChange?.2 ?? "", isPresented: Binding(get: { pendingChange != nil }, set: { if !$0 { pendingChange = nil } }), titleVisibility: .visible) {
            Button(t("common.confirm")) { if let c = pendingChange { Task { await change(c.0, c.1) } } }
        }
    }

    private func load() async {
        do { data = try await API.shared.call("users.list").array; error = nil }
        catch { self.error = error.localizedDescription }
    }

    private func change(_ u: JSON, _ patch: JSON) async {
        var input = patch
        input.set("userId", .string(u.id))
        do { try await API.shared.call("users.update", input); toast(t("x.userUpdated")); await load() }
        catch { toast(error.localizedDescription, error: true) }
    }
}

struct NewUserView: View {
    let onDone: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var staff: [JSON] = []
    @State private var name = ""
    @State private var email = ""
    @State private var password = ""
    @State private var role = "STAFF"
    @State private var staffId = ""
    @State private var busy = false
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(t("common.name"), text: $name)
                    TextField(t("common.email"), text: $email).keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField(t("auth.password"), text: $password).textContentType(.newPassword)
                } footer: { Text(t("x.passwordAtLeast6Characters")) }
                Section {
                    Picker(t("x.role"), selection: $role) { ForEach(ROLES, id: \.0) { Text("\(t($0.1)) — \(t($0.2))").tag($0.0) } }
                    if role == "STAFF" {
                        Picker(t("x.linkToCleanerProfile", "\(t("common.optional"))"), selection: $staffId) {
                            Text(t("x.none")).tag("")
                            ForEach(staff.filter { !$0["userId"].exists }.rows()) { s in Text(s["name"].str).tag(s.id) }
                        }
                    }
                }
            }
            .navigationTitle(t("x.newUser"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(t("common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(t("common.create")) { Task { await go() } }.disabled(busy) }
            }
            .task { staff = (try? await API.shared.call("staff.list"))?.array ?? [] }
        }
    }
    private func go() async {
        busy = true
        var input: JSON = ["name": .string(name), "email": .string(email), "password": .string(password), "role": .string(role)]
        input.set("staffId", .orOmit(staffId))
        do { try await API.shared.call("users.create", input); toast(t("x.userCreated")); await onDone(); dismiss() }
        catch { toast(error.localizedDescription, error: true) }
        busy = false
    }
}

/// Permanent account deletion. The email must be typed out to arm the button.
struct DeleteUserView: View {
    let user: JSON
    let onDone: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var typed = ""
    @State private var busy = false
    var body: some View {
        let armed = typed.trimmingCharacters(in: .whitespaces).lowercased() == user["email"].str.lowercased()
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(user["name"].str) · \(user["email"].str)").font(.subheadline.weight(.medium))
                        Text(t("x.thisRemovesTheAccountAndIts", "\(user["staffName"].nonEmpty.map { t("x.theCleanerProfileAndItsJob", "\($0)") } ?? "")"))
                            .font(.caption)
                    }
                    .foregroundStyle(Color(hex: 0xBE123C))
                    .listRowBackground(Color(hex: 0xFFF1F2))
                }
                Section { Text(t("x.toBlockSignInWithoutLosing")).font(.footnote).foregroundStyle(.secondary) }
                Section {
                    TextField(user["email"].str, text: $typed).textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: { Text(t("x.typeTheEmailAddressToConfirm")) }
                Section {
                    Button(role: .destructive) { Task { await go() } } label: { HStack { Spacer(); Text(busy ? t("x.deleting") : t("x.deletePermanently")).bold(); Spacer() } }
                        .disabled(!armed || busy)
                }
            }
            .navigationTitle(t("x.deleteUserPermanently"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(t("common.cancel")) { dismiss() } } }
        }
    }
    private func go() async {
        busy = true
        do {
            let r = try await API.shared.call("users.delete", ["userId": .string(user.id)])
            toast(r["unlinkedStaff"].nonEmpty.map { t("x.deletedCleanerProfileKept", "\(r["name"].str)", "\($0)") } ?? t("x.deleted", "\(r["name"].str)"))
            await onDone(); dismiss()
        } catch { toast(error.localizedDescription, error: true) }
        busy = false
    }
}

// MARK: - Activity log (audit/page.tsx)

struct AuditView: View {
    @State private var source = ""
    @State private var data: [JSON]?
    @State private var expanded: String?

    var body: some View {
        List {
            Section {
                ChipPicker(options: [("", t("common.all")), ("ui", t("x.manual")), ("assistant", t("x.aiAssistant")), ("system", t("x.system"))], selection: $source)
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            } footer: { Text(t("x.everyActionTakenInTheSystem")) }
            if data == nil { LoadingRow() }
            else if data?.isEmpty == true { EmptyState(text: t("common.empty")) }
            ForEach((data ?? []).rows()) { a in
                VStack(alignment: .leading, spacing: 6) {
                    Button { withAnimation { expanded = expanded == a.id ? nil : a.id } } label: {
                        HStack(spacing: 8) {
                            Circle().fill(a["ok"].truthy ? Color.green : Color.red).frame(width: 6, height: 6)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(a["action"].str).font(.system(.caption, design: .monospaced).weight(.medium)).foregroundStyle(.primary)
                                Text("\(a["actorName"].str) · \(a["createdAt"].date.map(Fmt.shortStamp) ?? "")").font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Tag(text: a["source"].str, bg: a["source"].str == "assistant" ? Brand.b100 : a["source"].str == "system" ? Color.purple.opacity(0.15) : Brand.ink100,
                                fg: a["source"].str == "assistant" ? Brand.b700 : a["source"].str == "system" ? .purple : Brand.ink500)
                        }
                    }
                    .buttonStyle(.row)
                    if expanded == a.id {
                        Text("INPUT").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        Text(pretty(a["payload"].string)).font(.system(size: 10, design: .monospaced)).textSelection(.enabled)
                        Text("RESULT").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        Text(pretty(a["result"].string)).font(.system(size: 10, design: .monospaced)).textSelection(.enabled)
                    }
                }
            }
        }
        .navigationTitle(t("nav.audit"))
        .task(id: source) { await load() }
        .refreshable { await load() }
    }

    private func pretty(_ v: String?) -> String {
        guard let v, !v.isEmpty else { return "—" }
        if let d = v.data(using: .utf8), let j = try? JSON.parse(d) { let p = j.prettyString; return p.isEmpty ? v : p }
        return v
    }

    private func load() async {
        var input: JSON = ["limit": 200]
        input.set("source", .orOmit(source))
        data = (try? await API.shared.call("audit.list", input))?.array ?? data
    }
}

// MARK: - Settings (settings/page.tsx)

/// What a setting shows before anyone has set it -- so what is on screen is what gets saved.
private let DEFAULTS: [String: String] = ["invoice.taxRateBp": "0", "invoice.dueDays": "14", "reminders.days": "1"]
private let MODELS = ["anthropic/claude-sonnet-4.5", "anthropic/claude-opus-4.1", "anthropic/claude-haiku-4.5",
                      "openai/gpt-4.1", "google/gemini-2.5-pro", "meta-llama/llama-3.3-70b-instruct"]

struct SettingsView: View {
    @State private var data: [String: String]?
    @State private var f: [String: String] = DEFAULTS
    /// Fields edited since the last save; one Save writes all of them.
    @State private var dirty: Set<String> = []
    @State private var apiKey = ""
    @State private var busy = false
    @State private var error: String?
    @State private var pickerItem: PhotosPickerItem?

    private var pending: Int { dirty.count + (apiKey.trimmingCharacters(in: .whitespaces).isEmpty ? 0 : 1) }

    private func bind(_ k: String) -> Binding<String> {
        Binding(get: { f[k] ?? "" }, set: { f[k] = $0; dirty.insert(k) })
    }
    /// Booking reminder lead times, stored as "1,3" -- the same setting the web page writes.
    private func reminderDay(_ d: String) -> Binding<Bool> {
        Binding(get: { (f["reminders.days"] ?? "").split(separator: ",").contains(Substring(d)) }, set: { on in
            var days = Set((f["reminders.days"] ?? "").split(separator: ",").map(String.init))
            if on { days.insert(d) } else { days.remove(d) }
            f["reminders.days"] = ["1", "3"].filter(days.contains).joined(separator: ",")
            dirty.insert("reminders.days")
        })
    }
    private func toggle(_ k: String) -> Binding<Bool> {
        Binding(get: { f[k] == "true" }, set: { f[k] = $0 ? "true" : "false"; dirty.insert(k) })
    }

    var body: some View {
        Form {
            LoadErrorView(error: error) { Task { await load() } }
            Section(t("x.businessProfile")) {
                TextField(t("x.businessName"), text: bind("business.name"))
                TextField(t("x.tagline"), text: bind("business.tagline"), prompt: Text("Cleaning Services"))
                TextField(t("common.email"), text: bind("business.email")).keyboardType(.emailAddress).textInputAutocapitalization(.never)
                TextField(t("common.phone"), text: bind("business.phone")).keyboardType(.phonePad)
                TextField(t("common.address"), text: bind("business.address"), axis: .vertical).lineLimit(2...4)
                TextField(t("x.registrationNumber"), text: bind("business.regNo"))
            }
            Section {
                HStack(spacing: 12) {
                    Group {
                        if let u = f["business.logoUrl"], !u.isEmpty, let url = URL(string: u) {
                            AsyncImage(url: url) { $0.resizable().scaledToFit() } placeholder: { ProgressView() }
                        } else { Text(t("x.noLogo")).font(.caption2).foregroundStyle(.secondary) }
                    }
                    .frame(width: 60, height: 60)
                    .background(Brand.ink50, in: .rect(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 8) {
                        PhotosPicker(selection: $pickerItem, matching: .images) { Text(f["business.logoUrl"]?.isEmpty == false ? t("x.replaceImage") : t("x.uploadImage")) }
                        if f["business.logoUrl"]?.isEmpty == false { Button(t("x.remove"), role: .destructive) { bind("business.logoUrl").wrappedValue = "" } }
                    }
                    .buttonStyle(.borderless).disabled(busy)
                }
                TextField(t("x.orPasteAnImageUrl"), text: bind("business.logoUrl")).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            } header: { Text(t("x.logo")) } footer: { Text(t("x.shownAtTheTopLeftOf")) }

            Section {
                TextField(t("x.bank"), text: bind("business.bank"), prompt: Text("AmBank"))
                TextField(t("x.accountName"), text: bind("business.accountName"))
                TextField(t("x.accountNumber"), text: bind("business.accountNumber")).keyboardType(.numberPad)
                TextField(t("x.invoicePaymentTerms"), text: bind("invoice.paymentTerms"), prompt: Text("Due immediately upon receipt"))
                TextField(t("x.quotationPaymentTerms"), text: bind("quote.paymentTerms"), prompt: Text("To be agreed upon acceptance"))
            } header: { Text(t("x.paymentDetailsOnInvoices")) } footer: { Text(t("x.printedInTheTermsRowAnd")) }

            Section {
                LabeledField(label: t("x.taxRateBasisPoints"), text: bind("invoice.taxRateBp"), keyboard: .numberPad)
                LabeledField(label: t("x.paymentTermsDays"), text: bind("invoice.dueDays"), keyboard: .numberPad)
                TextField(t("x.invoiceFooter"), text: bind("invoice.footer"), axis: .vertical).lineLimit(2...4)
            } header: { Text(t("x.invoiceDefaults")) } footer: { Text("600 = 6% SST") }

            Section {
                Toggle(t("x.bookingConfirmations"), isOn: toggle("notify.bookingConfirmation"))
                Toggle(t("x.paymentReminders"), isOn: toggle("notify.paymentReminders"))
                NavigationLink(value: Route.notificationPrefs) { Text(t("x.pushNotificationsOnThisPhone")) }
            } header: { Text(t("x.notifications")) } footer: { Text(t("x.notificationsAreDeliveredInAppPush")) }

            Section {
                Toggle(t("x.1DayBefore"), isOn: reminderDay("1"))
                Toggle(t("x.3DaysBefore"), isOn: reminderDay("3"))
            } header: { Text(t("x.bookingReminders")) } footer: { Text(t("x.sentEachMorningAtAbout8am")) }

            Section {
                Text(data?["ai.hasKey"] == "true" ? t("x.anOpenrouterApiKeyIsConfigured") : t("ai.noKey"))
                    .font(.footnote).foregroundStyle(data?["ai.hasKey"] == "true" ? Brand.good : Color(hex: 0x92400E))
                HStack {
                    TextField(t("x.model"), text: bind("ai.model")).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Menu { ForEach(MODELS, id: \.self) { m in Button(m) { bind("ai.model").wrappedValue = m } } } label: { Image(systemName: "chevron.down.circle") }
                }
                SecureField(t("x.openrouterApiKey"), text: $apiKey, prompt: Text("sk-or-v1-…"))
            } header: { Text(t("x.aiAssistant2")) } footer: { Text(t("x.anyOpenrouterModelThatSupportsTool")) }
        }
        .navigationTitle(t("nav.settings"))
        .safeAreaInset(edge: .bottom) {
            HStack {
                Text(pending == 0 ? t("x.allChangesSaved") : t("x.unsavedChange", "\(pending)", "\(pending == 1 ? "" : "s")")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(busy ? t("common.saving") : t("common.save")) { Task { await save() } }
                    .buttonStyle(.borderedProminent).disabled(busy || pending == 0)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.bar)
        }
        .task { await load() }
        .refreshable { await load() }
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task {
                if let d = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: d) { await uploadLogo(img) }
                pickerItem = nil
            }
        }
    }

    private func load() async {
        do {
            let r = try await API.shared.call("settings.get")
            var m: [String: String] = [:]
            for (k, v) in r.object { m[k] = v.str }
            data = m
            // A re-read must not overwrite something half-typed.
            var next = DEFAULTS.merging(m) { _, b in b }
            for k in dirty { next[k] = f[k] }
            f = next
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func save() async {
        guard pending > 0 else { return }
        busy = true
        var values: [String: JSON] = [:]
        for k in dirty { values[k] = .string(f[k] ?? "") }
        let key = apiKey.trimmingCharacters(in: .whitespaces)
        if !key.isEmpty { values["ai.apiKey"] = .string(key) }
        do {
            try await API.shared.call("settings.update", ["values": .object(values)])
            dirty = []; apiKey = ""
            toast(t("x.settingsSaved"))
            await load()
        } catch { toast(error.localizedDescription, error: true) }
        busy = false
    }

    private func uploadLogo(_ img: UIImage) async {
        busy = true
        do {
            let (d, m, n) = try ImageUpload.jpeg(img)
            let url = try await API.shared.upload(d, filename: n, mime: m)
            bind("business.logoUrl").wrappedValue = url
            toast(t("x.logoUploadedPressSaveToKeep"))
        } catch { toast(error.localizedDescription, error: true) }
        busy = false
    }
}

// MARK: - Push notifications (new: per-phone choice of what to be alerted about)

struct NotificationPrefsView: View {
    @State private var push = Push.shared
    @State private var testing = false
    @State private var testResult: String?

    /// Apple's answer per phone, in words.
    private func sendTest() async {
        testing = true; defer { testing = false }
        do {
            let r = try await API.shared.pushTest()
            if r["configured"].bool != true {
                let c = r["config"]
                let missing = [("APNS_KEY_ID", c["keyId"].bool), ("APNS_TEAM_ID", c["teamId"].bool), ("APNS_KEY", c["key"].bool)]
                    .filter { $0.1 != true }.map(\.0)
                testResult = t("x.theServerHasNoWorkingApple", "\(missing.joined(separator: ", "))")
                return
            }
            if let e = r["error"].string { testResult = t("x.theAppleKeyOnTheServer", "\(e)"); return }
            let lines = r["results"].array.enumerated().map { n, d -> String in
                let where_ = d["environment"].str == "sandbox" ? t("x.developmentBuild") : t("x.appStoreTestflightBuild")
                return d["status"].int == 200 ? t("x.phoneSent", "\(n + 1)", "\(where_)")
                    : t("x.phoneAppleRefused", "\(n + 1)", "\(where_)", "\(d["status"].int.map(String.init) ?? "?")", "\(d["reason"].str)")
            }
            testResult = lines.isEmpty ? t("x.noPhoneIsRegisteredForYour") : lines.joined(separator: "\n")
        } catch { testResult = error.localizedDescription }
    }
    var body: some View {
        Form {
            Section {
                switch push.status {
                case .denied:
                    Text(t("x.notificationsAreTurnedOffForBorneo")).foregroundStyle(.secondary)
                    Button(t("x.openSettings")) { push.requestAgain() }
                case .notDetermined:
                    Button(t("x.turnOnNotifications")) { push.requestAgain() }
                default:
                    Label(push.registered ? t("x.thisPhoneReceivesPushNotifications") : t("x.connectingToTheServer"),
                          systemImage: push.registered ? "checkmark.circle.fill" : "hourglass")
                        .foregroundStyle(push.registered ? Brand.good : .secondary)
                }
                if let e = push.lastError { Text(e).font(.caption).foregroundStyle(.red) }
            } footer: { Text(t("x.theBellInTheAppAlways")) }

            Section {
                Button { Task { await sendTest() } } label: {
                    HStack { Text(testing ? t("x.sending") : t("x.sendATestNotification")); Spacer(); if testing { ProgressView() } }
                }
                .disabled(!push.registered || testing)
                if let testResult { Text(testResult).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
            } footer: { Text(t("x.sendsToYourOwnPhonesOnly")) }

            Section(t("x.alertMeAbout")) {
                ForEach(PUSH_TYPES) { ty in
                    Toggle(isOn: Binding(get: { push.types.contains(ty.id) }, set: { push.setType(ty.id, on: $0) })) {
                        VStack(alignment: .leading, spacing: 2) { Text(t(ty.label)); Text(t(ty.detail)).font(.caption).foregroundStyle(.secondary) }
                    }
                    .disabled(!push.registered)
                }
            }
        }
        .navigationTitle(t("x.pushNotifications"))
        .task { await push.refreshStatus(); if push.status == .authorized && !push.registered { push.signedIn() } }
    }
}
