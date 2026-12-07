import Foundation
import Combine
import AppKit
import CryptoKit

@MainActor
final class UpgradeManager: ObservableObject {
    @Published var isRunning = false
    @Published var output = ""
    @Published var completedCount = 0
    @Published var totalCount = 0
    @Published var currentItemName = ""
    /// Items that were upgraded successfully.
    @Published var succeededCount = 0
    /// Items that were skipped or failed.
    @Published var failedCount = 0

    /// Apps that need the App Store — shown in the sheet's App Store section.
    @Published var appStoreApps: [AppInfo] = []
    /// Apps with no auto-upgrade method — shown in the "Manual Update" section.
    @Published var otherIntelApps: [AppInfo] = []

    private var upgradeTask: Task<Void, Never>?
    private var currentChild: ChildProcess?

    private static let armBrewPath   = "/opt/homebrew/bin/brew"
    private static let intelBrewPath = "/usr/local/bin/brew"

    private var armBrewAvailable: Bool {
        FileManager.default.isExecutableFile(atPath: Self.armBrewPath)
    }

    // MARK: - Public API

    /// Categorises all Intel apps and immediately starts auto-upgrades.
    func prepareAndStart(_ allIntelApps: [AppInfo]) {
        appStoreApps   = allIntelApps.filter { $0.source == .application && $0.isAppStoreApp }
        otherIntelApps = allIntelApps.filter {
            $0.source == .application
            && !$0.isAppStoreApp
            && $0.caskName == nil
            && $0.sparkleURL == nil
        }
        var targets: [AppInfo] = []
        targets += allIntelApps.filter { $0.source == .homebrew }
        targets += allIntelApps.filter { $0.source == .application && ($0.caskName != nil || $0.sparkleURL != nil) }

        if !targets.isEmpty {
            begin(targets)
        } else {
            output = ""
            completedCount = 0
            succeededCount = 0
            failedCount = 0
            totalCount = 0
            isRunning = false
        }
    }

    /// Upgrade a single app — works for Homebrew formulas, Cask apps, and Sparkle apps.
    func upgradeOne(_ item: AppInfo) {
        guard item.source == .homebrew || item.caskName != nil || item.sparkleURL != nil else { return }
        appStoreApps = []
        otherIntelApps = []
        begin([item])
    }

    func cancel() {
        upgradeTask?.cancel()
        currentChild?.terminate()
        isRunning = false
        currentItemName = ""
        output += "\n─── Cancelled ───\n"
    }

    // MARK: - Upgrade queue

    private func begin(_ targets: [AppInfo]) {
        upgradeTask?.cancel()
        currentChild?.terminate()
        output = ""
        completedCount = 0
        succeededCount = 0
        failedCount = 0
        totalCount = targets.count
        isRunning = true

        upgradeTask = Task {
            for item in targets {
                guard !Task.isCancelled else { break }
                currentItemName = item.name
                output += "▶ Upgrading \(item.name)...\n"
                let success = await upgradeItem(item)
                completedCount += 1
                if success { succeededCount += 1 } else { failedCount += 1 }
                output += success
                    ? "✓ \(item.name) done.\n\n"
                    : "⚠ \(item.name) was not upgraded.\n\n"
            }
            if !Task.isCancelled {
                isRunning = false
                currentItemName = ""
                output += "─── Finished: \(succeededCount) succeeded, \(failedCount) skipped or failed (of \(totalCount)) ───\n"
            }
        }
    }

    private func upgradeItem(_ item: AppInfo) async -> Bool {
        if item.source == .homebrew {
            return await replaceBrewFormula(item)
        }
        if let cask = item.caskName {
            return await replaceBrewCask(item, cask: cask)
        }
        if let feedURL = item.sparkleURL {
            return await runSparkleUpgrade(item: item, feedURL: feedURL)
        }
        return false
    }

    // MARK: - Homebrew

