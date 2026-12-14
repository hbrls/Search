"""Serve the Next.js static export, including arbitrary research IDs."""

import re

from starlette.types import ASGIApp, Receive, Scope, Send


class FrontendRewriteMiddleware:
    def __init__(self, app: ASGIApp):
        self.app = app

    async def __call__(self, scope: Scope, receive: Receive, send: Send):
        if scope["type"] == "http" and scope["method"] in {"GET", "HEAD"}:
            path = scope["path"]
            target = {
                "/": "/index.html",
                "/archive": "/archive.html",
                "/archive/": "/archive.html",
            }.get(path)
            if re.fullmatch(r"/research/[^/]+/?", path):
                is_navigation = (b"rsc", b"1") in scope["headers"]
                target = "/research/placeholder.txt" if is_navigation else "/research/placeholder.html"
            if target is not None:
                scope = {**scope, "path": target, "raw_path": target.encode("ascii")}
        await self.app(scope, receive, send)
