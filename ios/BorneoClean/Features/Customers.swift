import SwiftUI

// MARK: - Picker (CustomerPicker.tsx)

/**
 Choose a customer, or create one on the spot. The web shows a search box
 with the results underneath; on a phone that pushed the rest of the form off
 the screen, so the search opens as its own sheet.
 */
struct CustomerPicker: View {
    @Binding var customerId: String
    /// Called with the full customer record (addresses included) once chosen.
    var onSelected: (JSON?) -> Void = { _ in }
    var disabled = false

    @State private var selected: JSON?
    @State private var error: String?
    @State private var searching = false

    var body: some View {
        Group {
            if let s = selected {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s["name"].str).font(.body.weight(.medium))
                        if let c = s["company"].nonEmpty { Text(c).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    if !disabled { Button(t("x.change")) { searching = true }.font(.subheadline).buttonStyle(.borderless) }
                }
            } else if !customerId.isEmpty {
                if let error { LoadErrorView(error: error) { Task { await loadSelected() } } }
                else { HStack { Text(t("x.loadingSelectedCustomer")).foregroundStyle(.secondary); Spacer(); ProgressView() } }
            } else if !disabled {
                Button { searching = true } label: {
                    HStack { Label(t("x.chooseCustomer"), systemImage: "person.crop.circle.badge.plus"); Spacer(); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }
                }
            }
        }
        .task(id: customerId) { await loadSelected() }
        .sheet(isPresented: $searching) {
            CustomerSearchSheet { id in
                if id != customerId { selected = nil; customerId = id }
            }
        }
    }

    private func loadSelected() async {
        guard !customerId.isEmpty else { selected = nil; onSelected(nil); return }
        do {
            let c = try await API.shared.call("customers.get", ["customerId": .string(customerId)])
            selected = c; error = nil
            onSelected(c)
        } catch { self.error = error.localizedDescription }
    }
}

/// customers.search with the web picker's limit, and New customer.
struct CustomerSearchSheet: View {
    let onPick: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [JSON]?
    @State private var error: String?
    @State private var creating = false

    var body: some View {
        NavigationStack {
            List {
                Button { creating = true } label: { Label(t("x.newCustomer"), systemImage: "plus") }
                if let error { LoadErrorView(error: error) { Task { await search() } } }
                if results == nil && error == nil { LoadingRow() }
                else if results?.isEmpty == true { Text(t("x.noMatchingCustomers")).foregroundStyle(.secondary) }
                ForEach((results ?? []).rows()) { c in
                    Button { onPick(c.id); dismiss() } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c["name"].str).foregroundStyle(Color.primary)
                            let sub = [c["company"].nonEmpty ?? c["phone"].nonEmpty, c["addresses"][0]["line1"].nonEmpty].compactMap { $0 }.joined(separator: " · ")
                            if !sub.isEmpty { Text(sub).font(.caption).foregroundStyle(Color.secondary).lineLimit(1) }
                        }
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: t("x.searchNamePhoneOrCompany"))
            .navigationTitle(t("common.customer"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(t("common.cancel")) { dismiss() } } }
            .task(id: query) {
                if !query.isEmpty { try? await Task.sleep(nanoseconds: 200_000_000) }
                await search()
            }
            .sheet(isPresented: $creating) {
                CustomerFormView(initial: nil) { c in
                    if let c { onPick(c.id); dismiss() }
                }
            }
        }
    }

    private func search() async {
        var input: JSON = ["limit": 20]
        input.set("query", JSON.orOmit(query))
        do { results = try await API.shared.call("customers.search", input).array; error = nil }
        catch { self.error = error.localizedDescription }
    }
}

// MARK: - Forms (CustomerForm.tsx)