    private func replaceBrewFormula(_ item: AppInfo) async -> Bool {
        let path = item.executablePath ?? item.bundlePath
        let isIntelPrefix = path.contains("/usr/local/Cellar/")

        if isIntelPrefix && armBrewAvailable {
            // Removing a formula that others depend on would break them, so
            // refuse instead of forcing it with --ignore-dependencies.
            let dependents = await brewDependents(of: item.name, bin: Self.intelBrewPath)
            guard dependents.isEmpty else {
                output += "  ⚠ Skipped: \(item.name) is required by \(dependents.joined(separator: ", ")).\n"
                output += "    Migrate or remove those first, then rescan.\n"
                return false
            }
            output += "  Removing Intel version from /usr/local...\n"
            let removed = await run(Self.intelBrewPath,
                                    args: ["uninstall", "--ignore-dependencies", item.name],
                                    timeout: .seconds(600))
            guard removed.success else {
                output += "  ⚠ Could not remove the Intel version — nothing was changed.\n"
                return false
            }
            output += "  Installing ARM version via /opt/homebrew...\n"
            let alreadyInARM = FileManager.default.fileExists(
                atPath: "/opt/homebrew/Cellar/" + item.name)
            let cmd = alreadyInARM ? "reinstall" : "install"
            return await run(Self.armBrewPath, args: [cmd, item.name], timeout: .seconds(1800)).success
        }

        if isIntelPrefix {
            output += "  ⚠ ARM Homebrew (/opt/homebrew) not found — upgrade only\n"
            return await run(Self.intelBrewPath, args: ["upgrade", item.name], timeout: .seconds(1800)).success
        }

        output += "  Reinstalling via ARM Homebrew...\n"
        return await run(Self.armBrewPath, args: ["reinstall", item.name], timeout: .seconds(1800)).success
    }

    private func replaceBrewCask(_ item: AppInfo, cask: String) async -> Bool {
        await quitRunningApp(at: item.bundlePath, named: item.name)

        let isIntelCask = FileManager.default.fileExists(atPath: "/usr/local/Caskroom/" + cask)

        if isIntelCask && armBrewAvailable {
            output += "  Removing Intel cask from /usr/local...\n"
            let removed = await run(Self.intelBrewPath,
                                    args: ["uninstall", "--ignore-dependencies", "--cask", cask],
                                    timeout: .seconds(900))
            guard removed.success else {
                output += "  ⚠ Could not remove the Intel cask — nothing was changed.\n"
                return false
            }
            output += "  Installing ARM cask via /opt/homebrew...\n"
            let alreadyInARM = FileManager.default.fileExists(
                atPath: "/opt/homebrew/Caskroom/" + cask)
            let cmd = alreadyInARM ? "reinstall" : "install"
            return await installCask(cask, command: cmd, bin: Self.armBrewPath)
        }

        if isIntelCask {
            output += "  ⚠ ARM Homebrew (/opt/homebrew) not found — upgrade only\n"
            return await installCask(cask, command: "upgrade", bin: Self.intelBrewPath)
        }

        output += "  Reinstalling cask via ARM Homebrew...\n"
        return await installCask(cask, command: "reinstall", bin: Self.armBrewPath)
    }

    private func installCask(_ cask: String, command: String, bin: String) async -> Bool {
        let result = await run(bin, args: [command, "--cask", cask], timeout: .seconds(1800))
        if !result.success {
            output += "  ⚠ `brew \(command) --cask \(cask)` failed.\n"
            output += "    If it asks for an administrator password, run it once in Terminal:\n"
            output += "    \(bin) \(command) --cask \(cask)\n"
        }
        return result.success
    }

