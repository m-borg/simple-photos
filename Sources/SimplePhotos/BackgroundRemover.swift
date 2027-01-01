import AppKit
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

public enum BackgroundRemovalError: LocalizedError {
    case noForegroundDetected
    case renderFailed
    case photoshopNotInstalled
    case photoshopAutomationDenied
    case photoshopFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noForegroundDetected:
            return "No foreground subject detected"
        case .renderFailed:
            return "Could not render background-removed image"
        case .photoshopNotInstalled:
            return "Adobe Photoshop is not installed"
        case .photoshopAutomationDenied:
            return "Allow Simple Photos to control Photoshop in System Settings → Privacy & Security → Automation"
        case .photoshopFailed(let detail):
            return detail.isEmpty ? "Photoshop background removal failed" : "Photoshop error: \(detail)"
        }
    }
}

public enum BackgroundRemover {
    /// Uses macOS's native Vision foreground instance mask (the engine behind Finder Quick Actions -> Remove Background)
    /// to lift the foreground subject and return a transparent-background CGImage.
    public static func removeBackground(from cgImage: CGImage) throws -> CGImage {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])

        guard let observation = request.results?.first,
              !observation.allInstances.isEmpty else {
            throw BackgroundRemovalError.noForegroundDetected
        }

        let maskedPixelBuffer = try observation.generateMaskedImage(
            ofInstances: observation.allInstances,
            from: handler,
            croppedToInstancesExtent: false
        )

        let ciImage = CIImage(cvPixelBuffer: maskedPixelBuffer)
        let ciContext = CIContext(options: [.useSoftwareRenderer: false])
        guard let outputCGImage = ciContext.createCGImage(ciImage, from: ciImage.extent) else {
            throw BackgroundRemovalError.renderFailed
        }
        return outputCGImage
    }
}

public enum PhotoshopBackgroundRemover {
    public static let bundleIdentifier = "com.adobe.Photoshop"
    /// Minimum Photoshop version with AI subject/background removal (`autoCutout` arrived in CC 2018 v19.1;
    /// one-click `removeBackground` arrived in 2020 v21.0).
    private static let minimumSupportedVersion: (major: Int, minor: Int) = (19, 1)
    private static let lifecycleLock = NSLock()
    private static var cleanupGeneration: Int = 0
    private static let adobeHelperBundleIDs: Set<String> = [
        "com.adobe.AdobeCRDaemon",
        "com.adobe.AdobeIPCBroker",
        "com.adobe.CCXProcess"
    ]

    public static func parseVersion(_ versionString: String?) -> [Int] {
        guard let versionString else { return [] }
        return versionString
            .split(whereSeparator: { !$0.isNumber })
            .compactMap { Int($0) }
    }

    public static func compareVersions(_ a: [Int], _ b: [Int]) -> ComparisonResult {
        let count = max(a.count, b.count)
        for i in 0..<count {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av != bv {
                return av < bv ? .orderedAscending : .orderedDescending
            }
        }
        return .orderedSame
    }

    public static func isSupportedVersion(_ versionString: String?) -> Bool {
        let parts = parseVersion(versionString)
        guard !parts.isEmpty else {
            // Unknown version string: allow attempt rather than blocking a future release
            return true
        }
        let major = parts[0]
        let minor = parts.count > 1 ? parts[1] : 0
        if major != minimumSupportedVersion.major {
            return major > minimumSupportedVersion.major
        }
        return minor >= minimumSupportedVersion.minor
    }

    /// Discovers all installed Adobe Photoshop app bundles (past, present, beta, and future releases),
    /// preferring the newest supported non-beta release when multiple versions are installed.
    public static func installedAppURLs() -> [URL] {
        var seenPaths = Set<String>()
        var candidates: [URL] = []

        func addIfValid(_ url: URL) {
            let standardized = url.standardizedFileURL
            guard standardized.pathExtension.lowercased() == "app",
                  FileManager.default.fileExists(atPath: standardized.path),
                  seenPaths.insert(standardized.path).inserted else {
                return
            }
            candidates.append(standardized)
        }

        for url in NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleIdentifier) {
            addIfValid(url)
        }

