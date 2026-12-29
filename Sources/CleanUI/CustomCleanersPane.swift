import SwiftUI
import AppKit
import UniformTypeIdentifiers
import CleanCore

// Settings › Your Cleaners (the user's own cleaners), Settings › Cleaner Options (options for the
// built-ins and the minimums), and the sheets they open.

/// The home folder the folder rules use (the real one; the same as the runner's).
@MainActor
enum UserHome {
    static var path: String = {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir { return String(cString: dir) }
        return NSHomeDirectory()
    }()
}

// MARK: - Minimums

/// The choices of "skip when it would free less than" (decimal, like the panel's sizes).
public enum MinimumChoice {
    public static let values: [Int64?] = [nil, 100_000_000, 200_000_000, 500_000_000, 1_000_000_000, 2_000_000_000, 5_000_000_000]

    public static func title(_ v: Int64?) -> String {
        guard let v else { return "Always run" }
        return v >= 1_000_000_000 ? "\(v / 1_000_000_000) GB" : "\(v / 1_000_000) MB"
    }

    /// The nearest offered value at or below `v` (a value read from a recipe or a newer version).
    public static func snapped(_ v: Int64?) -> Int64? {
        guard let v, v > 0 else { return nil }
        return values.compactMap { $0 }.last { $0 <= v } ?? values[1]
    }
}

// MARK: - Recipe files

enum RecipeFiles {
    static var type: UTType { UTType(filenameExtension: CustomCleanerRecipe.fileExtension, conformingTo: .json) ?? .json }

    @MainActor
    static func export(_ cleaners: [CustomCleaner], minimums: [CleanerID: Int64], suggestedName: String) -> String? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = "\(suggestedName).\(CustomCleanerRecipe.fileExtension)"
        panel.message = "A recipe holds what the cleaners do, never whether a command was run by hand."
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            try CustomCleanerRecipe(cleaners: cleaners, minimums: minimums).data().write(to: url, options: .atomic)
            return nil
        } catch {
            return "Could not save the recipe: \(error.localizedDescription)"
        }
    }

    /// Asks for a recipe file and reads it. nil when cancelled.
    @MainActor
    static func pick() -> Result<CustomCleanerRecipe, Error>? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [type, .json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose a CleanMyMini recipe. You see what it does before anything is added."
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            let data = try Data(contentsOf: url)
            return .success(try CustomCleanerRecipe.read(data))
        } catch {
            return .failure(error)
        }
    }

    @MainActor
    static func chooseFolder(startingAt folder: String) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.showsHiddenFiles = true
        panel.prompt = "Choose"
        panel.message = "Choose the folder whose contents this cleaner removes. The folder itself stays."
        let rules = CustomFolderRules(home: UserHome.path)
        if let start = rules.expanded(folder) { panel.directoryURL = URL(fileURLWithPath: start) }
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let path = url.path
        let home = UserHome.path
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}

// MARK: - Your Cleaners pane

/// One edit in progress: a new cleaner or an existing one.
struct CustomEdit: Identifiable {
    let id = UUID()
    var cleaner: CustomCleaner
    var isNew: Bool
}

/// A read recipe waiting for the user's confirmation.
struct RecipeReview: Identifiable {
    let id = UUID()
    var recipe: CustomCleanerRecipe
}

struct CustomCleanersPane: View {
    let state: AppState
    let actions: any AppActions
    var toolInfo: ToolInfo? = nil
    var navigation: SettingsNavigation? = nil
    @State private var editing: CustomEdit?
    @State private var deleting: CustomCleaner?
    @State private var review: RecipeReview?
    @State private var problem: String?
    @State private var scriptFor: CleanerID?

    static let rowHeight: CGFloat = 40
    static let visibleRows = 5

    private var cleaners: [CustomCleaner] { state.settings.customCleaners }
    private var full: Bool { cleaners.count >= CustomCleaner.maximumCount }