    /// Installed formulae that depend on `formula`.
    private func brewDependents(of formula: String, bin: String) async -> [String] {
        let result = await run(bin, args: ["uses", "--installed", formula],
                               echo: false, timeout: .seconds(120))
        guard result.success else { return [] }
        return result.output
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Quits the app so its bundle can be replaced safely.
    private func quitRunningApp(at bundlePath: String, named appName: String) async {
        let target = URL(fileURLWithPath: bundlePath).standardizedFileURL
        // Match by bundle URL only: a name match could quit an unrelated app.
        func running() -> [NSRunningApplication] {
            NSWorkspace.shared.runningApplications.filter {
                $0.bundleURL?.standardizedFileURL == target && !$0.isTerminated
            }
        }
        let apps = running()
        guard !apps.isEmpty else { return }

        output += "  Quitting \(appName)...\n"
        apps.forEach { $0.terminate() }

        for _ in 0..<10 {
            try? await Task.sleep(for: .milliseconds(500))
            if running().isEmpty { return }
        }
        running().forEach { $0.forceTerminate() }
        try? await Task.sleep(for: .seconds(1))
    }

    // MARK: - Sparkle

    private func runSparkleUpgrade(item: AppInfo, feedURL: URL) async -> Bool {
        guard feedURL.scheme?.lowercased() == "https" else {
            output += "  ⚠ Update feed is not served over HTTPS — not installing automatically.\n"
            return false
        }

        output += "  Fetching update feed...\n"
        guard let releases = await fetchFeed(from: feedURL), !releases.isEmpty else {
            output += "  Could not read update feed\n"; return false
        }

        let os = ProcessInfo.processInfo.operatingSystemVersion
        let systemVersion = SemanticVersion("\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)")
        guard let release = SparkleFeed.bestRelease(from: releases,
                                                    systemVersion: systemVersion,
                                                    hostSupportsARM64: AppDevice.isAppleSilicon) else {
            output += "  No release in the feed applies to this Mac\n"; return false
        }
        output += "  Latest: \(release.displayVersion) — \(release.url.lastPathComponent)\n"

        // Never "upgrade" to something older than what is already installed.
        if let installed = installedVersion(matching: release, bundlePath: item.bundlePath),
           let candidate = SemanticVersion(release.comparableVersion ?? ""),
           candidate <= installed {
            output += "  Already up to date (v\(installed)).\n"
            return false
        }

        guard release.url.scheme?.lowercased() == "https" else {
            output += "  ⚠ Download URL is not HTTPS — not installing automatically.\n"
            NSWorkspace.shared.open(release.url)
            return false
        }

        // The download is only trustworthy if the app publishes the key its
        // feed entries are signed with, and the entry carries a signature.
        guard let publicKey = sparklePublicKey(bundlePath: item.bundlePath) else {
            output += "  ⚠ \(item.name) does not publish an EdDSA key (SUPublicEDKey), so the download cannot be verified.\n"
            output += "    Opening the download in your browser instead.\n"
            NSWorkspace.shared.open(release.url)
            return false
        }
        guard let signature = release.edSignature else {
            output += "  ⚠ The feed entry has no sparkle:edSignature — cannot verify the download.\n"
            output += "    Opening the download in your browser instead.\n"
            NSWorkspace.shared.open(release.url)
            return false
        }

        output += "  Downloading...\n"
        guard let localURL = await downloadFile(from: release.url) else {
            output += "  Download failed\n"; return false
        }
        var keepDownload = false
        defer { if !keepDownload { try? FileManager.default.removeItem(at: localURL) } }

        if let expected = release.length, expected > 0,
           let actual = fileSize(of: localURL), actual != UInt64(expected) {
            output += "  ⚠ Download size mismatch (expected \(expected) bytes, got \(actual)).\n"
            return false
        }

        guard Self.verifyEdDSA(file: localURL, signature: signature, publicKey: publicKey) else {
            output += "  ✗ Signature check failed — the download was discarded.\n"
            return false
        }
        output += "  ✓ Update signature verified\n"

        let outcome: InstallOutcome
        switch localURL.pathExtension.lowercased() {
        case "dmg": outcome = await installDMG(localURL, for: item)
        case "zip": outcome = await installZIP(localURL, for: item)
        default:
            output += "  Unsupported file type (.\(localURL.pathExtension)) — opening in Finder\n"
            outcome = .manual
        }

        switch outcome {
        case .installed:
            return true
        case .manual:
            keepDownload = true
            output += "  The verified download is selected in Finder — install it manually.\n"
            NSWorkspace.shared.activateFileViewerSelecting([localURL])
            return false
        case .failed:
            return false
        }
    }

    private func fetchFeed(from url: URL) async -> [SparkleRelease]? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode)
        else { return nil }
        return SparkleFeedParser.parse(data: data)
    }

    private func downloadFile(from url: URL) async -> URL? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 60 * 30
        guard let (tempURL, response) = try? await URLSession.shared.download(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode)
        else { return nil }
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + "_" + url.lastPathComponent)
        do { try FileManager.default.moveItem(at: tempURL, to: dest) } catch { return nil }
        return dest
    }

    private func fileSize(of url: URL) -> UInt64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value
    }

    /// The app's own Sparkle public key, used to verify feed downloads.
    private func sparklePublicKey(bundlePath: String) -> String? {
        guard let bundle = Bundle(path: bundlePath),
              let key = bundle.infoDictionary?["SUPublicEDKey"] as? String,
              !key.isEmpty
        else { return nil }
        return key
    }

    /// Version of the installed app, compared against the same field the feed
    /// entry provides (build number vs. marketing version).
    private func installedVersion(matching release: SparkleRelease, bundlePath: String) -> SemanticVersion? {
        guard let info = Bundle(path: bundlePath)?.infoDictionary else { return nil }
        let key = release.buildVersion != nil ? "CFBundleVersion" : "CFBundleShortVersionString"
        guard let raw = info[key] as? String else { return nil }
        return SemanticVersion(raw)
    }

    /// Verifies a Sparkle EdDSA (Ed25519) signature over the downloaded file.
    nonisolated static func verifyEdDSA(file: URL, signature: String, publicKey: String) -> Bool {
        guard let keyData = Data(base64Encoded: publicKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData),
              let signatureData = Data(base64Encoded: signature),
              let contents = try? Data(contentsOf: file, options: .mappedIfSafe)
        else { return false }
        return key.isValidSignature(signatureData, for: contents)
    }

    // MARK: - Installing a downloaded app

    private enum InstallOutcome {
        case installed
        /// Could not install automatically, but the verified download is still
        /// usable — hand it to the user in Finder.
        case manual
        case failed
    }

    private func installDMG(_ dmgURL: URL, for item: AppInfo) async -> InstallOutcome {
        output += "  Mounting disk image...\n"
        let result = await run("/usr/bin/hdiutil",
                               args: ["attach", "-nobrowse", "-noautoopen", "-readonly", "-plist", dmgURL.path],
                               echo: false, mergeStderr: false, timeout: .seconds(180))
        guard result.success, let mountPoint = Self.parseDMGMountPoint(from: result.output) else {
            output += "  Could not mount disk image\n"
            appendIndented(result.output)
            return .failed
        }
        let outcome = await installApp(from: mountPoint, for: item)
        let mp = mountPoint
        Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            p.arguments = ["detach", mp, "-quiet", "-force"]
            try? p.run()
            p.waitUntilExit()
        }
        return outcome
    }

    private func installZIP(_ zipURL: URL, for item: AppInfo) async -> InstallOutcome {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        output += "  Extracting archive...\n"
        let result = await run("/usr/bin/unzip", args: ["-q", zipURL.path, "-d", tempDir.path],
                               echo: false, timeout: .seconds(600))
        guard result.success else {
            output += "  Extraction failed\n"
            appendIndented(result.output)
            return .failed
        }
        return await installApp(from: tempDir.path, for: item)
    }

    private func installApp(from directory: String, for item: AppInfo) async -> InstallOutcome {
        let oldName = URL(fileURLWithPath: item.bundlePath).lastPathComponent
        guard let appPath = Self.findApp(in: directory, preferring: oldName) else {
            output += "  No .app bundle found\n"
            return .manual
        }
        return await installVerifiedApp(at: appPath, for: item)
    }

    /// Verifies the new bundle, swaps it in next to the old one, and rolls
    /// back if anything goes wrong.
    private func installVerifiedApp(at newAppPath: String, for item: AppInfo) async -> InstallOutcome {
        let fm = FileManager.default
        let newURL = URL(fileURLWithPath: newAppPath)
        let oldURL = URL(fileURLWithPath: item.bundlePath).standardizedFileURL
        let target = oldURL.deletingLastPathComponent().appendingPathComponent(newURL.lastPathComponent)
        let replacesOld = target.standardizedFileURL == oldURL

        output += "  Verifying \(newURL.lastPathComponent)...\n"
        guard await verifyCodeSignature(appPath: newAppPath, matching: oldURL.path) else {
            return .manual
        }

        // Only ask a running app to quit once the replacement is known to be good.
        await quitRunningApp(at: item.bundlePath, named: item.name)

        let backupDir = fm.temporaryDirectory.appendingPathComponent("fd-backup-" + UUID().uuidString)
        try? fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
        var backups: [(original: URL, backup: URL)] = []

        func moveAside(_ url: URL) -> Bool {
            guard fm.fileExists(atPath: url.path) else { return true }
            let backup = backupDir.appendingPathComponent(url.lastPathComponent)
            do {
                try fm.moveItem(at: url, to: backup)
                backups.append((url, backup))
                return true
            } catch {
                output += "  Could not move \(url.lastPathComponent) aside: \(error.localizedDescription)\n"
                return false
            }
        }

        var ok = true
        if replacesOld {
            ok = moveAside(oldURL)
        } else if fm.fileExists(atPath: target.path) {
            ok = moveAside(target)
        }

        if ok {
            output += "  Installing \(newURL.lastPathComponent) → \(target.path)...\n"
            let copy = await run("/usr/bin/ditto", args: [newAppPath, target.path],
                                 echo: false, timeout: .seconds(900))
            ok = copy.success
            if !ok {
                output += "  Copy failed:\n"
                appendIndented(copy.output)
            }
        }
        if ok {
            ok = await verifyInstalledApp(at: target.path)
        }
        if ok, !replacesOld, fm.fileExists(atPath: oldURL.path) {
            // The new version ships under a different bundle name: retire the old copy.
            if moveAside(oldURL) {
                output += "  Removed previous \(oldURL.lastPathComponent)\n"
            }
        }

        if ok {
            output += "  ✓ Installed\n"
            try? fm.removeItem(at: backupDir)
            return .installed
        }

        // Roll back so the user is left with exactly what they had.
        if fm.fileExists(atPath: target.path) { try? fm.removeItem(at: target) }
        for entry in backups.reversed() {
            try? fm.moveItem(at: entry.backup, to: entry.original)
        }
        try? fm.removeItem(at: backupDir)
        output += "  ↩ Nothing was changed — the previous version is still in place.\n"
        return .manual
    }

    /// Checks the freshly installed bundle: signature, Gatekeeper, and that it
    /// really is an Apple Silicon build (otherwise the upgrade is pointless).
    private func verifyInstalledApp(at appPath: String) async -> Bool {
        guard await verifyCodeSignature(appPath: appPath, matching: nil) else { return false }
        let executable = Bundle(path: appPath)?.executablePath
        let archs = executable.map { MachOReader.architectures(for: $0) } ?? []
        guard archs.contains(where: { $0.isARM }) else {
            output += "  ⚠ The new version is still Intel-only — not keeping it.\n"
            return false
        }
        return true
    }

    /// Verifies the code signature and Gatekeeper assessment. When
    /// `previousPath` is given, the signing team must match the installed app.
    private func verifyCodeSignature(appPath: String, matching previousPath: String?) async -> Bool {
        let verify = await run("/usr/bin/codesign",
                               args: ["--verify", "--deep", "--strict", "--verbose=2", appPath],
                               echo: false, timeout: .seconds(300))
        guard verify.success else {
            output += "  ✗ Code signature is invalid:\n"
            appendIndented(verify.output)
            return false
        }

        let assess = await run("/usr/sbin/spctl",
                               args: ["--assess", "--type", "execute", "--verbose=4", appPath],
                               echo: false, timeout: .seconds(120))
        guard assess.success else {
            output += "  ✗ Gatekeeper rejected this app (unsigned or not notarised):\n"
            appendIndented(assess.output)
            return false
        }

        if let previousPath,
           let newTeam = await teamID(of: appPath),
           let oldTeam = await teamID(of: previousPath),
           newTeam != oldTeam {
            output += "  ✗ Signed by a different team (\(newTeam) instead of \(oldTeam)) — not installing.\n"
            return false
        }
        return true
    }

    private func teamID(of appPath: String) async -> String? {
        let info = await run("/usr/bin/codesign", args: ["-dv", "--verbose=4", appPath],
                             echo: false, timeout: .seconds(60))
        for line in info.output.components(separatedBy: .newlines)
        where line.hasPrefix("TeamIdentifier=") {
            let value = String(line.dropFirst("TeamIdentifier=".count))
                .trimmingCharacters(in: .whitespaces)
            return value == "not set" ? nil : value
        }
        return nil
    }

    private func appendIndented(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        output += trimmed
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { "    " + $0 }
            .joined(separator: "\n") + "\n"
    }

    // MARK: - Process runner

    struct ProcessResult: Sendable {
        let exitCode: Int32
        let output: String
        let timedOut: Bool
        var success: Bool { exitCode == 0 && !timedOut }
    }

    /// Runs `exe` and returns its combined stdout + stderr.
    ///
    /// Nothing here blocks a Swift concurrency thread: the pipe is drained on a
    /// dispatch queue and exit is awaited through `terminationHandler`. A
    /// blocking `waitUntilExit()` plus a blocking read starved the watchdog on
    /// small machines, so timeouts and cancellation silently stopped working.
    @discardableResult
    func run(_ exe: String, args: [String], echo: Bool = true, mergeStderr: Bool = true,
             timeout: Duration = .seconds(120)) async -> ProcessResult {
        guard FileManager.default.isExecutableFile(atPath: exe) else {
            let message = "  Error: \(exe) is not available\n"
            if echo { output += message }
            return ProcessResult(exitCode: -1, output: message, timedOut: false)
        }

        let child = ChildProcess()
        child.process.executableURL = URL(fileURLWithPath: exe)
        child.process.arguments = args
        child.process.standardOutput = child.pipe
        child.process.standardError = mergeStderr ? child.pipe : FileHandle.nullDevice
        currentChild = child

        let buffer = OutputBuffer()
        DispatchQueue(label: "fd.process.reader", qos: .utility).async { [weak self] in
            let handle = child.pipe.fileHandleForReading
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                if echo, let text = String(data: chunk, encoding: .utf8), !text.isEmpty {
                    // Synchronous, so the log is complete once run() returns.
                    // The main thread is suspended awaiting the child here, so
                    // this cannot deadlock.
                    DispatchQueue.main.sync {
                        MainActor.assumeIsolated { self?.output += text }
                    }
                }
            }
            buffer.markFinished()
        }

        let timeoutSeconds = Double(timeout.components.seconds)
            + Double(timeout.components.attoseconds) / 1_000_000_000_000_000_000
        let watchdog = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "fd.process.watchdog"))
        watchdog.schedule(deadline: .now() + timeoutSeconds)
        watchdog.setEventHandler {
            guard child.process.isRunning else { return }
            child.markTimedOut()
            child.terminate()
        }

        let exitCode: Int32 = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !child.cancelled else {
                    continuation.resume(returning: -1)
                    return
                }
                child.process.terminationHandler = { process in
                    continuation.resume(returning: process.terminationStatus)
                }
                do {
                    try child.process.run()
                    watchdog.resume()
                } catch {
                    child.process.terminationHandler = nil
                    watchdog.cancel()
                    try? child.pipe.fileHandleForWriting.close()
                    buffer.markFinished()
                    continuation.resume(returning: -1)
                }
            }
        } onCancel: {
            child.markCancelled()
            child.terminate()
        }
        watchdog.cancel()
        // Best effort: helps the reader reach EOF if a grandchild inherited the pipe.
        try? child.pipe.fileHandleForWriting.close()

        // Wait for the reader to reach EOF, but never let a stray grandchild
        // that inherited the pipe stall the queue.
        for _ in 0..<40 where !buffer.isFinished {
            try? await Task.sleep(for: .milliseconds(50))
        }
        let text = buffer.text
        if currentChild === child { currentChild = nil }

        guard child.timedOut else {
            return ProcessResult(exitCode: exitCode, output: text, timedOut: false)
        }
        let message = "  ⚠ Timed out after \(Int(timeout.components.seconds))s\n"
        if echo { output += message }
        return ProcessResult(exitCode: exitCode, output: text + message, timedOut: true)
    }

    // MARK: - Parsing helpers

    nonisolated static func parseDMGMountPoint(from plistString: String) -> String? {
        guard let data = plistString.data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]]
        else { return nil }
        let mountPoints = entities.compactMap { $0["mount-point"] as? String }
        return mountPoints.first(where: { $0 != "/" }) ?? mountPoints.first
    }

    /// Finds the app bundle to install inside a mounted image or an extracted
    /// archive, preferring the bundle that keeps the installed app's name
    /// (disk images often ship an extra uninstaller app).
    nonisolated static func findApp(in directory: String, preferring name: String? = nil) -> String? {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: directory) else { return nil }

        func pick(_ candidates: [String], in base: String) -> String? {
            let apps = candidates.filter { $0.hasSuffix(".app") && !$0.hasPrefix(".") }
            if let name, let match = apps.first(where: { $0 == name }) { return base + "/" + match }
            return apps.sorted().first.map { base + "/" + $0 }
        }

        // Root level
        if let app = pick(entries, in: directory) { return app }
        // One level deep (e.g. some DMGs have a subfolder)
        for entry in entries.sorted() where !entry.hasPrefix(".") {
            let sub = directory + "/" + entry
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: sub, isDirectory: &isDir), isDir.boolValue else { continue }
            if let subEntries = try? fm.contentsOfDirectory(atPath: sub),
               let app = pick(subEntries, in: sub) { return app }
        }
        return nil
    }
}