        let fm = FileManager.default
        let applicationsDir = URL(fileURLWithPath: "/Applications", isDirectory: true)
        if let entries = try? fm.contentsOfDirectory(
            at: applicationsDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for entry in entries where entry.lastPathComponent.hasPrefix("Adobe Photoshop") {
                if entry.pathExtension.lowercased() == "app" {
                    addIfValid(entry)
                } else if let contents = try? fm.contentsOfDirectory(
                    at: entry,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                ) {
                    for app in contents where app.pathExtension.lowercased() == "app" && app.lastPathComponent.hasPrefix("Adobe Photoshop") {
                        addIfValid(app)
                    }
                }
            }
        }

        return candidates.sorted { lhs, rhs in
            let lhsBundle = Bundle(url: lhs)
            let rhsBundle = Bundle(url: rhs)
            let lhsVer = parseVersion(lhsBundle?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
            let rhsVer = parseVersion(rhsBundle?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
            let cmp = compareVersions(lhsVer, rhsVer)
            if cmp != .orderedSame {
                return cmp == .orderedDescending
            }
            let lhsBeta = lhs.lastPathComponent.localizedCaseInsensitiveContains("beta")
            let rhsBeta = rhs.lastPathComponent.localizedCaseInsensitiveContains("beta")
            if lhsBeta != rhsBeta {
                return !lhsBeta
            }
            return lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent) == .orderedDescending
        }
    }

    /// Returns the newest installed Adobe Photoshop app bundle URL supporting background removal.
    public static func installedAppURL() -> URL? {
        let all = installedAppURLs()
        if let supported = all.first(where: { url in
            let ver = Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            return isSupportedVersion(ver)
        }) {
            return supported
        }
        return all.first
    }

    public static var isInstalled: Bool {
        guard let url = installedAppURL() else { return false }
        let ver = Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return isSupportedVersion(ver)
    }

