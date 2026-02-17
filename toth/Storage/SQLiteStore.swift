import Foundation
import SQLite3

enum SQLiteStoreError: Error, CustomStringConvertible {
    case openDatabase(String)
    case prepare(String)
    case execute(String)
    case notInitialized

    var description: String {
        switch self {
        case .openDatabase(let detail):
            return "Failed to open database: \(detail)"
        case .prepare(let detail):
            return "Failed to prepare SQL statement: \(detail)"
        case .execute(let detail):
            return "Failed to execute SQL statement: \(detail)"
        case .notInitialized:
            return "Database was not initialized properly"
        }
    }
}

nonisolated(unsafe) private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

actor SQLiteStore {
    private var db: OpaquePointer?
    private var statementCache: [String: OpaquePointer] = [:]
    private let databaseURL: URL
    private var isOpen = false

    init(databaseURL: URL? = nil) {
        self.databaseURL = databaseURL ?? SQLiteStore.defaultDatabaseURL()
    }

    deinit {
        for (_, stmt) in statementCache {
            sqlite3_finalize(stmt)
        }
        statementCache.removeAll()
        if db != nil {
            sqlite3_close(db)
            db = nil
        }
    }

    // MARK: - Migration

    func migrate() throws {
        try ensureOpen()
        try performMigration()
    }

    // MARK: - Candles

    func upsertCandles(_ candles: [Candle], timeframe: String) throws {
        guard !candles.isEmpty else { return }
        try ensureOpen()

        let sql = """
        INSERT INTO candles (symbol, timeframe, open_time, close_time, open, high, low, close, volume)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(symbol, timeframe, open_time) DO UPDATE SET
            close_time = excluded.close_time,
            open = excluded.open,
            high = excluded.high,
            low = excluded.low,
            close = excluded.close,
            volume = excluded.volume;
        """

        try execute(sql: "BEGIN TRANSACTION;")
        do {
            let statement = try cachedStatement(sql)
            for candle in candles {
                sqlite3_bind_text(statement, 1, (candle.symbol as NSString).utf8String, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(statement, 2, (timeframe as NSString).utf8String, -1, SQLITE_TRANSIENT)
                sqlite3_bind_double(statement, 3, candle.openTime.timeIntervalSince1970)
                sqlite3_bind_double(statement, 4, candle.closeTime.timeIntervalSince1970)
                sqlite3_bind_double(statement, 5, candle.open)
                sqlite3_bind_double(statement, 6, candle.high)
                sqlite3_bind_double(statement, 7, candle.low)
                sqlite3_bind_double(statement, 8, candle.close)
                sqlite3_bind_double(statement, 9, candle.volume)
                if sqlite3_step(statement) != SQLITE_DONE {
                    let error = lastErrorMessage()
                    sqlite3_reset(statement)
                    sqlite3_clear_bindings(statement)
                    throw SQLiteStoreError.execute(error)
                }
                sqlite3_reset(statement)
                sqlite3_clear_bindings(statement)
            }
            try execute(sql: "COMMIT;")
        } catch {
            try? execute(sql: "ROLLBACK;")
            throw error
        }
    }

    func loadCandles(symbol: String, timeframe: String, limit: Int) throws -> [Candle] {
        try ensureOpen()
        let sql = """
        SELECT open_time, close_time, open, high, low, close, volume
        FROM candles
        WHERE symbol = ? AND timeframe = ?
        ORDER BY open_time DESC
        LIMIT ?;
        """

        let statement = try cachedStatement(sql)
        sqlite3_bind_text(statement, 1, (symbol as NSString).utf8String, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 2, (timeframe as NSString).utf8String, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int(statement, 3, Int32(limit))

        var candles: [Candle] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            candles.append(
                Candle(
                    symbol: symbol,
                    openTime: Date(timeIntervalSince1970: sqlite3_column_double(statement, 0)),
                    closeTime: Date(timeIntervalSince1970: sqlite3_column_double(statement, 1)),
                    open: sqlite3_column_double(statement, 2),
                    high: sqlite3_column_double(statement, 3),
                    low: sqlite3_column_double(statement, 4),
                    close: sqlite3_column_double(statement, 5),
                    volume: sqlite3_column_double(statement, 6)
                )
            )
        }
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
        return candles.reversed()
    }

    func loadCandlesForSymbols(_ symbols: [String], timeframe: String, limit: Int) throws -> [String: [Candle]] {
        var result: [String: [Candle]] = [:]
        for symbol in symbols {
            result[symbol] = try loadCandles(symbol: symbol, timeframe: timeframe, limit: limit)
        }
        return result
    }

    // MARK: - Social Metrics

    func upsertSocialMetrics(_ snapshots: [SocialSignalSnapshot]) throws {
        guard !snapshots.isEmpty else { return }
        try ensureOpen()

        let sql = """
        INSERT INTO social_metrics_hourly (
            symbol, time, sentiment, galaxy_score, alt_rank,
            social_dominance, interactions_24h, generated_at, source
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(symbol, time) DO UPDATE SET
            sentiment = excluded.sentiment,
            galaxy_score = excluded.galaxy_score,
            alt_rank = excluded.alt_rank,
            social_dominance = excluded.social_dominance,
            interactions_24h = excluded.interactions_24h,
            generated_at = excluded.generated_at,
            source = excluded.source;
        """

        try execute(sql: "BEGIN TRANSACTION;")
        do {
            let statement = try cachedStatement(sql)
            for item in snapshots {
                sqlite3_bind_text(statement, 1, (item.symbol as NSString).utf8String, -1, SQLITE_TRANSIENT)
                sqlite3_bind_double(statement, 2, item.time.timeIntervalSince1970)
                sqlite3_bind_double(statement, 3, item.sentiment)
                sqlite3_bind_double(statement, 4, item.galaxyScore)
                sqlite3_bind_double(statement, 5, item.altRank)
                sqlite3_bind_double(statement, 6, item.socialDominance)
                sqlite3_bind_double(statement, 7, item.interactions24h)
                sqlite3_bind_double(statement, 8, item.generatedAt.timeIntervalSince1970)
                sqlite3_bind_text(statement, 9, (item.source.rawValue as NSString).utf8String, -1, SQLITE_TRANSIENT)
                if sqlite3_step(statement) != SQLITE_DONE {
                    let error = lastErrorMessage()
                    sqlite3_reset(statement)
                    sqlite3_clear_bindings(statement)
                    throw SQLiteStoreError.execute(error)
                }
                sqlite3_reset(statement)
                sqlite3_clear_bindings(statement)
            }
            try execute(sql: "COMMIT;")
        } catch {
            try? execute(sql: "ROLLBACK;")
            throw error
        }
    }

    func loadLatestSocialMetric(symbol: String) throws -> SocialSignalSnapshot? {
        try ensureOpen()
        let sql = """
        SELECT time, sentiment, galaxy_score, alt_rank, social_dominance, interactions_24h, generated_at, source
        FROM social_metrics_hourly
        WHERE symbol = ?
        ORDER BY time DESC
        LIMIT 1;
        """

        let statement = try cachedStatement(sql)
        sqlite3_bind_text(statement, 1, (symbol as NSString).utf8String, -1, SQLITE_TRANSIENT)

        var snapshot: SocialSignalSnapshot?
        if sqlite3_step(statement) == SQLITE_ROW {
            snapshot = readSocialSnapshot(from: statement, symbol: symbol)
        }
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
        return snapshot
    }

    func loadSocialMetrics(symbol: String, limit: Int) throws -> [SocialSignalSnapshot] {
        try ensureOpen()
        let sql = """
        SELECT time, sentiment, galaxy_score, alt_rank, social_dominance, interactions_24h, generated_at, source
        FROM social_metrics_hourly
        WHERE symbol = ?
        ORDER BY time DESC
        LIMIT ?;
        """

        let statement = try cachedStatement(sql)
        sqlite3_bind_text(statement, 1, (symbol as NSString).utf8String, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int(statement, 2, Int32(limit))

        var snapshots: [SocialSignalSnapshot] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            snapshots.append(readSocialSnapshot(from: statement, symbol: symbol))
        }
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
        return snapshots.reversed()
    }

    // MARK: - Orders & Trades

    func upsertOrder(_ order: Order) throws {
        try ensureOpen()
        let sql = """
        INSERT INTO orders (id, symbol, side, type, quantity, price, status, created_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            status = excluded.status,
            price = excluded.price,
            quantity = excluded.quantity;
        """

        let statement = try cachedStatement(sql)
        sqlite3_bind_text(statement, 1, (order.id.uuidString as NSString).utf8String, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 2, (order.symbol as NSString).utf8String, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 3, (order.side.rawValue as NSString).utf8String, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 4, (order.type.rawValue as NSString).utf8String, -1, SQLITE_TRANSIENT)
        sqlite3_bind_double(statement, 5, order.quantity)
        sqlite3_bind_double(statement, 6, order.price)
        sqlite3_bind_text(statement, 7, (order.status.rawValue as NSString).utf8String, -1, SQLITE_TRANSIENT)
        sqlite3_bind_double(statement, 8, order.createdAt.timeIntervalSince1970)
        if sqlite3_step(statement) != SQLITE_DONE {
            let error = lastErrorMessage()
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
            throw SQLiteStoreError.execute(error)
        }
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
    }

    func insertTrade(_ trade: Trade) throws {
        try ensureOpen()
        let sql = """
        INSERT OR REPLACE INTO trades (id, symbol, side, quantity, price, fee, executed_at)
        VALUES (?, ?, ?, ?, ?, ?, ?);
        """

        let statement = try cachedStatement(sql)
        sqlite3_bind_text(statement, 1, (trade.id.uuidString as NSString).utf8String, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 2, (trade.symbol as NSString).utf8String, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(statement, 3, (trade.side.rawValue as NSString).utf8String, -1, SQLITE_TRANSIENT)
        sqlite3_bind_double(statement, 4, trade.quantity)
        sqlite3_bind_double(statement, 5, trade.price)
        sqlite3_bind_double(statement, 6, trade.fee)
        sqlite3_bind_double(statement, 7, trade.executedAt.timeIntervalSince1970)
        if sqlite3_step(statement) != SQLITE_DONE {
            let error = lastErrorMessage()
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
            throw SQLiteStoreError.execute(error)
        }
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
    }

    func loadTrades(symbol: String, limit: Int) throws -> [Trade] {
        try ensureOpen()
        let sql = """
        SELECT side, quantity, price, fee, executed_at
        FROM trades
        WHERE symbol = ?
        ORDER BY executed_at DESC
        LIMIT ?;
        """

        let statement = try cachedStatement(sql)
        sqlite3_bind_text(statement, 1, (symbol as NSString).utf8String, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int(statement, 2, Int32(limit))

        var trades: [Trade] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let sidePtr = sqlite3_column_text(statement, 0)
            let side = sidePtr.map { String(cString: $0) } ?? "buy"
            trades.append(
                Trade(
                    symbol: symbol,
                    side: OrderSide(rawValue: side) ?? .buy,
                    quantity: sqlite3_column_double(statement, 1),
                    price: sqlite3_column_double(statement, 2),
                    fee: sqlite3_column_double(statement, 3),
                    executedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 4))
                )
            )
        }
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
        return trades
    }

    func loadAllTrades(limit: Int = 10000) throws -> [Trade] {
        try ensureOpen()
        let sql = """
        SELECT id, symbol, side, quantity, price, fee, executed_at
        FROM trades
        ORDER BY executed_at DESC
        LIMIT ?;
        """

        let statement = try cachedStatement(sql)
        sqlite3_bind_int(statement, 1, Int32(limit))

        var trades: [Trade] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let sidePtr = sqlite3_column_text(statement, 2)
            let side = sidePtr.map { String(cString: $0) } ?? "buy"
            trades.append(
                Trade(
                    symbol: String(cString: sqlite3_column_text(statement, 1)),
                    side: OrderSide(rawValue: side) ?? .buy,
                    quantity: sqlite3_column_double(statement, 3),
                    price: sqlite3_column_double(statement, 4),
                    fee: sqlite3_column_double(statement, 5),
                    executedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 6))
                )
            )
        }
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
        return trades.reversed()
    }

    // MARK: - Portfolio State Persistence

    func savePortfolioState(_ portfolio: Portfolio) throws {
        try ensureOpen()

        // Encode positions as JSON
        struct PositionDTO: Codable {
            let symbol: String
            let quantity: Double
            let averagePrice: Double
            let highWaterMark: Double
            let entryATR: Double
        }

        let dtos = portfolio.positions.map { pos in
            PositionDTO(
                symbol: pos.symbol,
                quantity: pos.quantity,
                averagePrice: pos.averagePrice,
                highWaterMark: pos.highWaterMark,
                entryATR: pos.entryATR
            )
        }

        let encoder = JSONEncoder()
        let jsonData = try encoder.encode(dtos)
        let jsonString = String(data: jsonData, encoding: .utf8) ?? "[]"
        let cashDouble = NSDecimalNumber(decimal: portfolio.cashUSDT).doubleValue

        let sql = """
        INSERT OR REPLACE INTO portfolio_state (id, cash_usdt, positions_json, saved_at)
        VALUES ('current', ?, ?, ?);
        """

        let statement = try cachedStatement(sql)
        sqlite3_bind_double(statement, 1, cashDouble)
        sqlite3_bind_text(statement, 2, (jsonString as NSString).utf8String, -1, SQLITE_TRANSIENT)
        sqlite3_bind_double(statement, 3, Date().timeIntervalSince1970)

        if sqlite3_step(statement) != SQLITE_DONE {
            let error = lastErrorMessage()
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
            throw SQLiteStoreError.execute(error)
        }
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
    }

    func loadPortfolioState() throws -> Portfolio? {
        try ensureOpen()

        struct PositionDTO: Codable {
            let symbol: String
            let quantity: Double
            let averagePrice: Double
            let highWaterMark: Double
            let entryATR: Double
        }

        let sql = "SELECT cash_usdt, positions_json FROM portfolio_state WHERE id = 'current';"
        let statement = try cachedStatement(sql)

        guard sqlite3_step(statement) == SQLITE_ROW else {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
            return nil
        }

        let cashUsdt = sqlite3_column_double(statement, 0)
        let jsonPtr = sqlite3_column_text(statement, 1)
        let jsonString = jsonPtr.map { String(cString: $0) } ?? "[]"
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)

        guard let jsonData = jsonString.data(using: .utf8) else { return nil }
        let decoder = JSONDecoder()
        let dtos = try decoder.decode([PositionDTO].self, from: jsonData)

        let positions = dtos.map { dto in
            var pos = Position(symbol: dto.symbol, quantity: dto.quantity, averagePrice: dto.averagePrice)
            pos.highWaterMark = dto.highWaterMark
            pos.entryATR = dto.entryATR
            return pos
        }

        return Portfolio(cashUSDT: Decimal(cashUsdt), positions: positions)
    }

    func deletePortfolioState() throws {
        try ensureOpen()
        try execute(sql: "DELETE FROM portfolio_state WHERE id = 'current';")
    }

    // MARK: - Data Rotation (256GB SSD optimization)

    func pruneOldData(olderThan interval: TimeInterval = 90 * 24 * 3600, referenceTime: Date = Date()) throws {
        try ensureOpen()
        let cutoff = referenceTime.addingTimeInterval(-interval).timeIntervalSince1970

        let tables = [
            "DELETE FROM candles WHERE open_time < ?;",
            "DELETE FROM social_metrics_hourly WHERE time < ?;",
            "DELETE FROM trades WHERE executed_at < ?;",
            "DELETE FROM orders WHERE created_at < ?;"
        ]

        try execute(sql: "BEGIN TRANSACTION;")
        do {
            for sql in tables {
                let statement = try cachedStatement(sql)
                sqlite3_bind_double(statement, 1, cutoff)
                if sqlite3_step(statement) != SQLITE_DONE {
                    let error = lastErrorMessage()
                    sqlite3_reset(statement)
                    sqlite3_clear_bindings(statement)
                    throw SQLiteStoreError.execute(error)
                }
                sqlite3_reset(statement)
                sqlite3_clear_bindings(statement)
            }
            try execute(sql: "COMMIT;")
        } catch {
            try? execute(sql: "ROLLBACK;")
            throw error
        }
    }

    // MARK: - Private Helpers

    private func ensureOpen() throws {
        if isOpen, db != nil {
            return
        }

        do {
            try ensureParentDirectory()
            try openDatabase()
            try performMigration()
            isOpen = true
        } catch {
            if db != nil {
                sqlite3_close(db)
                db = nil
            }
            isOpen = false
            throw error
        }
    }

    private func readSocialSnapshot(from statement: OpaquePointer, symbol: String) -> SocialSignalSnapshot {
        let sourcePtr = sqlite3_column_text(statement, 7)
        let sourceRaw = sourcePtr.map { String(cString: $0) } ?? "lunarcrush"
        return SocialSignalSnapshot(
            symbol: symbol,
            time: Date(timeIntervalSince1970: sqlite3_column_double(statement, 0)),
            sentiment: sqlite3_column_double(statement, 1),
            galaxyScore: sqlite3_column_double(statement, 2),
            altRank: sqlite3_column_double(statement, 3),
            socialDominance: sqlite3_column_double(statement, 4),
            interactions24h: sqlite3_column_double(statement, 5),
            generatedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 6)),
            source: SocialSource(rawValue: sourceRaw) ?? .lunarCrush
        )
    }

    private func cachedStatement(_ sql: String) throws -> OpaquePointer {
        if let cached = statementCache[sql] {
            return cached
        }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw SQLiteStoreError.prepare(lastErrorMessage())
        }
        statementCache[sql] = statement
        return statement
    }

    private func performMigration() throws {
        let statements = [
            "PRAGMA journal_mode=WAL;",
            "PRAGMA synchronous=NORMAL;",
            """
            CREATE TABLE IF NOT EXISTS candles (
                symbol TEXT NOT NULL,
                timeframe TEXT NOT NULL,
                open_time REAL NOT NULL,
                close_time REAL NOT NULL,
                open REAL NOT NULL,
                high REAL NOT NULL,
                low REAL NOT NULL,
                close REAL NOT NULL,
                volume REAL NOT NULL,
                PRIMARY KEY(symbol, timeframe, open_time)
            );
            """,
            "CREATE INDEX IF NOT EXISTS idx_candles_symbol_timeframe_open_time ON candles(symbol, timeframe, open_time DESC);",
            """
            CREATE TABLE IF NOT EXISTS social_metrics_hourly (
                symbol TEXT NOT NULL,
                time REAL NOT NULL,
                sentiment REAL NOT NULL,
                galaxy_score REAL NOT NULL,
                alt_rank REAL NOT NULL,
                social_dominance REAL NOT NULL,
                interactions_24h REAL NOT NULL,
                generated_at REAL NOT NULL,
                source TEXT NOT NULL,
                PRIMARY KEY(symbol, time)
            );
            """,
            "CREATE INDEX IF NOT EXISTS idx_social_symbol_time ON social_metrics_hourly(symbol, time DESC);",
            """
            CREATE TABLE IF NOT EXISTS orders (
                id TEXT PRIMARY KEY,
                symbol TEXT NOT NULL,
                side TEXT NOT NULL,
                type TEXT NOT NULL,
                quantity REAL NOT NULL,
                price REAL NOT NULL,
                status TEXT NOT NULL,
                created_at REAL NOT NULL
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS trades (
                id TEXT PRIMARY KEY,
                symbol TEXT NOT NULL,
                side TEXT NOT NULL,
                quantity REAL NOT NULL,
                price REAL NOT NULL,
                fee REAL NOT NULL,
                executed_at REAL NOT NULL
            );
            """,
            "CREATE INDEX IF NOT EXISTS idx_trades_symbol_executed_at ON trades(symbol, executed_at DESC);",
            """
            CREATE TABLE IF NOT EXISTS portfolio_state (
                id TEXT PRIMARY KEY DEFAULT 'current',
                cash_usdt REAL NOT NULL,
                positions_json TEXT NOT NULL,
                saved_at REAL NOT NULL
            );
            """
        ]

        for statement in statements {
            try execute(sql: statement)
        }
    }

    private func ensureParentDirectory() throws {
        let parent = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    }

    private func openDatabase() throws {
        if sqlite3_open(databaseURL.path, &db) != SQLITE_OK {
            let detail = lastErrorMessage()
            if db != nil {
                sqlite3_close(db)
                db = nil
            }
            throw SQLiteStoreError.openDatabase(detail)
        }
    }

    private func execute(sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw SQLiteStoreError.execute(lastErrorMessage())
        }
    }

    private func lastErrorMessage() -> String {
        guard let db else { return "No database handle" }
        guard let cString = sqlite3_errmsg(db) else { return "Unknown SQLite error" }
        return String(cString: cString)
    }

    private static func defaultDatabaseURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return appSupport
            .appendingPathComponent("toth", isDirectory: true)
            .appendingPathComponent("toth.sqlite", isDirectory: false)
    }
}
