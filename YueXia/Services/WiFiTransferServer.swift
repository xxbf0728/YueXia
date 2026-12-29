import Foundation
import Network
import Observation

private enum WiFiUploadResult: Sendable {
    case imported
    case importedKeptBoth
    case skippedDuplicate
    case failed
}

enum WiFiTransferItemStatus: String, Hashable, Sendable {
    case imported
    case keptBoth
    case skipped
    case failed

    var label: String {
        switch self {
        case .imported: return "已新增"
        case .keptBoth: return "保留两份"
        case .skipped: return "已跳过"
        case .failed: return "失败"
        }
    }
}

struct WiFiTransferredLogItem: Identifiable, Hashable {
    let id = UUID()
    let fileName: String
    let seriesTitle: String?
    let sizeText: String
    let status: WiFiTransferItemStatus
    let timestamp: Date
}

@MainActor
@Observable
final class WiFiTransferServer {
    private static let maxLogCount = 200

    var isRunning = false
    var port: UInt16 = 8080
    var localIPAddress: String = "127.0.0.1"
    var errorMessage: String?
    var receivedLogs: [WiFiTransferredLogItem] = []
    private(set) var sessionToken: String = ""

    var serverURLString: String {
        if sessionToken.isEmpty {
            return "http://\(localIPAddress):\(port)"
        }
        return "http://\(localIPAddress):\(port)/?t=\(sessionToken)"
    }

    private var listener: NWListener?
    private weak var store: LibraryStore?
    private let serverQueue = DispatchQueue(label: "com.yuexia.wifi.server", qos: .userInitiated)
    private let activeSessions = ActiveSessionRegistry()

    func start(store: LibraryStore) {
        self.store = store
        stop()

        errorMessage = nil
        sessionToken = Self.generateSessionToken()
        localIPAddress = Self.resolveWiFiIPv4() ?? "请连接 Wi-Fi"

        startListener(on: 8080, allowFallback: true)
    }

    func stop() {
        listener?.cancel()
        listener = nil
        let registry = activeSessions
        serverQueue.async {
            registry.removeAllAndCancel()
        }
        isRunning = false
    }

