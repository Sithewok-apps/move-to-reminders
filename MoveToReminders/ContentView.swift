import AuthenticationServices
import EventKit
import SwiftUI

struct ContentView: View {
    var body: some View {
        TabView {
            MoveView().tabItem { Label("Move", systemImage: "arrow.right.doc.on.clipboard") }
            TodayView().tabItem { Label("Today", systemImage: "sun.max") }
        }
    }
}

// MARK: - Move

struct ListRow: Identifiable {
    let list: TodoList
    var tasks: [TodoTask]
    var id: String { list.id }
}

@MainActor
final class MoveModel: ObservableObject {
    @Published var rows: [ListRow] = []
    @Published var selected: Set<String> = []
    @Published var includeCompleted = false
    @Published var loading = false
    @Published var working = false
    @Published var progress = ""
    @Published var error: String?
    @Published var finished: String?
    /// True while showing built-in sample lists instead of a Microsoft account.
    @Published var isSample = false
    private var loadID = UUID()

    static let freeLimit = 50
    private let defaults = UserDefaults.standard
    /// The one list a free user may move, and how many of its tasks they've moved.
    var freeListID: String? { defaults.string(forKey: "freeListID") }
    var freeUsed: Int { defaults.integer(forKey: "freeUsed") }

    func load(auth: MicrosoftAuth) async {
        let id = UUID()
        loadID = id
        loading = true
        error = nil
        defer { if loadID == id { loading = false } }
        do {
            let graph = Graph(token: { try await auth.token(forceRefresh: $0) })
            var out: [ListRow] = []
            for list in try await graph.lists() {
                out.append(ListRow(list: list, tasks: try await graph.tasks(in: list)))
            }
            guard loadID == id else { return }
            rows = out
            isSample = false
            selected = selected.intersection(out.map(\.id))
        } catch {
            guard loadID == id else { return }
            self.error = error.localizedDescription
        }
    }

    /// Show built-in sample lists, so the app can be tried without signing in.
    func loadSample() {
        loadID = UUID()
        loading = false
        error = nil
        rows = Sample.rows()
        selected = Set(rows.map(\.id))
        isSample = true
    }

    func newCount(_ row: ListRow, writer: RemindersWriter) -> Int {
        writer.newTasks(row.tasks, includeCompleted: includeCompleted).count
    }

    /// Short status shown next to a list.
    func status(_ row: ListRow, writer: RemindersWriter) -> String {
        let count = newCount(row, writer: writer)
        if count > 0 { return "\(count) to move" }
        if row.tasks.isEmpty { return "empty" }
        if !includeCompleted && row.tasks.allSatisfy(\.isCompleted) { return "only completed tasks" }
        return "all moved"
    }

    /// How many tasks the current selection would move.
    func selectedCount(writer: RemindersWriter) -> Int {
        rows.filter { selected.contains($0.id) }.reduce(0) { $0 + newCount($1, writer: writer) }
    }