/// Create when `initial` is nil, edit when it is there.
struct CustomerFormView: View {
    let initial: JSON?
    var onDone: (JSON?) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var phone = ""
    @State private var email = ""
    @State private var company = ""
    @State private var line1 = ""
    @State private var city = "Kuching"
    @State private var notes = ""
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(t("common.name"), text: $name).textContentType(.name)
                    TextField(t("common.phone"), text: $phone).keyboardType(.phonePad).textContentType(.telephoneNumber)
                    TextField(t("common.email"), text: $email).keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField(t("x.company", "\(t("common.optional"))"), text: $company)
                }
                if initial == nil {
                    Section(t("common.address")) {
                        TextField(t("common.address"), text: $line1).textContentType(.fullStreetAddress)
                        TextField(t("x.city"), text: $city)
                    }
                }
                Section(t("common.notes")) {
                    TextField(t("common.notes"), text: $notes, axis: .vertical).lineLimit(2...5)
                }
                if initial != nil {
                    Section { Text(t("x.emptyingABoxClearsItService")).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle(initial.map { t("x.edit", "\($0["name"].str)") } ?? "\(t("common.new")) \(t("common.customer").lowercased())")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(t("common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy ? t("common.saving") : initial != nil ? t("common.save") : t("common.create")) { Task { await save() } }
                        .disabled(busy)
                }
            }
            .onAppear {
                if let i = initial {
                    name = i["name"].str; phone = i["phone"].str; email = i["email"].str
                    company = i["company"].str; notes = i["notes"].str
                    line1 = i["addresses"][0]["line1"].str; city = i["addresses"][0]["city"].nonEmpty ?? "Kuching"
                }
            }
        }
    }

    private func save() async {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return toast(t("x.nameIsRequired"), error: true) }
        busy = true
        do {
            if let i = initial {
                // Blanks go as "" on purpose: the registry reads that as "clear this".
                let c = try await API.shared.call("customers.update", [
                    "customerId": .string(i.id), "name": .string(name.trimmingCharacters(in: .whitespaces)),
                    "phone": .string(phone), "email": .string(email), "company": .string(company), "notes": .string(notes),
                ])
                toast(t("x.customerUpdated"))
                onDone(c)
            } else {
                var input: JSON = ["name": .string(name.trimmingCharacters(in: .whitespaces))]
                input.set("phone", .orOmit(phone)); input.set("email", .orOmit(email))
                input.set("company", .orOmit(company)); input.set("notes", .orOmit(notes))
                if !line1.isEmpty { input.set("address", ["label": "Home", "line1": .string(line1), "city": .string(city)]) }
                let c = try await API.shared.call("customers.create", input)
                toast(t("x.customerCreated"))
                onDone(c)
            }
            dismiss()
        } catch { toast(humanError(error.localizedDescription), error: true) }
        busy = false
    }
}

