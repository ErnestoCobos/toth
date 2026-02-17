#!/usr/bin/env python3
"""Tiny HTTP server for Toth web dashboard.
Serves the HTML from the project dir and the live JSON from ~/.toth-state.json.
"""
import http.server
import os
import json

PROJECT_DIR = os.path.dirname(os.path.abspath(__file__))
STATE_FILE = os.path.expanduser("~/.toth-state.json")
PORT = 8420


class TothHandler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=PROJECT_DIR, **kwargs)

    def do_GET(self):
        if self.path == "/api/state":
            self.serve_state()
        else:
            super().do_GET()

    def serve_state(self):
        try:
            with open(STATE_FILE, "rb") as f:
                data = f.read()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Access-Control-Allow-Origin", "*")
            self.send_header("Cache-Control", "no-cache")
            self.end_headers()
            self.wfile.write(data)
        except FileNotFoundError:
            self.send_response(404)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(json.dumps({"error": "No state file yet. Launch the app."}).encode())

    def log_message(self, format, *args):
        pass  # silence logs


if __name__ == "__main__":
    print(f"Toth dashboard: http://localhost:{PORT}/toth-web-preview.html")
    http.server.HTTPServer(("127.0.0.1", PORT), TothHandler).serve_forever()
