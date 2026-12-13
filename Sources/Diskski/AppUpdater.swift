import Combine
import Sparkle
import SwiftUI

@MainActor
final class AppUpdater: NSObject, ObservableObject, SPUUpdaterDelegate {
    @Published private(set) var canCheck = false
    @Published private(set) var lastChecked: Date?
    @Published private(set) var failure: String?
    @Published var automaticChecks = false {
        didSet { controller?.updater.automaticallyChecksForUpdates = automaticChecks }
    }
    @Published var automaticInstalls = false {
        didSet { controller?.updater.automaticallyDownloadsUpdates = automaticInstalls }
    }
    @Published var includeBeta = UserDefaults.standard.bool(forKey: "IncludeBetaUpdates") {
        didSet { UserDefaults.standard.set(includeBeta, forKey: "IncludeBetaUpdates") }
    }
    private var controller: SPUStandardUpdaterController?
    private weak var model: AppModel?

    func start(model: AppModel) {
        guard controller == nil else { return }
        guard let info = Bundle.main.infoDictionary,
              let feed = info["SUFeedURL"] as? String, URL(string: feed)?.scheme == "https",
              let key = info["SUPublicEDKey"] as? String, Data(base64Encoded: key)?.count == 32 else {
            failure = "This build has no configured update feed."
            return
        }
        self.model = model
        let driver = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        let updater = driver.updater
        do { try updater.start() } catch {
            failure = error.localizedDescription
            return
        }
        failure = nil
        automaticChecks = updater.automaticallyChecksForUpdates
        automaticInstalls = updater.automaticallyDownloadsUpdates
        controller = driver
        updater.publisher(for: \.canCheckForUpdates).receive(on: RunLoop.main).assign(to: &$canCheck)
        updater.publisher(for: \.lastUpdateCheckDate).receive(on: RunLoop.main).assign(to: &$lastChecked)
    }

    func check() { controller?.checkForUpdates(nil) }

    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        includeBeta ? ["beta"] : []
    }

    // Let a move, undo or Empty Trash finish before Sparkle restarts Diskski.
    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        guard model?.busy == true else { return false }
        Task { @MainActor in
            while model?.busy == true { try? await Task.sleep(for: .milliseconds(250)) }
            installHandler()
        }
        return true
    }
}

struct UpdateSettings: View {
    @ObservedObject var updates: AppUpdater

    var body: some View {
        Form {
            Section {
                LabeledContent("Installed version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown")
                Toggle("Check for updates daily", isOn: $updates.automaticChecks)
                Toggle("Download and install updates automatically", isOn: $updates.automaticInstalls)
                    .disabled(!updates.automaticChecks)
                Toggle("Include beta releases", isOn: $updates.includeBeta)
                HStack {
                    Text(updates.lastChecked.map { "Last checked " + $0.formatted() } ?? "No checks yet")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Check Now") { updates.check() }.disabled(!updates.canCheck)
                }
            } header: { Text("Software Updates") } footer: {
                Text(updates.failure ?? "Updates come from updates.chrisziko.net. Scan results stay on this Mac.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 300)
    }
}