    private static func generateSessionToken() -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        var rng = SystemRandomNumberGenerator()
        return String((0..<6).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &rng)] })
    }

    private func startListener(on targetPort: UInt16, allowFallback: Bool) {
        do {
            guard let nwPort = NWEndpoint.Port(rawValue: targetPort) else { return }
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let newListener = try NWListener(using: params, on: nwPort)
            newListener.service = NWListener.Service(name: "YueXia", type: "_http._tcp")

            newListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self, self.listener === newListener else { return }
                    switch state {
                    case .ready:
                        self.port = targetPort
                        self.isRunning = true
                        self.localIPAddress = Self.resolveWiFiIPv4() ?? self.localIPAddress
                    case .failed(let error):
                        if allowFallback && targetPort == 8080 {
                            newListener.cancel()
                            self.listener = nil
                            self.startListener(on: 18080, allowFallback: false)
                        } else {
                            self.isRunning = false
                            self.errorMessage = "端口启动失败：\(error.localizedDescription)"
                        }
                    case .cancelled:
                        self.isRunning = false
                    default:
                        break
                    }
                }
            }

            let queue = serverQueue
            let registry = activeSessions
            let token = sessionToken
            let initialIP = localIPAddress
            newListener.newConnectionHandler = { [weak self] connection in
                let session = HTTPConnectionSession(
                    connection: connection,
                    queue: queue,
                    sessionToken: token,
                    expectedPort: targetPort,
                    allowedLocalHosts: {
                        var hosts: Set<String> = ["127.0.0.1", "localhost"]
                        if !initialIP.isEmpty { hosts.insert(initialIP.lowercased()) }
                        if let resolved = WiFiTransferServer.resolveWiFiIPv4(), !resolved.isEmpty {
                            hosts.insert(resolved.lowercased())
                        }
                        return hosts
                    },
                    onUpload: { [weak self] tempURL, fileName, seriesTitle in
                        guard let self else { return .failed }
                        return await self.importUploadedFile(tempURL: tempURL, fileName: fileName, seriesTitle: seriesTitle)
                    }
                )
                let sessionID = ObjectIdentifier(session)
                guard registry.tryInsert(session) else {
                    HTTPConnectionSession.rejectServiceUnavailable(connection: connection, queue: queue)
                    return
                }
                session.onClose = { [weak registry] in
                    registry?.remove(id: sessionID)
                }
                session.start()
            }

            self.listener = newListener
            newListener.start(queue: serverQueue)
        } catch {
            self.errorMessage = "无法启动服务：\(error.localizedDescription)"
            self.isRunning = false
        }
    }

    private func appendLog(_ item: WiFiTransferredLogItem) {
        receivedLogs.insert(item, at: 0)
        if receivedLogs.count > Self.maxLogCount {
            receivedLogs.removeLast(receivedLogs.count - Self.maxLogCount)
        }
    }

    // MARK: - HTTP Connection Handling

    private func importUploadedFile(tempURL: URL, fileName: String, seriesTitle: String?) async -> WiFiUploadResult {
        defer { try? FileManager.default.removeItem(at: tempURL) }
        guard let store else { return .failed }

        // Rename temp file to preserve original file name and extension
        let namedTempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: namedTempDir, withIntermediateDirectories: true)
        let normalizedName = fileName.replacingOccurrences(of: "\\", with: "/")
        let cleanName = (normalizedName as NSString).lastPathComponent
        let namedURL = namedTempDir.appendingPathComponent(cleanName.isEmpty ? "upload.bin" : cleanName)
        defer { try? FileManager.default.removeItem(at: namedTempDir) }

        do {
            try FileManager.default.moveItem(at: tempURL, to: namedURL)
        } catch {
            return .failed
        }

        let incomingBytes = (try? FileManager.default.attributesOfItem(atPath: namedURL.path)[.size] as? Int64) ?? 0
        let incomingSizeText = ByteCountFormatter.string(fromByteCount: incomingBytes, countStyle: .file)

        let duplicate = await store.findDuplicateAsync(for: namedURL)
        if let duplicate, duplicate.reason == .identicalContent {
            appendLog(
                WiFiTransferredLogItem(
                    fileName: cleanName.isEmpty ? duplicate.existingBook.title : cleanName,
                    seriesTitle: seriesTitle,
                    sizeText: incomingSizeText,
                    status: .skipped,
                    timestamp: Date()
                )
            )
            return .skippedDuplicate
        }

        let isSameNameDifferentContent = (duplicate?.reason == .sameNameDifferentContent)
        if let imported = await store.importURL(namedURL, seriesTitle: seriesTitle) {
            appendLog(
                WiFiTransferredLogItem(
                    fileName: imported.title + "." + imported.format.rawValue,
                    seriesTitle: seriesTitle,
                    sizeText: imported.formattedFileSize,
                    status: isSameNameDifferentContent ? .keptBoth : .imported,
                    timestamp: Date()
                )
            )
            return isSameNameDifferentContent ? .importedKeptBoth : .imported
        }

        appendLog(
            WiFiTransferredLogItem(
                fileName: cleanName.isEmpty ? fileName : cleanName,
                seriesTitle: seriesTitle,
                sizeText: incomingSizeText,
                status: .failed,
                timestamp: Date()
            )
        )
        return .failed
    }

    // MARK: - Resolve Local Wi-Fi IPv4

    nonisolated static func resolveWiFiIPv4() -> String? {
        var address: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        for ptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
            let interface = ptr.pointee
            guard (Int32(interface.ifa_flags) & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING) else {
                continue
            }
            guard let ifaAddr = interface.ifa_addr else { continue }
            let addrFamily = ifaAddr.pointee.sa_family
            if addrFamily == UInt8(AF_INET) {
                let name = String(cString: interface.ifa_name)
                if name == "en0" || name == "en1" {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    getnameinfo(
                        ifaAddr,
                        socklen_t(ifaAddr.pointee.sa_len),
                        &hostname,
                        socklen_t(hostname.count),
                        nil,
                        socklen_t(0),
                        NI_NUMERICHOST
                    )
                    let ip = String(cString: hostname)
                    if !ip.isEmpty && ip != "127.0.0.1" {
                        address = ip
                        if name == "en0" { break }
                    }
                }
            }
        }
        return address
    }
}