/// Add an address when `initial` is nil, edit one when it is there.
struct AddressFormView: View {
    let customerId: String
    let initial: JSON?
    var onDone: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var label = "Site"
    @State private var line1 = ""
    @State private var line2 = ""
    @State private var city = "Kuching"
    @State private var state = "Sarawak"
    @State private var postcode = ""
    @State private var accessNotes = ""
    @State private var mapUrl = ""
    @State private var isPrimary = false
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledField(label: t("x.label"), text: $label, placeholder: t("x.homeOfficeShopLot"))
                    TextField(t("common.address"), text: $line1).textContentType(.streetAddressLine1)
                    TextField(t("x.addressLine2", "\(t("common.optional"))"), text: $line2).textContentType(.streetAddressLine2)
                    LabeledField(label: t("x.city"), text: $city)
                    LabeledField(label: t("x.state"), text: $state)
                    LabeledField(label: t("x.postcode"), text: $postcode, keyboard: .numberPad)
                }
                Section {
                    TextField(t("x.accessNotes"), text: $accessNotes, axis: .vertical).lineLimit(2...4)
                } footer: { Text(t("x.gateCodeWhereTheKeyIs")) }
                Section {
                    TextField("\(t("addr.mapLink")) (\(t("common.optional")))", text: $mapUrl, axis: .vertical)
                        .lineLimit(1...3).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                } footer: { Text(t("addr.mapLinkHint")) }
                Section {
                    if initial?["isPrimary"].truthy == true {
                        Text(t("x.thisIsThePrimaryAddressTo")).font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Toggle(t("x.makeThisThePrimaryAddress"), isOn: $isPrimary)
                    }
                }
            }
            .navigationTitle(initial.map { t("x.edit", "\($0["label"].str)") } ?? t("x.addAServiceAddress"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(t("common.cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(busy ? t("common.saving") : initial != nil ? t("common.save") : t("common.add")) { Task { await save() } }.disabled(busy)
                }
            }
            .onAppear {
                if let i = initial {
                    label = i["label"].nonEmpty ?? "Site"; line1 = i["line1"].str; line2 = i["line2"].str
                    city = i["city"].str; state = i["state"].str; postcode = i["postcode"].str
                    accessNotes = i["accessNotes"].str; mapUrl = i["mapUrl"].str; isPrimary = i["isPrimary"].truthy
                }
            }
        }
    }

    private func save() async {
        if line1.trimmingCharacters(in: .whitespaces).isEmpty { return toast(t("x.theStreetAddressIsRequired"), error: true) }
        if label.trimmingCharacters(in: .whitespaces).isEmpty { return toast(t("x.giveTheAddressALabelE"), error: true) }
        busy = true
        do {
            if let i = initial {
                var input: JSON = ["addressId": .string(i.id), "label": .string(label.trimmingCharacters(in: .whitespaces)),
                                   "line1": .string(line1.trimmingCharacters(in: .whitespaces)), "line2": .string(line2),
                                   "city": .string(city), "state": .string(state), "postcode": .string(postcode), "accessNotes": .string(accessNotes), "mapUrl": .string(mapUrl)]
                if isPrimary && !i["isPrimary"].truthy { input.set("isPrimary", true) }
                try await API.shared.call("customers.updateAddress", input)
                toast(t("x.addressUpdated"))
            } else {
                var input: JSON = ["customerId": .string(customerId), "label": .string(label.trimmingCharacters(in: .whitespaces)),
                                   "line1": .string(line1.trimmingCharacters(in: .whitespaces)), "isPrimary": .bool(isPrimary)]
                input.set("line2", .orOmit(line2)); input.set("city", .orOmit(city)); input.set("state", .orOmit(state))
                input.set("postcode", .orOmit(postcode)); input.set("accessNotes", .orOmit(accessNotes)); input.set("mapUrl", .orOmit(mapUrl))
                try await API.shared.call("customers.addAddress", input)
                toast(t("x.addressAdded"))
            }
            onDone(); dismiss()
        } catch { toast(humanError(error.localizedDescription), error: true) }
        busy = false
    }
}

// MARK: - List (customers/page.tsx)

struct CustomersView: View {
    @State private var app = AppState.shared
    @State private var q = ""
    @State private var data: [JSON]?
    @State private var error: String?
    @State private var creating = false
    @State private var editing: JSON?
    @State private var deleting: JSON?
    @State private var busyId: String?