// MARK: - Child process plumbing

/// Thread-safe box around a `Process` and its pipe so it can be handed to
/// detached tasks.
private final class ChildProcess: @unchecked Sendable {
    let process = Process()
    let pipe = Pipe()

    private let lock = NSLock()
    private var isCancelled = false
    private var hasTimedOut = false

    var cancelled: Bool { lock.withLock { isCancelled } }
    var timedOut: Bool { lock.withLock { hasTimedOut } }

    func markCancelled() { lock.withLock { isCancelled = true } }
    func markTimedOut() { lock.withLock { hasTimedOut = true } }

    /// SIGTERM, then SIGKILL if the child ignores it. Uses a dispatch timer so
    /// it still fires when the concurrency pool is busy.
    func terminate() {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) {
            if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
        }
    }
}

/// Thread-safe accumulator for a child's output.
private final class OutputBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var finished = false

    func append(_ chunk: Data) { lock.withLock { data.append(chunk) } }
    func markFinished() { lock.withLock { finished = true } }

    var isFinished: Bool { lock.withLock { finished } }
    var text: String { lock.withLock { String(data: data, encoding: .utf8) ?? "" } }
}

// MARK: - Version comparison

/// A tolerant version comparator: "1.10" > "1.9", "2.0-beta1" < "2.0".
struct SemanticVersion: Comparable, Hashable, Sendable {
    let components: [Int]
    let prerelease: String?