// MARK: - Streaming HTTP/1.1 Session

private final class ActiveSessionRegistry: @unchecked Sendable {
    static let maxConcurrentConnections = 8

    private let lock = NSLock()
    private var sessions: [ObjectIdentifier: HTTPConnectionSession] = [:]

    func tryInsert(_ session: HTTPConnectionSession) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard sessions.count < Self.maxConcurrentConnections else { return false }
        sessions[ObjectIdentifier(session)] = session
        return true
    }

    func remove(id: ObjectIdentifier) {
        lock.lock()
        sessions.removeValue(forKey: id)
        lock.unlock()
    }

    func removeAllAndCancel() {
        lock.lock()
        let active = Array(sessions.values)
        sessions.removeAll()
        lock.unlock()

        for session in active {
            session.cancel()
        }
    }
}

private final class HTTPConnectionSession: @unchecked Sendable {
    private static let maxUploadBytes: Int64 = 2 * 1024 * 1024 * 1024
    private static let diskSafetyMarginBytes: Int64 = 32 * 1024 * 1024
    private static let idleTimeoutSeconds: TimeInterval = 30

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let sessionToken: String
    private let expectedPort: UInt16
    private let allowedLocalHosts: @Sendable () -> Set<String>
    private let onUpload: @Sendable (URL, String, String?) async -> WiFiUploadResult
    var onClose: @Sendable () -> Void = {}

    private var isClosed = false
    private var isResponding = false
    private var idleTimer: DispatchSourceTimer?
    private var headerBuffer = Data()
    private var headersParsed = false
    private var method = "GET"
    private var path = "/"
    private var contentLength: Int64 = -1
    private var bytesReceived: Int64 = 0
    private var uploadFileName = "upload.bin"
    private var uploadSeries: String?
    private var uploadTokenHeader: String?
    private var originHeader: String?
    private var tempFileURL: URL?
    private var tempFileHandle: FileHandle?

    init(
        connection: NWConnection,
        queue: DispatchQueue,
        sessionToken: String,
        expectedPort: UInt16,
        allowedLocalHosts: @escaping @Sendable () -> Set<String>,
        onUpload: @escaping @Sendable (URL, String, String?) async -> WiFiUploadResult
    ) {
        self.connection = connection
        self.queue = queue
        self.sessionToken = sessionToken
        self.expectedPort = expectedPort
        self.allowedLocalHosts = allowedLocalHosts
        self.onUpload = onUpload
    }

