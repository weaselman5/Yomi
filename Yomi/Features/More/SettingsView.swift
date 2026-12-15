import SwiftUI
import Observation
import Security
import LocalAuthentication
import AVFAudio
import PhotosUI
import UniformTypeIdentifiers
import Vision

// MARK: - ConnectionTestStatus

private enum ConnectionTestStatus: Equatable {
    case idle
    case loading
    case connected(Int)
    case failed(String)

    var label: String {
        switch self {
        case .idle:              return ""
        case .loading:          return String(localized: "Connecting…")
        case .connected(let n): return String(localized: "Connected — \(n) sources")
        case .failed(let msg):  return String(localized: "Error: \(msg)")
        }
    }
    var color: Color {
        switch self {
        case .connected: return .green
        case .failed:    return .red
        default:         return .secondary
        }
    }
}

// MARK: - SettingsView

/// S142 calm pass (RESEARCH §26): one plain list with the system nav bar, bold sentence-case section titles,
/// native controls, no cards or separators. Regrouped by what each setting is about — the old "Library" card
/// mixed grid, tabs, downloads and background refresh. The duplicate About card is gone (More → About has it).
struct SettingsView: View {
    @AppStorage("ppRouletteSound") private var rouletteSound = true
    @State private var settings = AppSettings.shared
    @State private var notifications = NotificationManager.shared
    @State private var libraryCategories: [Category] = []
    @State private var appLockError: String?
    @Environment(\.openURL) private var openURL

    var body: some View {
        CalmList {
            Section {
                NavigationLink {
                    AppearanceStudioView()
                } label: {
                    valueLabel("Appearance", themeName)
                }
            }

            Section {
                NavigationLink("Metadata Providers") { PanelPunkMetadataProvidersView() }
            }

            Section {
                NavigationLink("Manga & Webtoon") { MangaReaderSettingsView() }
                NavigationLink("Novels") { NovelReaderSettingsView() }
                toggle("Keep screen on", isOn: $settings.keepScreenOn, note: "While a reader is open.")
            } header: { CalmSectionHeader("Reading") }

            Section {
                Stepper(value: $settings.libraryColumns, in: 2...6) {
                    valueLabel("Items per row", "\(settings.libraryColumns)")
                }
                Toggle("Show unread count", isOn: $settings.showUnreadBadge)
                Toggle("Item count on categories", isOn: $settings.showCategoryItemCounts)
                Picker("Default category", selection: $settings.defaultCategoryId) {
                    Text("None").tag(String?.none)
                    ForEach(libraryCategories) { Text($0.name).tag(Optional($0.id)) }
                }
                Picker("Open on", selection: $settings.defaultTab) {
                    Text("Library").tag(AppRouter.tabLibrary)
                    Text("Browse").tag(AppRouter.tabBrowse)
                    Text("History").tag(AppRouter.tabHistory)
                    Text("Updates").tag(AppRouter.tabUpdates)
                    Text("More").tag(AppRouter.tabMore)
                }
                NavigationLink("Customize Home") { PanelPunkHomeSettings() }
                NavigationLink("Remove Duplicates") { PanelPunkDuplicateCleanupView() }
                Toggle("Punk Roulette sound", isOn: $rouletteSound)
                NavigationLink("Customize tabs") { CustomizeTabsView() }
            } header: { CalmSectionHeader("Library") }

            Section {
                toggle("Only on Wi-Fi", isOn: $settings.downloadOnlyOnWiFi,
                       note: "Downloads wait for Wi-Fi and pause in Low Data Mode. Reading is never blocked.")
                    .onChange(of: settings.downloadOnlyOnWiFi) { _, _ in NetworkMonitor.shared.settingsChanged() }
                toggle("Delete manga after reading", isOn: $settings.deleteDownloadAfterReading,
                       note: "Removes a manga chapter's pages when you finish it.")
                Stepper(value: $settings.concurrentDownloads, in: 1...8) {
                    valueLabel("Pages at once", "\(settings.concurrentDownloads)")
                }
                toggle("Split tall pages", isOn: $settings.splitTallPages,
                       note: "Long-strip pages are saved in screen-sized parts, so downloaded chapters open lighter.")
            } header: { CalmSectionHeader("Downloads") } footer: {
                Text("Novel chapters are saved ahead while you read — see Novels. Keiyoushi downloads need Yomi open.")
            }

            Section {
                toggle("Check in the background", isOn: $settings.backgroundAutoRefreshEnabled,
                       note: "iOS decides when. Keiyoushi titles are checked when you refresh in Updates.")
                toggle("Download what's found", isOn: $settings.backgroundDownloadEnabled,
                       note: "New manga chapters from plugin sources.")
                    .disabled(!settings.backgroundAutoRefreshEnabled)
                NavigationLink("Update rules") { UpdatesSettingsView() }
            } header: { CalmSectionHeader("Updates") }

            Section {
                toggle("New chapters", isOn: notificationBinding($settings.sendUpdateNotifications),
                       note: "When a refresh finds chapters for your library.")
                toggle("Reading reminder", isOn: notificationBinding($settings.readingReminderEnabled),
                       note: "If you haven't opened Yomi in a while.")
                    .onChange(of: settings.readingReminderEnabled) { _, on in
                        if !on { NotificationManager.shared.cancelReadingReminder() }
                    }
                if settings.readingReminderEnabled {
                    Picker("Remind me after", selection: $settings.readingReminderDays) {
                        Text("1 day").tag(1)
                        Text("2 days").tag(2)
                        Text("3 days").tag(3)
                        Text("1 week").tag(7)
                    }
                }
                if notifications.isDenied && (settings.sendUpdateNotifications || settings.readingReminderEnabled) {
                    Button("Notifications are off for Yomi — turn them on in iOS Settings") {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                    }
                    .font(.subheadline)
                    .foregroundStyle(.orange)
                }
            } header: { CalmSectionHeader("Notifications") }

            Section {
                NavigationLink {
                    RepositoriesView()
                } label: {
                    valueLabel("Repositories", repositoryCount == 0 ? "None" : "\(repositoryCount)")
                }
                NavigationLink("Kavita / Komga (OPDS)") { OPDSSettingsView() }
            } header: { CalmSectionHeader("Sources") }

            Section {
                toggle("Incognito", isOn: $settings.isIncognito, note: "Reading progress and history aren't saved.")
                toggle("App Lock", isOn: appLockBinding, note: "Face ID or passcode when you open Yomi.")
                toggle("Hide in App Switcher", isOn: $settings.secureScreenEnabled)
                NavigationLink {
                    SafeModeView()
                } label: {
                    valueLabel("Safe Mode", !settings.safeMode ? String(localized: "Off") : SafeMode.isLocked ? String(localized: "Locked") : String(localized: "On"))
                }
                .accessibilityIdentifier("safeModeLink")
            } header: { CalmSectionHeader("Privacy") }

            Section {
    #if !targetEnvironment(macCatalyst)
                toggle("Rotate with device", isOn: $settings.rotationFollowDevice, note: "Off keeps Yomi in portrait.")
                    .onChange(of: settings.rotationFollowDevice) { _, _ in applyRotationSetting() }
    #endif
                Picker("Time", selection: $settings.use24HourClock) {
                    Text("Like iPhone").tag(Bool?.none)
                    Text("14:20").tag(Bool?.some(true))
                    Text("2:20 PM").tag(Bool?.some(false))
                }
                Picker("Date", selection: $settings.dateOrderDayFirst) {
                    Text("Like iPhone").tag(Bool?.none)
                    Text("28 Jul").tag(Bool?.some(true))
                    Text("Jul 28").tag(Bool?.some(false))
                }
                NavigationLink("Advanced") { AdvancedSettingsView() }
            } header: { CalmSectionHeader("General") }
        }
        .navigationTitle("Settings")
        .task {
            libraryCategories = (try? CategoryQueries.fetchAll()) ?? []
            await NotificationManager.shared.checkAuthorizationStatus()
        }
        .alert("App Lock wasn't turned on", isPresented: Binding(
            get: { appLockError != nil }, set: { if !$0 { appLockError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(appLockError ?? "")
        }
    }

    private var themeName: String {
        switch settings.canvas {
        case AppSettings.automaticCanvas: String(localized: "Automatic")
        case "Midnight": String(localized: "Black")
        case "Paper": String(localized: "Light")
        case "Sepia": String(localized: "Sepia")
        default: "Dark"
        }
    }

    /// Turning a notification on asks iOS for permission (S142 audit: Yomi only asked when a *manga* was added to
    /// the library, so a novel-only reader never got notifications even with these on).
    private func notificationBinding(_ value: Binding<Bool>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue }, set: { on in
            value.wrappedValue = on
            if on { Task { await NotificationManager.shared.requestPermission() } }
        })
    }

    /// App Lock only turns on after one successful unlock (S142 audit: on an iPhone without a passcode the lock
    /// screen said "Authentication not available" with no way past it).
    private var appLockBinding: Binding<Bool> {
        Binding(get: { settings.appLockEnabled }, set: { on in
            guard on else { settings.appLockEnabled = false; return }
            let context = LAContext()
            var error: NSError?
            guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
                appLockError = String(localized: "Set a passcode for this iPhone first (iOS Settings → Face ID & Passcode).")
                return
            }
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: String(localized: "Turn on App Lock")) { ok, _ in
                DispatchQueue.main.async { if ok { settings.appLockEnabled = true } }
            }
        })
    }

    #if !targetEnvironment(macCatalyst)
    /// The orientation mask is only read on rotation — ask iOS to re-read it now, and snap back to portrait.
    private func applyRotationSetting() {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        scene.windows.first?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        if !settings.rotationFollowDevice {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
        }
    }
    #endif
    private var repositoryCount: Int {
        settings.pluginCatalogURLs.count + settings.mihonRepoURLs.count
    }

    /// Toggle with a one-line grey note under the title (instead of the old caption paragraphs).
    private func toggle(_ title: LocalizedStringKey, isOn: Binding<Bool>, note: LocalizedStringKey? = nil) -> some View {
        Toggle(isOn: isOn) {
            Text(title)
            if let note { Text(note) }
        }
    }

    private func valueLabel(_ title: LocalizedStringKey, _ value: String) -> some View {
        LabeledContent(title, value: value)
    }
}

// MARK: - MangaReaderSettingsView

/// Defaults for new titles; the reader's own menu changes the mode for the title you're in.
private struct MangaReaderSettingsView: View {
    @State private var settings = AppSettings.shared