    var body: some View {
        let canEdit = app.user?.can(ADMIN_UP) == true
        let canDelete = app.user?.can(OWNER_ONLY) == true
        List {
            LoadErrorView(error: error) { Task { await load() } }
            if data == nil && error == nil { LoadingRow() }
            else if data?.isEmpty == true { EmptyState(text: t("common.empty")) }
            ForEach((data ?? []).rows()) { c in
                NavigationLink(value: Route.customer(c.id)) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(c["name"].str).font(.body.weight(.medium))
                            if c["active"].bool == false { Tag(text: "INACTIVE") }
                        }
                        if let co = c["company"].nonEmpty { Text(co).font(.caption).foregroundStyle(.secondary) }
                        HStack(spacing: 10) {
                            if let p = c["phone"].nonEmpty { Label(p, systemImage: "phone").monospacedDigit() }
                            if let a = c["addresses"][0]["line1"].nonEmpty {
                                Label(a + (c["addresses"].array.count > 1 ? " +\(c["addresses"].array.count - 1)" : ""), systemImage: "mappin")
                            }
                        }
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .swipeActions(edge: .trailing) {
                    if canDelete { Button(t("common.delete"), role: .destructive) { deleting = c.json }.tint(.red) }
                    if canEdit {
                        Button(c["active"].bool == false ? t("x.reactivate") : t("x.deactivate")) { Task { await setActive(c.json, c["active"].bool == false) } }.tint(.orange)
                    }
                }
                .swipeActions(edge: .leading) {
                    if canEdit { Button(t("common.edit")) { editing = c.json }.tint(Brand.b600) }
                }
                .opacity(busyId == c.id ? 0.5 : 1)
            }
        }
        .searchable(text: $q, prompt: "\(t("common.search"))…")
        .navigationTitle(t("nav.customers"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) { Button { creating = true } label: { Image(systemName: "plus") }.accessibilityLabel(t("common.new")) }
        }
        .task(id: q) { try? await Task.sleep(nanoseconds: 250_000_000); await load() }
        .refreshable { await load() }
        .onChange(of: app.refreshTick) { Task { await load() } }
        .sheet(isPresented: $creating) { CustomerFormView(initial: nil) { _ in Task { await load() } } }
        .sheet(item: Binding(get: { editing.map { Row($0) } }, set: { editing = $0?.json })) { r in
            CustomerFormView(initial: r.json) { _ in Task { await load() } }
        }
        .sheet(item: Binding(get: { deleting.map { Row($0) } }, set: { deleting = $0?.json })) { r in
            ConfirmDeleteSheet(title: t("x.deleteCustomerPermanently"), action: "customers.delete", input: ["customerId": .string(r.id)],
                               confirmText: r["name"].str, confirmLabel: t("x.theCustomerSName"),
                               message: t("x.andTheirSavedAddressesAreRemoved", "\(r["name"].str)"),
                               alternative: t("x.toStopThemAppearingOnNew"),
                               onDone: { Task { await load() } })
        }
    }

    private func load() async {
        var input: JSON = ["limit": 50, "includeInactive": true]
        input.set("query", .orOmit(q))
        do { data = try await API.shared.call("customers.search", input).array; error = nil }
        catch { self.error = error.localizedDescription }
    }

    private func setActive(_ c: JSON, _ active: Bool) async {
        busyId = c.id
        do {
            try await API.shared.call("customers.update", ["customerId": .string(c.id), "active": .bool(active)])
            toast(active ? t("x.reactivated", "\(c["name"].str)") : t("x.deactivatedHistoryKept", "\(c["name"].str)"))
            await load()
        } catch { toast(humanError(error.localizedDescription), error: true) }
        busyId = nil
    }
}

// MARK: - Detail (customers/[id]/page.tsx)

struct CustomerDetailView: View {
    let id: String
    @State private var app = AppState.shared
    @State private var c: JSON?
    @State private var error: String?
    @State private var editing = false
    @State private var addingAddress = false
    @State private var editingAddress: JSON?
    @State private var deletingAddress: JSON?
    @State private var busyId: String?
    @State private var newBooking = false

