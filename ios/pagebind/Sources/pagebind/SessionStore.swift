import Foundation

struct SessionLimits {
    let maxInputBytesPerFile: Int64
    let maxPixelDimension: Int
}

final class SessionStore {
    private let fileManager = FileManager.default
    private var limitsBySession: [String: SessionLimits] = [:]

    private var rootURL: URL {
        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first!
        return caches.appendingPathComponent("pagebind_sessions", isDirectory: true)
    }

    func createSession(
        maxInputBytesPerFile: Int64,
        maxPixelDimension: Int,
        staleSessionMaxAgeMs: Int64
    ) -> (String, URL) {
        _ = purgeStaleSessions(maxAgeMs: staleSessionMaxAgeMs)
        let sessionId = UUID().uuidString
        let dir = sessionDir(sessionId: sessionId)
        ensureSubdirs(at: dir)
        limitsBySession[sessionId] = SessionLimits(
            maxInputBytesPerFile: maxInputBytesPerFile,
            maxPixelDimension: maxPixelDimension
        )
        return (sessionId, dir)
    }

    func limits(for sessionId: String) -> SessionLimits {
        return limitsBySession[sessionId] ?? SessionLimits(
            maxInputBytesPerFile: 25 * 1024 * 1024,
            maxPixelDimension: 16000
        )
    }

    func sessionDir(sessionId: String) -> URL {
        return rootURL.appendingPathComponent(Self.sanitizeSegment(sessionId), isDirectory: true)
    }

    func rawDir(sessionId: String) -> URL {
        return sessionDir(sessionId: sessionId).appendingPathComponent("raw", isDirectory: true)
    }

    func thumbsDir(sessionId: String) -> URL {
        return sessionDir(sessionId: sessionId).appendingPathComponent("thumbs", isDirectory: true)
    }

    func preparedDir(sessionId: String) -> URL {
        return sessionDir(sessionId: sessionId).appendingPathComponent("prepared", isDirectory: true)
    }

    func ensureSubdirs(at dir: URL) {
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        applyProtection(to: dir)
        for sub in ["raw", "thumbs", "prepared"] {
            let subURL = dir.appendingPathComponent(sub, isDirectory: true)
            try? fileManager.createDirectory(at: subURL, withIntermediateDirectories: true)
            applyProtection(to: subURL)
        }
    }

    func applyProtection(to url: URL) {
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var mutableURL = url
        try? mutableURL.setResourceValues(resourceValues)
        try? fileManager.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
    }

    func findRawFile(sessionId: String, itemId: String) -> URL? {
        let safeItem = Self.sanitizeSegment(itemId)
        let dir = rawDir(sessionId: sessionId)
        guard let contents = try? fileManager.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil
        ) else {
            return nil
        }
        return contents.first {
            $0.deletingPathExtension().lastPathComponent == safeItem || $0.lastPathComponent == safeItem
        }
    }

    func removeItem(sessionId: String, itemId: String) {
        let safeItem = Self.sanitizeSegment(itemId)
        if let raw = findRawFile(sessionId: sessionId, itemId: safeItem) {
            try? fileManager.removeItem(at: raw)
        }
        let thumb = thumbsDir(sessionId: sessionId).appendingPathComponent("\(safeItem).jpg")
        let prepared = preparedDir(sessionId: sessionId).appendingPathComponent("\(safeItem).jpg")
        try? fileManager.removeItem(at: thumb)
        try? fileManager.removeItem(at: prepared)
    }

    func clearSession(sessionId: String) {
        let dir = sessionDir(sessionId: sessionId)
        for sub in ["raw", "thumbs", "prepared"] {
            try? fileManager.removeItem(at: dir.appendingPathComponent(sub, isDirectory: true))
        }
        ensureSubdirs(at: dir)
    }

    func disposeSession(sessionId: String) {
        limitsBySession.removeValue(forKey: sessionId)
        try? fileManager.removeItem(at: sessionDir(sessionId: sessionId))
    }

    func purgeStaleSessions(maxAgeMs: Int64) -> Int {
        guard let children = try? fileManager.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey]
        ) else {
            return 0
        }
        let cutoff = Date().addingTimeInterval(-Double(maxAgeMs) / 1000.0)
        var purged = 0
        for child in children {
            let values = try? child.resourceValues(forKeys: [.contentModificationDateKey, .isDirectoryKey])
            if values?.isDirectory == true, let mod = values?.contentModificationDate, mod < cutoff {
                if (try? fileManager.removeItem(at: child)) != nil {
                    purged += 1
                }
            }
        }
        return purged
    }

    static func sanitizeSegment(_ value: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        return String(value.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
    }

    static func sanitizeDisplayName(_ raw: String?, fallback: String) -> String {
        guard let trimmed = raw?.split(separator: "/").last?.split(separator: "\\").last else {
            return fallback
        }
        let str = String(trimmed).trimmingCharacters(in: .whitespacesAndNewlines)
        if str.isEmpty { return fallback }
        let forbidden = CharacterSet(charactersIn: "<>:\"/\\|?*\0")
        let cleaned = String(str.unicodeScalars.map { forbidden.contains($0) ? "_" : Character($0) })
        return String(cleaned.prefix(120))
    }
}
