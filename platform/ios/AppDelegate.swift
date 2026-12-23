import UIKit
import Flutter
import UniformTypeIdentifiers
import CryptoKit
import UserNotifications
import LocalAuthentication

@main
@objc class AppDelegate: FlutterAppDelegate, UIDocumentPickerDelegate, UIDocumentInteractionControllerDelegate {
    private let channelName = "docsgrid/storage"
    private var appLockContext: LAContext?
    private let currentBookmarkKey = "docsgrid_storage_bookmark"
    private let bookmarkListKey = "docsgrid_storage_bookmarks"
    private let phoneFolderBookmarkKey = "docsgrid_phone_browse_bookmark"
    private let recoveryDestinationBookmarkKey = "docsgrid_ios_recovery_destination_bookmark"
    private var pendingFolderIsPhone = false
    private var pendingFolderIsAuxiliary = false
    private var pendingFolderIsExport = false
    private var pendingFolderIsRecoveryDestination = false
    private var pendingFolderResult: FlutterResult?
    private var documentController: UIDocumentInteractionController?
    private var previewScopedURL: URL?
    private var previewScopeHeld = false
    private let storageQueue = DispatchQueue(label: "com.docsgrid.storage-io", qos: .userInitiated)
    private let storageQueueSlots = DispatchSemaphore(value: 64)
    private let duplicateQueue = DispatchQueue(label: "com.docsgrid.duplicate-io", qos: .utility)
    private let duplicateSlots = DispatchSemaphore(value: 1)

