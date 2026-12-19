import SwiftUI
import Sparkle

/// Sparkle owns the signed download, installation and relaunch. Keep the
/// decisions in the main window so background checks never take keyboard focus.
@MainActor @Observable
final class Updates: NSObject, SPUUserDriver {
    static let shared = Updates()
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"

    struct Action {
        let title: String
        let perform: () -> Void
        init(_ title: String, _ perform: @escaping () -> Void) {
            self.title = title
            self.perform = perform
        }
    }

    struct Notice {
        var title: String
        var detail = ""
        var primary: Action?
        var secondary: Action?
        var busy = false
        var fraction: Double?
    }

    private(set) var notice: Notice?
    private(set) var automatic = false
    @ObservationIgnored private var updater: SPUUpdater?
    @ObservationIgnored private var expected: UInt64 = 0
    @ObservationIgnored private var received: UInt64 = 0

    func start() {
        guard updater == nil else { return }
        let service = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: nil)
        do {
            try service.start()
            updater = service
            automatic = service.automaticallyChecksForUpdates
        } catch {
            showUpdaterError(error, acknowledgement: {})
        }
    }

    func setAutomatic(_ enabled: Bool) {
        updater?.automaticallyChecksForUpdates = enabled
        automatic = enabled
    }

    func check() {
        if updater == nil { start() }
        guard let updater, updater.canCheckForUpdates, notice == nil else { return }
        updater.checkForUpdates()
    }

    func respond(_ action: Action) {
        notice = nil
        action.perform()
    }

    func show(_ request: SPUUpdatePermissionRequest,
                                     reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        func choose(_ enabled: Bool) {
            automatic = enabled
            reply(SUUpdatePermissionResponse(automaticUpdateChecks: enabled, sendSystemProfile: false))
        }
        notice = Notice(title: "Check for updates automatically?",
                        primary: Action("Enable") { choose(true) }, secondary: Action("No Thanks") { choose(false) })
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        notice = Notice(title: "Checking for updates…", secondary: Action("Cancel", cancellation), busy: true)
    }

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
                         reply: @escaping (SPUUserUpdateChoice) -> Void) {
        let version = appcastItem.displayVersionString
        if appcastItem.isInformationOnlyUpdate {
            notice = Notice(title: "Beautiful Term \(version) is available",
                            primary: Action("View Release") {
                                NSWorkspace.shared.open(Self.releases)
                                reply(.dismiss)
                            }, secondary: Action("Later") { reply(.dismiss) })
        } else if state.stage == .installing {
            showReady(toInstallAndRelaunch: reply)
        } else {
            notice = Notice(title: "Beautiful Term \(version) is available",
                            detail: "You’re using v\(Self.version). You choose when to restart.",
                            primary: Action(state.stage == .downloaded ? "Prepare Update" : "Download") { reply(.install) },
                            secondary: Action("Later") { reply(.dismiss) })
        }
    }

    static let releases = URL(string: "https://github.com/aakritsubedi/beautiful-terminal/releases/latest")!

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        notice = Notice(title: "Beautiful Term v\(Self.version) is up to date",
                        primary: Action("Done", acknowledgement))
    }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        notice = Notice(title: "Update couldn’t finish", detail: error.localizedDescription,
                        primary: Action("View Releases") {
                            NSWorkspace.shared.open(Self.releases)
                            acknowledgement()
                        }, secondary: Action("Dismiss", acknowledgement))
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        expected = 0
        received = 0
        notice = Notice(title: "Downloading update…", secondary: Action("Cancel", cancellation), busy: true)
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        expected = expectedContentLength
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        received += length
        if expected > 0 { notice?.fraction = min(1, Double(received) / Double(expected)) }
    }

    func showDownloadDidStartExtractingUpdate() {
        notice = Notice(title: "Preparing update…", busy: true)
    }

    func showExtractionReceivedProgress(_ progress: Double) { notice?.fraction = progress }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        notice = Notice(title: "Update ready",
                        detail: "Restarting closes all sessions. Save your work first.",
                        primary: Action("Install & Restart") { reply(.install) },
                        secondary: Action("On Quit") { reply(.dismiss) })
    }

    func showInstallingUpdate(withApplicationTerminated terminated: Bool,
                              retryTerminatingApplication: @escaping () -> Void) {
        notice = Notice(title: "Installing update…",
                        primary: terminated ? nil : Action("Retry Restart", retryTerminatingApplication), busy: true)
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        notice = nil
        acknowledgement()
    }

    func dismissUpdateInstallation() { notice = nil }
}

struct UpdateBanner: View {
    let updates: Updates
    let notice: Updates.Notice

    var body: some View {
        HStack(spacing: 12) {
            if notice.busy {
                ProgressView(value: notice.fraction).progressViewStyle(.circular).controlSize(.small)
            } else {
                Image(systemName: "arrow.down.circle").font(.title2).foregroundStyle(.tint)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(notice.title).font(.headline)
                if !notice.detail.isEmpty {
                    Text(notice.detail).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            if let action = notice.secondary { Button(action.title) { updates.respond(action) } }
            if let action = notice.primary {
                Button(action.title) { updates.respond(action) }.buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .frame(maxWidth: 610)
        .background(.regularMaterial, in: .rect(cornerRadius: 14))
        .shadow(color: .black.opacity(0.16), radius: 10, y: 3)
        .padding(14)
    }
}