    func move(writer: RemindersWriter, isPro: Bool) async {
        working = true
        error = nil
        defer { working = false; progress = "" }
        var total = 0
        var capped = false
        let unlimited = isPro || isSample   // sample lists never use up the free allowance
        do {
            for row in rows where selected.contains(row.id) {
                var tasks = writer.newTasks(row.tasks, includeCompleted: includeCompleted)
                if !unlimited {
                    if let free = freeListID, free != row.id { capped = true; continue }
                    let left = max(0, Self.freeLimit - freeUsed)
                    if tasks.count > left { tasks = Array(tasks.prefix(left)); capped = true }
                    if tasks.isEmpty { continue }
                    defaults.set(row.id, forKey: "freeListID")
                }
                let name = row.list.displayName
                let added = try await writer.copy(tasks, from: row.list) { n in
                    self.progress = "\(name): \(n) of \(tasks.count)"
                }
                if !unlimited { defaults.set(freeUsed + added, forKey: "freeUsed") }
                total += added
            }
            var text = total == 1 ? "Moved 1 task to Reminders." : "Moved \(total) tasks to Reminders."
            if capped { text += " The free version moves one list, up to \(Self.freeLimit) tasks. Unlock Pro to move the rest." }
            finished = text
            objectWillChange.send()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct MoveView: View {
    @StateObject private var auth = MicrosoftAuth()
    @EnvironmentObject private var writer: RemindersWriter
    @StateObject private var store = Store()
    @StateObject private var model = MoveModel()
    @State private var showUnlock = false
    @State private var confirmForget = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    step(1, "Sign in to Microsoft", done: auth.isSignedIn) {
                        Task {
                            do { try await auth.signIn(); await model.load(auth: auth) }
                            catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {}   // user closed the sheet
                            catch { model.error = error.localizedDescription }
                        }
                    }
                    step(2, "Allow access to Reminders", done: writer.hasAccess) {
                        Task {
                            if await !writer.requestAccess() {
                                model.error = "Reminders access is off. Turn it on in Settings → Privacy & Security → Reminders → To Reminders (Full Access)."
                            }
                        }
                    }
                    if !auth.isSignedIn && !model.isSample {
                        Button("Try it with sample lists") { model.loadSample() }
                    }
                } footer: {
                    Text("Read-only: your To Do lists aren't changed. Everything happens on this device; nothing is sent to us.")
                }

                if auth.isSignedIn || model.isSample { listsSection }

                Section {
                    if store.isPro {
                        Label("Pro unlocked: every list, no limit", systemImage: "checkmark.seal.fill")
                    } else {
                        Button { showUnlock = true } label: { Label("Unlock Pro: move every list", systemImage: "lock.open") }
                    }
                    if auth.isSignedIn { Button("Sign out of Microsoft", role: .destructive) { auth.signOut(); model.rows = []; model.isSample = false } }
                    Button("Forget what was moved") { confirmForget = true }
                } footer: {
                    Text("Moved tasks are remembered, so you can run this again later and only new tasks come over. Steps become a checklist in the reminder's notes. Files and categories aren't moved.")
                }
            }
            .navigationTitle("To Reminders")
            .refreshable { if auth.isSignedIn { await model.load(auth: auth) } }
            .task { if auth.isSignedIn && model.rows.isEmpty { await model.load(auth: auth) } }
            .sheet(isPresented: $showUnlock) { UnlockView(store: store) }
            .alert("Something went wrong", isPresented: .init(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
                Button("OK") {}
            } message: { Text(model.error ?? "") }
            .alert("Done", isPresented: .init(get: { model.finished != nil }, set: { if !$0 { model.finished = nil } })) {
                if !store.isPro && model.finished?.contains("Unlock") == true { Button("Unlock Pro") { showUnlock = true } }
                Button("OK") {}
            } message: { Text(model.finished ?? "") }
            .confirmationDialog("Forget what was moved?", isPresented: $confirmForget, titleVisibility: .visible) {
                Button("Forget", role: .destructive) { writer.forgetHistory(); model.objectWillChange.send() }
            } message: {
                Text("Running again will then copy everything again, into new lists. Nothing in Reminders is deleted.")
            }
        }
    }

    @ViewBuilder private var listsSection: some View {
        Section {
            if model.loading && model.rows.isEmpty {
                HStack { ProgressView(); Text("Reading your To Do lists…").foregroundStyle(.secondary) }
            } else if model.rows.isEmpty {
                Text("No lists found. Pull down to try again.").foregroundStyle(.secondary)
            }
            ForEach(model.rows) { row in
                let count = model.newCount(row, writer: writer)
                Button {
                    if model.selected.contains(row.id) { model.selected.remove(row.id) } else { model.selected.insert(row.id) }
                } label: {
                    HStack {
                        Image(systemName: model.selected.contains(row.id) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(model.selected.contains(row.id) ? Color.accentColor : .secondary)
                        Text(row.list.wellknownListName == "defaultList" ? "Tasks" : row.list.displayName).foregroundStyle(.primary)
                        Spacer()
                        Text(model.status(row, writer: writer)).foregroundStyle(.secondary).font(.subheadline)
                    }
                }
                .disabled(count == 0)
            }
            Toggle("Include completed tasks", isOn: $model.includeCompleted)
            Button {
                Task { await model.move(writer: writer, isPro: store.isPro) }
            } label: {
                HStack {
                    if model.working { ProgressView(); Text(model.progress.isEmpty ? "Moving…" : model.progress) }
                    else { Text("Move to Reminders").bold() }
                }
                .frame(maxWidth: .infinity)
            }
            .disabled(model.selectedCount(writer: writer) == 0 || !writer.hasAccess || model.working || model.loading)
        } header: {
            Text("3. Pick lists to move")
        } footer: {
            if model.isSample && !auth.isSignedIn { Text("These are sample lists. Sign in to Microsoft to move your own.") }
            else if !store.isPro { Text("Free: one list, up to \(MoveModel.freeLimit) tasks.") }
        }
    }

    private func step(_ n: Int, _ title: String, done: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Image(systemName: done ? "checkmark.circle.fill" : "\(n).circle")
                    .foregroundStyle(done ? .green : Color.accentColor).font(.title3)
                Text(title).foregroundStyle(.primary)
            }
        }
        .disabled(done)
    }
}

