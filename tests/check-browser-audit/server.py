#!/usr/bin/env python3
"""Lokaler Fixture-Server mit durchgesetzter Nonce-CSP."""

from functools import partial
from http.server import HTTPServer, SimpleHTTPRequestHandler
import sys


class Handler(SimpleHTTPRequestHandler):
    def end_headers(self):
        self.send_header("Content-Security-Policy", "script-src 'self' 'nonce-Zml4dHVyZQ=='")
        super().end_headers()


if __name__ == "__main__":
    port, directory = sys.argv[1:]
    handler = partial(Handler, directory=directory)
    with HTTPServer(("127.0.0.1", int(port)), handler) as server:
        server.serve_forever()