    var body: some View {
        CalmList {
            Section {
                // Stored values are the old labels (ReaderMode raw values) — only the shown names changed (S142).
                Picker("Reading mode", selection: $settings.readerMode) {
                    Text("Right to left (manga)").tag("Manga (RTL)")
                    Text("Left to right").tag("Manhwa (LTR)")
                    Text("Vertical pages").tag("Paged (Vertical)")
                    Text("Long strip (webtoon)").tag("Webtoon")
                    Text("Continuous right to left").tag("Continuous (RTL)")
                    Text("Continuous left to right").tag("Continuous (LTR)")
                }
                Toggle(isOn: $settings.autoWebtoonFromTags) {
                    Text("Long strip for manhwa and manhua")
                    Text("Uses the title's genre tags.")
                }
                Picker("Two-page spreads", selection: $settings.pageLayout) {
                    Text("Off").tag("single")
                    Text("Always").tag("double")
                    Text("In landscape").tag("automatic")
                }
                if settings.pageLayout != "single" {
                    Toggle(isOn: $settings.doublePageCoverAlone) {
                        Text("Cover on its own")
                        Text("Keeps printed spreads together. Wide pages always get a screen of their own.")
                    }
                    Toggle(isOn: $settings.doublePageInvert) {
                        Text("Swap the two pages")
                        Text("For spreads that come out in the wrong order.")
                    }
                }
                Toggle("Crop borders", isOn: $settings.cropBorders)
                Picker("Tap zones", selection: $settings.tapZoneLayout) {
                    Text("Thirds").tag("default")
                    Text("Edges").tag("sides")
                    Text("L-shaped").tag("lShaped")
                    Text("Kindle").tag("kindle")
                    Text("Left and right halves").tag("rightLeft")
                    Text("Off (swipe only)").tag("disabled")
                }
            } header: { CalmSectionHeader("Pages") } footer: {
                Text("Tap zones turn the page in paged modes; the middle shows the menu. Hold a page to share or save it.")
            }

            Section {
                Picker("Tap zones", selection: $settings.stripTapZoneLayout) {
                    Text("Off (tap shows the menu)").tag("disabled")
                    Text("L-shaped").tag("lShaped")
                    Text("Top and bottom").tag("topBottom")
                }
                Picker("Long press", selection: $settings.stripLongPress) {
                    Text("Auto-scroll on/off").tag("autoScroll")
                    Text("Scroll while held").tag("hold")
                    Text("Share or save the page").tag("pageMenu")
                }
                Stepper(value: $settings.autoScrollSpeed, in: 1...10, step: 0.5) {
                    LabeledContent("Auto-scroll", value: "1 page / \(settings.autoScrollSpeed.formatted()) s")
                }
                Picker("Stop auto-scroll after", selection: $settings.autoScrollStopMinutes) {
                    Text("Never").tag(0)
                    ForEach([5, 10, 15, 30], id: \.self) { minutes in
                        Text("\(minutes) minutes").tag(minutes)
                    }
                    Text("1 hour").tag(60)
                }
                Toggle("Crop borders", isOn: $settings.cropBordersStrip)
                Toggle("Scroll bar", isOn: $settings.readerScrollIndicator)
                Picker("Side margins", selection: $settings.webtoonHorizontalPadding) {
                    Text("None").tag(0)
                    Text("Small").tag(8)
                    Text("Medium").tag(16)
                    Text("Large").tag(24)
                }
            } header: { CalmSectionHeader("Long Strip") } footer: {
                Text("Tap zones scroll most of a screen in long strip and turn the page in continuous; the middle shows the menu. Long press applies to long strip; in continuous, holding a page shares or saves it.")
            }

            Section {
                Toggle(isOn: $settings.readerPinchZoom) {
                    Text("Pinch to zoom")
                    Text("Zoom goes from 1× to 4×. Tap to zoom back out.")
                }
                NavigationLink("Toolbar") { ReaderToolbarEditor() }
            } header: { CalmSectionHeader("Reader") }

            Section {
                ReaderBackgroundPicker(selection: $settings.readerBackground)
            } header: { CalmSectionHeader("Background") } footer: {
                Text("Automatic is white or dark grey with the iPhone's appearance; in the paged modes it takes each page's own margin colour.")
            }
        }
        .navigationTitle("Manga & Webtoon")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - NovelReaderSettingsView

/// Reading behaviour, offline and listening. Text size, font, page colour and spacing live in the reader panel
/// only (PacoDealer, S136) — the copies that used to be here offered different steps than the panel (line spacing in
/// 0.1 steps vs Tight/Normal/Airy), so a value set here showed as nothing selected there (S142 audit).
private struct NovelReaderSettingsView: View {
    @State private var settings = AppSettings.shared
    @State private var player = ListenPlayer.shared
    private let voices = ListenPlayer.voices(for: ListenPlayer.shared.languageCode)

    var body: some View {
        CalmList {
            Section {
                Picker("Layout", selection: $settings.novelReadingMode) {
                    Text("Scroll").tag("scroll")
                    Text("Pages").tag("pages")
                }
                if settings.novelReadingMode == "pages" {
                    Toggle(isOn: $settings.novelPagesContinue) {
                        Text("Continue into next chapter")
                        Text("Off ends each chapter on a Next chapter page.")
                    }
                } else {
                    Toggle(isOn: $settings.novelInfiniteScroll) {
                        Text("Infinite scroll")
                        Text("Carries on into the next chapter.")
                    }
                    Toggle(isOn: $settings.novelSwipeChapters) {
                        Text("Swipe to change chapter")
                        Text("Left for next, right for previous.")
                    }
                }
                Picker("Show menu with", selection: $settings.novelMenuTaps) {
                    Text("One tap").tag(1)
                    Text("Two taps").tag(2)
                }
            } header: { CalmSectionHeader("Reading") } footer: {
                Text("Text size, font, page colour and spacing: tap the middle of a page while reading.")
            }

            // S178 (RESEARCH §25.3 #9): another theme at night — the same choice as the reader's Look tab.
            Section {
                Picker("Night theme", selection: $settings.novelNightTheme) {
                    Text("Off").tag("")
                    ForEach(NightTheme.choices) { Text($0.name).tag($0.id) }
                }
                if !settings.novelNightTheme.isEmpty {
                    Picker("Switch", selection: $settings.novelNightMode) {
                        Text("When the iPhone is dark").tag("system")
                        Text("At set times").tag("schedule")
                    }
                    if settings.novelNightMode == "schedule" {
                        DatePicker("From", selection: minutesBinding(\.novelNightStart), displayedComponents: .hourAndMinute)
                        DatePicker("Until", selection: minutesBinding(\.novelNightEnd), displayedComponents: .hourAndMinute)
                    }
                }
            } header: { CalmSectionHeader("Night") } footer: {
                Text("The reader changes to this theme at night and back in the morning. Choosing a theme in the reader at night changes the night theme.")
            }

            Section {
                Picker("Save ahead", selection: $settings.novelDownloadAhead) {
                    Text("Off").tag(0)
                    ForEach([5, 10, 20, 30], id: \.self) { Text("\($0) chapters").tag($0) }
                }
            } header: { CalmSectionHeader("Offline") } footer: {
                Text(settings.downloadOnlyOnWiFi
                     ? "While you read a novel in your library, the next chapters are saved so they open instantly and work offline. Only on Wi-Fi (Settings → Downloads)."
                     : "While you read a novel in your library, the next chapters are saved so they open instantly and work offline.")
            }

            // Same choices as the full player (S143): presets from the measured rate curve, not the raw
            // 0.3–0.75 utterance rate the old slider showed.
            Section {
                Picker("Speed", selection: Binding(get: { player.speed }, set: { player.setSpeed($0) })) {
                    ForEach(ListenPlayer.speedPresets, id: \.self) { speed in
                        Text(ListenPlayerView.speedLabel(speed)).tag(speed)
                    }
                }
                Picker("Voice", selection: Binding(get: { settings.ttsVoiceId }, set: { player.setVoice($0) })) {
                    Text("Automatic").tag("")
                    ForEach(voices, id: \.identifier) { voice in
                        Text(ListenPlayerView.voiceLabel(voice)).tag(voice.identifier)
                    }
                }
                Toggle(isOn: $settings.ttsHighlight) {
                    Text("Highlight sentence")
                    Text("Marks the sentence being read and follows it.")
                }
                Toggle(isOn: $settings.ttsAutoAdvance) {
                    Text("Continue into next chapter")
                }
                Toggle(isOn: $settings.ttsMixWithOthers) {
                    Text("Play over other audio")
                    Text(settings.ttsMixWithOthers
                         ? "Music and podcasts keep playing. Lock-screen controls don't appear."
                         : "Music and podcasts pause while you listen.")
                }
                .onChange(of: settings.ttsMixWithOthers) { _, _ in player.audioOptionsChanged() }
            } header: { CalmSectionHeader("Listening") } footer: {
                Text("A chosen voice reads novels in its language; others use the best installed voice. More natural voices: iPhone Settings → Accessibility → Read & Speak → Voices.")
            }
        }
        .navigationTitle("Novels")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// A time of day for a minutes-after-midnight setting.
    private func minutesBinding(_ key: ReferenceWritableKeyPath<AppSettings, Int>) -> Binding<Date> {
        Binding(get: {
            Calendar.current.date(bySettingHour: settings[keyPath: key] / 60, minute: settings[keyPath: key] % 60,
                                  second: 0, of: Date()) ?? Date()
        }, set: { date in
            let c = Calendar.current.dateComponents([.hour, .minute], from: date)
            settings[keyPath: key] = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        })
    }
}

// MARK: - UpdatesSettingsView

/// Which library titles a refresh checks. Notifications moved to Settings → Notifications (S142).
struct UpdatesSettingsView: View {
    @State private var settings = AppSettings.shared

    var body: some View {
        CalmList {
            Section {
                Toggle(isOn: $settings.skipUpdateWithUnread) {
                    Text("Titles with unread chapters")
                    Text("You haven't caught up yet.")
                }
                Toggle(isOn: $settings.skipUpdateNotStarted) {
                    Text("Titles you haven't started")
                }
                Toggle(isOn: $settings.skipUpdateCompleted) {
                    Text("Completed titles")
                    Text("Marked Completed by the source.")
                }
                Toggle(isOn: $settings.skipUpdateNotExpected) {
                    Text("Titles not due yet")
                    Text("Each title's release days tell when its next chapter is likely. Checked again from the day before.")
                }
                NavigationLink {
                    ExcludedCategoriesView(settings: settings)
                } label: {
                    LabeledContent("Categories", value: settings.excludedCategoryIds.isEmpty
                                   ? "None" : "\(settings.excludedCategoryIds.count)")
                }
            } header: { CalmSectionHeader("Don't Check") } footer: {
                Text("Skipped titles don't appear in the Updates Summary.")
            }
            Section {
                Toggle(isOn: $settings.updateRefreshMetadata) {
                    Text("Covers and details")
                    Text("Also updates each title's cover, summary, status and genres. Keiyoushi titles need one more request each.")
                }
                Toggle(isOn: $settings.detailRefreshHourly) {
                    Text("Refresh a title at most once an hour")
                    Text("Opening a title shows its saved chapters and asks the source again after an hour. Pull down to refresh any time.")
                }
            } header: { CalmSectionHeader("Refreshing") }
        }
        .navigationTitle("Update Rules")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - SuwayomiSettingsView

struct SuwayomiSettingsView: View {
    @State private var settings = AppSettings.shared
    @State private var status: ConnectionTestStatus = .idle

    var body: some View {
        CalmList {
            Section {
                TextField("http://192.168.1.x:4567", text: $settings.suwayomiURL)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onChange(of: settings.suwayomiURL) { _, _ in status = .idle }

                HStack {
                    Button("Test Connection") {
                        Task { await testConnection() }
                    }
                    .disabled(settings.suwayomiURL.trimmingCharacters(in: .whitespaces).isEmpty
                              || status == .loading)

                    if status == .loading {
                        ProgressView().scaleEffect(0.8)
                    } else if case .connected = status {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    } else if case .failed = status {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                    }

                    Spacer()

                    if !status.label.isEmpty {
                        Text(status.label)
                            .font(.caption)
                            .foregroundStyle(status.color)
                            .lineLimit(1)
                    }
                }

                Link(destination: URL(string: "https://github.com/Suwayomi/Suwayomi-Server#getting-started")!) {
                    HStack {
                        Label("Setup guide", systemImage: "book")
                        Spacer()
                        Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("For people who run their own Suwayomi server. Install it on your computer or NAS, then paste the local IP here.")
                    .font(.caption)
            }
        }
        .navigationTitle("Suwayomi Server")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func testConnection() async {
        status = .loading
        do {
            let sources = try await SuwayomiService.shared.fetchSources()
            status = .connected(sources.count)
        } catch {
            let msg = (error as? URLError)?.localizedDescription ?? error.localizedDescription
            status = .failed(String(msg.prefix(60)))
        }
    }
}

// MARK: - OPDSSettingsView

private struct OPDSSettingsView: View {
    @State private var settings = AppSettings.shared
    @State private var status: ConnectionTestStatus = .idle

    var body: some View {
        CalmList {
            Section {
                TextField("http://192.168.1.x:5000/opds/v1.2/catalog", text: $settings.opdsURL)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onChange(of: settings.opdsURL) { _, _ in status = .idle }

                TextField("Username (optional)", text: $settings.opdsUsername)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)

                SecureField("Password (optional)", text: $settings.opdsPassword)

                HStack {
                    Button("Test Connection") {
                        Task { await testConnection() }
                    }
                    .disabled(settings.opdsURL.trimmingCharacters(in: .whitespaces).isEmpty
                              || status == .loading)

                    if status == .loading {
                        ProgressView().scaleEffect(0.8)
                    } else if case .connected = status {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    } else if case .failed = status {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                    }

                    Spacer()

                    if !status.label.isEmpty {
                        Text(status.label)
                            .font(.caption)
                            .foregroundStyle(status.color)
                            .lineLimit(1)
                    }
                }
            } footer: {
                Text("Connect to a local Kavita or Komga library server via its OPDS catalog URL. Appears as a source in Browse.")
                    .font(.caption)
            }
        }
        .navigationTitle("OPDS Server")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func testConnection() async {
        status = .loading
        do {
            let count = try await OPDSService.shared.testConnection()
            status = .connected(count)
        } catch {
            let msg = (error as? URLError)?.localizedDescription ?? error.localizedDescription
            status = .failed(String(msg.prefix(60)))
        }
    }
}

// MARK: - ExcludedCategoriesView

private struct ExcludedCategoriesView: View {
    let settings: AppSettings
    @State private var categories: [Category] = []

    var body: some View {
        CalmList {
            if categories.isEmpty {
                Text("No categories yet. Create categories in your library to exclude them from update checks.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(categories) { cat in
                    Button {
                        var excluded = settings.excludedCategoryIds
                        if excluded.contains(cat.id) {
                            excluded.removeAll { $0 == cat.id }
                        } else {
                            excluded.append(cat.id)
                        }
                        settings.excludedCategoryIds = excluded
                    } label: {
                        HStack {
                            Text(cat.name)
                                .foregroundStyle(.primary)
                            Spacer()
                            if settings.excludedCategoryIds.contains(cat.id) {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .navigationTitle("Excluded Categories")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            categories = (try? CategoryQueries.fetchAll()) ?? []
        }
    }
}

// MARK: - Preview

#Preview {
    NavigationStack {
        SettingsView()
    }
}


// Local, read-only metadata service. No source or reading-progress records are modified.
@MainActor enum PanelPunkMetron {
    struct Named: Codable { let id: Int?; let name: String }
    struct Series: Codable {
        let id: Int
        let series: String
        let year_began: Int?
        let publisher: Named?
        let imprint: Named?
        let genres: [Named]?
        let desc: String?
        let image: String?
    }
    struct Page: Decodable { let next: String?; let results: [Series] }
    struct Stored: Codable { let series: Series? }
    static let account = "PanelPunk.Metron.Token"
    static var cache: [String: Stored] = {
        guard let data = try? Data(contentsOf: cacheURL) else { return [:] }
        return (try? JSONDecoder().decode([String: Stored].self, from: data)) ?? [:]
    }()
    static var cacheURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("PanelPunkMetron.json")
    }
    static func persist() throws {
        try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(cache).write(to: cacheURL, options: .atomic)
    }
    static func keychainQuery() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: account, kSecAttrAccount as String: "token"]
    }
    static func token() -> String {
        var query = keychainQuery()
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
    static func saveToken(_ token: String) -> Bool {
        let query = keychainQuery()
        let data = Data(token.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var new = query
        new[kSecValueData as String] = data
        new[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(new as CFDictionary, nil) == errSecSuccess
    }
    static func normalized(_ title: String) -> String {
        title.lowercased().replacingOccurrences(of: "[^\\p{L}\\p{N}]+", with: "", options: .regularExpression)
    }
    static func base(_ title: String) -> String {
        title.replacingOccurrences(of: "\\s*\\((?:19|20)[0-9]{2}(?:\\s*[-–]\\s*(?:(?:19|20)[0-9]{2})?)?\\)\\s*$", with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func year(_ title: String) -> Int? {
        guard let range = title.range(of: "\\((?:19|20)[0-9]{2}(?:\\s*[-–]\\s*(?:(?:19|20)[0-9]{2})?)?\\)\\s*$", options: .regularExpression) else { return nil }
        return Int(String(title[range].filter(\.isNumber).prefix(4)))
    }
    static func key(_ manga: Manga) -> String { normalized(manga.title) }
    static func publicationYear(_ manga: Manga) -> String? {
        if let range = manga.title.range(of: #"\((?:19|20)[0-9]{2}(?:\s*[-–]\s*(?:(?:19|20)[0-9]{2})?)?\)\s*$"#, options: .regularExpression) {
            let value = manga.title[range].trimmingCharacters(in: CharacterSet(charactersIn: "() ").union(.newlines))
            let years = value.split(whereSeparator: { $0 == "-" || $0 == "–" }).map { $0.trimmingCharacters(in: .whitespaces) }
            if years.count == 2 { return years.joined(separator: "–") }
            if value.hasSuffix("-") || value.hasSuffix("–") {
                return years.first.map { $0 + (manga.status == .unknown ? "" : (Notation.status(manga.status.rawValue).lowercased() == "ongoing" ? "–Present" : "")) }
            }
            return years.first
        }
        if let year = cache[key(manga)]?.series?.year_began { return String(year) }
        if let year = PanelPunkArtwork.metadata[key(manga)]?.volume?.start_year, !year.isEmpty { return year }
        return nil
    }
    static func displayTitle(_ manga: Manga) -> String {
        publicationYear(manga) == nil ? manga.title : base(manga.title)
    }
    static func heroMetadata(_ manga: Manga) -> String {
        let series = cache[key(manga)]?.series
        let names = [series?.publisher?.name ?? PanelPunkArtwork.metadata[key(manga)]?.volume?.publisher?.name, series?.imprint?.name].compactMap { $0 }
        var parts: [String] = []
        for name in names.isEmpty ? publishers(manga) : names {
            if !name.isEmpty && !parts.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { parts.append(name) }
        }
        if let year = publicationYear(manga) { parts.append(year) }
        return parts.joined(separator: " · ")
    }
    static func heroCredits(_ manga: Manga) -> String {
        var parts: [String] = []
        if let author = manga.author, !author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append("Writer: " + author) }
        if let artist = manga.artist, !artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append("Artist: " + artist) }
        return parts.joined(separator: " · ")
    }
    static func publishers(_ manga: Manga) -> [String] {
        guard let series = cache[key(manga)]?.series, let publisher = series.publisher else {
            if let publisher = PanelPunkArtwork.metadata[key(manga)]?.volume?.publisher?.name { return [PanelPunkCollectionsView.publisher(publisher) ?? publisher] }
            return PanelPunkCollectionsView.publisherLabels(manga.genres)
        }
        let names = [publisher.name, series.imprint?.name].compactMap { $0 }
        return Array(Set(names.map { PanelPunkCollectionsView.publisher($0) ?? $0 })).sorted()
    }
    static func genres(_ manga: Manga) -> [String] {
        PanelPunkCollectionsView.genreLabels(manga.genres + (cache[key(manga)]?.series?.genres?.map(\.name) ?? []))
    }
    static func get<T: Decodable>(_ path: String, query: [URLQueryItem] = [], token: String, maximumWait: TimeInterval? = nil) async throws -> T {
        try await PanelPunkMetronQueue.shared.waitForRequest(maximumWait: maximumWait)
        var url = URLComponents(string: "https://metron.cloud/api/" + path)!
        if !query.isEmpty { url.queryItems = query }
        var request = URLRequest(url: url.url!)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("PanelPunk/1.0", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = maximumWait ?? 35
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        PanelPunkMetronQueue.shared.observeLimits(http)
        if http.statusCode == 429 {
            throw NSError(domain: "Metron", code: 429,
                          userInfo: [NSLocalizedDescriptionKey: "Metron rate limit reached. Cached results remain available."])
        }
        guard http.statusCode == 200 else {
            throw NSError(domain: "Metron", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: http.statusCode == 429 ? "Rate limit reached. Resume later; saved matches are retained." : "Metron HTTP \(http.statusCode)"])
        }
        let decoded: T
        do { decoded = try JSONDecoder().decode(T.self, from: data) }
        catch let error as DecodingError {
            throw NSError(domain: "MetronDecode", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(path): \(String(describing: error))"])
        }
        return decoded
    }
    static func match(_ manga: Manga, token: String, maximumWait: TimeInterval? = nil) async throws -> Series? {
        let title = base(manga.title)
        guard !title.isEmpty else { return nil }
        var query = [URLQueryItem(name: "name", value: title)]
        if let y = year(manga.title) { query.append(URLQueryItem(name: "year_began", value: String(y))) }
        let page: Page = try await get("series/", query: query, token: token, maximumWait: maximumWait)
        let candidates = page.results.filter { normalized(base($0.series)) == normalized(title) && (year(manga.title) == nil || $0.year_began == year(manga.title)) }
        guard page.next == nil, candidates.count == 1, let candidate = candidates.first, candidate.publisher != nil else { return nil }
        do {
            let detail: Series = try await get("series/\(candidate.id)/", token: token, maximumWait: maximumWait)
            return detail
        } catch let error as NSError where error.domain == "MetronDecode" {
            // The exact search match is usable even if the detail schema differs.
            return candidate
        }
    }
}


@MainActor @Observable final class PanelPunkMetronQueue {
    static let shared = PanelPunkMetronQueue()
    private let enabledKey = "PanelPunk.Metron.AutoEnrich"
    private let cooldownKey = "PanelPunk.Metron.NextRequest"
    var enabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }
    var running = false
    var status = ""
    var matched = 0
    var total = 0
    var libraryTotal = 0
    var failures = 0
    var lastFailure = ""
    var secondsRemaining = 0
    private var task: Task<Void, Never>?
    private var nextRequest: Date {
        get { UserDefaults.standard.object(forKey: cooldownKey) as? Date ?? .distantPast }
        set { UserDefaults.standard.set(newValue, forKey: cooldownKey) }
    }
    func cooldown(_ header: String?) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
        let delay = header.flatMap { Double($0) } ?? header.flatMap { formatter.date(from: $0)?.timeIntervalSinceNow } ?? 65
        nextRequest = max(nextRequest, Date(timeIntervalSinceNow: max(65, delay + 2)))
    }
    /// Provider reset headers are absolute Unix timestamps.
    func observeLimits(_ response: HTTPURLResponse) {
        var reset: Date?
        var exhausted = false
        for scope in ["Burst", "Sustained"] {
            let remaining = response.value(forHTTPHeaderField: "X-RateLimit-\(scope)-Remaining").flatMap(Int.init)
            if let remaining, remaining <= 0 {
                exhausted = true
                if let timestamp = response.value(forHTTPHeaderField: "X-RateLimit-\(scope)-Reset").flatMap(Double.init),
                   timestamp.isFinite, timestamp > 0 {
                    reset = max(reset ?? .distantPast, Date(timeIntervalSince1970: timestamp + 2))
                }
            }
        }
        if let reset { nextRequest = max(nextRequest, reset) }
        if response.statusCode == 429 || (exhausted && reset == nil) {
            cooldown(response.value(forHTTPHeaderField: "Retry-After"))
        }
    }

    func waitForRequest(maximumWait: TimeInterval? = nil) async throws {
        let deadline = maximumWait.map { Date(timeIntervalSinceNow: $0) }
        while nextRequest > Date() {
            if let deadline, nextRequest > deadline {
                throw NSError(domain: "Metron", code: 429,
                              userInfo: [NSLocalizedDescriptionKey: "Metron is cooling down. Try again shortly."])
            }
            try Task.checkCancellation()
            secondsRemaining = max(0, Int(ceil(nextRequest.timeIntervalSinceNow)))
            try await Task.sleep(for: .seconds(min(1, nextRequest.timeIntervalSinceNow > 0 ? nextRequest.timeIntervalSinceNow : 0.01)))
        }
        try Task.checkCancellation()
        secondsRemaining = 0
        nextRequest = Date(timeIntervalSinceNow: 6)
    }
    func recount() {
        let keys = Set(( (try? MangaQueries.fetchLibrary()) ?? []).map { PanelPunkMetron.key($0) })
        libraryTotal = keys.count
        total = keys.filter { PanelPunkMetron.cache[$0] != nil }.count
        matched = keys.filter { PanelPunkMetron.cache[$0]?.series != nil }.count
    }
    func start() {
        UserDefaults.standard.set(true, forKey: enabledKey)
        resume()
    }
    func pause() {
        UserDefaults.standard.set(false, forKey: enabledKey)
        task?.cancel()
    }
    func suspend() { task?.cancel() }
    func resume() {
        guard enabled, !running, task == nil, !PanelPunkMetron.token().isEmpty, appDatabase != nil else { return }
        running = true
        task = Task {
            defer { running = false; task = nil; secondsRemaining = 0; recount() }
            do {
                var failed = Set<String>()
                failures = 0
                lastFailure = ""
                while !Task.isCancelled {
                    let titles = try await Task.detached(priority: .utility) {
                        try MangaQueries.fetchLibrary().sorted { ($0.lastReadAt ?? .distantPast) > ($1.lastReadAt ?? .distantPast) }
                    }.value
                    libraryTotal = Set(titles.map { PanelPunkMetron.key($0) }).count
                    recount()
                    let saved = PanelPunkMetron.token()
                    guard !saved.isEmpty else { return }
                    for manga in titles {
                        try Task.checkCancellation()
                        let key = PanelPunkMetron.key(manga)
                        if PanelPunkMetron.cache[key] != nil || failed.contains(key) { continue }
                        status = "Matching \(manga.title)"
                        var result: PanelPunkMetron.Series?
                        var decoded = false
                        while !decoded {
                            try Task.checkCancellation()
                            do {
                                result = try await PanelPunkMetron.match(manga, token: saved)
                                decoded = true
                            } catch let error as NSError where error.domain == "Metron" && error.code == 429 {
                                status = "Metron cooldown — automatically resuming"
                                try await waitForRequest()
                            } catch let error as NSError where error.domain == "MetronDecode" {
                                failed.insert(key)
                                failures = failed.count
                                lastFailure = "\(manga.title): \(error.localizedDescription)"
                                break
                            }
                        }
                        if decoded {
                            PanelPunkMetron.cache[key] = .init(series: result)
                            try PanelPunkMetron.persist()
                            recount()
                        }
                    }
                    status = "Library pass complete. Watching for new comics."
                    try await Task.sleep(for: .seconds(60))
                }
            } catch is CancellationError { status = "Paused. Saved matches retained." }
            catch {
                status = error.localizedDescription
                UserDefaults.standard.set(false, forKey: enabledKey)
            }
        }
    }
    func retry() {
        guard !running else { return }
        PanelPunkMetron.cache = PanelPunkMetron.cache.filter { $0.value.series != nil }
        do { try PanelPunkMetron.persist(); recount(); start() }
        catch { status = error.localizedDescription }
    }
    func test(_ value: String) async {
        guard !running else { return }
        running = true
        defer { running = false; secondsRemaining = 0 }
        do {
            let _: PanelPunkMetron.Page = try await PanelPunkMetron.get("series/", query: [URLQueryItem(name: "name", value: "Deadly Class")], token: value)
            status = "Connected to Metron."
        } catch { status = error.localizedDescription }
    }
}

struct PanelPunkMetronSettings: View {
    @State private var token = ""
    @State private var comicVineKey = ""
    @State private var comicVineStatus = ""
    @State private var cvQueue = PanelPunkCVQueue.shared
    @State private var cacheBytes: Int64 = 0
    @State private var confirmClear = false
    @State private var queue = PanelPunkMetronQueue.shared
    var body: some View {
        CalmList {
            Section(calm: "Metron connection") {
                SecureField("API token", text: $token).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Save & test connection") {
                    let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !value.isEmpty, PanelPunkMetron.saveToken(value) else { queue.status = "Could not save API token."; return }
                    token = ""
                    Task { await queue.test(value) }
                }.disabled(queue.running || token.isEmpty)
                Text(PanelPunkMetron.token().isEmpty ? "No token saved" : "Token saved in Keychain").font(.caption)
            }
            Section(calm: "Comic Vine") {
                SecureField("API key", text: $comicVineKey).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Save API key") {
                    comicVineStatus = PanelPunkArtwork.saveKey(comicVineKey.trimmingCharacters(in: .whitespacesAndNewlines)) ? "Saved in Keychain" : "Could not save key"
                    comicVineKey = ""
                }.disabled(comicVineKey.isEmpty)
                Text(PanelPunkArtwork.apiKey().isEmpty ? "No key saved" : "Key saved in Keychain").font(.caption)
                if !comicVineStatus.isEmpty { Text(comicVineStatus).font(.caption) }
                Button("Test saved connection") { Task { await cvQueue.test() } }.disabled(cvQueue.running || PanelPunkArtwork.apiKey().isEmpty)
                Button(cvQueue.running ? "Pause Comic Vine" : "Enrich missing metadata") {
                    if cvQueue.running { cvQueue.pause() } else { cvQueue.start() }
                }.disabled(PanelPunkArtwork.apiKey().isEmpty)
                Text("Comic Vine: \(cvQueue.matched) matched · \(cvQueue.processed) checked")
                if !cvQueue.status.isEmpty { Text(cvQueue.status).font(.caption) }
                Text("Issue artwork uses Metron first, then Comic Vine. Reading sources are never queried for new covers.").font(.caption)
            }
            Section(calm: "Artwork storage") {
                Text(ByteCountFormatter.string(fromByteCount: cacheBytes, countStyle: .file))
                Button("Refresh storage usage") { cacheBytes = PanelPunkArtwork.imageBytes() }
                Button("Clear cached issue images", role: .destructive) { confirmClear = true }
                    .disabled(!PanelPunkArtwork.imageTasks.isEmpty)
            }
            Section(calm: "Library enrichment") {
                if queue.running {
                    Button("Pause enrichment") { queue.pause() }
                } else {
                    Button("Enrich / resume library") { queue.start() }.disabled(PanelPunkMetron.token().isEmpty)
                }
                Text("\(queue.matched) matched · \(queue.total) processed · \(queue.libraryTotal) library titles")
                if queue.libraryTotal > 0 {
                    ProgressView(value: Double(min(queue.total, queue.libraryTotal)), total: Double(queue.libraryTotal))
                }
                Button("Retry unmatched titles") { queue.retry() }.disabled(queue.running || PanelPunkMetron.token().isEmpty)
                if queue.secondsRemaining > 4 { Text("Cooldown: \(queue.secondsRemaining)s — resumes automatically") }
                if queue.failures > 0 { Text("\(queue.failures) errors · \(queue.lastFailure)").font(.caption) }
                Text("Runs while PanelPunk is open. Progress is saved after each comic. New comics are checked automatically.").font(.caption)
                if !queue.status.isEmpty { Text(queue.status).font(.footnote) }
            }
        }.navigationTitle("Metadata").onAppear { queue.recount(); cvQueue.recount(); cacheBytes = PanelPunkArtwork.imageBytes() }
        .confirmationDialog("Clear cached issue images?", isPresented: $confirmClear) {
            Button("Clear images", role: .destructive) {
                guard PanelPunkArtwork.imageTasks.isEmpty else { return }
                PanelPunkArtwork.imageMemory.removeAllObjects()
                try? FileManager.default.removeItem(at: PanelPunkArtwork.imageDirectory)
                cacheBytes = PanelPunkArtwork.imageBytes()
            }
        } message: { Text("Reading progress, downloads and metadata matches are retained.") }
    }
}

enum PanelPunkShelfSize {
    static func width(_ size: Int, base: CGFloat) -> CGFloat {
        base * [CGFloat(0.78), 1, 1.25, 1.5][min(max(size, 0), 3)]
    }
}
struct PanelPunkHomeSettings: View {
    @AppStorage("ppPublisherLogoSize") private var publisherLogo = 1
    @AppStorage("ppHeroSize") private var hero = 1
    @AppStorage("ppIssueSize") private var issue = 1
    @AppStorage("ppDetailCoverSize") private var detailCover = 1
    private var issueLayout = PanelPunkIssueLayoutPreference()
    var body: some View {
        Form {
            ForEach(PanelPunkHomeSection.allCases) { section in
                NavigationLink(section.title) { PanelPunkLayoutEditor(section: section) }
            }
            picker("Publisher logos", $publisherLogo)
            picker("Hero height", $hero)
            picker("Comic detail cover", $detailCover)
            Picker("Issues layout", selection: issueLayout.selection) {
                ForEach(PanelPunkIssueLayout.allCases) { layout in
                    Label(layout.rawValue, systemImage: layout.icon).tag(layout)
                }
            }
            picker("Issue covers", $issue)
            Button("Restore Defaults") {
                publisherLogo = 1
                hero = 1
                issue = 1
                detailCover = 1
                issueLayout.value = .grid
            }
        }.navigationTitle("Customize Home")
    }
    private func picker(_ title: String, _ value: Binding<Int>) -> some View {
        Picker(title, selection: value) {
            ForEach(0..<4, id: \.self) { n in Text(["Small", "Medium", "Large", "Extra Large"][n]).tag(n) }
        }
    }
}
struct PanelPunkOutlineNumber: View {
    let value: String
    let size: CGFloat
    var body: some View {
        Text(value).font(.system(size: size, weight: .black, design: .default))
            .foregroundStyle(.clear)
            .overlay {
                Canvas { context, bounds in
                    let font = UIFont.systemFont(ofSize: size, weight: .black)
                    let attributed = NSAttributedString(string: value, attributes: [.font: font, .strokeColor: UIColor.red, .strokeWidth: 4])
                    let measured = attributed.size()
                    context.withCGContext { cg in
                        UIGraphicsPushContext(cg)
                        attributed.draw(at: CGPoint(x: (bounds.width - measured.width) / 2, y: (bounds.height - measured.height) / 2))
                        UIGraphicsPopContext()
                    }
                }
            }.accessibilityLabel(value)
    }
}

@MainActor enum PanelPunkArtwork {
    struct Issue: Decodable { let number: String; let image: String? }
    struct IssuePage: Decodable { let results: [Issue]; let next: String? }
    struct CVImage: Codable { let medium_url: String?; let super_url: String? }
    struct CVVolume: Codable {
        let id: Int; let name: String; let start_year: String?
        let description: String?; let image: CVImage?; let publisher: PanelPunkMetron.Named?
    }
    struct CVStored: Codable { let volume: CVVolume? }
    static var metadataFile: URL { file.deletingLastPathComponent().appendingPathComponent("PanelPunkComicVine.json") }
    static var metadata: [String: CVStored] = {
        (try? JSONDecoder().decode([String: CVStored].self, from: Data(contentsOf: metadataFile))) ?? [:]
    }()
    static func matchVolume(_ manga: Manga) async throws -> CVVolume? {
        let title = PanelPunkMetron.base(manga.title)
        let volumes: [CVVolume] = try await cv("volumes/", [.init(name: "filter", value: "name:" + title), .init(name: "field_list", value: "id,name,start_year,description,image,publisher"), .init(name: "limit", value: "100")])
        let matches = volumes.filter { PanelPunkMetron.normalized($0.name) == PanelPunkMetron.normalized(title) && (PanelPunkMetron.year(manga.title) == nil || $0.start_year == PanelPunkMetron.year(manga.title).map { String($0) }) }
        guard volumes.count < 100, matches.count == 1 else { return nil }
        return matches.first
    }
    static func persistMetadata() throws {
        try FileManager.default.createDirectory(at: metadataFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(metadata).write(to: metadataFile, options: .atomic)
    }
    static var imageDirectory: URL { file.deletingLastPathComponent().appendingPathComponent("IssueImages", isDirectory: true) }
    static func imageBytes() -> Int64 {
        let urls = (try? FileManager.default.contentsOfDirectory(at: imageDirectory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return urls.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
    struct CVIssue: Decodable { let issue_number: String; let image: CVImage? }
    struct CVPage<T: Decodable>: Decodable { let results: [T]; let status_code: Int }
    static var busy = false
    static var seriesArtwork: [String: String] = [:]
    static var recovering = Set<String>()
    static func recoverArtwork(_ manga: Manga) async -> String {
        let key = PanelPunkMetron.key(manga)
        guard recovering.insert(key).inserted else { return "Artwork search already running." }
        defer { recovering.remove(key) }
        var errors: [String] = []
        let token = PanelPunkMetron.token()
        if !token.isEmpty {
            do {
                if let match = try await PanelPunkMetron.match(manga, token: token) {
                    PanelPunkMetron.cache[key] = .init(series: match)
                    try PanelPunkMetron.persist()
                }
            } catch { errors.append("Metron: " + error.localizedDescription) }
        }
        if !apiKey().isEmpty {
            do {
                if let match = try await matchVolume(manga) {
                    metadata[key] = .init(volume: match)
                    try persistMetadata()
                }
            } catch { errors.append("Comic Vine: " + error.localizedDescription) }
        }
        NotificationCenter.default.post(name: Notification.Name("PanelPunkArtworkRecovered"), object: nil)
        if seriesCover(manga) != nil { return "Artwork found. Cover refreshed." }
        return errors.isEmpty ? "No unique artwork match found. Check your API credentials and comic title." : errors.joined(separator: "\n")
    }
    static func heroCover(_ manga: Manga) -> URL? {
        if let manual = PanelPunkDiscovery.manualArtwork("library:" + manga.id) { return manual }
        if let value = metadata[PanelPunkMetron.key(manga)]?.volume?.image?.super_url, value.hasPrefix("https://"), let url = URL(string: value) { return url }
        return seriesCover(manga)
    }
    static func seriesCover(_ manga: Manga) -> URL? {
        if let manual = PanelPunkDiscovery.manualArtwork("library:" + manga.id) { return manual }
        let key = PanelPunkMetron.key(manga)
        let value = PanelPunkMetron.cache[key]?.series?.image ?? metadata[key]?.volume?.image?.super_url ?? metadata[key]?.volume?.image?.medium_url ?? seriesArtwork[key] ?? covers[key]?["1.0"]
        guard let value, value.hasPrefix("https://") else { return nil }
        return URL(string: value)
    }
    static func summary(_ manga: Manga) -> String? {
        PanelPunkMetron.cache[PanelPunkMetron.key(manga)]?.series?.desc ?? metadata[PanelPunkMetron.key(manga)]?.volume?.description
    }
    static var nextCV: Date {
        get { UserDefaults.standard.object(forKey: "PanelPunk.ComicVine.NextRequest") as? Date ?? .distantPast }
        set { UserDefaults.standard.set(newValue, forKey: "PanelPunk.ComicVine.NextRequest") }
    }
    static var attempted: [String: Date] = [:]
    static var nextIssueArtworkPage: [String: Int] = [:]
    static var nextCVArtworkOffset: [String: Int] = [:]
    private static var requestedIssueNumbers: [String: Set<String>] = [:]
    private static var artworkJobs: [String: Task<Void, Never>] = [:]
    private static var artworkWaiters: [String: Int] = [:]
    static var covers: [String: [String: String]] = {
        (try? JSONDecoder().decode([String: [String: String]].self, from: Data(contentsOf: file))) ?? [:]
    }()
    static var file: URL { PanelPunkMetron.cacheURL.deletingLastPathComponent().appendingPathComponent("PanelPunkIssueArtwork.json") }
    static func apiKey() -> String {
        var q = PanelPunkMetron.keychainQuery()
        q[kSecAttrService as String] = "PanelPunk.ComicVine"
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
    static func saveKey(_ key: String) -> Bool {
        var q = PanelPunkMetron.keychainQuery()
        q[kSecAttrService as String] = "PanelPunk.ComicVine"
        let data = Data(key.utf8)
        let status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
    static func cv<T: Decodable>(_ path: String, _ query: [URLQueryItem], maximumWait: TimeInterval? = nil) async throws -> [T] {
        let data = try await cvData(path, query, maximumWait: maximumWait)
        let page = try JSONDecoder().decode(CVPage<T>.self, from: data)
        guard page.status_code == 1 else { throw NSError(domain: "Comic Vine API", code: page.status_code) }
        return page.results
    }

    static func cvData(_ path: String, _ query: [URLQueryItem], maximumWait: TimeInterval? = nil) async throws -> Data {
        let deadline = maximumWait.map { Date(timeIntervalSinceNow: $0) }
        while nextCV > Date() {
            if let deadline, nextCV > deadline {
                throw NSError(domain: "Comic Vine HTTP", code: 429,
                              userInfo: [NSLocalizedDescriptionKey: "Comic Vine is cooling down. Try again shortly."])
            }
            try await Task.sleep(for: .seconds(1))
        }
        try Task.checkCancellation()
        nextCV = Date(timeIntervalSinceNow: 20)
        var url = URLComponents(string: "https://comicvine.gamespot.com/api/" + path)!
        url.queryItems = query + [.init(name: "api_key", value: apiKey()), .init(name: "format", value: "json")]
        var request = URLRequest(url: url.url!)
        request.setValue("PanelPunk/1.0", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = maximumWait ?? 35
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 429 {
            let retry = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init) ?? 3600
            nextCV = max(nextCV, Date(timeIntervalSinceNow: max(retry, 20)))
        }
        guard http.statusCode == 200 else { throw NSError(domain: "Comic Vine HTTP", code: http.statusCode) }
        return data
    }
    static var imageMemory = NSCache<NSString, UIImage>()
    static func imageFile(_ url: String) -> URL {
        let name = Data(url.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
        return file.deletingLastPathComponent().appendingPathComponent("IssueImages", isDirectory: true).appendingPathComponent(name + ".jpg")
    }
    static func cachedImage(_ url: String) -> UIImage? {
        if let image = imageMemory.object(forKey: url as NSString) { return image }
        guard let image = UIImage(contentsOfFile: imageFile(url).path) else { return nil }
        imageMemory.setObject(image, forKey: url as NSString)
        return image
    }
    static var imageTasks: [String: Task<UIImage?, Never>] = [:]
    static func image(_ value: String) async -> UIImage? {
        if let cached = cachedImage(value) { return cached }
        if let task = imageTasks[value] { return await task.value }
        guard let url = URL(string: value), url.scheme == "https" else { return nil }
        let task = Task<UIImage?, Never> {
            let request = URLRequest(url: url, timeoutInterval: 15)
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let image = UIImage(data: data) else { return nil }
            let destination = imageFile(value)
            try? FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? image.jpegData(compressionQuality: 0.85)?.write(to: destination, options: .atomic)
            imageMemory.setObject(image, forKey: value as NSString)
            return image
        }
        imageTasks[value] = task
        let result = await task.value
        imageTasks[value] = nil
        return result
    }
    static func cachedURL(_ manga: Manga, _ chapter: Chapter) -> String? {
        guard let n = chapter.chapterNumber, n.isFinite else { return nil }
        return covers[PanelPunkMetron.key(manga)]?[String(Double(n))]
    }
    static func number(_ value: String) -> String { Double(value).map { String($0) } ?? value }
    static func prefetchVisible(_ manga: Manga, chapters: [Chapter]) async {
        for chapter in chapters.prefix(25) {
            guard !Task.isCancelled else { return }
            if let url = await cover(manga, chapter: chapter) {
                _ = await image(url)
            }
        }
    }
    static func cover(_ manga: Manga, chapter: Chapter) async -> String? {
        guard let n = chapter.chapterNumber, n.isFinite else { return nil }
        let key = PanelPunkMetron.key(manga)
        let issue = String(Double(n))
        if let url = covers[key]?[issue] { return url }
        guard !Task.isCancelled, !PanelPunkMetron.token().isEmpty || !apiKey().isEmpty else { return nil }
        if artworkJobs[key] == nil, (attempted[key] ?? .distantPast) >= Date() { return nil }
        requestedIssueNumbers[key, default: []].insert(issue)
        artworkWaiters[key, default: 0] += 1
        defer {
            let remaining = max(0, artworkWaiters[key, default: 1] - 1)
            if remaining == 0 {
                artworkWaiters.removeValue(forKey: key)
                // Finish the bounded metadata batch even if visible cards scroll away.
            } else {
                artworkWaiters[key] = remaining
            }
        }
        if artworkJobs[key] == nil {
            artworkJobs[key] = Task {
                defer {
                    artworkJobs.removeValue(forKey: key)
                    requestedIssueNumbers.removeValue(forKey: key)
                }
                // Keep the global metadata budget, but every visible card,
                // including the first caller, can consume each published page.
                while busy {
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                }
                guard !Task.isCancelled else { return }
                await loadIssueArtwork(manga, key: key, issue: issue)
            }
        }
        while artworkJobs[key] != nil {
            if let url = covers[key]?[issue] { return url }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return nil }
        }
        return covers[key]?[issue]
    }
    private static func loadIssueArtwork(_ manga: Manga, key: String, issue: String) async {
        busy = true
        defer { busy = false }
        attempted[key] = Date(timeIntervalSinceNow: 30)
        var found = covers[key] ?? [:]
        func publish() {
            covers[key] = found
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(covers).write(to: file, options: .atomic)
        }
        func needsMore() -> Bool {
            (requestedIssueNumbers[key] ?? [issue]).contains { found[$0] == nil }
        }
        do {
            let token = PanelPunkMetron.token()
            if !token.isEmpty {
                let series: PanelPunkMetron.Series?
                if let stored = PanelPunkMetron.cache[key] { series = stored.series }
                else {
                    series = try await PanelPunkMetron.match(manga, token: token, maximumWait: 10)
                    if let series {
                        PanelPunkMetron.cache[key] = .init(series: series)
                        try? PanelPunkMetron.persist()
                    }
                }
                if let series {
                    // Resolve the requested issue directly before scanning the series.
                    if found[issue] == nil {
                        let exact: IssuePage? = try? await PanelPunkMetron.get("issue/", query: [.init(name: "series_id", value: String(series.id)), .init(name: "number", value: issue.hasSuffix(".0") ? String(issue.dropLast(2)) : issue)], token: token, maximumWait: 10)
                        if let exact {
                            for item in exact.results where number(item.number) == issue {
                                if let image = item.image, image.hasPrefix("https://") { found[issue] = image }
                            }
                            publish()
                        }
                    }
                    var pageNumber = nextIssueArtworkPage[key, default: 1]
                    let endPage = pageNumber + 4
                    while pageNumber > 0 && pageNumber < endPage {
                        try Task.checkCancellation()
                        let page: IssuePage = try await PanelPunkMetron.get("issue/", query: [.init(name: "series_id", value: String(series.id)), .init(name: "page", value: String(pageNumber)), .init(name: "ordering", value: "number")], token: token, maximumWait: 10)
                        for item in page.results { if let image = item.image, image.hasPrefix("https://") { if found[number(item.number)] == nil { found[number(item.number)] = image } } }
                        nextIssueArtworkPage[key] = page.next == nil ? 0 : pageNumber + 1
                        publish()
                        if page.next == nil { break }
                        pageNumber += 1
                    }
                }
            }
        } catch { /* Secondary provider may still be available. */ }
        if needsMore() && !apiKey().isEmpty && !Task.isCancelled {
            do {
                let volume: CVVolume?
                if let stored = metadata[key] {
                    volume = stored.volume
                } else {
                    let title = PanelPunkMetron.base(manga.title)
                    let volumes: [CVVolume] = try await cv("volumes/", [.init(name: "filter", value: "name:" + title), .init(name: "field_list", value: "id,name,start_year,description,image,publisher"), .init(name: "limit", value: "100")], maximumWait: 10)
                    let matches = volumes.filter { PanelPunkMetron.normalized($0.name) == PanelPunkMetron.normalized(title) && (PanelPunkMetron.year(manga.title) == nil || $0.start_year == PanelPunkMetron.year(manga.title).map { String($0) }) }
                    volume = volumes.count < 100 && matches.count == 1 ? matches.first : nil
                    if let volume {
                        metadata[key] = .init(volume: volume)
                        try? persistMetadata()
                    }
                }
                if let volume {
                    let offset = nextCVArtworkOffset[key, default: 0]
                    if offset >= 0 {
                        try Task.checkCancellation()
                        let items: [CVIssue] = try await cv("issues/", [.init(name: "filter", value: "volume:" + String(volume.id)), .init(name: "field_list", value: "issue_number,image"), .init(name: "limit", value: "100"), .init(name: "offset", value: String(offset))], maximumWait: 10)
                        for item in items { if let image = item.image?.medium_url, image.hasPrefix("https://"), found[number(item.issue_number)] == nil { found[number(item.issue_number)] = image } }
                        nextCVArtworkOffset[key] = items.count < 100 ? -1 : offset + 100
                        publish()
                    }
                }
            } catch { }
        }
        publish()
        if Task.isCancelled || !needsMore() { attempted.removeValue(forKey: key) }
    }
}

@MainActor @Observable final class PanelPunkCVQueue {
    static let shared = PanelPunkCVQueue()
    var running = false
    var status = ""
    var matched = 0
    var processed = 0
    private var task: Task<Void, Never>?
    func recount() {
        let keys = Set(((try? MangaQueries.fetchLibrary()) ?? []).map { PanelPunkMetron.key($0) })
        processed = keys.filter { PanelPunkArtwork.metadata[$0] != nil }.count
        matched = keys.filter { PanelPunkArtwork.metadata[$0]?.volume != nil }.count
    }
    private let enabledKey = "PanelPunk.ComicVine.AutoEnrich"
    private var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    func pause() { UserDefaults.standard.set(false, forKey: enabledKey); task?.cancel() }
    func resume() { if enabled { run() } }
    func start() { UserDefaults.standard.set(true, forKey: enabledKey); run() }
    private func run() {
        guard appDatabase != nil else { return }
        begin()
    }
    func test() async {
        guard !running else { return }
        running = true
        defer { running = false; resume() }
        do {
            let _: [PanelPunkArtwork.CVVolume] = try await PanelPunkArtwork.cv("volumes/", [.init(name: "filter", value: "name:Deadly Class"), .init(name: "field_list", value: "id,name,start_year")])
            status = "Comic Vine connected."
        } catch { status = "Comic Vine connection failed: " + error.localizedDescription }
    }
    private func begin() {
        guard !running, !PanelPunkArtwork.apiKey().isEmpty else { return }
        running = true
        task = Task {
            defer { running = false; task = nil; recount() }
            do {
                let titles = try await Task.detached(priority: .utility) { try MangaQueries.fetchLibrary() }.value
                for manga in titles {
                    try Task.checkCancellation()
                    let key = PanelPunkMetron.key(manga)
                    guard PanelPunkArtwork.metadata[key] == nil else { continue }
                    let metron = PanelPunkMetron.cache[key]?.series
                    guard metron?.image == nil || metron?.desc == nil || metron?.publisher == nil else { continue }
                    status = "Comic Vine: " + manga.title
                    let result = try await PanelPunkArtwork.matchVolume(manga)
                    PanelPunkArtwork.metadata[key] = .init(volume: result)
                    try PanelPunkArtwork.persistMetadata()
                    recount()
                }
                status = "Comic Vine pass complete."
            } catch is CancellationError { status = "Paused. Saved matches retained." }
            catch { status = "Comic Vine paused: " + error.localizedDescription }
        }
    }
}


@MainActor enum PanelPunkLogoComics {
    static let logoMemory = NSCache<NSString, UIImage>()
    static func image(_ value: String) async -> UIImage? {
        if let image = logoMemory.object(forKey: value as NSString) { return image }
        if value.hasPrefix("local-logo:") {
            let name = String(value.dropFirst("local-logo:".count))
            guard UUID(uuidString: name) != nil else { return nil }
            guard let image = UIImage(contentsOfFile: importedDirectory.appendingPathComponent(name + ".png").path), hasVisiblePixels(image) else { return nil }
            logoMemory.setObject(image, forKey: value as NSString)
            return image
        }
        guard let url = URL(string: value), url.scheme == "https" else { return nil }
        let directory = PanelPunkArtwork.imageFile(value).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("TransparentLogos", isDirectory: true)
        let destination = directory.appendingPathComponent(PanelPunkArtwork.imageFile(value).deletingPathExtension().lastPathComponent + ".image")
        if let data = try? Data(contentsOf: destination), let image = UIImage(data: data) {
            logoMemory.setObject(image, forKey: value as NSString)
            return image
        }
        let request = URLRequest(url: url, timeoutInterval: 20)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let image = UIImage(data: data) else { return nil }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: destination, options: .atomic)
        logoMemory.setObject(image, forKey: value as NSString)
        return image
    }
    static var importedDirectory: URL {
        PanelPunkArtwork.imageFile("local").deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("ImportedLogos", isDirectory: true)
    }
    static func importLogo(_ image: UIImage) throws -> String {
        let name = UUID().uuidString
        // Normalize the extracted bitmap into a standard transparent UIKit image
        // before encoding; preserve its original colors and alpha channel.
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.scale = 1
        format.preferredRange = .standard
        let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        guard size.width > 0, size.height > 0 else { throw URLError(.cannotDecodeContentData) }
        let normalized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let data = normalized.pngData(), let decoded = UIImage(data: data),
              hasVisiblePixels(decoded) else {
            throw NSError(domain: "Logo Lab", code: 1, userInfo: [NSLocalizedDescriptionKey: "The saved logo has no visible pixels. Adjust the extraction tolerance and try again."])
        }
        try FileManager.default.createDirectory(at: importedDirectory, withIntermediateDirectories: true)
        try data.write(to: importedDirectory.appendingPathComponent(name + ".png"), options: .atomic)
        let key = "local-logo:" + name
        logoMemory.setObject(decoded, forKey: key as NSString)
        return key
    }
    static func hasVisiblePixels(_ image: UIImage) -> Bool {
        guard let cg = image.cgImage,
              let ctx = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 64, height: 64))
        guard let pixels = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        return stride(from: 3, to: 64 * 64 * 4, by: 4).contains { pixels[$0] > 16 }
    }
    static func qualified(_ name: String, year: String?) -> String {
        guard let year, Int(year) != nil, titleParts(name).1 == nil else { return name }
        return name + " (" + year + ")"
    }
    static func alias(_ name: String) -> String {
        guard let range = name.range(of: " by ", options: .caseInsensitive) else { return name }
        let suffix = String(name[range.upperBound...])
        guard suffix.contains("&") || suffix.localizedCaseInsensitiveContains(" and ") else { return name }
        let title = String(name[..<range.lowerBound])
        return qualified(title, year: titleParts(name).1.map { String($0) })
    }
    static var cached: [String: String] = UserDefaults.standard.dictionary(forKey: "ppLogoURLs.v3") as? [String: String] ?? [:]
    static var overrides: [String: String] = UserDefaults.standard.dictionary(forKey: "ppLogoOverrides") as? [String: String] ?? [:]
    static var candidateURLs: [String: [String: String]] = [:]
    static var misses: [String: Date] = [:]
    static func titleParts(_ value: String) -> (String, Int?) {
        let pattern = #"\s*\((\d{4})(?:\s*[-–]\s*\d{0,4})?\)"#
        let regex = try? NSRegularExpression(pattern: pattern)
        let range = NSRange(value.startIndex..., in: value)
        let year = regex?.firstMatch(in: value, range: range).flatMap { Range($0.range(at: 1), in: value) }.flatMap { Int(value[$0]) }
        let clean = regex?.stringByReplacingMatches(in: value, range: range, withTemplate: "") ?? value
        return (PanelPunkMetron.normalized(clean), year)
    }
    static func score(_ filename: String, name: String) -> Int? {
        let stem = (String(filename.dropFirst(5)) as NSString).deletingPathExtension
        let (base, year) = titleParts(name)
        let (file, fileYear) = titleParts(stem)
        guard !base.isEmpty else { return nil }
        if let requestedYear = year, let candidateYear = fileYear, requestedYear != candidateYear {
            return nil
        }
        let explicit = [base + "logo", "logo" + base, base + "logowide", "logo" + base + "wide"]
        var numbered = false
        for number in 1...9 {
            let suffix = String(number)
            if file == "logo" + base + suffix || file == base + "logo" + suffix {
                numbered = true
                break
            }
        }
        let isExplicit = explicit.contains(file)
        guard file == base || isExplicit || numbered else { return nil }
        let matchScore: Int
        if isExplicit { matchScore = 30 }
        else if numbered { matchScore = 25 }
        else { matchScore = 10 }
        let yearBonus = (year != nil && year == fileYear) ? 100 : 0
        return matchScore + yearBonus
    }
    static var busy = false
    static var diagnostics: [String: String] = [:]
    static var filenames: [String: [String]] = [:]
    static var attempts = Set<String>()
    static var failures = Set<String>()
    static func logo(_ name: String, force: Bool = false, variant: String = "default", comicID: String? = nil, provider: String = "Logo Comics") async -> UIImage? {
        let baseKey = PanelPunkMetron.normalized(name)
        let key = variant == "default" ? baseKey : baseKey + ":" + variant
        guard !key.isEmpty else { return nil }
        attempts.insert(key)
        if !force, let comicID, let url = overrides["comic:" + comicID], let image = await PanelPunkLogoComics.image(url) { return image }
        if !force, let url = overrides[baseKey], let image = await PanelPunkLogoComics.image(url) { return image }
        if force { misses.removeValue(forKey: key); cached.removeValue(forKey: key) }
        diagnostics[key] = "Searching file namespace…"
        if let url = cached[key] { if let image = await PanelPunkLogoComics.image(url) { diagnostics[key] = "Cached logo: " + url; return image }; cached.removeValue(forKey: key) }
        guard misses[key].map({ Date().timeIntervalSince($0) < 86400 }) != true else { return nil }
        while busy {
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return nil }
        }
        if let url = cached[key] { let image = await PanelPunkLogoComics.image(url); diagnostics[key] = image == nil ? "Cached URL image failed" : "Cached logo loaded"; return image }
        guard !Task.isCancelled else { return nil }
        busy = true
        defer { busy = false }
        do {
            let endpoint: String
            switch provider {
            case "Wikimedia Commons": endpoint = "https://commons.wikimedia.org/w/api.php"
            case "Logopedia": endpoint = "https://logos.fandom.com/api.php"
            default: endpoint = "https://logocomics.fandom.com/api.php"
            }
            var components = URLComponents(string: endpoint)!
            components.queryItems = [
                .init(name: "action", value: "query"), .init(name: "generator", value: "search"),
                .init(name: "gsrsearch", value: alias(name) + " logo"), .init(name: "gsrnamespace", value: "6"),
                .init(name: "gsrlimit", value: "50"), .init(name: "prop", value: "imageinfo"),
                .init(name: "iiprop", value: "url"), .init(name: "iiurlwidth", value: "800"),
                .init(name: "format", value: "json")
            ]
            guard let url = components.url else { return nil }
            var request = URLRequest(url: url, timeoutInterval: 25)
            request.setValue("PanelPunk/1.0 (comic logo metadata client)", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { diagnostics[key] = "Search HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)"; failures.insert(key); return nil }
            struct Info: Decodable { let url: String; let thumburl: String? }
            struct Page: Decodable { let title: String; let imageinfo: [Info]? }
            struct Query: Decodable { let pages: [String: Page]? }
            struct APIError: Decodable { let code: String; let info: String }
            struct Result: Decodable { let query: Query?; let error: APIError? }
            let result = try JSONDecoder().decode(Result.self, from: data)
            if let error = result.error { diagnostics[key] = error.code + ": " + error.info; failures.insert(key); return nil }
            let pages = result.query?.pages ?? [:]
            filenames[key] = pages.values.map(\.title).sorted()
            candidateURLs[key] = Dictionary(pages.values.compactMap { page -> (String, String)? in
                guard let info = page.imageinfo?.first else { return nil }
                return (page.title, info.thumburl ?? info.url)
            }, uniquingKeysWith: { first, _ in first })
            if provider != "Logo Comics" {
                diagnostics[key] = provider + ": " + String(pages.count) + " files returned. Select a candidate to preview."
                return nil
            }
            let ranked = pages.values.compactMap { page -> (Page, Int)? in
                if let exact = score(page.title, name: name) { return (page, exact + 20) }
                guard let alternative = score(page.title, name: alias(name)) else { return nil }
                return (page, alternative)
            }.sorted { $0.1 == $1.1 ? $0.0.title < $1.0.title : $0.1 > $1.1 }
            guard let best = ranked.first else { diagnostics[key] = "\(pages.count) files returned; no title matches"; misses[key] = Date(); return nil }
            let chosen = ranked.filter { $0.1 == best.1 }.map { $0.0 }
            guard chosen.count == 1, let info = chosen.first?.imageinfo?.first else { diagnostics[key] = "Multiple equally ranked logos; select a file manually"; misses[key] = Date(); return nil }
            let value = info.thumburl ?? info.url
            guard value.hasPrefix("https://"), let image = await PanelPunkLogoComics.image(value) else { diagnostics[key] = "Matched filename, but image download or decode failed"; failures.insert(key); return nil }
            diagnostics[key] = "Matched and decoded: " + (chosen.first?.title ?? name) + "\nProvider: Logo Comics Wiki\nURL: " + value
            failures.remove(key)
            cached[key] = value
            UserDefaults.standard.set(cached, forKey: "ppLogoURLs.v3")
            return image
        } catch { diagnostics[key] = error.localizedDescription; failures.insert(key); return nil }
    }
    static func test() async throws -> Int {
        var components = URLComponents(string: "https://logocomics.fandom.com/api.php")!
        components.queryItems = [
            .init(name: "action", value: "query"),
            .init(name: "list", value: "categorymembers"),
            .init(name: "cmtitle", value: "Category:Publisher Logos"),
            .init(name: "cmlimit", value: "10"),
            .init(name: "format", value: "json")
        ]
        guard let url = components.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: 25)
        request.setValue("PanelPunk/1.0 (comic logo metadata client)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw NSError(domain: "Logo Comics", code: (response as? HTTPURLResponse)?.statusCode ?? 0, userInfo: [NSLocalizedDescriptionKey: "Logo Comics HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)"])
        }
        struct Member: Decodable { let title: String }
        struct Query: Decodable { let categorymembers: [Member] }
        struct Result: Decodable { let query: Query }
        return try JSONDecoder().decode(Result.self, from: data).query.categorymembers.count
    }
}
struct PanelPunkLogoTitle<Fallback: View>: View {
    let name: String
    var publisher = false
    var height: CGFloat = 85
    var variant = "default"
    var comicID: String? = nil
    var year: String? = nil
    @AppStorage("ppLogoRevision") private var revision = 0
    @ViewBuilder var fallback: () -> Fallback
    @AppStorage("ppTitleLogos") private var titleLogos = true
    @AppStorage("ppPublisherLogos") private var publisherLogos = true
    @State private var image: UIImage?
    @State private var loadedName = ""
    private var enabled: Bool { publisher ? publisherLogos : titleLogos }
    var body: some View {
        Group {
            if enabled, loadedName == name, let image {
                Image(uiImage: image).renderingMode(.original).resizable().scaledToFit().frame(maxHeight: height).accessibilityLabel(name)
            } else { fallback() }
        }.task(id: "\(name):\(variant):\(enabled):\(comicID ?? ""):\(year ?? ""):\(revision)") {
            image = nil
            loadedName = name
            guard enabled else { return }
            let result = await PanelPunkLogoComics.logo(PanelPunkLogoComics.qualified(name, year: year), variant: variant, comicID: comicID)
            guard !Task.isCancelled else { return }
            image = result
        }
    }
}

struct PanelPunkLogoSettings: View {
    var comicID: String? = nil
    var comicTitle: String = ""
    var comicYear: String? = nil
    var coverURL: URL? = nil
    @State private var showLogoLab = false
    @AppStorage("ppLogoRevision") private var revision = 0
    private var overrideKey: String {
        if let comicID { return "comic:" + comicID }
        return PanelPunkMetron.normalized(testedName)
    }
    @AppStorage("ppTitleLogos") private var titleLogos = true
    @AppStorage("ppPublisherLogos") private var publisherLogos = true
    @State private var searchName = ""
    @State private var provider = "Logo Comics"
    @State private var photo: PhotosPickerItem?
    @State private var importing = false
    @State private var customURL = ""
    @State private var preview: UIImage?
    @State private var report = ""
    @State private var returnedFiles: [String] = []
    @State private var testedName = ""
    @State private var selectedURL: String?
    @State private var selectedFile = ""
    @State private var status = "Connection not tested"
    @State private var testing = false
    private func runLogoTest(_ name: String) {
        testing = true
        testedName = name
        selectedURL = nil
        preview = nil
        returnedFiles = []
        report = "Testing " + name + "…"
        Task {
            defer { testing = false }
            let key = PanelPunkMetron.normalized(name) + ":wide"
            preview = await PanelPunkLogoComics.logo(name, force: true, variant: "wide", provider: provider)
            report = name + ": " + (PanelPunkLogoComics.diagnostics[key] ?? "No result")
            returnedFiles = PanelPunkLogoComics.filenames[key] ?? []
        }
    }
    private func prepareImport(_ data: Data) {
        guard let image = UIImage(data: data) else { report = "Unable to decode image"; return }
        prepareImportImage(image)
    }
    private func prepareImportImage(_ image: UIImage) {
        do {
            selectedURL = try PanelPunkLogoComics.importLogo(image)
            preview = image
            selectedFile = "Imported logo"
            testedName = searchName.isEmpty ? comicTitle : searchName
            report = "Imported logo ready. Tap Use This Logo."
        } catch { report = error.localizedDescription }
    }
    private var importControls: some View {
        Section("Custom logo") {
            if coverURL != nil { Button("Extract from Cover") { showLogoLab = true } }
            PhotosPicker(selection: $photo, matching: .images) { Label("Import from Photos", systemImage: "photo") }
            Button("Import from Files") { importing = true }
            TextField("HTTPS image URL", text: $customURL).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Preview URL") {
                testing = true
                selectedURL = nil
                Task {
                    defer { testing = false }
                    preview = await PanelPunkLogoComics.image(customURL)
                    if preview != nil {
                        selectedURL = customURL
                        selectedFile = "Custom URL"
                        testedName = searchName.isEmpty ? comicTitle : searchName
                        report = "URL ready. Tap Use This Logo."
                    } else { report = "Unable to load image URL" }
                }
            }.disabled(testing || !customURL.hasPrefix("https://"))
        }.disabled(comicID == nil && searchName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    var body: some View {
        Form {
            Section {
                Button("Test Connection") {
                    testing = true
                    Task {
                        defer { testing = false }
                        do {
                            let count = try await PanelPunkLogoComics.test()
                            status = "Connected — \(count) publisher category entries returned."
                        } catch { status = error.localizedDescription }
                    }
                }.disabled(testing)
                if testing { ProgressView() }
                Text(status).font(.caption)
                Toggle("Title logos", isOn: $titleLogos)
                Toggle("Publisher logos", isOn: $publisherLogos)
                Text("\(PanelPunkLogoComics.cached.count) cached logo matches").font(.caption)
                Text("Tests use the same wide logo lookup as Home, detail pages and Roulette. Title and year-aware matching; ambiguous matches use text or a manual selection.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Publisher tests") {
                ForEach(["Marvel", "DC Comics", "Image Comics"], id: \.self) { name in
                    Button(name) { runLogoTest(name) }.disabled(testing)
                }
            }
            Section("Comic title tests") {
                Picker("Logo provider", selection: $provider) {
                    ForEach(["Logo Comics", "Wikimedia Commons", "Logopedia"], id: \.self) { Text($0).tag($0) }
                }.disabled(testing)
                ForEach(["X-Men: Deadly Genesis", "Absolute Superman", "Absolute Batman", "100 Bullets", "Batman", "Superman", "The Amazing Spider-Man", "Spawn", "The Walking Dead", "Invincible"], id: \.self) { name in
                    Button(name) { runLogoTest(name) }.disabled(testing)
                }
                TextField("Custom title or publisher", text: $searchName)
                Button("Search logo") { runLogoTest(searchName) }.disabled(testing || searchName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            importControls
            Section("Saved logos") {
                Text("\(PanelPunkLogoComics.overrides.count) manual assignments")
                Text("\(PanelPunkLogoComics.misses.count) unmatched searches this session")
            }
            Section("Diagnostics") {
                Text("Searched: \(PanelPunkLogoComics.attempts.count) · Cached: \(PanelPunkLogoComics.cached.count) · Unmatched: \(PanelPunkLogoComics.misses.count) · Errors: \(PanelPunkLogoComics.failures.count)")
                if !report.isEmpty { Text(report).textSelection(.enabled) }
                if let preview { Image(uiImage: preview).resizable().scaledToFit().frame(maxHeight: 160) }
                if let url = selectedURL, preview != nil {
                    Button("Use This Logo") {
                        PanelPunkLogoComics.overrides[overrideKey] = url
                        revision += 1
                        UserDefaults.standard.set(PanelPunkLogoComics.overrides, forKey: "ppLogoOverrides")
                        report = "Saved override: " + selectedFile
                    }
                }
                if !testedName.isEmpty {
                    Button("Clear Manual Override") {
                        PanelPunkLogoComics.overrides.removeValue(forKey: overrideKey)
                        revision += 1
                        UserDefaults.standard.set(PanelPunkLogoComics.overrides, forKey: "ppLogoOverrides")
                        runLogoTest(testedName)
                    }.disabled(testing)
                }
                ForEach(returnedFiles, id: \.self) { file in
                    Button {
                        guard let url = PanelPunkLogoComics.candidateURLs[PanelPunkMetron.normalized(testedName) + ":wide"]?[file] else { return }
                        testing = true
                        selectedURL = nil
                        preview = nil
                        Task {
                            defer { testing = false }
                            preview = await PanelPunkLogoComics.image(url)
                            if preview != nil { selectedURL = url; selectedFile = file }
                            report = file
                        }
                    } label: { Text(file).font(.caption) }.disabled(testing)
                }
            }
        }.navigationTitle(comicID == nil ? "Logo Comics" : "Edit Title Logo")
            .fullScreenCover(isPresented: $showLogoLab) {
                if let coverURL {
                    NavigationStack {
                        PanelPunkLogoLab(coverURL: coverURL, title: comicTitle) { image in
                            prepareImportImage(image)
                            showLogoLab = false
                        }
                    }
                }
            }
            .onChange(of: photo) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self) { prepareImport(data) }
                    else { report = "Unable to import photo" }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.image]) { result in
                do {
                    let url = try result.get()
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    prepareImport(try Data(contentsOf: url))
                } catch { report = error.localizedDescription }
            }
            .onAppear {
                if comicID != nil && searchName.isEmpty { searchName = PanelPunkLogoComics.qualified(comicTitle, year: comicYear) }
            }
    }
}


// MARK: - Local duplicate library cleanup

private struct PanelPunkDuplicateGroup: Identifiable {
    let id: String
    let title: String
    let year: String?
    let comics: [Manga]
}

private struct PanelPunkDuplicateCleanupView: View {
    @State private var groups: [PanelPunkDuplicateGroup] = []
    @State private var preferredSource = ""
    @State private var selected = Set<String>()
    @State private var loading = true
    @State private var applying = false
    @State private var confirm = false
    @State private var message: String?

    private var sources: [String] {
        Array(Set(groups.flatMap { $0.comics.map(\.sourceId) })).sorted {
            SourceStatus.sourceName($0).localizedStandardCompare(SourceStatus.sourceName($1)) == .orderedAscending
        }
    }

    // Never select a group without exactly one copy on the preferred source.
    private var eligible: [PanelPunkDuplicateGroup] {
        guard !preferredSource.isEmpty else { return [] }
        return groups.filter { group in
            group.comics.filter { $0.sourceId == preferredSource }.count == 1
        }
    }

    private var plan: [PanelPunkDuplicateGroup] { eligible.filter { selected.contains($0.id) } }
    private var removalCount: Int { plan.reduce(0) { $0 + $1.comics.count - 1 } }

    var body: some View {
        List {
            Section {
                Text("Scan your saved library for copies of the same series from different sources. Choose which source to keep. No metadata or source requests are made.")
                    .font(.subheadline).foregroundStyle(.secondary)
                if loading { ProgressView("Scanning library…") }
                else {
                    if PanelPunkGCD.installed {
                        Text("Offline GCD matching enabled. Inferred editions require manual review.").font(.caption)
                        PanelPunkGCDCredit()
                    }
                    Text("\(groups.count) possible duplicate groups")
                        .font(.headline)
                    Picker("Keep source", selection: $preferredSource) {
                        Text("Choose a source").tag("")
                        ForEach(sources, id: \.self) { id in
                            Text(SourceStatus.sourceName(id)).tag(id)
                        }
                    }
                    Button("Rescan library") { Task { await scan() } }
                }
            }
            if !preferredSource.isEmpty && !loading {
                Section {
                    Text("\(eligible.count) groups can keep this source. Groups without exactly one matching copy are left alone.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("Select all matching groups") { selected = Set(eligible.map(\.id)) }
                    Button("Deselect all") { selected = [] }
                }
                ForEach(eligible) { group in
                    Section {
                        Toggle(isOn: Binding(get: { selected.contains(group.id) }, set: { value in
                            if value { selected.insert(group.id) } else { selected.remove(group.id) }
                        })) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(group.title).font(.headline)
                                Text(group.year ?? "Year unavailable — review editions")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }.tint(.red)
                        ForEach(group.comics) { comic in
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(comic.title).font(.subheadline)
                                    Text(SourceStatus.sourceName(comic.sourceId)).font(.caption).foregroundStyle(.secondary)
                                    if comic.lastReadAt != nil {
                                        Text("Reading history saved").font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if comic.sourceId == preferredSource {
                                    Label("Keep", systemImage: "checkmark.circle").foregroundStyle(.green).font(.caption)
                                } else if selected.contains(group.id) {
                                    Label("Remove", systemImage: "minus.circle").foregroundStyle(.red).font(.caption)
                                }
                            }
                        }
                    }
                }
                Section {
                    Button("Remove \(removalCount) duplicates", role: .destructive) { confirm = true }
                        .disabled(removalCount == 0 || applying)
                    if applying { ProgressView() }
                } footer: {
                    Text("Only library membership changes. Progress, notes and downloads remain on their original copies; they are not merged into the kept source. You can add a removed copy again later.")
                }
            }
            if !loading, groups.isEmpty {
                ContentUnavailableView("No duplicates found", systemImage: "checkmark.circle")
            }
        }
        .navigationTitle("Remove Duplicates")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(applying)
        .task { await scan() }
        .onChange(of: preferredSource) { _, _ in
            // Unknown publication years need an explicit opt-in.
            selected = Set(eligible.filter { $0.year != nil }.map(\.id))
        }
        .confirmationDialog("Remove \(removalCount) library copies?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Remove duplicates", role: .destructive) { Task { await apply() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Keep \(SourceStatus.sourceName(preferredSource)) and remove only the selected other copies. Reading data is retained.")
        }
        .alert("Duplicate cleanup", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) { message = nil }
        } message: { Text(message ?? "") }
    }

    private func scan() async {
        loading = true
        defer { loading = false }
        let safe = SafeMode.filter
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                let titles = try MangaQueries.fetchLibrary().filter(safe.allows)
                let keys = (try? PanelPunkGCD.duplicateKeys(titles)) ?? [:]
                return (titles, keys)
            }.value
            try Task.checkCancellation()
            let titles = result.0, gcdKeys = result.1
            // GCD only supplies an identity when the complete title/year matches one record.
            // Without that, use the original conservative matching strategy.
            let grouped = Dictionary(grouping: titles) { manga -> String in
                if let id = gcdKeys[manga.id] { return "gcd:" + String(id) }
                let match = ComicMigrationMatch(manga.title)
                let base = match.title.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
                    .replacingOccurrences(of: "&", with: " and ")
                    .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
                    .map(String.init).joined()
                return base + "|" + (match.year ?? "?")
            }
            groups = grouped.compactMap { key, comics in
                guard let first = comics.first, !key.hasPrefix("|"),
                      Set(comics.map(\.sourceId)).count > 1 else { return nil }
                let match = ComicMigrationMatch(first.title)
                let explicitYears = Set(comics.compactMap { ComicMigrationMatch($0.title).year })
                let allExplicit = comics.allSatisfy { ComicMigrationMatch($0.title).year != nil }
                return PanelPunkDuplicateGroup(id: key, title: match.title,
                                               year: allExplicit && explicitYears.count == 1 ? explicitYears.first : nil,
                                               comics: comics.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending })
            }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            if !sources.contains(preferredSource) { preferredSource = "" }
            selected = Set(eligible.filter { $0.year != nil }.map(\.id))
        } catch {
            if !Task.isCancelled { message = error.localizedDescription }
        }
    }

    private func apply() async {
        let keepSource = preferredSource
        let pairs: [(keep: String, remove: [String])] = plan.compactMap { group in
            guard let keep = group.comics.first(where: { $0.sourceId == keepSource }) else { return nil }
            return (keep.id, group.comics.filter { $0.id != keep.id }.map(\.id))
        }
        applying = true
        defer { applying = false }
        do {
            let count = try await Task.detached(priority: .userInitiated) {
                try MangaQueries.removeDuplicateCopies(pairs)
            }.value
            NotificationCenter.default.post(name: .panelPunkLibraryChanged, object: nil)
            await scan()
            message = "Removed \(count) duplicate library copies. Reading history and downloads were retained."
        } catch {
            message = error.localizedDescription
        }
    }
}

 
// MARK: - Experimental cover logo extraction
struct PanelPunkLogoLab: View {
    let coverURL: URL
    let title: String
    var automatic = false
    let onUse: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var cover: UIImage?
    @State private var output: UIImage?
    @State private var left = 0.05
    @State private var top = 0.02
    @State private var width = 0.90
    @State private var height = 0.28
    @State private var tolerance = 0.20
    @State private var mode = "Light lettering"
    @State private var message = "Loading cover…"
    private var crop: CGRect {
        CGRect(x: left, y: top, width: min(width, 1-left), height: min(height, 1-top))
    }
    private var coverPreview: some View {
        GeometryReader { proxy in
            if let cover {
                let scale = min(proxy.size.width / cover.size.width, proxy.size.height / cover.size.height)
                let w = cover.size.width * scale
                let h = cover.size.height * scale
                ZStack(alignment: .topLeading) {
                    Image(uiImage: cover).resizable().frame(width: w, height: h)
                    Rectangle().strokeBorder(Color.red, lineWidth: 2)
                        .frame(width: w * crop.width, height: h * crop.height)
                        .offset(x: w * crop.minX, y: h * crop.minY)
                }.frame(width: proxy.size.width, height: proxy.size.height)
            }
        }
    }
    private func detectTitle() {
        guard let cg = cover?.cgImage else { return }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        do {
            try VNImageRequestHandler(cgImage: cg).perform([request])
            let words = Set(title.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count > 2 })
            let hits = (request.results ?? []).filter { observation in
                guard let text = observation.topCandidates(1).first?.string.lowercased() else { return false }
                let tokens = Set(text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
                return !words.isDisjoint(with: tokens)
            }
            guard let first = hits.first else { message = "Title not detected. Adjust the crop manually."; return }
            let bounds = hits.dropFirst().reduce(first.boundingBox) { $0.union($1.boundingBox) }
            left = max(0, bounds.minX - 0.03)
            top = max(0, 1 - bounds.maxY - 0.03)
            width = min(1-left, bounds.width + 0.06)
            height = min(1-top, bounds.height + 0.06)
            message = "Suggested title region. Adjust if needed."
            extract()
        } catch { message = error.localizedDescription }
    }
    @State private var savedDiagnostic: UIImage?
    @State private var diagnosticReport = ""
    @State private var diagnosticKey: String?
    private func checkExport(_ image: UIImage) {
        savedDiagnostic = nil
        diagnosticReport = ""
        if let diagnosticKey {
            let name = String(diagnosticKey.dropFirst("local-logo:".count))
            try? FileManager.default.removeItem(at: PanelPunkLogoComics.importedDirectory.appendingPathComponent(name + ".png"))
            PanelPunkLogoComics.logoMemory.removeObject(forKey: diagnosticKey as NSString)
        }
        do {
            let key = try PanelPunkLogoComics.importLogo(image)
            diagnosticKey = key
            let name = String(key.dropFirst("local-logo:".count))
            let url = PanelPunkLogoComics.importedDirectory.appendingPathComponent(name + ".png")
            let data = try Data(contentsOf: url)
            savedDiagnostic = UIImage(data: data)
            diagnosticReport = "Original: \(Int(image.size.width)) × \(Int(image.size.height)) · PNG: \(data.count) bytes · Visible pixels: \(savedDiagnostic.map { PanelPunkLogoComics.hasVisiblePixels($0) } == true ? "yes" : "no")"
        } catch { diagnosticReport = error.localizedDescription }
    }
    private func extract() {
        guard let cg = cover?.cgImage else { return }
        let rect = CGRect(x: crop.minX * CGFloat(cg.width), y: crop.minY * CGFloat(cg.height), width: crop.width * CGFloat(cg.width), height: crop.height * CGFloat(cg.height)).integral
        guard let region = cg.cropping(to: rect) else { return }
        let scale = min(1.0, 1200.0 / Double(max(region.width, region.height)))
        let w = max(1, Int(Double(region.width) * scale))
        let h = max(1, Int(Double(region.height) * scale))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w*4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return }
        ctx.draw(region, in: CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)))
        guard let pixels = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return }
        for i in stride(from: 0, to: w*h*4, by: 4) {
            let r = Double(pixels[i])/255, g = Double(pixels[i+1])/255, b = Double(pixels[i+2])/255
            let luminance = 0.2126*r + 0.7152*g + 0.0722*b
            let signal: Double
            switch mode {
            case "Dark lettering": signal = 1-luminance
            case "Saturated colors": signal = max(r,g,b)-min(r,g,b)
            default: signal = luminance
            }
            let alpha = max(0, min(1, (signal-tolerance)/0.18))
            for channel in 0..<4 { pixels[i+channel] = UInt8(Double(pixels[i+channel])*alpha) }
        }
        if let result = ctx.makeImage() {
            // Copy the extracted bitmap into independently owned storage before
            // the temporary CGContext is released.
            let extracted = UIImage(cgImage: result)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = false
            format.preferredRange = .standard
            output = UIGraphicsImageRenderer(size: extracted.size, format: format).image { _ in
                extracted.draw(at: .zero)
            }
            savedDiagnostic = nil
            diagnosticReport = ""
            message = "Preview the mask before saving."
        }
    }
    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 8) {
                coverPreview.frame(height: max(160, geo.size.height * 0.48))
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                Button("Detect title region", action: detectTitle).disabled(cover == nil)
                Text("Adjust title crop").font(.headline)
                Text("Left"); Slider(value: $left, in: 0...0.95)
                Text("Top"); Slider(value: $top, in: 0...0.95)
                Text("Width"); Slider(value: $width, in: 0.05...1)
                Text("Height"); Slider(value: $height, in: 0.05...1)
                Picker("Lettering", selection: $mode) {
                    ForEach(["Light lettering", "Dark lettering", "Saturated colors"], id: \.self) { Text($0) }
                }
                Text("Background removal"); Slider(value: $tolerance, in: 0...0.95)
                Button("Update transparent preview", action: extract).buttonStyle(.borderedProminent).tint(.red)
                if let output {
                    Image(uiImage: output).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 160).padding().background(Color(white: 0.15))
                    Button("Check saved PNG") { checkExport(output) }.buttonStyle(.bordered)
                    if let savedDiagnostic {
                        Text("Saved PNG — reloaded from disk").font(.caption.bold())
                        Image(uiImage: savedDiagnostic).renderingMode(.original).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 160).padding().background(Color(white: 0.15))
                    }
                    if !diagnosticReport.isEmpty { Text(diagnosticReport).font(.caption).textSelection(.enabled) }
                    Button("Use extracted logo") { onUse(output) }.buttonStyle(.borderedProminent).tint(.red)
                }
                Text(message).font(.caption).foregroundStyle(.secondary)
                    }.padding()
                }
            }
        }.navigationTitle("Logo Lab").toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        .task {
            cover = await PanelPunkArtwork.image(coverURL.absoluteString)
            message = cover == nil ? "Cover unavailable" : "Select the title region."
            if cover != nil { if automatic { detectTitle() } else { extract() } }
        }
    }
}