struct UnlockView: View {
    @ObservedObject var store: Store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Image(systemName: "checklist").font(.system(size: 56)).foregroundStyle(Color.accentColor)
                Text("Move to Reminders Pro").font(.title2.bold())
                VStack(alignment: .leading, spacing: 10) {
                    Label("Move every list, not just one", systemImage: "list.bullet")
                    Label("No task limit", systemImage: "infinity")
                    Label("Run it again any time for new tasks", systemImage: "arrow.clockwise")
                    Label("Pay once, no subscription", systemImage: "checkmark.seal")
                }
                Spacer()
                if store.isPro {
                    Text("Unlocked. Thank you!").font(.headline)
                } else if let product = store.product {
                    Button { Task { await store.buy() } } label: {
                        Text("Unlock for \(product.displayPrice)").bold().frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(store.buying)
                } else {
                    ProgressView("Connecting to the App Store…")
                }
                Button("Restore purchase") { Task { await store.restore() } }
            }
            .padding(24)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .alert(store.message ?? "", isPresented: .init(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) {
                Button("OK") {}
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Today

struct TodayView: View {
    @EnvironmentObject private var writer: RemindersWriter
    @State private var items: [EKReminder] = []
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if !writer.hasAccess {
                    Button("Allow access to Reminders") { Task { if await writer.requestAccess() { await reload() } } }
                } else if items.isEmpty {
                    Text("Nothing due today. 🎉").foregroundStyle(.secondary)
                }
                ForEach(items, id: \.calendarItemIdentifier) { r in
                    Button {
                        do { try writer.toggle(r); Task { await reload() } } catch { self.error = error.localizedDescription }
                    } label: {
                        HStack(alignment: .firstTextBaseline) {
                            Image(systemName: r.isCompleted ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(Color(cgColor: r.calendar.cgColor))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.title ?? "").foregroundStyle(.primary)
                                Text(label(r)).font(.caption).foregroundStyle(isOverdue(r) ? .red : .secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Today")
            .task { await reload() }
            .refreshable { await reload() }
            .onChange(of: writer.hasAccess) { Task { await reload() } }
            .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in Task { await reload() } }
            .alert("Couldn't update", isPresented: .init(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK") {}
            } message: { Text(error ?? "") }
        }
    }

    private func reload() async {
        guard writer.hasAccess else { return }
        items = await writer.dueToday()
    }

    private func dueDate(_ r: EKReminder) -> Date? { r.dueDateComponents.flatMap { Calendar.current.date(from: $0) } }

    private func isOverdue(_ r: EKReminder) -> Bool {
        guard let d = dueDate(r) else { return false }
        return d < Calendar.current.startOfDay(for: Date())
    }

    private func label(_ r: EKReminder) -> String {
        let list = r.calendar.title
        guard let d = dueDate(r) else { return list }
        if isOverdue(r) { return "\(list) · overdue since \(d.formatted(.dateTime.month().day()))" }
        return r.dueDateComponents?.hour != nil ? "\(list) · \(d.formatted(date: .omitted, time: .shortened))" : list
    }
}
