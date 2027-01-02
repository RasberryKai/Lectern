import AppKit
import LecternCore
import Observation
import os
import SwiftUI

nonisolated struct LectureRef: Codable, Hashable, Sendable, Identifiable {
    var id: UUID { lectureID }
    var moduleID: UUID
    var lectureID: UUID
}

nonisolated enum SidebarItem: Hashable {
    case overview
    case interlude
    case flashcards
    case module(UUID)
    case export(UUID, lectureID: UUID? = nil)
    case flashcardExport(UUID)
}

/// Files picked or dropped together, shown in the import sheet before they are merged into one lecture.
nonisolated struct PendingPDFImport: Identifiable, Sendable {
    nonisolated struct File: Identifiable, Sendable {
        let id = UUID()
        let edit: LecturePDFEdit
        let pageCount: Int
        let problem: String?

        var filename: String {
            switch edit {
            case .existing(let part, _): part.filename
            case .add(let url): url.lastPathComponent
            }
        }
    }
    enum Target: Sendable {
        case newLecture(slot: Int)
        case edit(lectureID: UUID, title: String, existingParts: [LecturePDFPart])
    }
    let id = UUID()
    let moduleID: UUID
    let target: Target
    var files: [File]
    var name: String
}

/// One library per app: one store, one runner (global AI concurrency), one service.
@Observable
final class AppModel {
    static let shared = AppModel()

    enum Phase: Equatable { case loading, ready, failed(String) }
    enum BackupStatus: Equatable { case saving, saved(URL), failed(String) }
    enum BackupImportStatus: Equatable { case preparing, readyToRestore, restored(URL), failed(String) }

    let store: LibraryStore
    let runner: JobRunner
    let imports: ImportQueue
    let backgroundChats = BackgroundChats()
    let library: LibraryService
    let keychain: KeychainStore
    let settingsStore = AISettingsStore()
    private let providerConfiguration: ProviderConfiguration
    private let isPerformanceFixture: Bool
    private let invalidPerformanceFixture: Bool

    private(set) var phase: Phase = .loading
    private(set) var dashboard: DashboardSnapshot? = nil
    private var lectureRowsByModule: [UUID: [LectureRowSummary]] = [:]
    private(set) var studyCatalog = StudyCatalog()
    private(set) var studyNow = Date()
    private(set) var studyPlan = StudyCatalog().plan()
    private(set) var studyLoading = true
    private(set) var studyShuffleSeed = UInt64.random(in: .min ... .max)
    private(set) var studySession: StudySessionModel?
    private(set) var studyError: String?
    private(set) var modules: [Module] = []
    private(set) var settings: AISettings = .default
    private(set) var settingsLoaded = false
    private(set) var backupStatus: BackupStatus?
    private(set) var backupImportStatus: BackupImportStatus?
    private(set) var backupRestoreNeedsRetry = false
    private(set) var apiKeySaved = false
    private(set) var bootstrapReport: BootstrapReport? = nil
    var showBootstrapReport = false
    var renamingLecture: LectureRef?
    var movingLecture: LectureRef?
    var activeLecture: LectureRef?
    private(set) var leavingLecture = false
    var selection: SidebarItem = .overview
    var errorMessage: String? = nil
    var showSettings = false
    var showStudySettingsOnOpen = false
    var showLibrarySettingsOnOpen = false
    var adhdModeEnabled = UserDefaults.standard.bool(forKey: "lectern.adhdMode") {
        didSet {
            UserDefaults.standard.set(adhdModeEnabled, forKey: "lectern.adhdMode")
            if !adhdModeEnabled {
                for window in lectureWindows.values { window.clearAskActivity() }
            }
        }
    }
    var adhdModeActivity = UserDefaults.standard.string(forKey: "lectern.adhdModeActivity")
        .flatMap(AskWaitPreference.init(rawValue:)) ?? .random {
        didSet { UserDefaults.standard.set(adhdModeActivity.rawValue, forKey: "lectern.adhdModeActivity") }
    }
    var showNewModule = false
    var pendingPracticeTopicID: UUID?
    let knowledgeWriter = KnowledgeWriter()
    var notesModuleID: UUID?
    var settingsModuleID: UUID? = nil
    var topicModuleID: UUID?
    var choosingTopicLectures: UUID?
    @ObservationIgnored private var topicControllers: [UUID: TopicController] = [:]
    private(set) var topicRecoveryComplete = false
    func topics(_ id: UUID) -> TopicController {
        if let existing = topicControllers[id] { return existing }
        let controller = TopicController(moduleID: id)
        controller.imports = imports
        topicControllers[id] = controller
        return controller
    }
    /// A new import or existing lecture open in the PDF sheet.
    var pendingImport: PendingPDFImport? = nil
    /// Lecture windows read and clear this to switch mode when "Review"/"Open" targets an open window.
    var requestedModes: [UUID: LectureMode] = [:]
    var requestedSourcePages: [UUID: Int] = [:]
    var requestedSourceCards: [UUID: UUID] = [:]
    private(set) var unpersistedJobFailures = Set<UUID>()

    @ObservationIgnored private(set) lazy var aiSettingsAutosave = makeAISettingsAutosave()
    @ObservationIgnored private(set) lazy var cardRulesAutosave = makeCardRulesAutosave()
    @ObservationIgnored private(set) lazy var studyPreferencesAutosave = makeStudyPreferencesAutosave()
    @ObservationIgnored private var moduleStudyAutosaves: [UUID: SettingsAutosave<StudyOverrides>] = [:]

    /// The popover's choices while they save. Nil shows what is stored.
    private var unsavedStudyOptions: StudySessionOptions?
    var customStudyError: String?
    @ObservationIgnored private var customStudySave: Task<Void, Never>?
    @ObservationIgnored private var customStudyRevision = 0