    private static func jsonStringLiteral(_ value: String) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: [value], options: [.withoutEscapingSlashes]),
           let json = String(data: data, encoding: .utf8),
           json.count >= 2 {
            // Strip surrounding [ and ]
            return String(json.dropFirst().dropLast())
        }
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
        return "\"\(escaped)\""
    }

    private static func appleScriptStringLiteral(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    public static func buildExtendScript(inputPath: String, outputPath: String) -> String {
        let inputLiteral = jsonStringLiteral(inputPath)
        let outputLiteral = jsonStringLiteral(outputPath)
        // Pure ES3 ExtendScript for maximum compatibility across Photoshop CC 2018 (v19.1) through 2026+ and future versions.
        return """
        #target photoshop
        (function () {
            var prevDialogs = app.displayDialogs;
            var doc = null;
            app.displayDialogs = DialogModes.NO;
            try {
                var inFile = new File(\(inputLiteral));
                var outFile = new File(\(outputLiteral));
                doc = app.open(inFile);

                if (doc.mode !== DocumentMode.RGB) {
                    doc.changeMode(ChangeMode.RGB);
                }
                if (doc.bitsPerChannel === BitsPerChannelType.THIRTYTWO) {
                    doc.bitsPerChannel = BitsPerChannelType.EIGHT;
                }

                var layer = doc.activeLayer;
                if (layer.isBackgroundLayer) {
                    layer.isBackgroundLayer = false;
                }
                if (layer.allLocked) {
                    layer.allLocked = false;
                }

                // Tier 1: One-click Remove Background (Photoshop 2020 v21.0+)
                var removed = false;
                try {
                    executeAction(stringIDToTypeID("removeBackground"), undefined, DialogModes.NO);
                    removed = true;
                } catch (removeBgErr) {}

                // Tier 2: Select Subject (autoCutout, CC 2018 v19.1+) + Reveal Selection layer mask
                if (!removed) {
                    var selectDesc = new ActionDescriptor();
                    selectDesc.putBoolean(stringIDToTypeID("sampleAllLayers"), false);
                    executeAction(stringIDToTypeID("autoCutout"), selectDesc, DialogModes.NO);

                    try {
                        var maskDesc = new ActionDescriptor();
                        maskDesc.putClass(charIDToTypeID("Nw  "), charIDToTypeID("Chnl"));
                        var ref = new ActionReference();
                        ref.putEnumerated(charIDToTypeID("Chnl"), charIDToTypeID("Chnl"), charIDToTypeID("Msk "));
                        maskDesc.putReference(charIDToTypeID("At  "), ref);
                        maskDesc.putEnumerated(charIDToTypeID("Usng"), charIDToTypeID("UsrM"), charIDToTypeID("RvlS"));
                        executeAction(charIDToTypeID("Mk  "), maskDesc, DialogModes.NO);
                        removed = true;
                    } catch (maskErr) {
                        // Tier 3: Invert selection and clear background directly
                        doc.selection.invert();
                        doc.selection.clear();
                        doc.selection.deselect();
                        removed = true;
                    }
                }

                var pngOptions = new PNGSaveOptions();
                pngOptions.compression = 6;
                pngOptions.interlaced = false;
                doc.saveAs(outFile, pngOptions, true, Extension.LOWERCASE);
                return "OK";
            } catch (e) {
                return "ERROR: " + e.toString();
            } finally {
                if (doc !== null) {
                    try {
                        doc.close(SaveOptions.DONOTSAVECHANGES);
                    } catch (closeErr) {}
                }
                app.displayDialogs = prevDialogs;
            }
        })();
        """
    }

    public static func buildAppleScript(appPath: String, scriptPath: String) -> String {
        let appLiteral = appleScriptStringLiteral(appPath)
        let scriptLiteral = appleScriptStringLiteral(scriptPath)
        return """
        set jsxFile to POSIX file \(scriptLiteral)
        with timeout of 120 seconds
            tell application \(appLiteral)
                return do javascript file jsxFile
            end tell
        end timeout
        """
    }

    public static func buildQuitAppleScript(appPath: String) -> String {
        let appLiteral = appleScriptStringLiteral(appPath)
        return """
        tell application \(appLiteral)
            if (count of documents) is 0 then
                quit
            end if
        end tell
        """
    }

    private static func snapshotAdobeHelperPIDs() -> Set<pid_t> {
        var pids = Set<pid_t>()
        for app in NSWorkspace.shared.runningApplications {
            if let bid = app.bundleIdentifier, adobeHelperBundleIDs.contains(bid) {
                pids.insert(app.processIdentifier)
            }
        }
        return pids
    }

    private static func isAnyOtherAdobeGUIAppRunning() -> Bool {
        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular,
                  let bid = app.bundleIdentifier,
                  bid.hasPrefix("com.adobe."),
                  !adobeHelperBundleIDs.contains(bid) else {
                continue
            }
            return true
        }
        return false
    }

    private static func launchInBackground(appURL: URL) -> NSRunningApplication? {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.hides = true
        config.addsToRecentItems = false

        let semaphore = DispatchSemaphore(value: 0)
        var launchedApp: NSRunningApplication?
        NSWorkspace.shared.openApplication(at: appURL, configuration: config) { app, _ in
            launchedApp = app
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 15)
        launchedApp?.hide()
        return launchedApp
    }

    private static func nextCleanupGeneration() -> Int {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        cleanupGeneration &+= 1
        return cleanupGeneration
    }

    private static func isLatestCleanupGeneration(_ gen: Int) -> Bool {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        return cleanupGeneration == gen
    }

    private static func quitAndCleanupHelpers(appURL: URL, preExistingHelperPIDs: Set<pid_t>, expectedGeneration: Int) {
        guard isLatestCleanupGeneration(expectedGeneration) else { return }
        if !NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", buildQuitAppleScript(appPath: appURL.path)]
            process.standardOutput = Pipe()
            process.standardError = Pipe()
            try? process.run()
            process.waitUntilExit()

            // Wait up to 10s for Photoshop's main process to finish exiting
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline {
                guard isLatestCleanupGeneration(expectedGeneration) else { return }
                if NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty {
                    break
                }
                Thread.sleep(forTimeInterval: 0.2)
            }
        }

        // Only clean up helper subprocesses if no newer job started and Photoshop itself actually exited
        guard isLatestCleanupGeneration(expectedGeneration),
              NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty else {
            return
        }

        let otherAdobeActive = isAnyOtherAdobeGUIAppRunning()
        for app in NSWorkspace.shared.runningApplications {
            guard let bid = app.bundleIdentifier,
                  adobeHelperBundleIDs.contains(bid),
                  !preExistingHelperPIDs.contains(app.processIdentifier) else {
                continue
            }
            // Always clean up Crash Processor from this Photoshop bundle; only terminate shared IPC/CCX helpers
            // when no other Adobe Creative Cloud GUI app is running.
            if bid == "com.adobe.AdobeCRDaemon" {
                if app.bundleURL?.path.hasPrefix(appURL.path) == true || !otherAdobeActive {
                    app.terminate()
                }
            } else if !otherAdobeActive {
                app.terminate()
            }
        }

        // Give terminated helpers a brief moment to exit; force terminate any stubborn spawned helper
        let cleanupDeadline = Date().addingTimeInterval(2.5)
        while Date() < cleanupDeadline {
            let remaining = NSWorkspace.shared.runningApplications.filter { app in
                guard let bid = app.bundleIdentifier,
                      adobeHelperBundleIDs.contains(bid),
                      !preExistingHelperPIDs.contains(app.processIdentifier) else {
                    return false
                }
                return bid == "com.adobe.AdobeCRDaemon" || !otherAdobeActive
            }
            if remaining.isEmpty { break }
            Thread.sleep(forTimeInterval: 0.15)
        }
        for app in NSWorkspace.shared.runningApplications {
            guard let bid = app.bundleIdentifier,
                  adobeHelperBundleIDs.contains(bid),
                  !preExistingHelperPIDs.contains(app.processIdentifier),
                  (bid == "com.adobe.AdobeCRDaemon" || !otherAdobeActive) else {
                continue
            }
            app.forceTerminate()
        }
    }

    /// Runs Adobe Photoshop's Remove Background command via AppleScript + ExtendScript on a temp PNG copy.
    /// If Photoshop wasn't already running, launches it hidden in the background and quits it (along with
    /// any helper processes it spawned) afterward, clearing macOS's "Running in Background" Dock badge.
    /// Leaves the original image file untouched.
    public static func removeBackground(
        from cgImage: CGImage,
        onStatus: (@Sendable (String) -> Void)? = nil
    ) throws -> CGImage {
        guard let appURL = installedAppURL() else {
            throw BackgroundRemovalError.photoshopNotInstalled
        }

        let myGeneration = nextCleanupGeneration()
        let wasAlreadyRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty
        var preExistingHelperPIDs = Set<pid_t>()
        var launchedByUs = false
        if !wasAlreadyRunning {
            onStatus?("Starting Photoshop…")
            preExistingHelperPIDs = snapshotAdobeHelperPIDs()
            _ = launchInBackground(appURL: appURL)
            launchedByUs = true
        }
        defer {
            if launchedByUs {
                let capturedHelpers = preExistingHelperPIDs
                DispatchQueue.global(qos: .utility).async {
                    quitAndCleanupHelpers(
                        appURL: appURL,
                        preExistingHelperPIDs: capturedHelpers,
                        expectedGeneration: myGeneration
                    )
                }
            }
        }

        onStatus?("Removing background in Photoshop…")

        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("SimplePhotos-PS-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let inputURL = tempDir.appendingPathComponent("input.png")
        let outputURL = tempDir.appendingPathComponent("output.png")
        let scriptURL = tempDir.appendingPathComponent("remove_bg.jsx")

        guard let dest = CGImageDestinationCreateWithURL(inputURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw BackgroundRemovalError.renderFailed
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw BackgroundRemovalError.renderFailed
        }

        let jsx = buildExtendScript(inputPath: inputURL.path, outputPath: outputURL.path)
        try jsx.write(to: scriptURL, atomically: true, encoding: .utf8)

        let appleScript = buildAppleScript(appPath: appURL.path, scriptPath: scriptURL.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", appleScript]

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()

        // Allow time for Photoshop cold launch + AI model execution (up to 120s)
        let timedOutBox = TimeoutFlag()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 120)
        timer.setEventHandler {
            if process.isRunning {
                timedOutBox.markTimedOut()
                process.terminate()
            }
        }
        timer.resume()
        process.waitUntilExit()
        timer.cancel()

        if timedOutBox.didTimeOut {
            throw BackgroundRemovalError.photoshopFailed("Timed out waiting for Photoshop")
        }

        let stdout = String(data: stdoutPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let stderr = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if process.terminationStatus != 0 {
            if stderr.contains("-1743") || stderr.localizedCaseInsensitiveContains("Not authorized") {
                throw BackgroundRemovalError.photoshopAutomationDenied
            }
            throw BackgroundRemovalError.photoshopFailed(stderr)
        }

        if stdout.hasPrefix("ERROR:") {
            let msg = String(stdout.dropFirst("ERROR:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            throw BackgroundRemovalError.photoshopFailed(msg)
        }

        guard fm.fileExists(atPath: outputURL.path),
              let source = CGImageSourceCreateWithURL(outputURL as CFURL, nil),
              let resultCG = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
            throw BackgroundRemovalError.photoshopFailed("Output image was not created")
        }

        return resultCG
    }
}

private final class TimeoutFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func markTimedOut() {
        lock.lock()
        flag = true
        lock.unlock()
    }

    var didTimeOut: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }
}