    var body: some View {
        Form {
            Section {
                SettingRow(.customCleaners) { list }
            } header: {
                HStack {
                    Text("Your cleaners")
                    Spacer()
                    Text("\(cleaners.count) of \(CustomCleaner.maximumCount)").monospacedDigit()
                }
            } footer: {
                HStack(spacing: 8) {
                    Button("Add Cleaner…") { editing = CustomEdit(cleaner: CustomCleaner(name: ""), isNew: true) }
                        .disabled(full)
                    Button("Import…") { importRecipe() }
                        .disabled(full)
                    Button("Export All…") { export(cleaners, name: "My cleaners") }
                        .disabled(cleaners.isEmpty)
                    Spacer()
                    if full { Text("The limit is \(CustomCleaner.maximumCount).").font(.caption).foregroundStyle(.secondary) }
                }
            }
            Section("Safety") {
                SettingRow(.customRules) {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(Texts.customFolderRulesSummary, systemImage: "folder.badge.minus")
                        Label(Texts.customCommandRulesSummary, systemImage: "terminal")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .settingsFormStyle()
        .sheet(item: $editing) { edit in
            CustomCleanerEditor(original: edit.cleaner, isNew: edit.isNew,
                                minimum: state.settings.minimum(edit.cleaner.id),
                                others: cleaners.filter { $0.id != edit.cleaner.id },
                                onSave: { saved, minimum in save(saved, minimum: minimum, isNew: edit.isNew) },
                                onCancel: { editing = nil })
        }
        .sheet(item: $review) { r in
            RecipeImportSheet(recipe: r.recipe, existing: cleaners, onAdd: { add($0) }, onCancel: { review = nil })
        }
        .alert(item: Binding(get: { deleting.map { DeleteRequest(cleaner: $0) } }, set: { if $0 == nil { deleting = nil } })) { req in
            Alert(title: Text("Delete “\(req.cleaner.name)”?"),
                  message: Text("Its past cleans stay in History, under this name."),
                  primaryButton: .destructive(Text("Delete")) { delete(req.cleaner) },
                  secondaryButton: .cancel())
        }
        .alert("Recipe", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: {
            Text(problem ?? "")
        }
        .modifier(ScriptSheet(state: state, toolInfo: toolInfo, navigation: navigation, scriptFor: $scriptFor, pane: .custom))
        .onChange(of: navigation?.customEditRequest, initial: true) { _, request in
            guard let request else { return }
            navigation?.customEditRequest = nil
            if request == "new" {
                editing = CustomEdit(cleaner: CustomCleaner(name: ""), isNew: true)
            } else if request.hasPrefix("import:") {
                let path = String(request.dropFirst("import:".count))
                do {
                    review = RecipeReview(recipe: try CustomCleanerRecipe.read(Data(contentsOf: URL(fileURLWithPath: path))))
                } catch {
                    problem = (error as? CustomCleanerRecipe.ReadError)?.description ?? "This file could not be read: \(error.localizedDescription)"
                }
            } else if let c = state.settings.custom(CleanerID(request)) {
                editing = CustomEdit(cleaner: c, isNew: false)
            }
        }
    }

    @ViewBuilder private var list: some View {
        if cleaners.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("No cleaners of your own yet").font(.callout.weight(.medium))
                Text(Texts.customEmptyHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
        } else {
            let rows = VStack(spacing: 0) {
                ForEach(cleaners) { c in
                    row(c)
                    if c.id != cleaners.last?.id { Divider() }
                }
            }
            if cleaners.count > Self.visibleRows {
                ScrollView { rows }
                    .frame(height: CGFloat(Self.visibleRows) * (Self.rowHeight + 1))
                    .scrollBounceBehavior(.basedOnSize)
            } else {
                rows
            }
        }
    }

    private func row(_ c: CustomCleaner) -> some View {
        let isOn = Binding(
            get: { state.settings.enabledCleaners.contains(c.id) },
            set: { on in
                var s = state.settings
                if on { s.enabledCleaners.insert(c.id) } else { s.enabledCleaners.remove(c.id) }
                actions.updateSettings(SettingsRules.validated(s))
            })
        return HStack(spacing: 8) {
            Image(systemName: c.kind == .emptyFolder ? "folder.badge.minus" : "terminal")
                .foregroundStyle(.secondary)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(c.name).font(.callout.weight(.medium)).lineLimit(1)
                Text(Texts.customRowDetail(c, minimum: state.settings.minimum(c.id)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(c.summary)
            }
            Spacer(minLength: 6)
            if c.kind == .command && !c.ranByHand {
                Text("not run by hand yet")
                    .font(.caption)
                    .foregroundStyle(Color.warningText)
                    .help(Texts.notRunByHandHelp)
            }
            Toggle(c.name, isOn: isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
            Menu {
                Button("Edit…") { editing = CustomEdit(cleaner: c, isNew: false) }
                Button("Duplicate") { duplicate(c) }.disabled(full)
                if toolInfo?.script != nil { Button(Texts.showScriptButton) { scriptFor = c.id } }
                Button("Export…") { export([c], name: c.name) }
                Divider()
                Button("Delete…", role: .destructive) { deleting = c }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Edit, duplicate, export or delete \(c.name)")
            .accessibilityLabel("Actions for \(c.name)")
        }
        .frame(height: Self.rowHeight)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { editing = CustomEdit(cleaner: c, isNew: false) }
    }

    // MARK: Changes

    private func save(_ c: CustomCleaner, minimum: Int64?, isNew: Bool) {
        var s = state.settings
        if let i = s.customCleaners.firstIndex(where: { $0.id == c.id }) {
            s.customCleaners[i] = c
        } else {
            guard s.customCleaners.count < CustomCleaner.maximumCount else { editing = nil; return }
            s.customCleaners.append(c)
            // A new folder cleaner starts on; a new command starts on too, but stays out of
            // automatic cleaning until it ran by hand.
            s.enabledCleaners.insert(c.id)
        }
        s.setMinimum(c.id, minimum)
        actions.updateSettings(SettingsRules.validated(s))
        editing = nil
    }

    private func duplicate(_ c: CustomCleaner) {
        var copy = c
        copy.id = CustomCleaner.newID()
        copy.name = String((c.name + " copy").prefix(60))
        copy.ranByHand = false
        // Two cleaners never empty the same folder: the copy opens in the editor to change it.
        editing = CustomEdit(cleaner: copy, isNew: true)
    }

    private func delete(_ c: CustomCleaner) {
        var s = state.settings
        s.removeCustom(c.id)
        actions.updateSettings(s)
        deleting = nil
    }

    private func add(_ imported: [(CustomCleaner, Int64?)]) {
        var s = state.settings
        for (c, minimum) in imported where s.customCleaners.count < CustomCleaner.maximumCount {
            s.customCleaners.append(c)
            // Imported commands start off and unproven; folders that pass the rules start on.
            if c.kind == .emptyFolder { s.enabledCleaners.insert(c.id) }
            s.setMinimum(c.id, MinimumChoice.snapped(minimum))
        }
        actions.updateSettings(SettingsRules.validated(s))
        review = nil
    }

    private func importRecipe() {
        guard let result = RecipeFiles.pick() else { return }
        switch result {
        case .success(let recipe): review = RecipeReview(recipe: recipe)
        case .failure(let error):
            problem = (error as? CustomCleanerRecipe.ReadError)?.description ?? "This file could not be read: \(error.localizedDescription)"
        }
    }

    private func export(_ list: [CustomCleaner], name: String) {
        var minimums: [CleanerID: Int64] = [:]
        for c in list { if let m = state.settings.minimum(c.id) { minimums[c.id] = m } }
        if let error = RecipeFiles.export(list, minimums: minimums, suggestedName: name) { problem = error }
    }
}

private struct DeleteRequest: Identifiable {
    let cleaner: CustomCleaner
    var id: CleanerID { cleaner.id }
}

// MARK: - Editor

struct CustomCleanerEditor: View {
    let original: CustomCleaner
    let isNew: Bool
    let others: [CustomCleaner]
    let onSave: (CustomCleaner, Int64?) -> Void
    let onCancel: () -> Void
    @State private var draft: CustomCleaner
    @State private var minimum: Int64?
    @State private var busyText: String
    @State private var ageOn: Bool
    @State private var patternOn: Bool

    init(original: CustomCleaner, isNew: Bool, minimum: Int64?, others: [CustomCleaner],
         onSave: @escaping (CustomCleaner, Int64?) -> Void, onCancel: @escaping () -> Void) {
        self.original = original
        self.isNew = isNew
        self.others = others
        self.onSave = onSave
        self.onCancel = onCancel
        _draft = State(initialValue: original)
        _minimum = State(initialValue: MinimumChoice.snapped(minimum))
        _busyText = State(initialValue: original.busyProcessNames.joined(separator: ", "))
        _ageOn = State(initialValue: original.olderThanDays != nil)
        _patternOn = State(initialValue: !(original.namePattern ?? "").isEmpty)
    }

    static let width: CGFloat = 540

    /// The cleaner as it would be saved.
    private var result: CustomCleaner {
        var c = draft
        c.name = c.name.trimmingCharacters(in: .whitespaces)
        c.olderThanDays = ageOn ? (c.olderThanDays ?? 30) : nil
        c.namePattern = patternOn ? c.namePattern?.trimmingCharacters(in: .whitespaces) : nil
        if c.namePattern?.isEmpty == true { c.namePattern = nil }
        c.previewCommand = c.previewCommand?.trimmingCharacters(in: .whitespacesAndNewlines)
        if c.previewCommand?.isEmpty == true { c.previewCommand = nil }
        c.busyProcessNames = CustomCleaner.parseProcessNames(busyText)
        if c.kind == .emptyFolder { c.ranByHand = false }
        // A changed command must be run by hand again before it joins automatic cleaning.
        if !isNew, c.commandChanged(from: original) { c.ranByHand = false }
        if isNew { c.ranByHand = false }
        return c
    }

    private var refusal: CustomFolderRefusal? {
        guard draft.kind == .emptyFolder, !draft.folder.isEmpty else { return nil }
        return CustomFolderRules(home: UserHome.path).check(
            draft.folder, buildFolderConfirmed: draft.isBuildFolder,
            otherFolders: others.filter { $0.kind == .emptyFolder }.map { ($0.name, $0.folder) })
    }

    private var problem: String? {
        result.basicProblem() ?? refusal?.message
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(isNew ? "New cleaner" : "Edit cleaner")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 20)
                .padding(.top, 16)
            Form {
                Section {
                    TextField("Name", text: $draft.name, prompt: Text("Gradle cache"))
                    Picker("Kind", selection: $draft.kind) {
                        ForEach(CustomCleanerKind.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                if draft.kind == .emptyFolder { folderSection } else { commandSection }
                Section {
                    TextField("Busy while running", text: $busyText, prompt: Text("Process names, like gradle, java"))
                        .help("Process names, separated by commas. While one runs, CleanMyMini asks before this step.")
                    Picker("Skip when it would free less than", selection: $minimum) {
                        ForEach(MinimumChoice.values, id: \.self) { Text(MinimumChoice.title($0)).tag($0) }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                if let problem {
                    Label(problem, systemImage: refusal != nil ? "hand.raised.fill" : "info.circle")
                        .font(.caption)
                        .foregroundStyle(refusal != nil ? Color.red : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("customEditorProblem")
                }
                Spacer(minLength: 12)
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Add" : "Save") { onSave(result, minimum) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(problem != nil)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
        .frame(width: Self.width)
    }

    @ViewBuilder private var folderSection: some View {
        Section {
            LabeledContent("Folder") {
                HStack(spacing: 6) {
                    TextField("Folder", text: $draft.folder, prompt: Text("~/.gradle/caches"))
                        .labelsHidden()
                        .font(.system(.body, design: .monospaced))
                    Button("Choose…") {
                        if let f = RecipeFiles.chooseFolder(startingAt: draft.folder.isEmpty ? "~" : draft.folder) { draft.folder = f }
                    }
                }
            }
            HStack {
                Toggle("Only items not changed for", isOn: $ageOn)
                Spacer()
                if ageOn {
                    Text("\(draft.olderThanDays ?? 30) days").monospacedDigit().foregroundStyle(.secondary)
                    Stepper("Days", value: Binding(get: { draft.olderThanDays ?? 30 },
                                                   set: { draft.olderThanDays = min(max($0, 1), 3650) }),
                            in: CustomCleaner.ageRange)
                        .labelsHidden()
                }
            }
            HStack {
                Toggle("Only names matching", isOn: $patternOn)
                Spacer()
                if patternOn {
                    TextField("Pattern", text: Binding(get: { draft.namePattern ?? "" }, set: { draft.namePattern = $0 }),
                              prompt: Text("*.log"))
                        .labelsHidden()
                        .frame(width: 160)
                }
            }
            if refusal?.rule == .gitRoot || draft.isBuildFolder {
                Toggle("This is a build folder: everything in it can be rebuilt", isOn: $draft.isBuildFolder)
            }
        } header: {
            Text("Empty a folder")
        } footer: {
            if refusal == nil, !draft.folder.isEmpty {
                FormFooter("The items inside are removed; the folder stays. Links are removed as links, never followed. Checked again before every run.")
            }
        }
    }

    @ViewBuilder private var commandSection: some View {
        Section {
            Label(Texts.commandWarning, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $draft.command)
                .font(.system(.body, design: .monospaced))
                .frame(height: 40)
                .scrollContentBackground(.hidden)
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.quaternary))
                .accessibilityLabel("Command")
            LabeledContent("Preview command") {
                TextField("Preview command", text: Binding(get: { draft.previewCommand ?? "" }, set: { draft.previewCommand = $0 }),
                          prompt: Text("Optional: lists what it would remove"))
                    .labelsHidden()
                    .font(.system(.body, design: .monospaced))
            }
            HStack {
                Text("Stop it after")
                Spacer()
                Text("\(draft.timeoutMinutes) min").monospacedDigit().foregroundStyle(.secondary)
                Stepper("Minutes", value: $draft.timeoutMinutes, in: CustomCleaner.timeoutRange).labelsHidden()
            }
        } header: {
            Text("Run a command")
        }
    }
}

// MARK: - Import review

struct RecipeImportSheet: View {
    let recipe: CustomCleanerRecipe
    let existing: [CustomCleaner]
    let onAdd: ([(CustomCleaner, Int64?)]) -> Void
    let onCancel: () -> Void

    private struct Entry: Identifiable {
        let id: CleanerID
        let cleaner: CustomCleaner
        let minimum: Int64?
        let problem: String?
    }

    private var entries: [Entry] {
        var accepted: [CustomCleaner] = existing
        var out: [Entry] = []
        for (c, minimum) in recipe.importedCleaners() {
            var problem = c.basicProblem()
            if problem == nil, c.kind == .emptyFolder {
                problem = CustomFolderRules(home: UserHome.path).check(
                    c.folder, buildFolderConfirmed: c.isBuildFolder,
                    otherFolders: accepted.filter { $0.kind == .emptyFolder }.map { ($0.name, $0.folder) })?.message
            }
            if problem == nil, accepted.count >= CustomCleaner.maximumCount {
                problem = "No room: you have \(CustomCleaner.maximumCount) cleaners already."
            }
            if problem == nil { accepted.append(c) }
            out.append(Entry(id: c.id, cleaner: c, minimum: minimum, problem: problem))
        }
        return out
    }

    var body: some View {
        let list = entries
        let ok = list.filter { $0.problem == nil }
        VStack(alignment: .leading, spacing: 12) {
            Text("Add from a recipe?").font(.headline)
            Text("This is exactly what the recipe would add. Read the folders and commands before you add them.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(list) { e in entryView(e) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 300)
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button(ok.count == 1 ? "Add 1 Cleaner" : "Add \(ok.count) Cleaners") {
                    onAdd(ok.map { ($0.cleaner, $0.minimum) })
                }
                .keyboardShortcut(.defaultAction)
                .disabled(ok.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 540)
    }

    private func entryView(_ e: Entry) -> some View {
        let c = e.cleaner
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: c.kind == .emptyFolder ? "folder.badge.minus" : "terminal").foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(c.name).font(.callout.weight(.semibold))
                Text(c.kind.title).font(.caption).foregroundStyle(.secondary)
            }
            Text(c.kind == .emptyFolder ? c.folder : c.command)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if c.kind == .emptyFolder, c.olderThanDays != nil || !(c.namePattern ?? "").isEmpty {
                Text(c.summary).font(.caption).foregroundStyle(.secondary)
            }
            if c.kind == .command, let p = c.previewCommand, !p.isEmpty {
                Text("Preview: \(p)").font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
            }
            if !c.busyProcessNames.isEmpty {
                Text("Busy while \(c.busyProcessNames.joined(separator: ", ")) runs").font(.caption).foregroundStyle(.secondary)
            }
            if let m = MinimumChoice.snapped(e.minimum) {
                Text("Skipped when it would free less than \(MinimumChoice.title(m))").font(.caption).foregroundStyle(.secondary)
            }
            Group {
                if let p = e.problem {
                    Label("Not added. \(p)", systemImage: "hand.raised.fill").foregroundStyle(.red)
                } else if c.kind == .command {
                    Label(Texts.importedCommandNote, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                } else {
                    Label("Added switched on. The folder rules are checked again before every run.", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary.opacity(0.5)))
    }
}

// MARK: - Cleaner Options pane

struct CleanerOptionsPane: View {
    let state: AppState
    let actions: any AppActions
    var navigation: SettingsNavigation? = nil
    @State private var editingMinimums = false

    static let xcodeDays = [0, 3, 7, 14, 30]
    static let brewDays = [0, 7, 14, 30, 90]

    var body: some View {
        Form {
            Section {
                optionRow(.xcodeKeepDerived, tool: .xcode) {
                    Picker(SettingsCatalog[.xcodeKeepDerived].title, selection: settingBinding(state, actions, \.xcodeKeepDerivedDays)) {
                        ForEach(Self.xcodeDays, id: \.self) { Text($0 == 0 ? "Off" : "\($0) days").tag($0) }
                    }
                }
                optionRow(.brewPruneAge, tool: .homebrew) {
                    Picker(SettingsCatalog[.brewPruneAge].title, selection: settingBinding(state, actions, \.brewPruneDays)) {
                        ForEach(Self.brewDays, id: \.self) { Text($0 == 0 ? "None" : "\($0) days").tag($0) }
                    }
                }
                optionRow(.pnpmKeepStore, tool: .pnpm) {
                    Toggle(SettingsCatalog[.pnpmKeepStore].title, isOn: settingBinding(state, actions, \.pnpmKeepStore))
                        .toggleStyle(.switch)
                }
            } header: {
                Text("Developer tools")
            } footer: {
                FormFooter("Each option changes the tool’s own command (Script… shows it). Mole’s are under Mole.")
            }
            Section {
                optionRow(.leftoversStaleAfter, tool: .systemLeftovers) {
                    Picker(SettingsCatalog[.leftoversStaleAfter].title,
                           selection: settingBinding(state, actions, \.systemLeftoversStaleDays)) {
                        ForEach(Settings.allowedStaleDays, id: \.self) { Text(Texts.staleAfterTitle($0)).tag($0) }
                    }
                }
                optionRow(.leftoversLogStore, tool: .systemLeftovers) {
                    Toggle(SettingsCatalog[.leftoversLogStore].title, isOn: settingBinding(state, actions, \.systemLeftoversIncludeLogStore))
                        .toggleStyle(.switch)
                }
            } header: {
                Text("System leftovers")
            }
            Section {
                SettingRow(.minimums) {
                    LabeledContent {
                        HStack(spacing: 10) {
                            Text(Texts.minimumsSummary(state.settings))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Button("Choose…") { editingMinimums = true }
                        }
                    } label: {
                        SettingLabel(.minimums)
                    }
                }
            } header: {
                Text("Minimums")
            } footer: {
                FormFooter("Uses each cleaner’s estimate; one without an estimate runs. A cleaner you run on its own always runs.")
            }
        }
        .settingsFormStyle()
        .sheet(isPresented: $editingMinimums) {
            MinimumsSheet(state: state, actions: actions) { editingMinimums = false }
        }
        .onChange(of: navigation?.customEditRequest, initial: true) { _, request in
            guard request == "minimums" else { return }
            navigation?.customEditRequest = nil
            editingMinimums = true
        }
    }

    /// A row with the option's control, or "Not installed" when its tool is missing.
    private func optionRow<Control: View>(_ id: SettingID, tool cleaner: CleanerID, @ViewBuilder control: () -> Control) -> some View {
        SettingRow(id) {
            LabeledContent {
                if let why = state.unavailable[cleaner] {
                    Text(Texts.unavailableLabel(why)).foregroundStyle(.secondary).help(why)
                } else {
                    control()
                        .labelsHidden()
                        .fixedSize()
                        .disabled(!state.settings.enabledCleaners.contains(cleaner))
                        .help(state.settings.enabledCleaners.contains(cleaner) ? "" : "\(cleaner.title) is turned off")
                }
            } label: {
                SettingLabel(id, extraDetail: Texts.optionNote(id, state: state))
            }
        }
    }
}

/// Every cleaner's minimum, one menu each.
struct MinimumsSheet: View {
    let state: AppState
    let actions: any AppActions
    let onDone: () -> Void

    var body: some View {
        let ids = Texts.visibleCleaners(state.unavailable)
        VStack(alignment: .leading, spacing: 10) {
            Text("Skip small steps").font(.headline)
            Text("In a clean of several cleaners, a cleaner whose estimate is under its minimum is skipped and the panel says so.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(ids) { id in
                        HStack(spacing: 8) {
                            Image(systemName: CleanerRow<EmptyView>.icon(id)).foregroundStyle(.secondary).frame(width: 20)
                                .accessibilityHidden(true)
                            Text(id.title).lineLimit(1)
                            Spacer()
                            if let est = state.estimates[id] {
                                Text("now \(Format.bytes(est))").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                            }
                            Picker(id.title, selection: Binding(
                                get: { MinimumChoice.snapped(state.settings.minimum(id)) },
                                set: { v in
                                    var s = state.settings
                                    s.setMinimum(id, v)
                                    actions.updateSettings(s)
                                })) {
                                ForEach(MinimumChoice.values, id: \.self) { Text(MinimumChoice.title($0)).tag($0) }
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                        .padding(.vertical, 4)
                        if id != ids.last { Divider() }
                    }
                }
            }
            .frame(maxHeight: 360)
            HStack {
                Spacer()
                Button("Done", action: onDone).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

// MARK: - Mole's keep list

struct MoleKeepPathsSheet: View {
    let state: AppState
    let actions: any AppActions
    let onDone: () -> Void
    @State private var text: String

    init(state: AppState, actions: any AppActions, onDone: @escaping () -> Void) {
        self.state = state
        self.actions = actions
        self.onDone = onDone
        _text = State(initialValue: state.settings.moleKeepPaths.joined(separator: "\n"))
    }

    private var lines: [String] { text.components(separatedBy: "\n") }
    private var problems: [String] { lines.compactMap(MoleKeepPaths.problem) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Paths Mole keeps").font(.headline)
            Text(Texts.moleKeepExplanation)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text)
                .font(.system(.body, design: .monospaced))
                .frame(height: 140)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
                .accessibilityLabel("Paths, one per line")
            if let first = problems.first {
                Label(first, systemImage: "info.circle").font(.caption).foregroundStyle(.red)
            } else {
                Text("One path per line, starting with ~/ or /. At most \(MoleKeepPaths.maximumCount).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel", action: onDone).keyboardShortcut(.cancelAction)
                Button("Save") {
                    var s = state.settings
                    s.moleKeepPaths = MoleKeepPaths.cleaned(lines)
                    actions.updateSettings(s)
                    onDone()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!problems.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}