    init?(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.lowercased().hasPrefix("v") { text.removeFirst() }
        if let plus = text.firstIndex(of: "+") { text = String(text[text.startIndex..<plus]) }

        var main = text
        var pre: String?
        if let dash = text.firstIndex(of: "-") {
            main = String(text[text.startIndex..<dash])
            pre = String(text[text.index(after: dash)...])
        }

        var numbers: [Int] = []
        for part in main.split(separator: ".", omittingEmptySubsequences: false) {
            let digits = part.prefix(while: { $0.isNumber })
            guard !digits.isEmpty, let value = Int(digits) else { return nil }
            if digits.count != part.count {
                // "3b1" → 3 with a pre-release marker
                let suffix = String(part.dropFirst(digits.count))
                pre = pre.map { $0 + suffix } ?? suffix
            }
            numbers.append(value)
        }
        guard !numbers.isEmpty else { return nil }

        components = numbers
        prerelease = (pre?.isEmpty ?? true) ? nil : pre
    }

    /// Equality follows the ordering, so "1.2" and "1.2.0" are the same version.
    static func == (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        !(lhs < rhs) && !(rhs < lhs)
    }

    func hash(into hasher: inout Hasher) {
        var normalized = components
        while normalized.count > 1, normalized.last == 0 { normalized.removeLast() }
        hasher.combine(normalized)
        hasher.combine(prerelease)
    }

