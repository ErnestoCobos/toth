import Foundation
import Combine

/// Streams real-time kline (candlestick) data from Binance via WebSocket.
/// Uses combined streams to subscribe to multiple symbols at once.
/// Reconnects automatically with exponential backoff on failure.
final class BinanceWebSocketClient: NSObject {
    // MARK: - Public

    /// Emits a new Candle every time a kline message arrives (open or closed).
    let candleSubject = PassthroughSubject<Candle, Never>()

    /// Emits `true` when connected, `false` when disconnected.
    let connectionStatusSubject = CurrentValueSubject<Bool, Never>(false)

    // MARK: - Private

    private let config: AppConfig
    private var task: URLSessionWebSocketTask?
    private var wsSession: URLSession?
    private var reconnectTask: Task<Void, Never>?
    private var currentSymbols: [String] = []
    private var backoffSeconds: TimeInterval = 1.0
    private var intentionalDisconnect = false

    private static let minBackoff: TimeInterval = 1.0
    private static let maxBackoff: TimeInterval = 60.0

    // MARK: - Init

    init(config: AppConfig) {
        self.config = config
        super.init()
    }

    // MARK: - Legacy API (kept for backward compatibility)

    func connectMarketStream(symbol: String) {
        connect(symbols: [symbol])
    }

    // MARK: - Public API

    /// Connect to kline streams for all given symbols using the combined stream endpoint.
    func connect(symbols: [String]) {
        intentionalDisconnect = false
        currentSymbols = symbols
        backoffSeconds = Self.minBackoff
        openConnection()
    }

    /// Disconnect and stop reconnection attempts.
    func disconnect() {
        intentionalDisconnect = true
        reconnectTask?.cancel()
        reconnectTask = nil
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        wsSession?.invalidateAndCancel()
        wsSession = nil
        connectionStatusSubject.send(false)
    }

    // MARK: - Connection

    private func openConnection() {
        task?.cancel(with: .normalClosure, reason: nil)
        wsSession?.invalidateAndCancel()

        guard !currentSymbols.isEmpty else { return }

        let baseURL: String
        if config.environment == .testnet {
            baseURL = "wss://stream.testnet.binance.vision/stream?streams="
        } else {
            baseURL = "wss://stream.binance.com:9443/stream?streams="
        }

        let streams = currentSymbols.map { symbol in
            "\(symbol.lowercased())@kline_\(config.timeFrame)"
        }
        let combined = streams.joined(separator: "/")
        let urlString = baseURL + combined

        guard let url = URL(string: urlString) else {
            AppLogger.warn("WebSocket: invalid URL — \(urlString)")
            return
        }

        let newSession = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        self.wsSession = newSession
        let wsTask = newSession.webSocketTask(with: url)
        self.task = wsTask
        connectionStatusSubject.send(false)
        wsTask.resume()

        receiveLoop()

        AppLogger.info("WebSocket: connecting to \(currentSymbols.count) streams")
    }

    // MARK: - Receive Loop

    private func receiveLoop() {
        task?.receive { [weak self] result in
            guard let self, !self.intentionalDisconnect else { return }
            switch result {
            case .success(let message):
                self.handleMessage(message)
                self.receiveLoop()
            case .failure(let error):
                AppLogger.warn("WebSocket receive error: \(error.localizedDescription)")
                self.connectionStatusSubject.send(false)
                self.scheduleReconnect()
            }
        }
    }

    // MARK: - Message Parsing

    private func handleMessage(_ message: URLSessionWebSocketTask.Message) {
        let data: Data
        switch message {
        case .data(let d):
            data = d
        case .string(let s):
            guard let d = s.data(using: .utf8) else { return }
            data = d
        @unknown default:
            return
        }

        // Combined stream wrapper: {"stream":"btcusdt@kline_1h","data":{...}}
        guard let wrapper = try? JSONDecoder().decode(CombinedStreamWrapper.self, from: data) else {
            return
        }

        let k = wrapper.data.k
        guard let openVal = Double(k.o),
              let highVal = Double(k.h),
              let lowVal = Double(k.l),
              let closeVal = Double(k.c),
              let volumeVal = Double(k.v) else {
            return
        }

        let openTime = Date(timeIntervalSince1970: Double(k.t) / 1000.0)
        let closeTime = Date(timeIntervalSince1970: Double(k.T) / 1000.0)

        let candle = Candle(
            symbol: k.s.uppercased(),
            openTime: openTime,
            closeTime: closeTime,
            open: openVal,
            high: highVal,
            low: lowVal,
            close: closeVal,
            volume: volumeVal
        )

        // Only publish finalized (closed) candles for persistence.
        // Open candles update every second and would flood SQLite.
        guard k.x else { return }

        candleSubject.send(candle)
    }

    // MARK: - Reconnection (Exponential Backoff)

    private func scheduleReconnect() {
        guard !intentionalDisconnect else { return }
        reconnectTask?.cancel()

        let delay = backoffSeconds
        backoffSeconds = min(backoffSeconds * 2.0, Self.maxBackoff)

        AppLogger.info("WebSocket: reconnecting in \(Int(delay))s")

        reconnectTask = Task { [weak self] in
            let delayNs = UInt64(delay * 1_000_000_000)
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled else { return }
            self?.openConnection()
        }
    }
}

// MARK: - URLSessionWebSocketDelegate

extension BinanceWebSocketClient: URLSessionWebSocketDelegate {
    nonisolated func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        connectionStatusSubject.send(true)
        backoffSeconds = Self.minBackoff
        AppLogger.info("WebSocket: connected")
    }

    nonisolated func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        connectionStatusSubject.send(false)
        if !intentionalDisconnect {
            scheduleReconnect()
        }
        AppLogger.info("WebSocket: closed (code: \(closeCode.rawValue))")
    }
}

// MARK: - Combined Stream JSON Models

private struct CombinedStreamWrapper: Decodable {
    let stream: String
    let data: KlineEvent
}

private struct KlineEvent: Decodable {
    let e: String   // "kline"
    let E: Int64    // event time
    let s: String   // symbol
    let k: KlinePayload
}

private struct KlinePayload: Decodable {
    let t: Int64    // kline start time (ms)
    let T: Int64    // kline close time (ms)
    let s: String   // symbol
    let i: String   // interval
    let o: String   // open price
    let c: String   // close price
    let h: String   // high price
    let l: String   // low price
    let v: String   // base asset volume
    let x: Bool     // is this kline closed?
}