    var body: some View {
        let canEdit = app.user?.can(ADMIN_UP) == true
        List {
            if let error, c == nil { LoadErrorView(error: error) { Task { await load() } } }
            if c == nil && error == nil { LoadingRow() }
            if let c {
                if c["active"].bool == false {
                    Callout(text: t("x.deactivatedEverythingHereIsKeptBut"), tone: .normal)
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                }
                Section(t("x.contact")) {
                    if let p = c["phone"].nonEmpty {
                        PhoneMenu(phone: p) { KV(k: t("common.phone"), v: p, tone: Brand.b600) }
                    } else { KV(k: t("common.phone"), v: "—") }
                    KV(k: t("common.email"), v: c["email"].nonEmpty ?? "—")
                    KV(k: t("x.customerSince"), v: c["createdAt"].date.map(Fmt.date) ?? "—")
                    KV(k: t("x.lifetimePaid"), v: Fmt.moneyUI(totalPaid(c)))
                    KV(k: t("dash.outstanding"), v: Fmt.moneyUI(outstanding(c)), tone: outstanding(c) > 0 ? Brand.warn : nil)
                    if let n = c["notes"].nonEmpty { Text(n).font(.footnote).foregroundStyle(.secondary) }
                }

                Section {
                    let addresses = c["addresses"].array.sorted { ($0["isPrimary"].truthy ? 1 : 0) > ($1["isPrimary"].truthy ? 1 : 0) }
                    if addresses.isEmpty { Text(t("x.noAddressOnFileYet")).foregroundStyle(.secondary) }
                    ForEach(addresses.rows()) { a in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(a["label"].str).font(.subheadline.weight(.semibold))
                                if a["isPrimary"].truthy { Tag(text: t("x.primary"), bg: Brand.b50, fg: Brand.b600) }
                                if a["mapUrl"].nonEmpty != nil { Tag(text: t("addr.pin"), bg: Brand.b50, fg: Brand.b600) }
                            }
                            let line = [a["line1"], a["line2"], a["city"], a["postcode"], a["state"]].compactMap(\.nonEmpty).joined(separator: ", ")
                            AddressMenu(address: addressLine(a.json), mapUrl: a["mapUrl"].nonEmpty) { Text(line).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading) }
                            if let n = a["accessNotes"].nonEmpty { Label(n, systemImage: "key").font(.caption).foregroundStyle(.secondary) }
                        }
                        .swipeActions(edge: .trailing) {
                            if canEdit {
                                Button(t("common.delete"), role: .destructive) { deletingAddress = a.json }.tint(.red)
                                Button(t("common.edit")) { editingAddress = a.json }.tint(Brand.b600)
                            }
                        }
                        .contextMenu {
                            if canEdit {
                                if !a["isPrimary"].truthy { Button(t("x.makePrimary")) { Task { await makePrimary(a.json) } } }
                                Button(t("common.edit")) { editingAddress = a.json }
                                Button(t("x.remove"), role: .destructive) { deletingAddress = a.json }
                            }
                        }
                        .opacity(busyId == a.id ? 0.5 : 1)
                    }
                } header: {
                    HStack { Text(t("x.serviceAddresses")); Spacer(); if canEdit { Button(t("common.add")) { addingAddress = true }.font(.caption) } }
                } footer: { if canEdit && !c["addresses"].array.isEmpty { Text(t("x.swipeOrPressAndHoldAn")) } }