    override func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        GeneratedPluginRegistrant.register(with: self)
        if let controller = window?.rootViewController as? FlutterViewController {
            let aboutChannel = FlutterMethodChannel(name: "docsgrid/about", binaryMessenger: controller.binaryMessenger)
            aboutChannel.setMethodCallHandler { call, result in
                if call.method == "openPrivacyPolicy" {
                    guard let address = call.arguments as? String,
                          address == "https://arunsonly.github.io/Docs-Grid/privacy.html?v=2",
                          let url = URL(string: address) else { result(false); return }
                    UIApplication.shared.open(url, options: [:]) { opened in result(opened) }
                    return
                }
                guard call.method == "installedVersion" else { result(FlutterMethodNotImplemented); return }
                let info = Bundle.main.infoDictionary ?? [:]
                result(["version": info["CFBundleShortVersionString"] as? String ?? "",
                        "build": info["CFBundleVersion"] as? String ?? ""])
            }
            let lockChannel = FlutterMethodChannel(name: "docsgrid/app_lock",
                binaryMessenger: controller.binaryMessenger)
            lockChannel.setMethodCallHandler { [weak self] call, result in
                guard let self else { result(false); return }
                let context = LAContext()
                var error: NSError?
                switch call.method {
                case "available":
                    result(context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error))
                case "authenticate":
                    guard self.appLockContext == nil else {
                        result(FlutterError(code: "BUSY", message: "Authentication is already in progress.", details: nil))
                        return
                    }
                    guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
                        result(false)
                        return
                    }
                    self.appLockContext = context
                    context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock DocsGrid") { success, _ in
                        DispatchQueue.main.async {
                            self.appLockContext = nil
                            context.invalidate()
                            result(success)
                        }
                    }
                default: result(FlutterMethodNotImplemented)
                }
            }
            let channel = FlutterMethodChannel(name: channelName, binaryMessenger: controller.binaryMessenger)
            channel.setMethodCallHandler { [weak self] call, result in
                guard let self else {
                    result(FlutterError(code: "UNAVAILABLE", message: "DocsGrid storage is unavailable.", details: nil))
                    return
                }
                if call.method == "chooseFolder" ||
                    call.method == "choosePhoneFolder" ||
                    call.method == "chooseBackupExportFolder" ||
                    call.method == "chooseIosRecoveryDestination" ||
                    call.method == "choosePdfRecoveryFolder" ||
                    call.method == "chooseBackupChainFolder" ||
                    call.method == "openPdf" {
                    self.handle(call, result: result)
                } else {
                    // Bound pending provider operations. Reject immediately on
                    // the main thread rather than allowing an unbounded GCD backlog.
                    guard self.storageQueueSlots.wait(timeout: .now()) == .success else {
                        result(FlutterError(
                            code: "BUSY",
                            message: "DocsGrid storage is busy. Please retry after the current file operation finishes.",
                            details: nil
                        ))
                        return
                    }
                    self.storageQueue.async {
                        defer { self.storageQueueSlots.signal() }
                        self.handle(call) { value in
                            DispatchQueue.main.async { result(value) }
                        }
                    }
                }
            }
            let duplicateChannel = FlutterMethodChannel(
                name: "docsgrid/duplicates", binaryMessenger: controller.binaryMessenger)
            duplicateChannel.setMethodCallHandler { [weak self] call, result in
                guard let self else {
                    result(FlutterError(code: "UNAVAILABLE", message: "Storage unavailable.", details: nil))
                    return
                }
                guard call.method == "probe" else { result(FlutterMethodNotImplemented); return }
                guard self.duplicateSlots.wait(timeout: .now()) == .success else {
                    result(FlutterError(code: "BUSY", message: "Duplicate worker busy.", details: nil))
                    return
                }
                self.duplicateQueue.async {
                    defer { self.duplicateSlots.signal() }
                    do {
                        let args = call.arguments as? [String: Any] ?? [:]
                        let raw = try self.stringArg(args, "uri")
                        let url = raw.hasPrefix("/") ? URL(fileURLWithPath: raw) : try self.urlArg(args, "uri")
                        let value = try self.duplicateProbe(url: url, hash: args["hash"] as? Bool == true)
                        DispatchQueue.main.async { result(value) }
                    } catch {
                        DispatchQueue.main.async {
                            result(FlutterError(code: "DUPLICATE_PROBE", message: error.localizedDescription, details: nil))
                        }
                    }
                }
            }
            let notificationChannel = FlutterMethodChannel(
                name: "docsgrid/notifications",
                binaryMessenger: controller.binaryMessenger
            )
            notificationChannel.setMethodCallHandler { call, result in
                if call.method == "isReminderSoundEnabled" {
                    UNUserNotificationCenter.current().getNotificationSettings { settings in
                        let enabled = settings.soundSetting == .enabled
                        DispatchQueue.main.async { result(enabled) }
                    }
                    return
                }
                guard call.method == "openSettings" else {
                    result(FlutterMethodNotImplemented)
                    return
                }
                guard let settingsURL = URL(string: UIApplication.openSettingsURLString) else {
                    result(FlutterError(code: "SETTINGS_ERROR", message: "Notification settings URL is unavailable.", details: nil))
                    return
                }
                DispatchQueue.main.async {
                    UIApplication.shared.open(settingsURL, options: [:]) { opened in
                        if opened {
                            result(true)
                        } else {
                            result(FlutterError(code: "SETTINGS_ERROR", message: "Could not open iOS app settings.", details: nil))
                        }
                    }
                }
            }
        }
        return super.application(application, didFinishLaunchingWithOptions: launchOptions)
    }

    private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        do {
            let args = call.arguments as? [String: Any] ?? [:]
            switch call.method {
            case "chooseFolder", "choosePhoneFolder", "chooseBackupExportFolder", "choosePdfRecoveryFolder", "chooseBackupChainFolder", "chooseIosRecoveryDestination":
                guard pendingFolderResult == nil else {
                    result(FlutterError(code: "BUSY", message: "Folder picker is already open.", details: nil))
                    return
                }
                pendingFolderResult = result
                pendingFolderIsPhone = call.method == "choosePhoneFolder"
                pendingFolderIsAuxiliary = call.method != "chooseFolder" && call.method != "choosePhoneFolder"
                pendingFolderIsRecoveryDestination = call.method == "chooseIosRecoveryDestination"
                pendingFolderIsExport = call.method == "chooseBackupExportFolder" || pendingFolderIsRecoveryDestination
                let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
                picker.delegate = self
                picker.allowsMultipleSelection = false
                picker.modalPresentationStyle = .formSheet
                window?.rootViewController?.present(picker, animated: true)
            case "getIosRecoveryDestination":
                result(try selectedRecoveryDestination())
            case "clearIosRecoveryDestination":
                // Disconnect automatic copies only. Never delete external files.
                UserDefaults.standard.removeObject(forKey: recoveryDestinationBookmarkKey)
                result(true)
            case "getAccessibleScanRoots":
                // iOS cannot enumerate all device storage. Only scan the
                // independently granted Apple Files browsing folder.
                if let folder = try selectedPhoneFolder() {
                    result([folder])
                } else {
                    result([])
                }
            case "getFreeStorageBytes":
                let attributes = try FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())
                result(attributes[.systemFreeSize] as? NSNumber)
            case "getPortableDataLocations":
                guard let selected = try selectedFolder(), let root = URL(string: selected["uri"] ?? "") else {
                    throw storageError("Choose a DocsGrid storage folder first.")
                }
                // Match Android's root detection. Selecting an existing DocsGrid
                // folder must reuse it rather than create DocsGrid/DocsGrid.
                let docsGrid = try docsGridRoot(for: root)
                let documents = try ensureDirectory(parent: docsGrid, name: "Documents")
                let folders = try ensureDirectory(parent: docsGrid, name: "Folders")
                let database = try ensureDirectory(parent: docsGrid, name: "Database")
                let recovery = try ensureDirectory(parent: docsGrid, name: "Recovery")
                result([
                    "rootUri": docsGrid.absoluteString,
                    "databaseUri": database.absoluteString,
                    "recoveryUri": recovery.absoluteString,
                    "libraryUri": folders.absoluteString,
                    "documentsUri": documents.absoluteString
                ])
            case "consumeSharedPdfs":
                let root = incomingShareDirectory()
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                // Do not destroy accepted copies from a development
                // installation which still used the old cache directory.
                let locations = [root, legacyIncomingShareDirectory()]
                var files: [URL] = []
                for folder in locations where FileManager.default.fileExists(atPath: folder.path) {
                    files += try FileManager.default.contentsOfDirectory(
                        at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                        options: [.skipsHiddenFiles]
                    )
                }
                result(files.filter { $0.pathExtension.lowercased() == "pdf" }.map { file in
                    let base = file.deletingPathExtension().lastPathComponent
                    let name: String
                    if base.count > 37, UUID(uuidString: String(base.prefix(36))) != nil,
                       base.dropFirst(36).first == "_" {
                        name = String(base.dropFirst(37))
                    } else {
                        name = base
                    }
                    return ["path": file.path, "name": name]
                })
            case "finishSharedPdf":
                let path = try stringArg(args, "path")
                let outcome = try stringArg(args, "outcome")
                guard outcome == "committed" || outcome == "cancelled" else {
                    throw storageError("Invalid incoming-share completion state.")
                }
                let target = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
                let permittedRoots = [incomingShareDirectory(), legacyIncomingShareDirectory()]
                    .map { $0.standardizedFileURL.resolvingSymlinksInPath().path }
                guard permittedRoots.contains(target.deletingLastPathComponent().path),
                      target.pathExtension.lowercased() == "pdf",
                      UUID(uuidString: String(target.deletingPathExtension()
                            .lastPathComponent.prefix(36))) != nil else {
                    throw storageError("The selected file is not an owned DocsGrid incoming share.")
                }
                if FileManager.default.fileExists(atPath: target.path) {
                    try FileManager.default.removeItem(at: target)
                }
                result(true)
            case "getSelectedFolder":
                guard let selected = try selectedFolder(), let root = URL(string: selected["uri"] ?? "") else {
                    result(nil)
                    return
                }
                let docsGrid = try docsGridRoot(for: root)
                let folders = try ensureDirectory(parent: docsGrid, name: "Folders")
                result(["uri": folders.absoluteString, "name": "DocsGrid/Folders"])
            case "checkStorageAccess":
                result(checkStorageAccess())
            case "savePdf":
                let parent = try urlArg(args, "treeUri")
                guard let typed = args["bytes"] as? FlutterStandardTypedData else {
                    throw storageError("PDF bytes were not supplied.")
                }
                let name = try stringArg(args, "name")
                result(try savePdf(parent: parent, name: name, data: typed.data).absoluteString)
            case "createDirectory":
                let parent = try urlArg(args, "parentUri")
                let name = try stringArg(args, "name")
                result(try createDirectory(parent: parent, name: name).absoluteString)
            case "copyPdf":
                let source = try urlArg(args, "sourceUri")
                let parent = try urlArg(args, "parentUri")
                let name = try stringArg(args, "name")
                result(try copyPdf(source: source, parent: parent, name: name,
                    preserveLastModified: (args["preserveLastModified"] as? Bool) == true).absoluteString)
            case "copyPdfToPath", "copyStorageFileToPath":
                let source = try urlArg(args, "sourceUri")
                let destinationPath = try stringArg(args, "destinationPath")
                let destination = URL(fileURLWithPath: destinationPath)
                guard isInsideAppContainer(destination.resolvingSymlinksInPath()) else {
                    throw storageError("The staging destination must be inside DocsGrid.")
                }
                try withAllBookmarkAccess {
                    let accessed = source.startAccessingSecurityScopedResource()
                    defer { if accessed { source.stopAccessingSecurityScopedResource() } }
                    let parent = destination.deletingLastPathComponent()
                    try FileManager.default.createDirectory(
                        at: parent,
                        withIntermediateDirectories: true
                    )
                    // Never truncate or remove an existing destination. Stage in
                    // the same directory, verify, then atomically publish.
                    guard !FileManager.default.fileExists(atPath: destination.path) else {
                        throw storageError("The destination file already exists.")
                    }
                    let sourceDigest = try sha256Pdf(url: source)
                    let stamp: Date?
                    if (args["preserveLastModified"] as? Bool) == true {
                        stamp = try source.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                    } else { stamp = nil }
                    let temporary = parent.appendingPathComponent(".docsgrid-copy-\(UUID().uuidString).tmp")
                    defer { try? FileManager.default.removeItem(at: temporary) }
                    FileManager.default.createFile(atPath: temporary.path, contents: nil)
                    let input = try FileHandle(forReadingFrom: source)
                    defer { try? input.close() }
                    let output = try FileHandle(forWritingTo: temporary)
                    defer { try? output.close() }
                    while true {
                        let chunk = try input.read(upToCount: 64 * 1024) ?? Data()
                        if chunk.isEmpty { break }
                        try output.write(contentsOf: chunk)
                    }
                    try output.synchronize()
                    guard sourceDigest == (try sha256Pdf(url: temporary)) else {
                        throw storageError("The temporary PDF copy failed SHA-256 verification.")
                    }
                    if let stamp = stamp {
                        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: temporary.path)
                    }
                    try FileManager.default.moveItem(at: temporary, to: destination)
                }
                result(true)
            case "copyFileToStorage":
                let source = URL(fileURLWithPath: try stringArg(args, "sourcePath"))
                let parent = try urlArg(args, "parentUri")
                let name = try stringArg(args, "name")
                guard isInsideAppContainer(source.resolvingSymlinksInPath()) else {
                    throw storageError("Only DocsGrid-owned staged files can be exported.")
                }
                result(try exportVerifiedFile(source: source, parent: parent, name: name).absoluteString)
            case "samePhysicalPdf":
                let first = try urlArg(args, "sourceUri")
                let second = try urlArg(args, "otherUri")
                let same = try withAllBookmarkAccess {
                    if first.resolvingSymlinksInPath().standardizedFileURL == second.resolvingSymlinksInPath().standardizedFileURL { return true }
                    let a = try first.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
                    let b = try second.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
                    guard let a = a as? NSObject, let b = b as? NSObject else {
                        throw storageError("The Files provider did not expose a safe file identity.")
                    }
                    return a.isEqual(b)
                }
                result(same)
            case "sha256Pdf":
                let url = try urlArg(args, "uri")
                result(try sha256Pdf(url: url))
            case "pdfMoveMetadata":
                let url = try urlArg(args, "uri")
                result(try withAllBookmarkAccess {
                    let values = try url.resourceValues(forKeys: [.nameKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
                    guard values.isDirectory != true else { throw storageError("Expected a PDF file.") }
                    var row: [String: Any] = ["name": values.name ?? url.lastPathComponent]
                    if let size = values.fileSize { row["sizeBytes"] = size }
                    if let stamp = values.contentModificationDate {
                        row["lastModified"] = Int64(stamp.timeIntervalSince1970 * 1000)
                    }
                    return row
                })
            case "writeTextFile":
                let parent = try urlArg(args, "parentUri")
                let name = try stringArg(args, "name")
                let contents = try stringArgAllowEmpty(args, "contents")
                result(try writeTextFile(parent: parent, name: name, contents: contents).absoluteString)
            case "readTextFile":
                let url = try urlArg(args, "uri")
                result(try readTextFile(url: url))
            case "listDirectory":
                let url = try urlArg(args, "uri")
                result(try listDirectory(url: url))
            case "readPdf":
                let url = try urlArg(args, "uri")
                result(try readPdf(url: url))
            case "findChildUri":
                let parent = try urlArg(args, "parentUri")
                let name = try stringArg(args, "name")
                result(try findChild(parent: parent, name: name).absoluteString)
            case "renamePdf":
                let url = try urlArg(args, "uri")
                let name = try stringArg(args, "name")
                result(try renameItem(url: url, name: name).absoluteString)
            case "deletePdf":
                let url = try urlArg(args, "uri")
                try deleteItem(url: url, expectedSha256: args["expectedSha256"] as? String)
                result(true)
            case "openPdf":
                let url = try urlArg(args, "uri")
                DispatchQueue.main.async {
                    // The actual security-scoped resource must remain open for
                    // the whole preview/menu lifetime, not just the dispatch.
                    if self.previewScopedURL != nil {
                        result(FlutterError(code: "BUSY", message: "Another PDF preview is already active.", details: nil))
                        return
                    }
                    let granted = url.startAccessingSecurityScopedResource()
                    guard granted || self.isInsideAppContainer(url) else {
                        result(FlutterError(code: "PERMISSION", message: "Selected PDF access has expired.", details: nil))
                        return
                    }
                    guard FileManager.default.fileExists(atPath: url.path),
                          let view = self.window?.rootViewController?.view else {
                        if granted { url.stopAccessingSecurityScopedResource() }
                        result(FlutterError(code: "NOT_FOUND", message: "Selected PDF is unavailable.", details: nil))
                        return
                    }
                    let controller = UIDocumentInteractionController(url: url)
                    controller.delegate = self
                    self.documentController = controller
                    self.previewScopedURL = url
                    self.previewScopeHeld = granted
                    let presented = controller.presentPreview(animated: true)
                        || controller.presentOptionsMenu(from: view.bounds, in: view, animated: true)
                    if !presented {
                        self.releaseDocumentPreviewAccess()
                        result(FlutterError(code: "OPEN_FAILED", message: "Could not present a PDF preview or chooser.", details: nil))
                        return
                    }
                    // This confirms presentation, never successful rendering.
                    result(true)
                }
            default:
                result(FlutterMethodNotImplemented)
            }
        } catch {
            let nativeError = error as NSError
            let code = nativeError.domain == "DocsGridStorageNotFound" ? "NOT_FOUND" : "STORAGE_ERROR"
            result(FlutterError(code: code, message: error.localizedDescription, details: nil))
        }
    }

    private func incomingShareDirectory() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory,
                                 in: .userDomainMask)[0]
            .appendingPathComponent("DocsGrid", isDirectory: true)
            .appendingPathComponent("incoming_docs", isDirectory: true)
    }

    private func legacyIncomingShareDirectory() -> URL {
        FileManager.default.urls(for: .cachesDirectory,
                                 in: .userDomainMask)[0]
            .appendingPathComponent("DocsGrid", isDirectory: true)
            .appendingPathComponent("incoming_docs", isDirectory: true)
    }

    override func application(
        _ app: UIApplication,
        open url: URL,
        options: [UIApplication.OpenURLOptionsKey: Any] = [:]
    ) -> Bool {
        guard url.isFileURL else { return false }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard accessed || isInsideAppContainer(url) else { return false }

        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey])
            guard values.isRegularFile == true else { return false }
            let cache = incomingShareDirectory()
            try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
            let rawName = url.deletingPathExtension().lastPathComponent
            let safeName = rawName.replacingOccurrences(
                of: "[^A-Za-z0-9._ -]",
                with: "_",
                options: .regularExpression
            )
            let target = cache.appendingPathComponent("\(UUID().uuidString)_\(safeName).pdf")
            // A process interruption must never publish a partially copied
            // file as a ready-to-import PDF.
            let partial = target.appendingPathExtension("part")
            let coordinator = NSFileCoordinator(filePresenter: nil)
            var coordinationError: NSError?
            var copyError: Error?
            coordinator.coordinate(
                readingItemAt: url,
                options: [],
                error: &coordinationError
            ) { coordinatedURL in
                do {
                    try FileManager.default.copyItem(at: coordinatedURL, to: partial)
                } catch {
                    copyError = error
                }
            }
            if let coordinationError {
                try? FileManager.default.removeItem(at: partial)
                throw coordinationError
            }
            if let copyError {
                try? FileManager.default.removeItem(at: partial)
                throw copyError
            }
            let header: Data
            do {
                let handle = try FileHandle(forReadingFrom: partial)
                defer { try? handle.close() }
                header = try handle.read(upToCount: 5) ?? Data()
            } catch {
                try? FileManager.default.removeItem(at: partial)
                throw error
            }
            guard header == Data("%PDF-".utf8) else {
                try? FileManager.default.removeItem(at: partial)
                return false
            }
            do {
                try FileManager.default.moveItem(at: partial, to: target)
            } catch {
                try? FileManager.default.removeItem(at: partial)
                throw error
            }
            return true
        } catch {
            return false
        }
    }

    private func validateLeafName(_ name: String) throws {
        guard !name.isEmpty, name != ".", name != "..",
              !name.contains("/"), !name.contains("\\"),
              !name.contains("\0") else {
            throw storageError("Invalid file or folder name.")
        }
    }

    private func stringArg(_ args: [String: Any], _ key: String) throws -> String {
        guard let value = args[key] as? String, !value.isEmpty else {
            throw storageError("Missing required value: \(key)")
        }
        return value
    }

    private func stringArgAllowEmpty(_ args: [String: Any], _ key: String) throws -> String {
        guard let value = args[key] as? String else {
            throw storageError("Missing required value: \\(key)")
        }
        return value
    }

    private func urlArg(_ args: [String: Any], _ key: String) throws -> URL {
        let value = try stringArg(args, key)
        guard let url = URL(string: value), url.isFileURL else {
            throw storageError("Invalid file location.")
        }
        return url
    }

    private func storageError(_ message: String) -> NSError {
        NSError(domain: "DocsGridStorage", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private func bookmarkDataList() -> [Data] {
        var values = UserDefaults.standard.array(forKey: bookmarkListKey) as? [Data] ?? []
        if let current = UserDefaults.standard.data(forKey: currentBookmarkKey), !values.contains(current) {
            values.append(current)
        }
        if let recovery = UserDefaults.standard.data(forKey: recoveryDestinationBookmarkKey), !values.contains(recovery) {
            values.append(recovery)
        }
        return values
    }

    /// Reuses an already-selected DocsGrid root. When the user selects its
    /// parent directory, the canonical DocsGrid child is created idempotently.
    private func docsGridRoot(for selectedRoot: URL) throws -> URL {
        let selectedName = selectedRoot.lastPathComponent.lowercased()
        if selectedName == "docsgrid" || selectedName == "com.docsgrid" {
            return selectedRoot
        }
        return try ensureDirectory(parent: selectedRoot, name: "DocsGrid")
    }

    private func withAllBookmarkAccess<T>(_ work: () throws -> T) throws -> T {
        let stored = bookmarkDataList()
        var started: [URL] = []
        var refreshedBookmarks: [Data] = []
        var everyBookmarkResolved = true
        // Install cleanup before resolving any bookmark so an error half-way
        // through the list cannot leak already-started security scopes.
        defer { started.forEach { $0.stopAccessingSecurityScopedResource() } }

        for data in stored {
            var stale = false
            let root: URL
            do {
                root = try URL(
                    resolvingBookmarkData: data,
                    options: [],
                    relativeTo: nil,
                    bookmarkDataIsStale: &stale
                )
            } catch {
                // One obsolete bookmark must not block operations in another
                // still-authorized Files folder. A request targeting this
                // revoked location will fail at its actual provider operation.
                everyBookmarkResolved = false
                continue
            }

            let accessed = root.startAccessingSecurityScopedResource()
            guard accessed || isInsideAppContainer(root) else {
                everyBookmarkResolved = false
                continue
            }
            if accessed { started.append(root) }
            if stale {
                do {
                    refreshedBookmarks.append(
                        try root.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
                    )
                } catch {
                    everyBookmarkResolved = false
                    continue
                }
            } else {
                refreshedBookmarks.append(data)
            }
        }

        // Keep the original bookmark list intact if any entry could not be
        // resolved. This avoids shifting bookmark indexes or discarding a
        // permission that may become available again after reconnecting a provider.
        if everyBookmarkResolved && refreshedBookmarks != stored {
            UserDefaults.standard.set(refreshedBookmarks, forKey: bookmarkListKey)
            if let current = UserDefaults.standard.data(forKey: currentBookmarkKey),
               let index = stored.firstIndex(of: current) {
                UserDefaults.standard.set(refreshedBookmarks[index], forKey: currentBookmarkKey)
            }
        }
        return try work()
    }

    private func checkStorageAccess() -> [String: String] {
        guard let data = UserDefaults.standard.data(forKey: currentBookmarkKey) else {
            return ["status": "not_configured", "message": "No external folder has been selected. App-private storage is available."]
        }
        do {
            var stale = false
            let root = try URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
            let accessed = root.startAccessingSecurityScopedResource()
            defer { if accessed { root.stopAccessingSecurityScopedResource() } }
            guard accessed || isInsideAppContainer(root) else {
                return ["status": "revoked", "message": "iOS could not reopen the saved Files permission. Select the folder again; existing PDF records will be preserved."]
            }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                return ["status": "revoked", "message": "The saved Files folder is unavailable. Select the folder again."]
            }
            return ["status": "available", "message": stale ? "Files access is available; the bookmark will be refreshed on use." : "Saved Files folder access is active.", "name": root.lastPathComponent]
        } catch {
            return ["status": "revoked", "message": "The saved Files permission is no longer valid. Select the folder again; existing PDF records will be preserved."]
        }
    }

    private func isInsideAppContainer(_ url: URL) -> Bool {
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().standardizedFileURL.path
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        return path == home || path.hasPrefix(home + "/")
    }

    private func selectedFolder() throws -> [String: String]? {
        guard let data = UserDefaults.standard.data(forKey: currentBookmarkKey) else { return nil }
        var stale = false
        let root = try URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        let accessed = root.startAccessingSecurityScopedResource()
        defer { if accessed { root.stopAccessingSecurityScopedResource() } }
        guard accessed || isInsideAppContainer(root) else {
            throw storageError("The saved Files permission is unavailable. Select the storage folder again.")
        }
        guard FileManager.default.fileExists(atPath: root.path) else {
            throw storageError("The saved Files folder no longer exists. Select the folder again.")
        }
        if stale {
            let refreshed = try root.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            UserDefaults.standard.set(refreshed, forKey: currentBookmarkKey)
            var bookmarks = bookmarkDataList()
            if let index = bookmarks.firstIndex(of: data) {
                bookmarks[index] = refreshed
            } else {
                bookmarks.append(refreshed)
            }
            UserDefaults.standard.set(bookmarks, forKey: bookmarkListKey)
        }
        return ["uri": root.absoluteString, "name": root.lastPathComponent]
    }

    private func selectedRecoveryDestination() throws -> [String: String]? {
        guard let data = UserDefaults.standard.data(forKey: recoveryDestinationBookmarkKey) else { return nil }
        var stale = false
        let root = try URL(resolvingBookmarkData: data, options: [], relativeTo: nil,
                           bookmarkDataIsStale: &stale)
        let accessed = root.startAccessingSecurityScopedResource()
        defer { if accessed { root.stopAccessingSecurityScopedResource() } }
        guard accessed && !isInsideAppContainer(root) else {
            throw storageError("Recovery folder access expired. Choose it again in Backup & Recovery.")
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw storageError("Recovery folder is unavailable. Reconnect it or choose another location.")
        }
        if stale {
            let updated = try root.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            UserDefaults.standard.set(updated, forKey: recoveryDestinationBookmarkKey)
            var bookmarks = bookmarkDataList()
            if let index = bookmarks.firstIndex(of: data) { bookmarks[index] = updated }
            else { bookmarks.append(updated) }
            UserDefaults.standard.set(bookmarks, forKey: bookmarkListKey)
        }
        return ["uri": root.absoluteString, "name": root.lastPathComponent]
    }

    private func selectedPhoneFolder() throws -> [String: String]? {
        guard let data = UserDefaults.standard.data(forKey: phoneFolderBookmarkKey)
        else { return nil }
        var stale = false
        let root = try URL(resolvingBookmarkData: data, options: [],
                           relativeTo: nil, bookmarkDataIsStale: &stale)
        let accessed = root.startAccessingSecurityScopedResource()
        defer { if accessed { root.stopAccessingSecurityScopedResource() } }
        guard accessed || isInsideAppContainer(root) else {
            throw storageError("The chosen Apple Files browse folder is unavailable. Select it again.")
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw storageError("The chosen Files browse folder is no longer available.")
        }
        if stale {
            let refreshed = try root.bookmarkData(options: [],
                includingResourceValuesForKeys: nil, relativeTo: nil)
            UserDefaults.standard.set(refreshed, forKey: phoneFolderBookmarkKey)
            var bookmarks = bookmarkDataList()
            if let index = bookmarks.firstIndex(of: data) {
                bookmarks[index] = refreshed
            } else {
                bookmarks.append(refreshed)
            }
            UserDefaults.standard.set(bookmarks, forKey: bookmarkListKey)
        }
        return ["uri": root.absoluteString, "name": root.lastPathComponent]
    }

    private func uniqueURL(parent: URL, requestedName: String) -> URL {
        let base = (requestedName as NSString).deletingPathExtension
        let ext = (requestedName as NSString).pathExtension
        var candidate = parent.appendingPathComponent(requestedName)
        var suffix = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            let next = ext.isEmpty ? "\(base) (\(suffix))" : "\(base) (\(suffix)).\(ext)"
            candidate = parent.appendingPathComponent(next)
            suffix += 1
        }
        return candidate
    }

    private func savePdf(parent: URL, name: String, data: Data) throws -> URL {
        try validateLeafName(name)
        return try withAllBookmarkAccess {
            let target = uniqueURL(parent: parent, requestedName: name)
            try data.write(to: target, options: .atomic)
            let saved = try Data(contentsOf: target)
            guard SHA256.hash(data: data).elementsEqual(SHA256.hash(data: saved)) else {
                try? FileManager.default.removeItem(at: target)
                throw storageError("Saved PDF verification failed.")
            }
            return target
        }
    }

    private func ensureDirectory(parent: URL, name: String) throws -> URL {
        try withAllBookmarkAccess {
            let target = parent.appendingPathComponent(name, isDirectory: true)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: target.path, isDirectory: &isDirectory) {
                guard isDirectory.boolValue else {
                    throw storageError("A file blocks the required DocsGrid folder: \(name)")
                }
                return target
            }
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            return target
        }
    }

    private func createDirectory(parent: URL, name: String) throws -> URL {
        try validateLeafName(name)
        return try withAllBookmarkAccess {
            let target = parent.appendingPathComponent(name, isDirectory: true)
            guard !FileManager.default.fileExists(atPath: target.path) else {
                throw storageError("A folder or file with this name already exists in the selected storage location.")
            }
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            return target
        }
    }

    private func copyPdf(source: URL, parent: URL, name: String,
                         preserveLastModified: Bool = false) throws -> URL {
        try validateLeafName(name)
        return try withAllBookmarkAccess {
            let target = uniqueURL(parent: parent, requestedName: name)
            let stamp: Date?
            if preserveLastModified {
                stamp = try source.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            } else { stamp = nil }
            try FileManager.default.copyItem(at: source, to: target)
            do {
                let originalHash = try sha256Pdf(url: source)
                let copiedHash = try sha256Pdf(url: target)
                guard originalHash == copiedHash else {
                    throw storageError("PDF verification failed; original file was kept.")
                }
                if let stamp = stamp {
                    try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: target.path)
                }
                return target
            } catch {
                try? FileManager.default.removeItem(at: target)
                throw error
            }
        }
    }

    // Publish a ZIP only after verification, without replacing an existing file.
    private func exportVerifiedFile(source: URL, parent: URL, name: String) throws -> URL {
        try validateLeafName(name)
        return try withAllBookmarkAccess {
            let digest = try sha256Pdf(url: source)
            let target = parent.appendingPathComponent(name)
            let temporary = parent.appendingPathComponent(".docsgrid-export-\(UUID().uuidString).part")
            defer { try? FileManager.default.removeItem(at: temporary) }
            let coordinator = NSFileCoordinator(filePresenter: nil)
            var coordinationError: NSError?
            var failure: Error?
            coordinator.coordinate(writingItemAt: target, options: [], error: &coordinationError) { coordinated in
                do {
                    guard !FileManager.default.fileExists(atPath: coordinated.path) else {
                        throw self.storageError("An export with this name already exists. Nothing was replaced.")
                    }
                    try FileManager.default.copyItem(at: source, to: temporary)
                    guard try self.sha256Pdf(url: temporary) == digest else {
                        throw self.storageError("Export checksum verification failed.")
                    }
                    try FileManager.default.moveItem(at: temporary, to: coordinated)
                } catch { failure = error }
            }
            if let coordinationError { throw coordinationError }
            if let failure { throw failure }
            return target
        }
    }

    private func listDirectory(url: URL) throws -> [[String: Any]] {
        try withAllBookmarkAccess {
            let values = try FileManager.default.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )
            return try values.map { child in
                let resource = try child.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
                var row: [String: Any] = [
                    "name": child.lastPathComponent,
                    "uri": child.absoluteString,
                    "isDirectory": resource.isDirectory ?? false,
                    "size": resource.fileSize ?? 0,
                    "sizeKnown": resource.fileSize != nil
                ]
                if let modified = resource.contentModificationDate {
                    row["lastModified"] = Int64(modified.timeIntervalSince1970 * 1000)
                }
                return row
            }
        }
    }

    private func readTextFile(url: URL) throws -> String {
        try withAllBookmarkAccess {
            // Bound reads even when an iCloud/Files provider does not report
            // a reliable size. Avoid String(contentsOf:) on untrusted JSON.
            let maxBytes = 64 * 1024 * 1024
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var bytes = Data()
            while let chunk = try handle.read(upToCount: 64 * 1024),
                  !chunk.isEmpty {
                guard chunk.count <= maxBytes - bytes.count else {
                    throw storageError("Metadata exceeds the supported 64 MiB read limit.")
                }
                bytes.append(chunk)
            }
            guard let content = String(data: bytes, encoding: .utf8) else {
                throw storageError("Metadata is not valid UTF-8.")
            }
            return content
        }
    }

    private func writeTextFile(parent: URL, name: String, contents: String) throws -> URL {
        guard !name.isEmpty, !name.contains("/"), !name.contains("\\") else {
            throw storageError("Invalid metadata filename.")
        }
        return try withAllBookmarkAccess {
            let target = parent.appendingPathComponent(name)
            let temporary = parent.appendingPathComponent(".\(name).tmp-\(UUID().uuidString)")
            let backup = parent.appendingPathComponent(".\(name).previous-\(UUID().uuidString)")
            let data = Data(contents.utf8)
            try data.write(to: temporary, options: .atomic)
            guard try Data(contentsOf: temporary) == data else {
                try? FileManager.default.removeItem(at: temporary)
                throw storageError("Metadata verification failed.")
            }
            var movedOld = false
            do {
                if FileManager.default.fileExists(atPath: target.path) {
                    try FileManager.default.moveItem(at: target, to: backup)
                    movedOld = true
                }
                try FileManager.default.moveItem(at: temporary, to: target)
                if movedOld { try? FileManager.default.removeItem(at: backup) }
                return target
            } catch {
                try? FileManager.default.removeItem(at: temporary)
                if movedOld && !FileManager.default.fileExists(atPath: target.path) {
                    try? FileManager.default.moveItem(at: backup, to: target)
                }
                throw error
            }
        }
    }

    private func duplicateStamp(url: URL) throws -> [String: Any] {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let device = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber,
              let size = attributes[.size] as? NSNumber,
              let modified = attributes[.modificationDate] as? Date,
              device.int64Value > 0, inode.int64Value > 0, size.int64Value > 0 else {
            throw storageError("Verified PDF identity or size unavailable.")
        }
        let created = (attributes[.creationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return ["identity": "\(device):\(inode)", "size": size,
                "revision": "\(size):\(modified.timeIntervalSince1970):\(created)"]
    }

    private func duplicateProbe(url: URL, hash: Bool) throws -> [String: Any] {
        try withAllBookmarkAccess {
            let before = try duplicateStamp(url: url)
            if !hash { return before }
            let checksum = try sha256Pdf(url: url)
            var after = try duplicateStamp(url: url)
            guard before["identity"] as? String == after["identity"] as? String,
                  before["revision"] as? String == after["revision"] as? String else {
                throw storageError("PDF changed during verification.")
            }
            after["digest"] = checksum
            return after
        }
    }

    private func sha256Pdf(url: URL) throws -> String {
        try withAllBookmarkAccess {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hasher = SHA256()
            while true {
                let chunk = try handle.read(upToCount: 64 * 1024) ?? Data()
                if chunk.isEmpty { break }
                hasher.update(data: chunk)
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }
    }

    private func readPdf(url: URL) throws -> FlutterStandardTypedData {
        try withAllBookmarkAccess {
            return FlutterStandardTypedData(bytes: try Data(contentsOf: url))
        }
    }

    private func findChild(parent: URL, name: String) throws -> URL {
        try withAllBookmarkAccess {
            let children = try FileManager.default.contentsOfDirectory(
                at: parent, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            )
            guard let match = children.first(where: { $0.lastPathComponent == name }) else {
                throw NSError(
                    domain: "DocsGridStorageNotFound",
                    code: 404,
                    userInfo: [NSLocalizedDescriptionKey: "Could not find '\(name)' inside the selected folder."]
                )
            }
            return match
        }
    }

    private func renameItem(url: URL, name: String) throws -> URL {
        try validateLeafName(name)
        return try withAllBookmarkAccess {
            let target = url.deletingLastPathComponent().appendingPathComponent(name)
            if target != url && FileManager.default.fileExists(atPath: target.path) {
                throw storageError("A file or folder with this name already exists.")
            }
            try FileManager.default.moveItem(at: url, to: target)
            return target
        }
    }

    private func deleteItem(url: URL, expectedSha256: String? = nil) throws {
        try withAllBookmarkAccess {
            if let expected = expectedSha256 {
                guard try sha256Pdf(url: url) == expected else {
                    throw storageError("Phone PDF changed during Move. Original retained.")
                }
            }
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            let values = try url.resourceValues(forKeys: [.isDirectoryKey])
            if values.isDirectory == true {
                // Include hidden entries. removeItem(at:) recursively deletes
                // directory contents, so refuse unless the folder is truly empty.
                let children = try FileManager.default.contentsOfDirectory(
                    at: url,
                    includingPropertiesForKeys: nil,
                    options: []
                )
                guard children.isEmpty else {
                    throw storageError("Folder contains files or subfolders and cannot be deleted.")
                }
            }
            try FileManager.default.removeItem(at: url)
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first, let callback = pendingFolderResult else { return }
        pendingFolderResult = nil
        let isPhoneFolder = pendingFolderIsPhone
        let isAuxiliary = pendingFolderIsAuxiliary
        let isExport = pendingFolderIsExport
        let isRecoveryDestination = pendingFolderIsRecoveryDestination
        pendingFolderIsPhone = false
        pendingFolderIsAuxiliary = false
        pendingFolderIsExport = false
        pendingFolderIsRecoveryDestination = false
        do {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            guard accessed || isInsideAppContainer(url) else {
                throw storageError("Files did not grant access to the selected folder.")
            }
            if isExport && isInsideAppContainer(url.resolvingSymlinksInPath()) {
                throw storageError("Choose a folder outside DocsGrid, such as iCloud Drive, for independent recovery.")
            }
            let data = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            var bookmarks = bookmarkDataList()
            if !bookmarks.contains(data) { bookmarks.append(data) }
            UserDefaults.standard.set(bookmarks, forKey: bookmarkListKey)
            // The Files browse permission must NEVER redirect Grid's
            // separately selected PDF/backup storage.
            if !isAuxiliary {
                UserDefaults.standard.set(data, forKey: isPhoneFolder
                    ? phoneFolderBookmarkKey : currentBookmarkKey)
            }
            if isRecoveryDestination {
                UserDefaults.standard.set(data, forKey: recoveryDestinationBookmarkKey)
            }
            callback(["uri": url.absoluteString, "name": url.lastPathComponent])
        } catch {
            callback(FlutterError(code: "PERMISSION", message: error.localizedDescription, details: nil))
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        let callback = pendingFolderResult
        pendingFolderResult = nil
        pendingFolderIsPhone = false
        pendingFolderIsAuxiliary = false
        pendingFolderIsExport = false
        pendingFolderIsRecoveryDestination = false
        callback?(nil)
    }

    private func releaseDocumentPreviewAccess() {
        if previewScopeHeld { previewScopedURL?.stopAccessingSecurityScopedResource() }
        previewScopeHeld = false
        previewScopedURL = nil
        documentController = nil
    }

    func documentInteractionControllerDidEndPreview(_ controller: UIDocumentInteractionController) {
        releaseDocumentPreviewAccess()
    }

    func documentInteractionControllerDidDismissOptionsMenu(_ controller: UIDocumentInteractionController) {
        releaseDocumentPreviewAccess()
    }

    func documentInteractionControllerViewControllerForPreview(_ controller: UIDocumentInteractionController) -> UIViewController {
        return window?.rootViewController ?? UIViewController()
    }
}
