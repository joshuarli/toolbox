import json
import threading
import time
from collections.abc import Iterator
from http.server import BaseHTTPRequestHandler, HTTPServer
from typing import ClassVar
from unittest.mock import MagicMock, patch

import pytest

from tool.music.http import HttpStatusError, RateLimiter, Session


class TestRateLimiter:
    def test_acquire_no_wait(self):
        rl = RateLimiter(rate=100.0)
        rl.acquire()

    def test_acquire_blocks(self, monkeypatch):
        rl = RateLimiter(rate=1.0)
        rl.acquire()
        sleeps = []
        monkeypatch.setattr(time, "sleep", sleeps.append)
        rl.acquire()
        assert len(sleeps) > 0

    def test_rate_limiter_refills(self):
        # High rate refills tokens almost instantly — two rapid acquires
        # should not need to sleep.
        rl = RateLimiter(rate=1e6)
        rl.acquire()
        # Second acquire with a very high rate should refill immediately
        sleeps = []
        with patch("tool.music.http.time.sleep", side_effect=sleeps.append):
            rl.acquire()
        assert len(sleeps) == 0


class _Handler(BaseHTTPRequestHandler):
    seen: ClassVar[list[dict]] = []
    statuses: ClassVar[list[int]] = []

    def _respond(self):
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length)
        self.seen.append({"method": self.command, "path": self.path, "headers": dict(self.headers), "body": body})
        status = self.statuses.pop(0) if self.statuses else 200
        payload = json.dumps({"path": self.path}).encode()
        self.send_response(status)
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    do_GET = do_POST = _respond  # noqa: N815

    def log_message(self, *args):
        pass


@pytest.fixture
def server() -> Iterator[str]:
    _Handler.seen = []
    _Handler.statuses = []
    httpd = HTTPServer(("127.0.0.1", 0), _Handler)
    thread = threading.Thread(target=httpd.serve_forever, daemon=True)
    thread.start()
    yield f"http://127.0.0.1:{httpd.server_port}"
    httpd.shutdown()
    httpd.server_close()


class TestSessionInit:
    def test_custom_user_agent(self):
        assert Session(user_agent="test/1.0").headers["User-Agent"] == "test/1.0"

    def test_rate_limiter_optional(self):
        assert Session(user_agent="test/1.0").rate_limiter is None

    def test_with_rate_limiter(self):
        rl = RateLimiter()
        assert Session(user_agent="test/1.0", rate_limiter=rl).rate_limiter is rl


class TestSessionRequests:
    def test_get_sends_user_agent_and_params(self, server):
        s = Session(user_agent="test/1.0")
        data = s.get(f"{server}/x", params={"q": "hello", "page": 1}, headers={"X-Custom": "val"})
        [seen] = _Handler.seen
        assert json.loads(data) == {"path": "/x?q=hello&page=1"}
        assert seen["headers"]["User-Agent"] == "test/1.0"
        assert seen["headers"]["X-Custom"] == "val"

    def test_get_rate_limits(self, server):
        rl = MagicMock()
        Session(user_agent="test/1.0", rate_limiter=rl).get(server)
        rl.acquire.assert_called_once()

    def test_get_json_and_text(self, server):
        s = Session(user_agent="test/1.0")
        assert s.get_json(f"{server}/a") == {"path": "/a"}
        assert s.get_text(f"{server}/b") == '{"path": "/b"}'

    def test_error_status_returns_body(self, server):
        _Handler.statuses = [404]
        status, data = Session(user_agent="test/1.0").request("GET", f"{server}/missing")
        assert status == 404
        assert json.loads(data) == {"path": "/missing"}

    def test_retries_retryable_statuses_then_returns_the_last(self, server, monkeypatch):
        monkeypatch.setattr(time, "sleep", lambda _seconds: None)
        _Handler.statuses = [503, 503, 200]
        status, _data = Session(user_agent="test/1.0").request("GET", server, retries=2)
        assert status == 200
        assert len(_Handler.seen) == 3
        _Handler.statuses = [503, 503]
        status, _data = Session(user_agent="test/1.0").request("GET", server, retries=1)
        assert status == 503

    def test_max_bytes_reads_one_byte_past_the_limit(self, server):
        _status, data = Session(user_agent="test/1.0").request("GET", server, max_bytes=5)
        assert len(data) == 6

    def test_connection_failure_raises_after_retries(self, monkeypatch):
        monkeypatch.setattr(time, "sleep", lambda _seconds: None)
        with patch.object(Session, "_wait") as wait, pytest.raises(OSError, match=r"Errno|refused"):
            Session(user_agent="test/1.0").request("GET", "http://127.0.0.1:1/", retries=1)
        assert wait.call_count == 2


class TestStatusErrors:
    def test_get_json_raises_status_error_with_body(self, server):
        _Handler.statuses = [503]
        session = Session(user_agent="test/1.0")
        with pytest.raises(HttpStatusError) as excinfo:
            session.get_json(f"{server}/down")
        assert excinfo.value.status == 503
        assert excinfo.value.body == b'{"path": "/down"}'

    def test_get_text_raises_status_error(self, server):
        _Handler.statuses = [404]
        with pytest.raises(HttpStatusError):
            Session(user_agent="test/1.0").get_text(f"{server}/missing")

    def test_low_level_request_still_returns_error_statuses(self, server):
        _Handler.statuses = [404]
        status, data = Session(user_agent="test/1.0").request("GET", f"{server}/missing")
        assert status == 404
        assert json.loads(data) == {"path": "/missing"}