                Section("\(t("nav.jobs")) (\(c["jobs"].array.count))") {
                    if c["jobs"].array.isEmpty { Text(t("common.empty")).foregroundStyle(.secondary) }
                    ForEach(Array(c["jobs"].array.prefix(10)).rows()) { j in
                        NavigationLink(value: Route.job(j.id)) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(j["ref"].str).font(.subheadline.weight(.medium))
                                    Text(j["scheduledAt"].date.map(Fmt.dateTime) ?? "").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 3) {
                                    MoneyText(cents: j["revenueCents"].i).font(.caption).foregroundStyle(.secondary)
                                    StatusBadge(status: j["status"].str, label: t("job.status.\(j["status"].str)"))
                                }
                            }
                        }
                    }
                }

                Section("\(t("nav.invoices")) (\(c["invoices"].array.count))") {
                    if c["invoices"].array.isEmpty { Text(t("common.empty")).foregroundStyle(.secondary) }
                    ForEach(Array(c["invoices"].array.prefix(10)).rows()) { i in
                        NavigationLink(value: Route.invoice(i.id)) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(i["ref"].str).font(.subheadline.weight(.medium))
                                    Text(i["issuedAt"].date.map(Fmt.date) ?? "").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 3) {
                                    MoneyText(cents: invoiceSub(i.json)).font(.caption).foregroundStyle(.secondary)
                                    StatusBadge(status: i["status"].str, label: t("inv.status.\(i["status"].str)"))
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(c?["name"].str ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let c, canEdit {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button { editing = true } label: { Label(t("common.edit"), systemImage: "pencil") }
                        Button { newBooking = true } label: { Label(t("x.newBooking"), systemImage: "calendar.badge.plus") }
                        Button { Task { await setActive(c["active"].bool == false) } } label: {
                            Label(c["active"].bool == false ? t("x.reactivate") : t("x.deactivate"), systemImage: c["active"].bool == false ? "arrow.uturn.backward" : "pause.circle")
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
        }
        .loads(load)
        .sheet(isPresented: $editing) { if let c { CustomerFormView(initial: c) { _ in Task { await load() } } } }
        .sheet(isPresented: $addingAddress) { AddressFormView(customerId: id, initial: nil) { Task { await load() } } }
        .sheet(isPresented: $newBooking) { BookingFormView(presetCustomerId: id, onDone: { Task { await load() } }) }
        .sheet(item: Binding(get: { editingAddress.map { Row($0) } }, set: { editingAddress = $0?.json })) { r in
            AddressFormView(customerId: id, initial: r.json) { Task { await load() } }
        }
        .sheet(item: Binding(get: { deletingAddress.map { Row($0) } }, set: { deletingAddress = $0?.json })) { r in
            ConfirmDeleteSheet(title: t("x.removeThisAddress"), action: "customers.deleteAddress", input: ["addressId": .string(r.id)], removes: true,
                               message: t("x.isRemovedFromSRecordN", "\(r["label"].str)", "\(r["line1"].str)", "\(c?["name"].str ?? "")"),
                               onDone: { Task { await load() } })
        }
    }

    /// customers/[id] "Lifetime paid": payments less refunds.
    private func totalPaid(_ c: JSON) -> Int {
        c["payments"].array.reduce(0) { $0 + ($1["isRefund"].truthy ? -$1["amountCents"].i : $1["amountCents"].i) }
    }

    /// customers/[id] "Outstanding", exactly as the page adds it up: line items
    /// less discount (no tax), less what was paid, never below zero, VOID skipped.
    private func outstanding(_ c: JSON) -> Int {
        c["invoices"].array.reduce(0) { a, i in
            let sub = invoiceSub(i)
            let paid = i["payments"].array.reduce(0) { $0 + ($1["isRefund"].truthy ? -$1["amountCents"].i : $1["amountCents"].i) }
            return i["status"].str == "VOID" ? a : a + max(0, sub - paid)
        }
    }

    private func invoiceSub(_ i: JSON) -> Int {
        i["items"].array.reduce(0) { $0 + $1["qty"].i * $1["priceCents"].i } - i["discountCents"].i
    }

    private func load() async {
        do { c = try await API.shared.call("customers.get", ["customerId": .string(id)]); error = nil }
        catch { self.error = error.localizedDescription }
    }

    private func makePrimary(_ a: JSON) async {
        busyId = a.id
        do {
            try await API.shared.call("customers.updateAddress", ["addressId": .string(a.id), "isPrimary": true])
            toast(t("x.isNowThePrimaryAddress", "\(a["label"].str)"))
            await load()
        } catch { toast(humanError(error.localizedDescription), error: true) }
        busyId = nil
    }

    private func setActive(_ active: Bool) async {
        guard let c else { return }
        do {
            try await API.shared.call("customers.update", ["customerId": .string(c.id), "active": .bool(active)])
            toast(active ? t("x.reactivated", "\(c["name"].str)") : t("x.deactivatedHistoryKept", "\(c["name"].str)"))
            await load()
        } catch { toast(humanError(error.localizedDescription), error: true) }
    }
}