    static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for index in 0..<count {
            let l = index < lhs.components.count ? lhs.components[index] : 0
            let r = index < rhs.components.count ? rhs.components[index] : 0
            if l != r { return l < r }
        }
        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil):     return false
        case (nil, _?):      return false  // a release outranks any pre-release
        case (_?, nil):      return true
        case let (l?, r?):   return l.compare(r, options: .numeric) == .orderedAscending
        }
    }
}

// MARK: - Sparkle feed

/// One `<item>` of a Sparkle appcast that carries a downloadable enclosure.
struct SparkleRelease: Sendable, Hashable {
    let url: URL
    /// `sparkle:version` — compared against the app's CFBundleVersion.
    let buildVersion: String?
    /// `sparkle:shortVersionString` — compared against CFBundleShortVersionString.
    let shortVersion: String?
    let minimumSystemVersion: String?
    /// Non-nil for beta / custom channels, which are never auto-installed.
    let channel: String?
    /// Base64 EdDSA signature of the enclosure.
    let edSignature: String?
    let length: Int?
    /// Lower-cased tokens from `sparkle:hardwareRequirements`, e.g. ["arm64"].
    let hardwareRequirements: Set<String>

    var displayVersion: String { shortVersion ?? buildVersion ?? "?" }
    var comparableVersion: String? { buildVersion ?? shortVersion }
}