    @ObservationIgnored private var lectureWindows: [UUID: LectureWindowModel] = [:]
    @ObservationIgnored private var eventTask: Task<Void, Never>? = nil
    @ObservationIgnored private var reloadTask: Task<Void, Never>? = nil
    @ObservationIgnored private var libraryReloadRevision = 0
    @ObservationIgnored private var apiKeyRefreshRevision = 0
    private static let performance = OSSignposter(subsystem: "com.lectern.mac", category: "Responsiveness")
    @ObservationIgnored private var studyRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var studyRefreshRevision = 0
    @ObservationIgnored private var studyRefreshDeadline: Date?
    @ObservationIgnored private var unsnapshottedStudyDue: Date?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var started = false
    @ObservationIgnored private var librarySessionLock: LibrarySessionLock?
    private var solveRefillTasks: [SolveRefillKey: Task<Void, Never>] = [:]
    private var solveRefillFailures: [SolveRefillKey: (date: Date, message: String)] = [:]

    private nonisolated struct SolveRefillKey: Hashable {
        let lecture: LectureRef
        let cardID: UUID
        let revisionID: UUID?

        init(_ entry: StudyCard) {
            lecture = LectureRef(moduleID: entry.moduleID, lectureID: entry.lectureID)
            cardID = entry.id
            revisionID = entry.card.currentRevisionID
        }
    }

    init(store fixtureStore: LibraryStore? = nil, fixtureProviders: [any AIProvider] = []) {
        let environment = ProcessInfo.processInfo.environment
        if let fixtureStore {
            store = fixtureStore
        } else if let fixture = QAFixture.root {
            store = LibraryStore(rootURL: fixture.appendingPathComponent("Library", isDirectory: true))
        } else if let root = environment["LECTERN_LIBRARY_ROOT"], !root.isEmpty {
            store = LibraryStore(rootURL: URL(fileURLWithPath: (root as NSString).expandingTildeInPath, isDirectory: true))
        } else {
            store = LibraryStore()
        }
        let configuration = ProviderConfiguration(.default)
        providerConfiguration = configuration
        let fixtureMode = environment["LECTERN_PERFORMANCE_PROVIDER"]
        let isFixture = !QAFixture.isQA && (fixtureMode == "stream" || fixtureMode == "offline")
            && environment["LECTERN_SKIP_LEGACY_IMPORT"] == "1"
            && environment["LECTERN_LIBRARY_ROOT"] != nil
            && FileManager.default.fileExists(atPath: store.rootURL.appendingPathComponent("lectern-performance-fixture.json").path)
        isPerformanceFixture = fixtureStore != nil || isFixture
        invalidPerformanceFixture = fixtureStore == nil && !QAFixture.isQA && fixtureMode != nil && !isFixture
        let keychain: KeychainStore
        if QAFixture.isQA {
            keychain = KeychainStore(service: Bundle.main.bundleIdentifier ?? "com.lectern.qa")
        } else if isPerformanceFixture {
            keychain = KeychainStore(service: "com.lectern.fixture.ai")
        } else {
            keychain = KeychainStore()
        }
        self.keychain = keychain
        let providers: [any AIProvider]
        if fixtureStore != nil {
            providers = fixtureProviders
        } else if QAFixture.isQA {
            // A lease must explicitly opt in, inside its own synthetic Library.
            let marker = store.rootURL.appendingPathComponent("lectern-ask-fixture")
            providers = FileManager.default.fileExists(atPath: marker.path)
                ? AIBackend.allCases.map { AskFixtureProvider(backend: $0) } : []
        } else if isFixture {
            providers = AIBackend.allCases.map { PerformanceFixtureProvider(backend: $0, offline: fixtureMode == "offline") }
        } else {
            providers = [
                ConfigurableProvider(backend: .claudeCLI, configuration: configuration, keychain: keychain),
                ConfigurableProvider(backend: .codexCLI, configuration: configuration, keychain: keychain),
                ConfigurableProvider(backend: .messagesAPI, configuration: configuration, keychain: keychain)
            ]
        }
        runner = JobRunner(store: store, providers: providers, waitsForStartupRecovery: fixtureStore == nil)
        imports = ImportQueue(store: store, runner: runner)
        library = LibraryService(store: store, runner: runner)
        topicRecoveryComplete = fixtureStore != nil
        imports.backend = settings.backend
        imports.model = settings.selectedModel
        imports.report = { [weak self] message in self?.errorMessage = message }
        imports.changed = { [weak self] workspace, id in
            guard let self else { return }
            let controller = self.topics(id)
            if workspace.revision >= controller.workspace.revision { controller.workspace = workspace }
            do { try await self.reloadNow() } catch { self.errorMessage = error.localizedDescription }
        }
        if fixtureStore != nil { imports.enableProcessing() }
    }

    // MARK: Startup

    func start() async {
        guard !started else { return }
        started = true
        guard !invalidPerformanceFixture else {
            phase = .failed("Choose a generated fixture library and set LECTERN_SKIP_LEGACY_IMPORT=1.")
            return
        }
        do {
            librarySessionLock = try LibrarySessionLock(rootURL: store.rootURL)
        } catch {
            phase = .failed(error.localizedDescription)
            await loadAISettings()
            await refreshInitialAPIKeyState()
            return
        }
        await finishStartup()
    }

    func retryBackupRestore() async {
        guard backupRestoreNeedsRetry, case .failed = phase else { return }
        phase = .loading
        await finishStartup()
    }

