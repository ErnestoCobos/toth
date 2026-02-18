import Foundation
import Network

/// Lightweight HTTP server that streams AppState as Server-Sent Events (SSE).
/// Listens on localhost:8420. Serves:
///   GET /events  → SSE stream (text/event-stream)
///   GET /state   → JSON snapshot (application/json)
///   GET /        → Embedded HTML dashboard
///
/// Pure Foundation + Network.framework — no third-party dependencies.
final class EmbeddedSSEServer {
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var sseConnections: Set<ObjectIdentifier> = []
    private let queue = DispatchQueue(label: "toth.sse-server", qos: .utility)
    private(set) var isRunning = false
    let port: UInt16

    init(port: UInt16 = 8420) {
        self.port = port
    }

    deinit {
        stop()
    }

    // MARK: - Lifecycle

    func start() {
        guard !isRunning else { return }

        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
        } catch {
            AppLogger.error("SSE server: Failed to create listener: \(error)")
            return
        }

        listener?.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.isRunning = true
                AppLogger.info("SSE server: Listening on http://localhost:\(self?.port ?? 0)")
            case .failed(let error):
                AppLogger.error("SSE server: Listener failed: \(error)")
                self?.isRunning = false
            case .cancelled:
                self?.isRunning = false
            default:
                break
            }
        }

        listener?.newConnectionHandler = { [weak self] connection in
            self?.handleNewConnection(connection)
        }

        listener?.start(queue: queue)
    }

    func stop() {
        listener?.cancel()
        listener = nil
        for (_, conn) in connections {
            conn.cancel()
        }
        connections.removeAll()
        sseConnections.removeAll()
        isRunning = false
    }

    // MARK: - Broadcast SSE Event

    /// Send a JSON snapshot to all connected SSE clients.
    func broadcast(jsonData: Data) {
        guard !sseConnections.isEmpty else { return }
        // Format as SSE: "data: <json>\n\n"
        // JSON must be single-line for SSE
        let compactJSON: Data
        if let obj = try? JSONSerialization.jsonObject(with: jsonData),
           let compact = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) {
            compactJSON = compact
        } else {
            compactJSON = jsonData
        }

        var message = Data("data: ".utf8)
        message.append(compactJSON)
        message.append(Data("\n\n".utf8))

        for connId in sseConnections {
            guard let conn = connections[connId] else {
                sseConnections.remove(connId)
                continue
            }
            conn.send(content: message, completion: .contentProcessed { [weak self] error in
                if error != nil {
                    self?.queue.async {
                        self?.removeConnection(connId)
                    }
                }
            })
        }
    }

    // MARK: - Connection Handling

    private func handleNewConnection(_ connection: NWConnection) {
        let connId = ObjectIdentifier(connection)
        connections[connId] = connection

        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.queue.async {
                    self?.removeConnection(connId)
                }
            default:
                break
            }
        }

        connection.start(queue: queue)
        receiveHTTPRequest(connection: connection, connId: connId)
    }

    private func removeConnection(_ connId: ObjectIdentifier) {
        sseConnections.remove(connId)
        connections[connId]?.cancel()
        connections.removeValue(forKey: connId)
    }

    private func receiveHTTPRequest(connection: NWConnection, connId: ObjectIdentifier) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
            guard let self, let data, error == nil else {
                self?.queue.async { self?.removeConnection(connId) }
                return
            }

            let request = String(data: data, encoding: .utf8) ?? ""
            self.routeRequest(request, connection: connection, connId: connId)

            if isComplete {
                self.queue.async { self.removeConnection(connId) }
            }
        }
    }

    private func routeRequest(_ request: String, connection: NWConnection, connId: ObjectIdentifier) {
        let firstLine = request.split(separator: "\r\n").first.map(String.init) ?? ""
        let parts = firstLine.split(separator: " ")
        let path = parts.count >= 2 ? String(parts[1]) : "/"

        switch path {
        case "/events":
            handleSSE(connection: connection, connId: connId)
        case "/state":
            handleStateJSON(connection: connection, connId: connId)
        case "/", "/index.html":
            handleDashboardHTML(connection: connection, connId: connId)
        default:
            sendResponse(connection: connection, connId: connId, status: "404 Not Found",
                         contentType: "text/plain", body: Data("Not Found".utf8))
        }
    }

    // MARK: - Route Handlers

    private func handleSSE(connection: NWConnection, connId: ObjectIdentifier) {
        let header = """
        HTTP/1.1 200 OK\r
        Content-Type: text/event-stream\r
        Cache-Control: no-cache\r
        Connection: keep-alive\r
        Access-Control-Allow-Origin: *\r
        \r

        """
        connection.send(content: Data(header.utf8), completion: .contentProcessed { [weak self] error in
            guard error == nil else {
                self?.queue.async { self?.removeConnection(connId) }
                return
            }
            self?.sseConnections.insert(connId)
        })
    }

    private func handleStateJSON(connection: NWConnection, connId: ObjectIdentifier) {
        // Read latest state from file (non-blocking, file is tiny)
        let url = StateExporter.outputURL
        let body: Data
        if FileManager.default.fileExists(atPath: url.path),
           let data = try? Data(contentsOf: url) {
            body = data
        } else {
            body = Data("{\"error\":\"No state available yet\"}".utf8)
        }
        sendResponse(connection: connection, connId: connId, status: "200 OK",
                     contentType: "application/json", body: body,
                     extraHeaders: "Access-Control-Allow-Origin: *\r\n")
    }

    private func handleDashboardHTML(connection: NWConnection, connId: ObjectIdentifier) {
        let body = Data(EmbeddedSSEServer.dashboardHTML.utf8)
        sendResponse(connection: connection, connId: connId, status: "200 OK",
                     contentType: "text/html; charset=utf-8", body: body)
    }

    private func sendResponse(connection: NWConnection, connId: ObjectIdentifier,
                               status: String, contentType: String, body: Data,
                               extraHeaders: String = "") {
        let header = """
        HTTP/1.1 \(status)\r
        Content-Type: \(contentType)\r
        Content-Length: \(body.count)\r
        Connection: close\r
        \(extraHeaders)\r

        """
        var response = Data(header.utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { [weak self] _ in
            self?.queue.async { self?.removeConnection(connId) }
        })
    }

    // MARK: - Embedded HTML Dashboard

    static let dashboardHTML: String = """
    <!DOCTYPE html>
    <html lang="en">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>Toth Trading Terminal</title>
    <style>
    :root {
        --bg: #0d1117; --card: #161b22; --border: #30363d;
        --text: #e6edf3; --dim: #8b949e; --accent: #3399ff;
        --green: #2ea043; --red: #f85149; --amber: #d29922;
    }
    * { margin: 0; padding: 0; box-sizing: border-box; }
    body { font-family: -apple-system, BlinkMacSystemFont, 'SF Pro', system-ui, sans-serif;
           background: var(--bg); color: var(--text); padding: 20px; }
    .header { display: flex; justify-content: space-between; align-items: center; margin-bottom: 20px; }
    .header h1 { font-size: 24px; font-weight: 800; letter-spacing: -0.5px; }
    .header h1 span { color: var(--accent); }
    .status { display: flex; align-items: center; gap: 8px; font-size: 13px; color: var(--dim); }
    .dot { width: 8px; height: 8px; border-radius: 50%; }
    .dot.on { background: var(--green); box-shadow: 0 0 6px var(--green); }
    .dot.off { background: var(--dim); }
    .kpi-strip { display: grid; grid-template-columns: repeat(auto-fit, minmax(120px, 1fr)); gap: 10px; margin-bottom: 20px; }
    .kpi { background: var(--card); border: 1px solid var(--border); border-radius: 10px;
           padding: 14px 12px; text-align: center; }
    .kpi .value { font-size: 20px; font-weight: 700; font-variant-numeric: tabular-nums; }
    .kpi .label { font-size: 10px; text-transform: uppercase; letter-spacing: 0.6px; color: var(--dim); margin-top: 4px; }
    .grid { display: grid; grid-template-columns: 1fr 1fr; gap: 16px; margin-bottom: 20px; }
    @media (max-width: 800px) { .grid { grid-template-columns: 1fr; } }
    .card { background: var(--card); border: 1px solid var(--border); border-radius: 12px; padding: 16px; }
    .card h3 { font-size: 13px; font-weight: 600; color: var(--dim); margin-bottom: 12px;
               text-transform: uppercase; letter-spacing: 0.5px; }
    .row { display: flex; justify-content: space-between; padding: 6px 0; border-bottom: 1px solid var(--border); }
    .row:last-child { border-bottom: none; }
    .row .lbl { color: var(--dim); font-size: 13px; }
    .row .val { font-weight: 600; font-size: 13px; font-variant-numeric: tabular-nums; }
    .halt-banner { background: linear-gradient(135deg, #d1242f, #cf222e); color: white;
                   padding: 14px 18px; border-radius: 12px; margin-bottom: 16px;
                   display: none; font-weight: 600; font-size: 14px; }
    .halt-banner.visible { display: flex; align-items: center; gap: 10px; }
    table { width: 100%; border-collapse: collapse; font-size: 12px; }
    th { text-align: left; padding: 8px 6px; color: var(--dim); font-weight: 600;
         border-bottom: 1px solid var(--border); text-transform: uppercase; font-size: 10px; letter-spacing: 0.5px; }
    td { padding: 7px 6px; border-bottom: 1px solid var(--border); font-variant-numeric: tabular-nums; }
    .badge { font-size: 9px; font-weight: 700; padding: 2px 6px; border-radius: 3px;
             text-transform: uppercase; display: inline-block; }
    .badge.buy { background: rgba(46,160,67,0.15); color: var(--green); }
    .badge.sell { background: rgba(248,81,73,0.15); color: var(--red); }
    .badge.hold { background: rgba(210,153,34,0.15); color: var(--amber); }
    .badge.executed { background: rgba(46,160,67,0.15); color: var(--green); }
    .badge.skipped { background: rgba(210,153,34,0.15); color: var(--amber); }
    .badge.rejected { background: rgba(248,81,73,0.15); color: var(--red); }
    .positive { color: var(--green); }
    .negative { color: var(--red); }
    .footer { text-align: center; color: var(--dim); font-size: 11px; margin-top: 24px; }
    </style>
    </head>
    <body>
    <div class="header">
        <h1><span>TOTH</span> Trading Terminal</h1>
        <div class="status">
            <div class="dot" id="sse-dot"></div>
            <span id="sse-status">Connecting...</span>
            <span id="last-update" style="margin-left: 12px;"></span>
        </div>
    </div>
    <div class="halt-banner" id="halt-banner">TRADING HALTED: <span id="halt-reason"></span></div>
    <div class="kpi-strip" id="kpi-strip"></div>
    <div class="grid">
        <div class="card" id="portfolio-card"><h3>Portfolio</h3><div id="portfolio-rows"></div></div>
        <div class="card" id="engine-card"><h3>Engine Status</h3><div id="engine-rows"></div></div>
    </div>
    <div class="card" style="margin-bottom:20px" id="positions-card"><h3>Positions</h3><div id="positions-table"></div></div>
    <div class="card" style="margin-bottom:20px" id="decisions-card"><h3>Recent Decisions</h3><div id="decisions-table"></div></div>
    <div class="footer">Toth SSE Dashboard &mdash; Auto-refreshing via EventSource</div>

    <script>
    let evtSource = null;
    let pollTimer = null;
    const BASE = window.location.origin;

    function connectSSE() {
        try {
            evtSource = new EventSource(BASE + '/events');
            evtSource.onopen = () => {
                document.getElementById('sse-dot').className = 'dot on';
                document.getElementById('sse-status').textContent = 'Live (SSE)';
                if (pollTimer) { clearInterval(pollTimer); pollTimer = null; }
            };
            evtSource.onmessage = (e) => {
                try { render(JSON.parse(e.data)); } catch {}
            };
            evtSource.onerror = () => {
                evtSource.close();
                document.getElementById('sse-dot').className = 'dot off';
                document.getElementById('sse-status').textContent = 'Polling fallback';
                startPolling();
            };
        } catch {
            startPolling();
        }
    }

    function startPolling() {
        if (pollTimer) return;
        pollTimer = setInterval(async () => {
            try {
                const res = await fetch(BASE + '/state');
                const data = await res.json();
                render(data);
            } catch {}
        }, 2000);
        fetchOnce();
    }

    async function fetchOnce() {
        try {
            const res = await fetch(BASE + '/state');
            const data = await res.json();
            render(data);
        } catch {}
    }

    function render(s) {
        if (!s || s.error) return;
        document.getElementById('last-update').textContent = new Date(s.timestamp).toLocaleTimeString();

        // Halt banner
        const hb = document.getElementById('halt-banner');
        if (s.engine.isHalted) {
            hb.classList.add('visible');
            document.getElementById('halt-reason').textContent = s.engine.haltReason || 'Unknown';
        } else { hb.classList.remove('visible'); }

        // KPIs
        const eq = s.portfolio.equityUSDT;
        const kpis = [
            { label: 'Equity', value: '$' + eq.toFixed(2), cls: '' },
            { label: 'Return', value: (s.metrics.totalReturnPct >= 0 ? '+' : '') + s.metrics.totalReturnPct.toFixed(2) + '%',
              cls: s.metrics.totalReturnPct >= 0 ? 'positive' : 'negative' },
            { label: 'Sharpe', value: s.metrics.sharpeRatio.toFixed(2), cls: s.metrics.sharpeRatio >= 1 ? 'positive' : '' },
            { label: 'Max DD', value: s.metrics.maxDrawdownPct.toFixed(2) + '%', cls: 'negative' },
            { label: 'Positions', value: s.portfolio.positionCount, cls: '' },
            { label: 'Daily P&L', value: (s.engine.dailyPnLPct >= 0 ? '+' : '') + s.engine.dailyPnLPct.toFixed(2) + '%',
              cls: s.engine.dailyPnLPct >= 0 ? 'positive' : 'negative' },
            { label: 'Live DD', value: s.engine.currentDrawdownPct.toFixed(2) + '%',
              cls: s.engine.currentDrawdownPct > 5 ? 'negative' : '' },
        ];
        document.getElementById('kpi-strip').innerHTML = kpis.map(k =>
            `<div class="kpi"><div class="value ${k.cls}">${k.value}</div><div class="label">${k.label}</div></div>`
        ).join('');

        // Portfolio card
        document.getElementById('portfolio-rows').innerHTML = [
            row('Total Equity', '$' + eq.toFixed(2)),
            row('Cash', '$' + s.portfolio.cashUSDT.toFixed(2)),
            row('Positions', s.portfolio.positionCount),
            row('Cost (bps)', s.engine.expectedCostBps.toFixed(1)),
        ].join('');

        // Engine card
        const stateColor = s.engine.state === 'running' ? 'var(--green)' : 'var(--dim)';
        const wsColor = s.engine.webSocketConnected ? 'var(--green)' : 'var(--red)';
        document.getElementById('engine-rows').innerHTML = [
            row('State', `<span style="color:${stateColor}">${s.engine.state}</span>`),
            row('WebSocket', `<span style="color:${wsColor}">${s.engine.webSocketConnected ? 'Connected' : 'Disconnected'}</span>`),
            row('Mode', s.engine.isPaperTrading ? 'Paper' : '<span class="negative">Live</span>'),
            row('ML Mode', s.engine.mlMode),
            row('Social', s.engine.socialDataStatus),
            row('Last Reason', s.engine.lastCycleReason),
        ].join('');

        // Positions table
        if (s.positions.length > 0) {
            let html = '<table><tr><th>Symbol</th><th>Qty</th><th>Avg Price</th><th>Current</th><th>P&L</th><th>SL</th><th>TP</th></tr>';
            for (const p of s.positions) {
                const pnlCls = p.marketPnl >= 0 ? 'positive' : 'negative';
                html += `<tr><td><strong>${p.symbol}</strong></td><td>${p.quantity.toFixed(6)}</td>
                    <td>$${p.averagePrice.toFixed(2)}</td><td>$${p.currentPrice.toFixed(2)}</td>
                    <td class="${pnlCls}">$${p.marketPnl.toFixed(2)}</td>
                    <td>$${p.stopLossPrice.toFixed(2)}</td><td>$${p.takeProfitPrice.toFixed(2)}</td></tr>`;
            }
            html += '</table>';
            document.getElementById('positions-table').innerHTML = html;
        } else {
            document.getElementById('positions-table').innerHTML = '<div style="color:var(--dim);font-size:13px;padding:8px 0;">No open positions</div>';
        }

        // Decisions table
        if (s.decisions.length > 0) {
            let html = '<table><tr><th>Symbol</th><th>Signal</th><th>Action</th><th>Regime</th><th>Edge</th><th>Net Edge</th><th>Reason</th></tr>';
            for (const d of s.decisions) {
                html += `<tr><td><strong>${d.symbol}</strong></td>
                    <td><span class="badge ${d.signal}">${d.signal}</span></td>
                    <td><span class="badge ${d.action}">${d.action}</span></td>
                    <td>${d.regime}</td>
                    <td>${d.edgeBps.toFixed(1)}</td>
                    <td class="${d.netEdgeBps >= 0 ? 'positive' : 'negative'}">${d.netEdgeBps >= 0 ? '+' : ''}${d.netEdgeBps.toFixed(1)}</td>
                    <td style="max-width:200px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;">${d.reason}</td></tr>`;
            }
            html += '</table>';
            document.getElementById('decisions-table').innerHTML = html;
        } else {
            document.getElementById('decisions-table').innerHTML = '<div style="color:var(--dim);font-size:13px;padding:8px 0;">No decisions yet</div>';
        }
    }

    function row(label, value) {
        return `<div class="row"><span class="lbl">${label}</span><span class="val">${value}</span></div>`;
    }

    connectSSE();
    fetchOnce();
    </script>
    </body>
    </html>
    """
}