enum SparkleFeed {
    /// Picks the newest release that applies to this Mac.
    static func bestRelease(from releases: [SparkleRelease],
                            systemVersion: SemanticVersion?,
                            hostSupportsARM64: Bool = true) -> SparkleRelease? {
        let eligible = releases.filter { release in
            if let channel = release.channel, !channel.isEmpty { return false }
            if let minimum = release.minimumSystemVersion,
               let required = SemanticVersion(minimum),
               let systemVersion, required > systemVersion { return false }
            if release.hardwareRequirements.contains("arm64"), !hostSupportsARM64 { return false }
            return true
        }
        return eligible.max { isOlder($0, than: $1) }
    }

    private static func isOlder(_ lhs: SparkleRelease, than rhs: SparkleRelease) -> Bool {
        switch (SemanticVersion(lhs.comparableVersion ?? ""),
                SemanticVersion(rhs.comparableVersion ?? "")) {
        case let (l?, r?): return l < r
        case (nil, _?):    return true
        case (_?, nil):    return false
        default:
            return lhs.displayVersion.compare(rhs.displayVersion, options: .numeric) == .orderedAscending
        }
    }
}

final class SparkleFeedParser: NSObject, XMLParserDelegate {
    private(set) var releases: [SparkleRelease] = []

    private var insideItem = false
    private var itemAttributes: [String: String] = [:]
    private var itemElements: [String: String] = [:]
    private var enclosureAttributes: [String: String]?
    private var currentElementName: String?
    private var currentElementKey: String?
    private var currentText = ""