    private func finishStartup() async {
        let startup = Self.performance.beginInterval("Prepare library rows", id: Self.performance.makeSignpostID())
        let restoredBackup: Bool
        do {
            restoredBackup = try await applyPendingBackup()
        } catch {
            backupRestoreNeedsRetry = true
            backupImportStatus = .failed(error.localizedDescription)
            phase = .failed(error.localizedDescription)
            Self.performance.endInterval("Prepare library rows", startup)
            return
        }
        backupRestoreNeedsRetry = false
        let skipLegacy = QAFixture.isQA || restoredBackup || ProcessInfo.processInfo.environment["LECTERN_SKIP_LEGACY_IMPORT"] == "1"
        // Settings select the provider but reading Keychain status can wait.
        async let configuration: Void = loadAISettings()
        let reports: [MigrationReport]
        var warnings: [String]
        do {
            try await library.prepareForLibraryAccess()
            (reports, warnings) = await library.importLegacyLibrary(enabled: !skipLegacy)
            try await reloadLibraryRows()
            phase = .ready
        } catch {
            phase = .failed(error.localizedDescription)
            Self.performance.endInterval("Prepare library rows", startup)
            return
        }
        Self.performance.endInterval("Prepare library rows", startup)
        observeJobs()
        observeEnvironment()

        // Let the visible library proceed while AI recovery is gated at the runner.
        let recovery = Self.performance.beginInterval("Recover interrupted jobs", id: Self.performance.makeSignpostID())
        var interrupted = 0
        var recoveredJobs = false
        do {
            interrupted = try await runner.recoverInterruptedJobs()
            recoveredJobs = true
            if interrupted > 0 {
                try await reloadLibraryRows()
                for window in Array(lectureWindows.values) {
                    try await window.session.refresh()
                }
            }
        } catch {
            warnings.append("Couldn't finish recovering interrupted AI jobs. Restart Lectern to retry. \(error.localizedDescription)")
        }
        Self.performance.endInterval("Recover interrupted jobs", recovery)
        do {
            try await runner.cleanSnapshots()
        } catch {
            warnings.append("Couldn't remove expired AI snapshots. \(error.localizedDescription)")
        }
        await configuration
        // New jobs take the configured backend and can only start after recovery.
        if recoveredJobs {
            await runner.finishStartupRecovery()
            topicRecoveryComplete = true
            await imports.start(modules)
            for module in modules where !module.isArchived {
                topics(module.id).sync(self, rows: lectureRows(in: module.id), force: true)
            }
        }
        bootstrapReport = BootstrapReport(interruptedJobs: interrupted, migrations: reports, warnings: warnings)
        showBootstrapReport = interrupted > 0 || !warnings.isEmpty
            || reports.contains { !$0.failures.isEmpty || !$0.imported.isEmpty }
        async let keyStatus: Void = refreshInitialAPIKeyState()
        await refreshStudy()
        await keyStatus
    }

    private func loadAISettings() async {
        settings = await settingsStore.load()
        providerConfiguration.update(settings)
        imports.backend = settings.backend
        imports.model = settings.selectedModel
        settingsLoaded = true
    }

    private func refreshInitialAPIKeyState() async {
        guard !QAFixture.isQA, !isPerformanceFixture else { return }
        let revision = apiKeyRefreshRevision
        let keychain = self.keychain
        let exists = await Task.detached(priority: .utility) { ((try? keychain.loadAPIKey()) ?? nil) != nil }.value
        if apiKeyRefreshRevision == revision { apiKeySaved = exists }
    }

    func observeJobs() {
        guard eventTask == nil else { return }
        eventTask = Task { [weak self, runner] in
            let events = await runner.events()
            for await event in events {
                guard let self else { return }
                self.backgroundChats.receive(event)
                if ["Succeeded", "Failed", "Cancelled", "Persistence failed", "Queued"].contains(event.stage) {
                    if event.stage == "Persistence failed" {
                        self.unpersistedJobFailures.insert(event.jobID)
                    } else {
                        self.unpersistedJobFailures.remove(event.jobID)
                    }
                    self.scheduleReload()
                }
            }
        }
    }

