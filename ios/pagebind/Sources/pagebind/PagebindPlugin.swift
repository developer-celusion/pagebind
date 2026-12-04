import AVFoundation
import Flutter
import PhotosUI
import UIKit
import UniformTypeIdentifiers

public class PagebindPlugin: NSObject,
    FlutterPlugin,
    UIImagePickerControllerDelegate,
    UINavigationControllerDelegate,
    PHPickerViewControllerDelegate,
    UIDocumentPickerDelegate,
    UIAdaptivePresentationControllerDelegate {

    private let store = SessionStore()
    private let workerQueue = DispatchQueue(label: "dev.pagebind.pagebind.worker", qos: .userInitiated)

    private enum PendingRequest {
        case camera(result: FlutterResult, sessionId: String)
        case photoPicker(result: FlutterResult, sessionId: String)
        case documentPicker(result: FlutterResult, sessionId: String, limit: Int?)
        case saveAs(result: FlutterResult, tempExportURL: URL)
    }

    private var pendingRequest: PendingRequest?

    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(
            name: "dev.pagebind.pagebind/methods",
            binaryMessenger: registrar.messenger()
        )
        let instance = PagebindPlugin()
        registrar.addMethodCallDelegate(instance, channel: channel)
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        let args = call.arguments as? [String: Any] ?? [:]
        switch call.method {
        case "createSession":
            handleCreateSession(args: args, result: result)
        case "captureFromCamera":
            handleCaptureFromCamera(args: args, result: result)
        case "pickImages":
            handlePickImages(args: args, result: result)
        case "pickFiles":
            handlePickFiles(args: args, result: result)
        case "hasLostData":
            result(false)
        case "recoverLostData":
            result([[String: Any]]())
        case "prepareImageForPdf":
            handlePrepareImageForPdf(args: args, result: result)
        case "removeItem":
            handleRemoveItem(args: args, result: result)
        case "clearSession":
            handleClearSession(args: args, result: result)
        case "disposeSession":
            handleDisposeSession(args: args, result: result)
        case "purgeStaleSessions":
            handlePurgeStaleSessions(args: args, result: result)
        case "saveAs":
            handleSaveAs(args: args, result: result)
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    private func handleCreateSession(args: [String: Any], result: @escaping FlutterResult) {
        let maxBytes = (args["maxInputBytesPerFile"] as? NSNumber)?.int64Value ?? (25 * 1024 * 1024)
        let maxPixels = (args["maxPixelDimension"] as? NSNumber)?.intValue ?? 16000
        let maxAgeMs = (args["staleSessionMaxAgeMs"] as? NSNumber)?.int64Value ?? (24 * 3600 * 1000)

        workerQueue.async { [weak self] in
            guard let self = self else { return }
            let (sessionId, dir) = self.store.createSession(
                maxInputBytesPerFile: maxBytes,
                maxPixelDimension: maxPixels,
                staleSessionMaxAgeMs: maxAgeMs
            )
            DispatchQueue.main.async {
                result([
                    "sessionId": sessionId,
                    "sessionDir": dir.path
                ])
            }
        }
    }

    private func handleCaptureFromCamera(args: [String: Any], result: @escaping FlutterResult) {
        guard pendingRequest == nil else {
            result(FlutterError(code: "requestInProgress", message: "Another request is active.", details: nil))
            return
        }
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            result(FlutterError(code: "cameraUnavailable", message: "Camera is unavailable.", details: nil))
            return
        }
        guard let presenter = topViewController() else {
            result(FlutterError(code: "cameraUnavailable", message: "No active view controller.", details: nil))
            return
        }

        let sessionId = args["sessionId"] as? String ?? ""
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        switch status {
        case .authorized:
            presentCamera(presenter: presenter, sessionId: sessionId, result: result)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    if granted, let top = self.topViewController() {
                        self.presentCamera(presenter: top, sessionId: sessionId, result: result)
                    } else {
                        result(FlutterError(code: "permissionDenied", message: "Camera access was denied.", details: nil))
                    }
                }
            }
        default:
            result(FlutterError(code: "permissionDenied", message: "Camera access was denied.", details: nil))
        }
    }

    private func presentCamera(presenter: UIViewController, sessionId: String, result: @escaping FlutterResult) {
        pendingRequest = .camera(result: result, sessionId: sessionId)
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = ["public.image"]
        picker.delegate = self
        presenter.present(picker, animated: true)
    }

    private func handlePickImages(args: [String: Any], result: @escaping FlutterResult) {
        guard pendingRequest == nil else {
            result(FlutterError(code: "requestInProgress", message: "Another request is active.", details: nil))
            return
        }
        guard let presenter = topViewController() else {
            result(FlutterError(code: "unknown", message: "No active view controller.", details: nil))
            return
        }

        let sessionId = args["sessionId"] as? String ?? ""
        let limit = (args["limit"] as? NSNumber)?.intValue ?? 0

        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = max(0, limit)
        if #available(iOS 15.0, *) {
            config.selection = .ordered
        }

        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        picker.presentationController?.delegate = self
        pendingRequest = .photoPicker(result: result, sessionId: sessionId)
        presenter.present(picker, animated: true)
    }

    private func handlePickFiles(args: [String: Any], result: @escaping FlutterResult) {
        guard pendingRequest == nil else {
            result(FlutterError(code: "requestInProgress", message: "Another request is active.", details: nil))
            return
        }
        guard let presenter = topViewController() else {
            result(FlutterError(code: "unknown", message: "No active view controller.", details: nil))
            return
        }

        let sessionId = args["sessionId"] as? String ?? ""
        let limit = (args["limit"] as? NSNumber)?.intValue
        let types: [UTType] = [.jpeg, .png, .webP, .heic, .heif]
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.allowsMultipleSelection = (limit == nil || (limit ?? 0) > 1)
        picker.delegate = self
        picker.presentationController?.delegate = self
        pendingRequest = .documentPicker(result: result, sessionId: sessionId, limit: limit)
        presenter.present(picker, animated: true)
    }

    private func handlePrepareImageForPdf(args: [String: Any], result: @escaping FlutterResult) {
        let sessionId = args["sessionId"] as? String ?? ""
        let itemId = args["itemId"] as? String ?? ""
        let rotation = (args["rotationQuarterTurns"] as? NSNumber)?.intValue ?? 0
        let compression = args["compression"] as? [String: Any] ?? [:]
        let maxLongestEdge = (compression["maxLongestEdgePx"] as? NSNumber)?.intValue
        let quality = (compression["quality"] as? NSNumber)?.intValue ?? 75
        let grayscale = (compression["grayscale"] as? Bool) ?? false

        workerQueue.async { [weak self] in
            guard let self = self else { return }
            guard let rawURL = self.store.findRawFile(sessionId: sessionId, itemId: itemId) else {
                DispatchQueue.main.async {
                    result(FlutterError(code: "readFailed", message: "Source image is unavailable.", details: nil))
                }
                return
            }

            let outURL = self.store.preparedDir(sessionId: sessionId)
                .appendingPathComponent("\(SessionStore.sanitizeSegment(itemId)).jpg")
            do {
                let prepared = try ImageProcessor.prepareForPdf(
                    rawURL: rawURL,
                    outURL: outURL,
                    maxLongestEdgePx: maxLongestEdge,
                    quality: quality,
                    grayscale: grayscale,
                    rotationQuarterTurns: rotation
                )
                self.store.applyProtection(to: outURL)
                DispatchQueue.main.async {
                    result([
                        "jpegPath": prepared.jpegPath,
                        "width": prepared.width,
                        "height": prepared.height,
                        "sizeBytes": prepared.sizeBytes
                    ])
                }
            } catch {
                DispatchQueue.main.async {
                    result(FlutterError(code: "unsupportedFormat", message: "Failed to process image.", details: nil))
                }
            }
        }
    }

    private func handleRemoveItem(args: [String: Any], result: @escaping FlutterResult) {
        let sessionId = args["sessionId"] as? String ?? ""
        let itemId = args["itemId"] as? String ?? ""
        workerQueue.async { [weak self] in
            self?.store.removeItem(sessionId: sessionId, itemId: itemId)
            DispatchQueue.main.async { result(nil) }
        }
    }

    private func handleClearSession(args: [String: Any], result: @escaping FlutterResult) {
        let sessionId = args["sessionId"] as? String ?? ""
        workerQueue.async { [weak self] in
            self?.store.clearSession(sessionId: sessionId)
            DispatchQueue.main.async { result(nil) }
        }
    }

    private func handleDisposeSession(args: [String: Any], result: @escaping FlutterResult) {
        let sessionId = args["sessionId"] as? String ?? ""
        workerQueue.async { [weak self] in
            self?.store.disposeSession(sessionId: sessionId)
            DispatchQueue.main.async { result(nil) }
        }
    }

    private func handlePurgeStaleSessions(args: [String: Any], result: @escaping FlutterResult) {
        let maxAgeMs = (args["maxAgeMs"] as? NSNumber)?.int64Value ?? (24 * 3600 * 1000)
        workerQueue.async { [weak self] in
            let count = self?.store.purgeStaleSessions(maxAgeMs: maxAgeMs) ?? 0
            DispatchQueue.main.async { result(count) }
        }
    }

    private func handleSaveAs(args: [String: Any], result: @escaping FlutterResult) {
        guard pendingRequest == nil else {
            result(FlutterError(code: "requestInProgress", message: "Another request is active.", details: nil))
            return
        }
        guard let presenter = topViewController() else {
            result(FlutterError(code: "unknown", message: "No active view controller.", details: nil))
            return
        }

        let pdfPath = args["pdfPath"] as? String ?? ""
        let fileName = args["fileName"] as? String ?? "document.pdf"
        let srcURL = URL(fileURLWithPath: pdfPath)
        guard FileManager.default.fileExists(atPath: pdfPath) else {
            result(FlutterError(code: "readFailed", message: "PDF file is no longer available.", details: nil))
            return
        }

        let tempExportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pagebind_export_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempExportDir, withIntermediateDirectories: true)
        let exportURL = tempExportDir.appendingPathComponent(fileName)
        do {
            try FileManager.default.copyItem(at: srcURL, to: exportURL)
        } catch {
            result(FlutterError(code: "readFailed", message: "Could not prepare PDF for export.", details: nil))
            return
        }

        let picker = UIDocumentPickerViewController(forExporting: [exportURL], asCopy: true)
        picker.delegate = self
        picker.presentationController?.delegate = self
        pendingRequest = .saveAs(result: result, tempExportURL: exportURL)
        presenter.present(picker, animated: true)
    }

    // MARK: - UIImagePickerControllerDelegate

    public func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true)
        guard case let .camera(result, _) = pendingRequest else { return }
        pendingRequest = nil
        result([[String: Any]]())
    }

    public func imagePickerController(
        _ picker: UIImagePickerController,
        didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
    ) {
        picker.dismiss(animated: true)
        guard case let .camera(result, sessionId) = pendingRequest else { return }
        pendingRequest = nil

        guard let image = info[.originalImage] as? UIImage else {
            result([[String: Any]]())
            return
        }

        workerQueue.async { [weak self] in
            guard let self = self else { return }
            let itemId = UUID().uuidString
            let rawURL = self.store.rawDir(sessionId: sessionId).appendingPathComponent("\(itemId).jpg")
            guard let jpegData = image.jpegData(compressionQuality: 0.96) else {
                DispatchQueue.main.async {
                    result(FlutterError(code: "unsupportedFormat", message: "Failed to encode captured photo.", details: nil))
                }
                return
            }
            do {
                try jpegData.write(to: rawURL, options: .atomic)
                self.store.applyProtection(to: rawURL)
            } catch {
                DispatchQueue.main.async {
                    result(FlutterError(code: "insufficientStorage", message: "Failed to save captured photo.", details: nil))
                }
                return
            }

            let outcome = self.importRawFile(
                sessionId: sessionId,
                itemId: itemId,
                rawURL: rawURL,
                source: "camera",
                displayName: "camera_\(itemId.prefix(8)).jpg"
            )
            DispatchQueue.main.async {
                if let item = outcome.item {
                    result([item])
                } else {
                    try? FileManager.default.removeItem(at: rawURL)
                    result(FlutterError(
                        code: outcome.errorCode ?? "unsupportedFormat",
                        message: outcome.errorReason ?? "Failed to import captured photo.",
                        details: nil
                    ))
                }
            }
        }
    }

    // MARK: - PHPickerViewControllerDelegate

    public func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard case let .photoPicker(result, sessionId) = pendingRequest else { return }
        pendingRequest = nil

        if results.isEmpty {
            result(["added": [[String: Any]](), "rejected": [[String: Any]]()])
            return
        }

        let group = DispatchGroup()
        var orderedItems = Array<[String: Any]?>(repeating: nil, count: results.count)
        var orderedRejected = Array<[String: Any]?>(repeating: nil, count: results.count)
        let lock = NSLock()

        for (index, itemResult) in results.enumerated() {
            group.enter()
            let provider = itemResult.itemProvider
            let suggestedName = SessionStore.sanitizeDisplayName(
                provider.suggestedName,
                fallback: "photo_\(index + 1).jpg"
            )

            provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] url, _ in
                defer { group.leave() }
                guard let self = self, let url = url else {
                    lock.lock()
                    orderedRejected[index] = [
                        "displayName": suggestedName,
                        "reason": "Could not load selected photo.",
                        "code": "readFailed"
                    ]
                    lock.unlock()
                    return
                }

                let itemId = UUID().uuidString
                let rawURL = self.store.rawDir(sessionId: sessionId).appendingPathComponent("\(itemId).bin")
                do {
                    try FileManager.default.copyItem(at: url, to: rawURL)
                    self.store.applyProtection(to: rawURL)
                } catch {
                    lock.lock()
                    orderedRejected[index] = [
                        "displayName": suggestedName,
                        "reason": "Could not copy selected photo.",
                        "code": "readFailed"
                    ]
                    lock.unlock()
                    return
                }

                let outcome = self.importRawFile(
                    sessionId: sessionId,
                    itemId: itemId,
                    rawURL: rawURL,
                    source: "photoPicker",
                    displayName: suggestedName
                )
                lock.lock()
                if let item = outcome.item {
                    orderedItems[index] = item
                } else {
                    try? FileManager.default.removeItem(at: rawURL)
                    orderedRejected[index] = [
                        "displayName": suggestedName,
                        "reason": outcome.errorReason ?? "Unsupported image.",
                        "code": outcome.errorCode ?? "unsupportedFormat"
                    ]
                }
                lock.unlock()
            }
        }

        group.notify(queue: .main) {
            result([
                "added": orderedItems.compactMap { $0 },
                "rejected": orderedRejected.compactMap { $0 }
            ])
        }
    }

    // MARK: - UIDocumentPickerDelegate

    public func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        switch pendingRequest {
        case let .documentPicker(result, _, _):
            pendingRequest = nil
            result(["added": [[String: Any]](), "rejected": [[String: Any]]()])
        case let .saveAs(result, tempExportURL):
            pendingRequest = nil
            try? FileManager.default.removeItem(at: tempExportURL.deletingLastPathComponent())
            result(false)
        default:
            break
        }
    }

    public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        switch pendingRequest {
        case let .saveAs(result, tempExportURL):
            pendingRequest = nil
            try? FileManager.default.removeItem(at: tempExportURL.deletingLastPathComponent())
            result(!urls.isEmpty)

        case let .documentPicker(result, sessionId, limit):
            pendingRequest = nil
            let capped = (limit != nil && limit! > 0) ? Array(urls.prefix(limit!)) : urls
            workerQueue.async { [weak self] in
                guard let self = self else { return }
                var added = [[String: Any]]()
                var rejected = [[String: Any]]()

                for (index, url) in capped.enumerated() {
                    let displayName = SessionStore.sanitizeDisplayName(
                        url.lastPathComponent,
                        fallback: "file_\(index + 1)"
                    )
                    let itemId = UUID().uuidString
                    let rawURL = self.store.rawDir(sessionId: sessionId).appendingPathComponent("\(itemId).bin")
                    do {
                        try FileManager.default.copyItem(at: url, to: rawURL)
                        self.store.applyProtection(to: rawURL)
                    } catch {
                        rejected.append([
                            "displayName": displayName,
                            "reason": "Could not read selected file.",
                            "code": "readFailed"
                        ])
                        continue
                    }

                    let outcome = self.importRawFile(
                        sessionId: sessionId,
                        itemId: itemId,
                        rawURL: rawURL,
                        source: "documentPicker",
                        displayName: displayName
                    )
                    if let item = outcome.item {
                        added.append(item)
                    } else {
                        try? FileManager.default.removeItem(at: rawURL)
                        rejected.append([
                            "displayName": displayName,
                            "reason": outcome.errorReason ?? "Unsupported image.",
                            "code": outcome.errorCode ?? "unsupportedFormat"
                        ])
                    }
                }

                DispatchQueue.main.async {
                    result(["added": added, "rejected": rejected])
                }
            }

        default:
            break
        }
    }

    public func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        switch pendingRequest {
        case let .photoPicker(result, _), let .documentPicker(result, _, _):
            pendingRequest = nil
            result(["added": [[String: Any]](), "rejected": [[String: Any]]()])
        case let .saveAs(result, tempExportURL):
            pendingRequest = nil
            try? FileManager.default.removeItem(at: tempExportURL.deletingLastPathComponent())
            result(false)
        default:
            break
        }
    }

    // MARK: - Helpers

    private struct ImportOutcome {
        let item: [String: Any]?
        let errorCode: String?
        let errorReason: String?
    }

    private func importRawFile(
        sessionId: String,
        itemId: String,
        rawURL: URL,
        source: String,
        displayName: String
    ) -> ImportOutcome {
        let limits = store.limits(for: sessionId)
        let attrs = try? FileManager.default.attributesOfItem(atPath: rawURL.path)
        let sizeBytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        if sizeBytes <= 0 {
            return ImportOutcome(item: nil, errorCode: "readFailed", errorReason: "File is empty.")
        }
        if sizeBytes > limits.maxInputBytesPerFile {
            return ImportOutcome(item: nil, errorCode: "fileTooLarge", errorReason: "File exceeds byte size limit.")
        }

        guard let bounds = ImageProcessor.inspectBounds(at: rawURL) else {
            return ImportOutcome(item: nil, errorCode: "unsupportedFormat", errorReason: "Unsupported or corrupt image format.")
        }
        if max(bounds.width, bounds.height) > limits.maxPixelDimension {
            return ImportOutcome(item: nil, errorCode: "fileTooLarge", errorReason: "Image pixel dimensions exceed limit.")
        }

        let thumbURL = store.thumbsDir(sessionId: sessionId).appendingPathComponent("\(itemId).jpg")
        guard ImageProcessor.createThumbnail(rawURL: rawURL, thumbURL: thumbURL) else {
            return ImportOutcome(item: nil, errorCode: "unsupportedFormat", errorReason: "Could not decode image thumbnail.")
        }
        store.applyProtection(to: thumbURL)

        return ImportOutcome(
            item: [
                "id": itemId,
                "source": source,
                "displayName": displayName,
                "thumbnailPath": thumbURL.path,
                "width": bounds.width,
                "height": bounds.height,
                "originalBytes": sizeBytes
            ],
            errorCode: nil,
            errorReason: nil
        )
    }

    private func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
        let root = scenes.first?.windows.first(where: { $0.isKeyWindow })?.rootViewController
            ?? UIApplication.shared.windows.first(where: { $0.isKeyWindow })?.rootViewController
        var current = root
        while let presented = current?.presentedViewController {
            current = presented
        }
        return current
    }
}