    /// Sparkle allows these both as attributes and as child elements of
    /// `<item>`; the official format uses child elements for most of them.
    private static let textElements = [
        "minimumSystemVersion", "channel", "version", "shortVersionString",
        "hardwareRequirements",
    ]

    static func parse(data: Data) -> [SparkleRelease] {
        let delegate = SparkleFeedParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.releases
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        switch elementName {
        case "item":
            insideItem = true
            itemAttributes = attributeDict
            itemElements = [:]
            enclosureAttributes = nil
        case "enclosure" where insideItem:
            enclosureAttributes = attributeDict
        default:
            if insideItem, let key = Self.key(for: elementName) {
                currentElementName = elementName
                currentElementKey = key
                currentText = ""
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard currentElementKey != nil else { return }
        currentText += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        if let name = currentElementName, name == elementName {
            itemElements[currentElementKey ?? ""] = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            currentElementName = nil
            currentElementKey = nil
            currentText = ""
            return
        }

        guard elementName == "item" else { return }
        defer {
            insideItem = false
            itemAttributes = [:]
            itemElements = [:]
            enclosureAttributes = nil
            currentElementName = nil
            currentElementKey = nil
            currentText = ""
        }
        guard let enclosure = enclosureAttributes else { return }

        // Precedence: enclosure attributes > item child elements > item attributes.
        var attributes = itemAttributes
        for (key, value) in itemElements where !value.isEmpty { attributes[key] = value }
        attributes.merge(enclosure) { _, enclosureValue in enclosureValue }

        guard let urlString = value(attributes, "url"),
              let url = URL(string: urlString)
        else { return }

        releases.append(SparkleRelease(
            url: url,
            buildVersion: value(attributes, "sparkle:version"),
            shortVersion: value(attributes, "sparkle:shortVersionString"),
            minimumSystemVersion: value(attributes, "sparkle:minimumSystemVersion"),
            channel: value(attributes, "sparkle:channel"),
            edSignature: value(attributes, "sparkle:edSignature"),
            length: value(attributes, "length").flatMap { Int($0) },
            hardwareRequirements: hardwareRequirements(attributes)
        ))
    }

    /// Sparkle writes requirements as a whitespace or comma separated list.
    private func hardwareRequirements(_ attributes: [String: String]) -> Set<String> {
        guard let raw = value(attributes, "sparkle:hardwareRequirements") else { return [] }
        let separators = CharacterSet.whitespaces.union(CharacterSet(charactersIn: ","))
        return Set(raw
            .components(separatedBy: separators)
            .map { $0.lowercased() }
            .filter { !$0.isEmpty })
    }

    /// Normalises `<sparkle:minimumSystemVersion>` / `<minimumSystemVersion>`
    /// to the `sparkle:`-prefixed attribute spelling.
    private static func key(for elementName: String) -> String? {
        for local in textElements
        where elementName == local || elementName.hasSuffix(":" + local) {
            return "sparkle:" + local
        }
        return nil
    }

    /// Looks up an attribute by exact name, then by any namespace prefix
    /// (`sparkle:version`, `sp:version`, …).
    private func value(_ attributes: [String: String], _ name: String) -> String? {
        if let exact = attributes[name] { return exact }
        let local = name.hasPrefix("sparkle:") ? String(name.dropFirst("sparkle:".count)) : name
        let suffix = ":" + local
        return attributes.first { $0.key.hasSuffix(suffix) }?.value
    }
}