    static func rejectServiceUnavailable(connection: NWConnection, queue: DispatchQueue) {
        let body = Data("Service Unavailable".utf8)
        let header = "HTTP/1.1 503 Service Unavailable\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(body)

        let timeoutWork = DispatchWorkItem {
            connection.cancel()
        }
        queue.asyncAfter(deadline: .now() + 3, execute: timeoutWork)

        connection.start(queue: queue)
        connection.send(content: payload, completion: .contentProcessed { _ in
            timeoutWork.cancel()
            connection.cancel()
        })
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.close()
            default:
                break
            }
        }
        connection.start(queue: queue)
        resetIdleTimer()
        receiveNextChunk()
    }

    func cancel() {
        close()
    }

    private func resetIdleTimer() {
        cancelIdleTimer()
        guard !isClosed, !isResponding else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.idleTimeoutSeconds)
        timer.setEventHandler { [weak self] in
            guard let self, !self.isClosed, !self.isResponding else { return }
            self.close()
        }
        idleTimer = timer
        timer.resume()
    }

    private func cancelIdleTimer() {
        idleTimer?.cancel()
        idleTimer = nil
    }

    private func receiveNextChunk() {
        guard !isClosed else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self, !self.isClosed else { return }
            if let data, !data.isEmpty {
                self.resetIdleTimer()
                self.processIncoming(data)
            }
            if let error {
                _ = error
                self.close()
                return
            }
            if isComplete {
                if !self.isResponding {
                    self.close()
                }
                return
            }
            if !self.isResponding && (!self.headersParsed || self.bytesReceived < self.contentLength) {
                self.receiveNextChunk()
            }
        }
    }

    private func processIncoming(_ data: Data) {
        if !headersParsed {
            headerBuffer.append(data)
            let delimiter = Data([0x0D, 0x0A, 0x0D, 0x0A]) // \r\n\r\n
            guard let range = headerBuffer.range(of: delimiter) else {
                if headerBuffer.count > 65_536 {
                    headerBuffer.removeAll()
                    sendResponse(status: "431 Request Header Fields Too Large", contentType: "text/plain; charset=utf-8", body: Data("Headers Too Large".utf8))
                }
                return
            }

            let headerData = headerBuffer.subdata(in: 0..<range.lowerBound)
            let bodyTail = headerBuffer.subdata(in: range.upperBound..<headerBuffer.count)
            headerBuffer.removeAll()
            headersParsed = true

            parseHeaders(headerData)

            if method == "GET" {
                handleGETRequest()
                return
            }

            if method == "POST" && isUploadPath(path) {
                guard let providedToken = uploadTokenHeader,
                      Self.constantTimeEquals(providedToken, sessionToken) else {
                    sendResponse(
                        status: "401 Unauthorized",
                        contentType: "application/json; charset=utf-8",
                        body: Data(#"{"ok":false,"status":"failed","message":"会话令牌无效或已过期，请重新扫码或复制最新链接"}"#.utf8)
                    )
                    return
                }

                guard isAllowedOrigin(originHeader) else {
                    sendResponse(
                        status: "403 Forbidden",
                        contentType: "application/json; charset=utf-8",
                        body: Data(#"{"ok":false,"status":"failed","message":"拒绝非本机来源的跨站请求"}"#.utf8)
                    )
                    return
                }

                guard contentLength > 0 else {
                    sendResponse(
                        status: "400 Bad Request",
                        contentType: "application/json; charset=utf-8",
                        body: Data(#"{"ok":false,"status":"failed","message":"上传内容为空或长度无效"}"#.utf8)
                    )
                    return
                }

                guard contentLength <= Self.maxUploadBytes else {
                    sendResponse(
                        status: "413 Payload Too Large",
                        contentType: "application/json; charset=utf-8",
                        body: Data(#"{"ok":false,"status":"failed","message":"单文件大小不能超过 2 GB"}"#.utf8)
                    )
                    return
                }

                guard hasSufficientDiskSpace(for: contentLength) else {
                    sendResponse(
                        status: "507 Insufficient Storage",
                        contentType: "application/json; charset=utf-8",
                        body: Data(#"{"ok":false,"status":"failed","message":"设备可用存储空间不足"}"#.utf8)
                    )
                    return
                }

                guard prepareTempUploadFile() else {
                    failUpload()
                    return
                }
                appendBodyBytes(bodyTail)
                checkUploadCompletion()
                return
            }

            sendResponse(status: "404 Not Found", contentType: "text/plain; charset=utf-8", body: Data("Not Found".utf8))
        } else {
            appendBodyBytes(data)
            checkUploadCompletion()
        }
    }

    private func isUploadPath(_ requestPath: String) -> Bool {
        let basePath = requestPath.split(separator: "?", maxSplits: 1).first.map(String.init) ?? requestPath
        return basePath == "/api/upload"
    }

    private func isAllowedOrigin(_ origin: String?) -> Bool {
        guard let origin, !origin.isEmpty else { return true }
        guard let components = URLComponents(string: origin),
              let scheme = components.scheme?.lowercased(), scheme == "http",
              let host = components.host?.lowercased(), !host.isEmpty else {
            return false
        }
        let originPort = components.port ?? 80
        guard originPort == Int(expectedPort) else {
            return false
        }
        return allowedLocalHosts().contains(host)
    }

    private static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard !a.isEmpty, a.count == b.count else { return false }
        var diff: UInt8 = 0
        for idx in 0..<a.count {
            diff |= a[idx] ^ b[idx]
        }
        return diff == 0
    }

    private func parseHeaders(_ data: Data) {
        let text = String(data: data, encoding: .utf8) ?? ""
        let lines = text.components(separatedBy: "\r\n")
        if let first = lines.first {
            let parts = first.split(separator: " ")
            if parts.count >= 2 {
                method = String(parts[0]).uppercased()
                path = String(parts[1])
            }
        }
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "content-length":
                contentLength = Int64(value) ?? -1
            case "x-filename":
                let decoded = value.removingPercentEncoding ?? value
                let normalized = decoded.replacingOccurrences(of: "\\", with: "/")
                let baseName = (normalized as NSString).lastPathComponent
                uploadFileName = baseName.isEmpty ? "upload.bin" : baseName
            case "x-series":
                let decoded = (value.removingPercentEncoding ?? value).trimmingCharacters(in: .whitespacesAndNewlines)
                uploadSeries = decoded.isEmpty ? nil : decoded
            case "x-upload-token":
                uploadTokenHeader = value
            case "origin":
                originHeader = value
            default:
                break
            }
        }
    }

    private func hasSufficientDiskSpace(for requiredBytes: Int64) -> Bool {
        let tempDir = FileManager.default.temporaryDirectory
        guard let values = try? tempDir.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ]) else {
            return true
        }
        let available: Int64?
        if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
            available = important
        } else if let standard = values.volumeAvailableCapacity {
            available = Int64(standard)
        } else {
            available = nil
        }
        guard let available else { return true }
        return available > Self.diskSafetyMarginBytes && (available - Self.diskSafetyMarginBytes) >= requiredBytes
    }

    private func failUpload() {
        cleanupTemp()
        sendResponse(status: "500 Internal Server Error", contentType: "application/json",
                     body: Data(#"{"ok":false,"status":"failed","message":"文件未完整写入，请检查空间后重试"}"#.utf8))
    }

    private func prepareTempUploadFile() -> Bool {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("yuexia_rx_\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { return false }
        tempFileURL = url
        tempFileHandle = try? FileHandle(forWritingTo: url)
        return tempFileHandle != nil
    }

    private func appendBodyBytes(_ data: Data) {
        guard !isResponding, !data.isEmpty else { return }
        guard let handle = tempFileHandle, Int64(data.count) <= contentLength - bytesReceived else {
            failUpload()
            return
        }
        do {
            try handle.write(contentsOf: data)
            bytesReceived += Int64(data.count)
        } catch { failUpload() }
    }

    private func checkUploadCompletion() {
        guard !isResponding, bytesReceived == contentLength else { return }
        guard let handle = tempFileHandle, let tempURL = tempFileURL else { failUpload(); return }
        do {
            try handle.synchronize()
            try handle.close()
            tempFileHandle = nil
            let values = try tempURL.resourceValues(forKeys: [.fileSizeKey])
            guard let fileSize = values.fileSize, Int64(fileSize) == contentLength else { failUpload(); return }
        } catch { failUpload(); return }
        isResponding = true
        cancelIdleTimer()
        tempFileURL = nil

        let name = uploadFileName
        let series = uploadSeries
        let uploadHandler = onUpload
        Task { [weak self] in
            let result = await uploadHandler(tempURL, name, series)
            let status: String
            let json: String
            switch result {
            case .imported:
                status = "200 OK"
                json = "{\"ok\":true,\"status\":\"imported\",\"message\":\"已导入书架\"}"
            case .importedKeptBoth:
                status = "200 OK"
                json = "{\"ok\":true,\"status\":\"imported_kept_both\",\"message\":\"同名不同内容，已保留两份\"}"
            case .skippedDuplicate:
                status = "200 OK"
                json = "{\"ok\":true,\"status\":\"skipped\",\"message\":\"内容完全一致，已跳过\"}"
            case .failed:
                status = "400 Bad Request"
                json = "{\"ok\":false,\"status\":\"failed\",\"error\":\"不支持的格式或导入失败\"}"
            }
            guard let self else { return }
            self.queue.async {
                self.sendResponse(status: status, contentType: "application/json; charset=utf-8", body: Data(json.utf8))
            }
        }
    }

    private func handleGETRequest() {
        guard let components = URLComponents(string: "http://localhost" + path) else {
            sendResponse(status: "400 Bad Request", contentType: "text/plain; charset=utf-8", body: Data("Bad Request".utf8))
            return
        }
        if components.path == "/" {
            let queryToken = components.queryItems?.first(where: { $0.name == "t" })?.value
            guard let queryToken, Self.constantTimeEquals(queryToken, sessionToken) else {
                sendResponse(
                    status: "401 Unauthorized",
                    contentType: "text/plain; charset=utf-8",
                    body: Data("Unauthorized: invalid or missing session token".utf8)
                )
                return
            }
            let html = Self.uploadPageHTML(token: sessionToken)
            sendResponse(status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(html.utf8))
        } else {
            sendResponse(status: "404 Not Found", contentType: "text/plain; charset=utf-8", body: Data("Not Found".utf8))
        }
    }

    private func sendResponse(status: String, contentType: String, body: Data) {
        guard !isClosed else { return }
        isResponding = true
        cancelIdleTimer()
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(body)
        connection.send(content: payload, completion: .contentProcessed { [weak self] _ in
            self?.close()
        })
    }

    private func close() {
        guard !isClosed else { return }
        isClosed = true
        cancelIdleTimer()
        cleanupTemp()
        connection.stateUpdateHandler = nil
        connection.cancel()
        let closeHandler = onClose
        onClose = {}
        closeHandler()
    }

    private func cleanupTemp() {
        try? tempFileHandle?.close()
        tempFileHandle = nil
        if let tempFileURL {
            try? FileManager.default.removeItem(at: tempFileURL)
            self.tempFileURL = nil
        }
    }

    private static func uploadPageHTML(token: String) -> String {
        """
    <!DOCTYPE html>
    <html lang="zh-CN">
    <head>
      <meta charset="UTF-8" />
      <meta name="viewport" content="width=device-width, initial-scale=1.0" />
      <title>阅匣 YueXia · Wi-Fi 传书</title>
      <style>
        :root { color-scheme: light dark; }
        body { font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif; margin: 0; padding: 28px 18px; background: #0d1117; color: #f0f6fc; display: flex; justify-content: center; }
        .wrap { width: 100%; max-width: 640px; }
        h1 { font-size: 24px; margin: 0 0 6px; }
        p.sub { color: #8b949e; margin: 0 0 20px; font-size: 14px; }
        .card { background: #161b22; border: 1px solid #30363d; border-radius: 16px; padding: 18px; margin-bottom: 16px; }
        input[type=text] { width: 100%; box-sizing: border-box; padding: 10px 12px; border-radius: 10px; border: 1px solid #30363d; background: #0d1117; color: #fff; font-size: 14px; }
        .drop { border: 2px dashed #388bfd; border-radius: 16px; padding: 40px 20px; text-align: center; cursor: pointer; background: rgba(56,139,253,0.06); transition: 0.2s; }
        .drop.drag { background: rgba(56,139,253,0.18); }
        .btn { display: inline-block; margin-top: 12px; padding: 10px 20px; border-radius: 10px; background: #0a84ff; color: #fff; border: none; font-size: 14px; font-weight: 600; cursor: pointer; }
        .list { margin-top: 12px; display: flex; flex-direction: column; gap: 10px; }
        .item { background: #0d1117; border: 1px solid #30363d; border-radius: 10px; padding: 10px 12px; font-size: 13px; }
        .bar { height: 6px; border-radius: 4px; background: #21262d; margin-top: 6px; overflow: hidden; }
        .bar > div { height: 100%; width: 0%; background: #3fb950; transition: width 0.15s; }
      </style>
    </head>
    <body>
      <div class="wrap">
        <h1>阅匣 · Wi-Fi 局域网传书</h1>
        <p class="sub">支持直接拖拽或选择 TXT、CBZ、ZIP，大体积漫画包自动流式传输。</p>
        <div class="card">
          <div style="font-size:13px;color:#8b949e;margin-bottom:8px;">可选：归入指定系列合集（如：海贼王）</div>
          <input id="series" type="text" placeholder="留空则直接放入书架根目录" />
        </div>
        <div class="card">
          <div id="drop" class="drop">
            <div style="font-size:16px;font-weight:600;">拖拽文件到这里，或点击选择文件</div>
            <div style="font-size:12px;color:#8b949e;margin-top:6px;">支持一次多选批量上传</div>
            <button class="btn" type="button" onclick="document.getElementById('picker').click()">选择书籍 / 漫画文件</button>
            <input id="picker" type="file" multiple accept=".txt,.cbz,.zip" style="display:none" />
          </div>
          <div id="list" class="list"></div>
        </div>
      </div>
      <script>
        const UPLOAD_TOKEN = '\(token)';
        const drop = document.getElementById('drop');
        const picker = document.getElementById('picker');
        const list = document.getElementById('list');
        const seriesInput = document.getElementById('series');

        drop.addEventListener('dragover', e => { e.preventDefault(); drop.classList.add('drag'); });
        drop.addEventListener('dragleave', () => drop.classList.remove('drag'));
        drop.addEventListener('drop', e => {
          e.preventDefault();
          drop.classList.remove('drag');
          handleFiles(e.dataTransfer.files);
        });
        picker.addEventListener('change', e => handleFiles(e.target.files));

        async function handleFiles(fileList) {
          for (const file of Array.from(fileList)) {
            await uploadOne(file);
          }
        }

        function uploadOne(file) {
          return new Promise(resolve => {
            const row = document.createElement('div');
            row.className = 'item';
            const titleLine = document.createElement('div');
            const nameEl = document.createElement('strong');
            nameEl.textContent = file.name;
            const st = document.createElement('span');
            st.className = 'st';
            st.textContent = '准备中...';
            titleLine.appendChild(nameEl);
            titleLine.appendChild(document.createTextNode(' '));
            titleLine.appendChild(st);
            const bar = document.createElement('div');
            bar.className = 'bar';
            const fill = document.createElement('div');
            bar.appendChild(fill);
            row.appendChild(titleLine);
            row.appendChild(bar);
            list.prepend(row);

            const xhr = new XMLHttpRequest();
            xhr.open('POST', '/api/upload', true);
            xhr.setRequestHeader('X-Upload-Token', UPLOAD_TOKEN);
            xhr.setRequestHeader('X-Filename', encodeURIComponent(file.name));
            xhr.setRequestHeader('X-Series', encodeURIComponent(seriesInput.value || ''));
            xhr.upload.onprogress = e => {
              if (e.lengthComputable) {
                const pct = Math.round((e.loaded / e.total) * 100);
                fill.style.width = pct + '%';
                st.textContent = pct + '%';
              }
            };
            xhr.onload = () => {
              let resp = null;
              try { resp = JSON.parse(xhr.responseText); } catch (e) {}
              if (xhr.status === 200) {
                fill.style.width = '100%';
                if (resp && resp.status === 'skipped') {
                  fill.style.background = '#d29922';
                  st.textContent = resp.message || '已存在，已跳过';
                  st.style.color = '#d29922';
                } else {
                  st.textContent = (resp && resp.message) || '已导入书架';
                  st.style.color = '#3fb950';
                }
              } else {
                st.textContent = (resp && (resp.message || resp.error)) || '导入失败';
                st.style.color = '#f85149';
              }
              resolve();
            };
            xhr.onerror = () => { st.textContent = '网络中断'; st.style.color = '#f85149'; resolve(); };
            xhr.send(file);
          });
        }
      </script>
    </body>
    </html>
    """
    }
}