    private func observeEnvironment() {
        let center = NotificationCenter.default
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: .moduleNotesChanged, object: PromptBuilder.hash(store.rootURL.resolvingSymlinksInPath().path),
            queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.scheduleReload() } })
        observers.append(center.addObserver(forName: .moduleNotesChanged, object: nil, queue: nil) { [weak self] _ in
            Task { @MainActor in self?.scheduleReload() }
        })
        let names: [Notification.Name] = [NSApplication.didBecomeActiveNotification, .NSCalendarDayChanged, .NSSystemTimeZoneDidChange]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleReload() }
            })
        }
    }

    // MARK: Library state

    /// Coalesces bursts (job events, typing-driven saves) into one dashboard read.
    func scheduleReload() {
        guard phase == .ready else { return }
        reloadTask?.cancel()
        reloadTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            do { try await self.reloadNow() } catch { self.errorMessage = error.localizedDescription }
        }
    }

    func reloadNow() async throws {
        try await reloadLibraryRows()
        await refreshStudy()
    }

    private func reloadLibraryRows() async throws {
        libraryReloadRevision += 1
        let revision = libraryReloadRevision
        let snapshot = try await store.libraryRows(now: Date(), timeZone: .current)
        guard revision == libraryReloadRevision, !Task.isCancelled else { return }
        let list = snapshot.modules
        if dashboard != snapshot.dashboard { dashboard = snapshot.dashboard }
        if modules != list {
            let previous = Dictionary(uniqueKeysWithValues: modules.map { ($0.id, $0) })
            modules = list
            if phase == .ready {
                for module in list where previous[module.id]?.activeNotes != module.activeNotes {
                    knowledgeWriter.update(module, app: self)
                }
            }
        }
        if lectureRowsByModule != snapshot.rowsByModule {
            lectureRowsByModule = snapshot.rowsByModule
            for module in list where !module.isArchived {
                topics(module.id).sync(self, rows: lectureRows(in: module.id))
            }
        }
        if let id = topicModuleID, !list.contains(where: { $0.id == id && !$0.isArchived }) { topicModuleID = nil }
        if case .module(let id) = selection, !list.contains(where: { $0.id == id }) { selection = .overview }
        if case .export(let id, _) = selection, !list.contains(where: { $0.id == id }) { selection = .overview }
        if case .flashcardExport(let id) = selection, !list.contains(where: { $0.id == id }) { selection = .flashcards }
    }

    func lectureRows(in moduleID: UUID) -> [LectureRowSummary] { lectureRowsByModule[moduleID] ?? [] }

    // MARK: Study

    func refreshStudy() async {
        studyRefreshRevision += 1
        let revision = studyRefreshRevision
        do {
            let now = Date()
            let catalog = try await store.studyCatalog(now: now)
            let seed = studyShuffleSeed
            let plan = await Task.detached(priority: .utility) { catalog.plan(shuffleSeed: seed, now: now) }.value
            guard revision == studyRefreshRevision, !Task.isCancelled else { return }
            studyCatalog = catalog
            studyPlan = plan
            studyLoading = false
            studyNow = now
            studyError = nil
            if let due = unsnapshottedStudyDue, due <= now { unsnapshottedStudyDue = nil }
            let sessionDue = studySession?.admitDueCards(from: catalog, at: now)
            let tomorrow = Calendar.current.dateInterval(of: .day, for: now)?.end ?? now.addingTimeInterval(3600)
            let libraryDue = catalog.decks.lazy.flatMap(\.approvedCards)
                .compactMap(\.memory?.due).filter { $0 > now }.min()
            scheduleStudyRefresh(at: [libraryDue, sessionDue, unsnapshottedStudyDue].compactMap { $0 }.reduce(tomorrow, min))
            for entry in catalog.decks.lazy.flatMap(\.approvedCards) where entry.card.solve != nil {
                prepareSolveCases(for: entry)
            }
        } catch {
            guard revision == studyRefreshRevision, !Task.isCancelled else { return }
            studyLoading = false
            studyError = error.localizedDescription
            if studySession?.status == .studying { scheduleStudyRefresh(at: Date().addingTimeInterval(5)) }
        }
    }

    func studyGradeSaved(due: Date) {
        unsnapshottedStudyDue = min(unsnapshottedStudyDue ?? due, due)
        watchStudyDue(due)
    }

    func watchStudyDue(_ due: Date) {
        if due < (studyRefreshDeadline ?? .distantFuture) { scheduleStudyRefresh(at: due) }
    }

    private func scheduleStudyRefresh(at deadline: Date) {
        studyRefreshTask?.cancel()
        studyRefreshDeadline = deadline
        let delay = max(0.25, deadline.timeIntervalSinceNow)
        studyRefreshTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.refreshStudy()
        }
    }

    func startStudy(scope: StudyScope, options: StudySessionOptions? = nil,
                    includeFuture: Bool = false, extraNewPerModule: Int = 0, limitNewInSession: Int? = nil) async {
        do { try await flushCustomStudy() } catch { errorMessage = error.localizedDescription; return }
        await refreshStudy()
        if let studyError { errorMessage = studyError; return }
        let resolved = options ?? studyCatalog.configuration(moduleID: scope.moduleID).session
        let plan = studyCatalog.plan(scope: scope, options: resolved, includeFuture: includeFuture,
                                     extraNewPerModule: extraNewPerModule, limitNewInSession: limitNewInSession,
                                     shuffleSeed: studyShuffleSeed, now: studyNow)
        studySession = StudySessionModel(app: self, scope: scope, options: resolved,
                                         includeFuture: includeFuture, extraNewPerModule: extraNewPerModule, plan: plan,
                                         custom: studyCatalog.preferences.activeCustom.used(in: resolved))
        if let due = plan.nextDue { watchStudyDue(due) }
        studyShuffleSeed = UInt64.random(in: .min ... .max)
    }

    // MARK: Custom study settings

    var customStudyOptions: StudySessionOptions {
        unsavedStudyOptions ?? studyCatalog.configuration(moduleID: nil).session
    }

    var customStudy: StudyCustomOptions {
        guard let unsavedStudyOptions else { return studyCatalog.preferences.activeCustom }
        return StudyCustomOptions(unsavedStudyOptions).differing(from: studyCatalog.preferences.defaults.session)
    }

    func setCustomStudyOptions(_ options: StudySessionOptions) {
        let previous = customStudyOptions
        guard options != previous else { return }
        saveCustomStudy(showing: options) { try await $0.saveCustomStudyChanges(from: previous, to: options) }
    }

    func resetCustomStudy() {
        saveCustomStudy(showing: studyCatalog.preferences.defaults.session) { try await $0.resetCustomStudyOptions() }
    }

    private func saveCustomStudy(showing options: StudySessionOptions,
                                 _ save: @escaping (LibraryStore) async throws -> StudyPreferences) {
        unsavedStudyOptions = options
        customStudyError = nil
        customStudyRevision += 1
        let revision = customStudyRevision
        let previous = customStudySave
        customStudySave = Task {
            await previous?.value
            do {
                studyCatalog = studyCatalog.replacing(preferences: try await save(store))
            } catch {
                customStudyError = "Couldn’t save the study settings. \(error.localizedDescription)"
            }
            await refreshStudy()
            // While a newer edit is still saving, its choices stay visible.
            guard revision == customStudyRevision else { return }
            customStudySave = nil
            unsavedStudyOptions = nil
        }
    }

    /// Waits for running saves, so neither a new session nor quitting misses the latest choice.
    private func flushCustomStudy() async throws {
        guard customStudySave != nil else { return }
        while let save = customStudySave { await save.value }
        if let customStudyError { throw LibraryError.unavailable(customStudyError) }
    }

    func endStudy() {
        studySession = nil
        scheduleReload()
    }

    func solveRefillStatus(for entry: StudyCard) -> (running: Bool, error: String?) {
        let key = SolveRefillKey(entry)
        return (solveRefillTasks[key] != nil, solveRefillFailures[key]?.message)
    }

    func prepareSolveCases(for entry: StudyCard, requested: Bool = false, checkLatest: Bool = false) {
        let key = SolveRefillKey(entry)
        guard let solve = entry.card.solve, !solve.draft.reusesSample, solveRefillTasks[key] == nil else { return }
        if !requested {
            guard checkLatest || entry.availableSolveCases.count < SolveCard.refillThreshold,
                  solveRefillFailures[key].map({ Date().timeIntervalSince($0.date) >= 900 }) != false else { return }
        }
        solveRefillFailures[key] = nil
        solveRefillTasks[key] = Task { [weak self] in
            guard let self else { return }
            defer { self.solveRefillTasks[key] = nil }
            do {
                guard let latest = try await self.store.solveRefillCandidate(entry), let solve = latest.card.solve else { return }
                let available = latest.availableSolveCases.count
                guard requested || available < SolveCard.refillThreshold else { return }
                let count = SolveCard.poolTarget - available
                guard count > 0 else { return }
                let contents: [SolveCaseContent]
                if solve.draft.sample.variance != nil {
                    contents = solve.varianceVariants(count: count)
                } else {
                    let lecture = try await self.store.loadLecture(moduleID: latest.moduleID, lectureID: latest.lectureID)
                    let notes = lecture.slides.filter { latest.card.sourcePages.contains($0.pageIndex + 1) }
                        .map { $0.note }.filter { !$0.isEmpty }
                    contents = try await self.runner.prepareSolveVariants(
                        draft: solve.draft, existingCases: solve.cases, count: count,
                        backend: self.settings.backend, model: self.settings.selectedModel,
                        sourceContext: notes.joined(separator: "\n\n"), moduleID: latest.moduleID,
                        lectureID: latest.lectureID, sourcePages: latest.card.sourcePages,
                        isStillApproved: { [store = self.store] in try await store.solveRefillCandidate(latest) != nil }
                    )
                }
                if contents.isEmpty {
                    throw LibraryError.unavailable("No new cases with a verified answer key were returned.")
                }
                let added = try await self.store.appendSolveCases(contents, to: latest)
                guard added > 0 else { return }
                if let window = self.lectureWindows[latest.lectureID] { try? await window.session.refresh() }
                // Clear the in-flight marker after refreshing so a partial batch does not immediately retry.
                await self.refreshStudy()
            } catch {
                self.solveRefillFailures[key] = (Date(), error.localizedDescription)
            }
        }
    }

    func openStudySource(_ ref: LectureRef, page: Int) {
        requestedSourcePages[ref.lectureID] = page
        openLecture(ref, mode: .prepare)
    }

    func openStudySettings() {
        showStudySettingsOnOpen = true
        showSettings = true
    }

    func module(_ id: UUID) -> Module? { modules.first { $0.id == id } }
    func progress(_ id: UUID) -> ModuleProgress? { dashboard?.modules.first { $0.module.id == id } }
    func isArchived(_ moduleID: UUID) -> Bool { module(moduleID)?.isArchived ?? false }
    var activeModules: [Module] { dashboard?.modules.map(\.module) ?? modules.filter { !$0.isArchived } }
    var archivedModules: [Module] { dashboard?.archivedModules ?? modules.filter(\.isArchived) }

    /// Runs a throwing operation and surfaces its message in the window instead of failing silently.
    func perform(_ operation: () async throws -> Void) async {
        do { try await operation() } catch { errorMessage = error.localizedDescription }
    }

    // MARK: Modules

    @discardableResult
    func createModule(name: String, instructions: String = "") async throws -> Module {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LibraryError.invalid("Give the module a name.") }
        let module = try await store.createModule(name: trimmed, instructions: instructions)
        try await reloadNow()
        selection = .module(module.id)
        return module
    }

    func removeLecture(_ ref: LectureRef) async {
        await perform { try await removeLecture(ref, confirming: nil) }
    }

    private func removeLecture(_ ref: LectureRef, confirming proposal: ModuleProposal?) async throws {
        guard lectureWindows[ref.lectureID] == nil, activeLecture != ref else {
            throw LibraryError.invalid("Close this lecture before removing it.")
        }
        try await store.removeLecture(moduleID: ref.moduleID, lectureID: ref.lectureID, confirming: proposal)
        try await reloadNow()
    }

    func applyModuleChange(_ proposal: ModuleProposal, confirmedRemoval: UUID?) async throws -> ModuleWorkspace {
        let moduleID = proposal.moduleID
        guard selection == .module(moduleID), !isArchived(moduleID) else { throw LectureError.staleSnapshot }
        if proposal.removesLecture {
            guard let id = confirmedRemoval, proposal.lectureID == id else { throw LectureError.staleSnapshot }
            try await removeLecture(.init(moduleID: moduleID, lectureID: id), confirming: proposal)
            return try await store.workspace(moduleID)
        }
        let window = proposal.lectureID.flatMap { lectureWindows[$0] }
        try await window?.flushAllThrowing()
        let result = try await store.applyModuleProposal(proposal)
        try await window?.session.refresh()
        try await reloadNow()
        return result
    }

    func setLectureStatus(_ status: LectureProgressStatus?, for ref: LectureRef) async {
        await perform {
            _ = try await store.updateLecture(moduleID: ref.moduleID, lectureID: ref.lectureID) {
                $0.progressOverride = status
            }
            try await reloadNow()
        }
    }

    func setEmptySlotStatus(_ status: LectureProgressStatus?, for slotID: LectureSlot.ID) async {
        await perform {
            try await store.setEmptySlotStatus(status, slotID: slotID)
            try await reloadNow()
        }
    }

    func renameLecture(_ ref: LectureRef, name: String) async throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LibraryError.invalid("Give the presentation a name.") }
        let workspace = lectureWindows[ref.lectureID]
        try await workspace?.flushAllThrowing()
        _ = try await store.updateLecture(moduleID: ref.moduleID, lectureID: ref.lectureID) { lecture in
            lecture.name = trimmed
        }
        try await workspace?.session.refresh()
        try await reloadNow()
    }

    func moveLecture(_ ref: LectureRef, toSlot slot: Int) async throws {
        try await lectureWindows[ref.lectureID]?.flushAllThrowing()
        _ = try await store.moveLecture(moduleID: ref.moduleID, lectureID: ref.lectureID, toSlot: slot)
        try await reloadNow()
    }

    func exportLecturePDF(_ ref: LectureRef, named lectureName: String, includeNotes: Bool) async {
        let panel = NSSavePanel()
        let name = lectureName.replacingOccurrences(of: "/", with: "-")
        panel.nameFieldStringValue = includeNotes ? "\(name) - with notes.pdf" : "\(name).pdf"
        panel.allowedContentTypes = [.pdf]
        let response = if let window = NSApp.keyWindow {
            await panel.beginSheetModal(for: window)
        } else {
            await panel.begin()
        }
        guard response == .OK, let url = panel.url else { return }

        await perform {
            if includeNotes { try await lectureWindows[ref.lectureID]?.flushNoteNow() }
            try await store.exportLecturePDF(moduleID: ref.moduleID, lectureID: ref.lectureID,
                                             includeNotes: includeNotes, to: url)
        }
    }

    func exportAnkiPackage(moduleID: UUID, to url: URL) async throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        for window in lectureWindows.values.filter({ $0.ref.moduleID == moduleID }) {
            try await window.flushForAnkiExport()
        }
        try await store.exportAnkiPackage(moduleID: moduleID, to: url)
    }

    func exportModule(moduleID: UUID, contents: ModuleExportContents, to url: URL) async throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if contents.includesNotes {
            let windows = lectureWindows.values.filter { $0.ref.moduleID == moduleID }
            for window in windows {
                if contents.includesFlashcards {
                    try await window.flushAllThrowing()
                } else {
                    try await window.flushNoteNow()
                }
            }
        }
        try await store.exportModule(moduleID: moduleID, contents: contents, to: url)
    }

    /// One PDF imports straight away. Two or more open the import sheet, which merges them into one lecture.
    func importPDFs(_ urls: [URL], into moduleID: UUID, slot: Int? = nil) async {
        let pdfs = urls.filter { $0.pathExtension.lowercased() == "pdf" }
        let skipped = urls.count - pdfs.count
        let skippedNote = skipped > 0 ? "Only PDF files can be imported; \(Format.count(skipped, "other file")) left out." : nil
        if pdfs.count >= 2 {
            await openImportSheet(pdfs, into: moduleID, slot: slot)
            if let skippedNote { errorMessage = skippedNote }
            return
        }
        var failures: [String] = []
        if let url = pdfs.first {
            do {
                let target = try await importSlot(in: moduleID, preferred: slot)
                _ = try await store.importPDF(from: url, moduleID: moduleID, slot: target)
            }
            catch { failures.append("\(url.lastPathComponent): \(error.localizedDescription)") }
        }
        if let skippedNote { failures.append(skippedNote) }
        try? await reloadNow()
        if !failures.isEmpty { errorMessage = failures.joined(separator: "\n") }
    }

    func chooseAndImportPDFs(into moduleID: UUID, slot: Int? = nil) async {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Choose lecture slides. Several PDFs become one lecture; you set the order next."
        panel.prompt = "Import"
        guard panel.runModal() == .OK else { return }
        await importPDFs(panel.urls, into: moduleID, slot: slot)
    }

    /// Prefer the first unfinished empty slot, leaving completed lectures without PDFs alone.
    private func importSlot(in moduleID: UUID, preferred: Int?) async throws -> Int {
        if let preferred { return preferred }
        let module = try await store.loadModule(moduleID: moduleID)
        guard let slot = module.nextImportSlot else { throw LibraryError.invalid("This module has reached its lecture limit.") }
        return slot
    }

    private func openImportSheet(_ urls: [URL], into moduleID: UUID, slot: Int?) async {
        let ordered = PDFMerge.naturalOrder(urls)
        let files = await inspectPDFs(ordered)
        do {
            let target = try await importSlot(in: moduleID, preferred: slot)
            pendingImport = PendingPDFImport(moduleID: moduleID, target: .newLecture(slot: target), files: files,
                                         name: PDFMerge.suggestedName(for: ordered.map(\.lastPathComponent)))
        } catch { errorMessage = error.localizedDescription }
    }

    func inspectPDFs(_ urls: [URL]) async -> [PendingPDFImport.File] {
        await Task.detached(priority: .userInitiated) {
            urls.map { url -> PendingPDFImport.File in
                do { return .init(edit: .add(url), pageCount: try PDFMerge.pageCount(of: url), problem: nil) }
                catch { return .init(edit: .add(url), pageCount: 0, problem: error.localizedDescription) }
            }
        }.value
    }

    func openPDFEditor(for ref: LectureRef, adding urls: [URL] = []) async {
        let pdfs = urls.filter { $0.pathExtension.lowercased() == "pdf" }
        guard urls.isEmpty || !pdfs.isEmpty else { errorMessage = "Only PDF files can be added."; return }
        do {
            let lecture = try await store.loadLecture(moduleID: ref.moduleID, lectureID: ref.lectureID)
            let parts = lecture.editablePDFParts
            var offset = 0
            let existing = parts.map { part in
                let start = offset
                offset += part.pageCount
                return PendingPDFImport.File(edit: .existing(part, pages: start..<offset), pageCount: part.pageCount, problem: nil)
            }
            let additions = await inspectPDFs(PDFMerge.naturalOrder(pdfs))
            let index = (module(ref.moduleID)?.lectureSlots[ref.lectureID] ?? 1) - 1
            pendingImport = PendingPDFImport(moduleID: ref.moduleID,
                                            target: .edit(lectureID: ref.lectureID, title: Format.lectureTitle(index: index, name: lecture.name), existingParts: parts),
                                            files: existing + additions, name: lecture.name)
            if pdfs.count < urls.count { errorMessage = "Only PDF files can be added; \(Format.count(urls.count - pdfs.count, "other file")) left out." }
        } catch { errorMessage = error.localizedDescription }
    }

    func savePDFEdits(_ edits: [LecturePDFEdit], removing removedRanges: [Range<Int>],
                      confirming confirmation: LecturePDFRemovalImpact?, basedOn parts: [LecturePDFPart], for ref: LectureRef) async throws {
        let workspace = lectureWindows[ref.lectureID]
        try await workspace?.flushAllThrowing()
        let lecture = try await store.editPDFs(edits, removing: removedRanges, confirming: confirmation,
                                               basedOn: parts, moduleID: ref.moduleID, lectureID: ref.lectureID)
        await workspace?.reloadAfterExternalChange()
        try? await reloadNow()
        if lecture.pageCount > parts.reduce(0, { $0 + $1.pageCount }) {
            selection = .module(ref.moduleID)
            openLecture(ref, mode: .prepare)
        }
    }

    /// Merges the sheet's files in order into one lecture and opens it in Prepare.
    func importMerged(_ urls: [URL], name: String, into moduleID: UUID, slot: Int) async throws {
        let lecture = try await store.importPDFs(urls, name: name, moduleID: moduleID, slot: slot)
        try? await reloadNow()
        selection = .module(moduleID)
        openLecture(LectureRef(moduleID: moduleID, lectureID: lecture.id), mode: .prepare)
    }

    /// Lectures with durable running or queued jobs. Archive refuses these.
    func runningJobs(in moduleID: UUID) async throws -> [(lectureID: UUID, jobID: UUID)] {
        try await store.lectures(in: moduleID).flatMap { lecture in
            lecture.jobs.filter { $0.state == .running }.map { (lectureID: lecture.id, jobID: $0.id) }
        }
    }

    /// Flush open editors for the module, optionally cancel its jobs, then archive.
    func archive(moduleID: UUID, cancellingJobs: Bool) async throws {
        for window in lectureWindows.values where window.ref.moduleID == moduleID {
            try await window.flushAllThrowing()
        }
        let running = try await runningJobs(in: moduleID)
        if !running.isEmpty {
            guard cancellingJobs else {
                throw LibraryError.invalid("AI is still working on \(Format.count(running.count, "job")) in this module. Wait or cancel them first.")
            }
            for job in running { try await runner.cancel(moduleID: moduleID, lectureID: job.lectureID, jobID: job.jobID) }
        }
        try await store.setModuleArchived(moduleID: moduleID, archived: true)
        imports.setArchived(true, moduleID: moduleID)
        try await reloadNow()
        for window in lectureWindows.values where window.ref.moduleID == moduleID { await window.reloadAfterExternalChange() }
    }

    func unarchive(moduleID: UUID) async throws {
        try await store.setModuleArchived(moduleID: moduleID, archived: false)
        imports.setArchived(false, moduleID: moduleID)
        try await reloadNow()
        for window in lectureWindows.values where window.ref.moduleID == moduleID { await window.reloadAfterExternalChange() }
    }

    // MARK: Settings

    private func makeAISettingsAutosave() -> SettingsAutosave<AISettings> {
        SettingsAutosave(delay: .zero) { [weak self] value in
            guard let self else { return }
            try await self.settingsStore.save(value)
            self.settings = value
            self.providerConfiguration.update(value)
            self.imports.backend = value.backend
            self.imports.model = value.selectedModel
        }
    }

    private func makeCardRulesAutosave() -> SettingsAutosave<CardRulesSelection> {
        SettingsAutosave { [store] selection in
            try await store.saveRules(selection.rules)
        }
    }

    private func makeStudyPreferencesAutosave() -> SettingsAutosave<StudyPreferences> {
        SettingsAutosave { [weak self, store] value in
            try await store.saveStudyPreferences(value)
            await self?.refreshStudy()
        }
    }

    @ObservationIgnored private var moduleStudyBaselines: [UUID: StudyOverrides] = [:]
    @ObservationIgnored private var moduleStudyCommitted: [UUID: StudyOverrides] = [:]

    func beginModuleStudyDraft(for moduleID: UUID, initial: StudyOverrides) {
        moduleStudyBaselines[moduleID] = initial
        moduleStudyCommitted[moduleID] = nil
    }

    func reconcileModuleStudyDraft(for moduleID: UUID, draft: StudyOverrides) -> StudyOverrides? {
        guard !hasPendingModuleStudySettings(for: moduleID), draft == moduleStudyBaselines[moduleID],
              let committed = moduleStudyCommitted.removeValue(forKey: moduleID) else { return nil }
        moduleStudyBaselines[moduleID] = committed
        return committed
    }

    func moduleStudyAutosave(for moduleID: UUID) -> SettingsAutosave<StudyOverrides> {
        if let autosave = moduleStudyAutosaves[moduleID] { return autosave }
        let autosave = SettingsAutosave<StudyOverrides> { [weak self, store] overrides in
            let committed: StudyOverrides
            if let baseline = self?.moduleStudyBaselines[moduleID] {
                committed = try await store.saveStudyOverrideChanges(moduleID: moduleID, from: baseline, to: overrides)
            } else {
                try await store.saveStudyOverrides(moduleID: moduleID, overrides)
                committed = overrides
            }
            // Queued edits compare with what was in the UI when submitted. Reconcile
            // independently merged values into the UI only after the queue drains.
            self?.moduleStudyCommitted[moduleID] = committed
            self?.moduleStudyBaselines[moduleID] = overrides
            await self?.refreshStudy()
        }
        moduleStudyAutosaves[moduleID] = autosave
        return autosave
    }

    func flushModuleStudySettings(for moduleID: UUID) async throws {
        try await moduleStudyAutosaves[moduleID]?.flush()
    }

    func hasPendingModuleStudySettings(for moduleID: UUID) -> Bool {
        moduleStudyAutosaves[moduleID]?.hasPendingChanges == true
    }

    func exportLibraryBackup(to url: URL) async {
        guard backupStatus != .saving, backupImportStatus != .preparing else { return }
        backupStatus = .saving
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            for window in Array(lectureWindows.values) {
                try await window.flushAllThrowing()
            }
            try await flushSettings()
            try await store.exportLibraryBackup(to: url, preferences: backupPreferences())
            backupStatus = .saved(url)
        } catch {
            backupStatus = .failed(error.localizedDescription)
        }
    }

    func prepareBackupImport(from url: URL) async {
        guard backupStatus != .saving, backupImportStatus != .preparing, backupImportStatus != .readyToRestore else { return }
        guard librarySessionLock != nil else {
            backupImportStatus = .failed("Open this library in Lectern before importing a backup.")
            return
        }
        backupImportStatus = .preparing
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            try await store.stageLibraryBackupImport(from: url)
            backupImportStatus = .readyToRestore
        } catch {
            backupImportStatus = .failed(error.localizedDescription)
        }
    }

    private var preferencesDomain: String {
        Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
    }

    private func backupPreferences() throws -> Data {
        let preferences = UserDefaults.standard.persistentDomain(forName: preferencesDomain) ?? [:]
        return try PropertyListSerialization.data(fromPropertyList: preferences, format: .xml, options: 0)
    }

    private func applyPendingBackup() async throws -> Bool {
        guard let restored = try await store.restorePendingLibraryBackup(previousPreferences: backupPreferences()) else {
            if backupRestoreNeedsRetry {
                throw LibraryError.unavailable("Lectern couldn't find the pending backup.")
            }
            return false
        }
        let plist = try PropertyListSerialization.propertyList(from: restored.preferences, options: [], format: nil)
        guard let preferences = plist as? [String: Any] else {
            throw LibraryError.invalid("The backup preferences could not be read.")
        }
        let defaults = UserDefaults.standard
        defaults.setPersistentDomain(preferences, forName: preferencesDomain)
        guard defaults.synchronize() else {
            throw LibraryError.unavailable("Lectern couldn't save the imported preferences.")
        }
        try await store.finishPendingLibraryBackupImport()
        adhdModeEnabled = defaults.bool(forKey: "lectern.adhdMode")
        adhdModeActivity = defaults.string(forKey: "lectern.adhdModeActivity")
            .flatMap(AskWaitPreference.init(rawValue:)) ?? .random
        backupImportStatus = .restored(restored.previousLibrary)
        return true
    }

    var hasPendingSettings: Bool {
        aiSettingsAutosave.hasPendingChanges
            || cardRulesAutosave.hasPendingChanges || studyPreferencesAutosave.hasPendingChanges
            || customStudySave != nil
            || moduleStudyAutosaves.values.contains(where: \.hasPendingChanges)
    }

    func flushSettings() async throws {
        try await aiSettingsAutosave.flush()
        try await cardRulesAutosave.flush()
        try await studyPreferencesAutosave.flush()
        try await flushCustomStudy()
        for autosave in Array(moduleStudyAutosaves.values) where autosave.hasPendingChanges {
            try await autosave.flush()
        }
    }

    func refreshAPIKeyState() {
        guard !QAFixture.isQA, !isPerformanceFixture else { return }
        apiKeyRefreshRevision += 1
        apiKeySaved = ((try? keychain.loadAPIKey()) ?? nil) != nil
    }

    var cliExecutable: URL { ClaudeCLIProvider.resolveExecutable(configuredPath: settings.claudeCLIPath) }
    var cliFound: Bool { FileManager.default.isExecutableFile(atPath: cliExecutable.path) }
    var codexExecutable: URL { CodexCLIProvider.resolveExecutable(configuredPath: settings.codexCLIPath) }
    var codexFound: Bool { FileManager.default.isExecutableFile(atPath: codexExecutable.path) }

    /// Short status for the sidebar footer. CLI login itself is checked by the provider at call time.
    var backendStatus: (text: String, ready: Bool) {
        guard !QAFixture.isQA else { return ("AI is disabled in QA", false) }
        return switch settings.backend {
        case .claudeCLI: cliFound ? (settings.backend.foundStatus, true) : (settings.backend.missingStatus, false)
        case .codexCLI: codexFound ? (settings.backend.foundStatus, true) : (settings.backend.missingStatus, false)
        case .messagesAPI: apiKeySaved ? (settings.backend.foundStatus, true) : (settings.backend.missingStatus, false)
        }
    }

    // MARK: Lecture windows

    func register(_ window: LectureWindowModel) { lectureWindows[window.ref.lectureID] = window }
    func unregister(_ window: LectureWindowModel) {
        if lectureWindows[window.ref.lectureID] === window { lectureWindows.removeValue(forKey: window.ref.lectureID) }
    }
    var hasOpenLectureWindows: Bool { !lectureWindows.isEmpty }

    func closeForWindow() async -> Bool {
        do { try await flushSettings() }
        catch {
            let alert = NSAlert()
            alert.messageText = "Settings could not be saved"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            return false
        }
        if let studySession, !(await studySession.prepareForWindowClose()) { return false }
        return await closeAllLectureWindows()
    }

    /// Application termination: every window must save before the app may quit.
    func closeAllLectureWindows() async -> Bool {
        var failures: [String] = []
        for window in Array(lectureWindows.values) {
            do { try await window.closeAndFlush() }
            catch { failures.append("\(window.session.lecture.name): \(error.localizedDescription)") }
        }
        if !failures.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Some edits could not be saved"
            alert.informativeText = failures.joined(separator: "\n") + "\n\nLectern stays open so nothing is lost."
            alert.runModal()
            return false
        }
        return true
    }

    /// Keep the workspace visible if saving fails; navigation must never discard edits.
    func returnToLibrary(destination: SidebarItem? = nil) async {
        guard !leavingLecture else { return }
        leavingLecture = true
        defer { leavingLecture = false }
        do {
            if let ref = activeLecture, let workspace = lectureWindows[ref.lectureID] {
                try await workspace.closeAndFlush()
            }
            if let ref = activeLecture {
                requestedModes.removeValue(forKey: ref.lectureID)
                requestedSourcePages.removeValue(forKey: ref.lectureID)
                requestedSourceCards.removeValue(forKey: ref.lectureID)
            }
            if destination == nil { await studySession?.resumeAfterChatReview() }
            activeLecture = nil
            if let destination {
                if let studySession, !(await studySession.prepareForWindowClose()) { return }
                selection = destination
                endStudy()
            }
            scheduleReload()
        } catch {
            errorMessage = "Your edits could not be saved. The lecture stays open. \(error.localizedDescription)"
        }
    }

    func openLecture(_ ref: LectureRef, mode: LectureMode?) {
        if let mode { requestedModes[ref.lectureID] = mode }
        activeLecture = ref
    }

    func openLectureSource(_ ref: LectureRef, page: Int?, cardID: UUID?) async {
        let mode: LectureMode = cardID == nil ? .prepare : .review
        if activeLecture == ref {
            if let window = lectureWindows[ref.lectureID] {
                if let cardID { window.showReviewCard(cardID) }
                else if let page { window.jumpToPrepare(page: page) }
            } else {
                if let page { requestedSourcePages[ref.lectureID] = page }
                if let cardID { requestedSourceCards[ref.lectureID] = cardID }
                requestedModes[ref.lectureID] = mode
            }
            return
        }
        guard !leavingLecture else { return }
        leavingLecture = true
        defer { leavingLecture = false }
        do {
            if let current = activeLecture, let workspace = lectureWindows[current.lectureID] {
                try await workspace.closeAndFlush()
            }
        } catch {
            errorMessage = "Your edits could not be saved. The lecture stays open. \(error.localizedDescription)"
            return
        }
        if let current = activeLecture {
            requestedModes.removeValue(forKey: current.lectureID)
            requestedSourcePages.removeValue(forKey: current.lectureID)
            requestedSourceCards.removeValue(forKey: current.lectureID)
        }
        if let window = lectureWindows[ref.lectureID] {
            if let cardID { window.showReviewCard(cardID) }
            else if let page { window.jumpToPrepare(page: page) }
        } else {
            if let page { requestedSourcePages[ref.lectureID] = page }
            if let cardID { requestedSourceCards[ref.lectureID] = cardID }
        }
        openLecture(ref, mode: mode)
    }
}
