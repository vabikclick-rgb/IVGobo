"""Local IVGobo API over one stdio MCP connection. Python 3.9+, no dependencies."""
import base64
import json
from pathlib import Path
import subprocess
import time
import uuid


_MEDIA_LIMIT = 512
_MEDIA_MAX_OFFSET = 2**31 - 1


class Error(RuntimeError):
    """Protocol or tool failure. A failed batch instead has state='failed'."""


def _check_media_page(page, offset, limit, *, allow_legacy):
    items = page.get("items") if isinstance(page, dict) else None
    if not isinstance(items, list) or len(items) > limit:
        raise Error("Invalid IVGobo media page")
    names = set()
    for item in items:
        if not isinstance(item, dict) or not all(
                isinstance(item.get(key), str) and item[key] for key in ("file", "kind")):
            raise Error("Expected a media filename and kind")
        if item["file"] in names:
            raise Error("Repeated filename in IVGobo media page")
        names.add(item["file"])
    # Only the original no-argument call accepts a pre-0.30 items-only reply.
    if allow_legacy and set(page) == {"items"}:
        return
    if type(page.get("has_more")) is not bool:
        raise Error("Missing or invalid has_more. Media paging requires IVGobo 0.30 or later.")
    if page["has_more"]:
        cursor = page.get("next_offset")
        if (len(items) != limit or type(cursor) is not int
                or cursor != offset + len(items) or cursor > _MEDIA_MAX_OFFSET):
            raise Error("Invalid IVGobo media continuation")
    elif "next_offset" in page:
        raise Error("Unexpected continuation on the final media page")


def step(step_id, name, *, depends_on=(), **arguments):
    """Create a batch step using ordinary MCP tool arguments."""
    if not name.startswith("ivgobo_"):
        name = "ivgobo_" + name
    item = dict(id=step_id, name=name, arguments=arguments)
    if depends_on:
        item["depends_on"] = [depends_on] if isinstance(depends_on, str) else list(depends_on)
    return item


def ref(step_id, field="file"):
    """Reference an earlier result in a top-level argument."""
    return {"$ref": f"{step_id}.{field}"}


def _engine():
    folder = Path(__file__).resolve().parent
    for candidate in ("Helpers/ivgobo", "bin/ivgobo"):
        path = folder.parent / candidate
        if path.is_file():
            return path
    manifest = folder.parent / "Cargo.toml"
    if manifest.is_file():
        version = next(line.split('"')[1] for line in manifest.read_text().splitlines()
                       if line.startswith("version = "))
        return folder.parent / ".build" / version / "IVGobo.app/Contents/Helpers/ivgobo"
    raise Error("Pass engine= with the path to IVGobo.app/Contents/Helpers/ivgobo")


class Client:
    """Use as a context manager. Calls on one client are sequential."""

    def __init__(self, project=None, *, engine=None):
        self.project = Path.cwd() if project is None else Path(project).expanduser().absolute()
        self.engine = Path(engine).expanduser().absolute() if engine else _engine()
        self.process = None
        self._job_ids = False
        self.last_job_id = None
        self.requests = self.sent = self.received = 0

    def __enter__(self):
        if self.process is not None:
            raise Error("Client is already open")
        self.process = subprocess.Popen([self.engine, "mcp", self.project],
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        try:
            version = "2025-11-25"
            reply = self._rpc("initialize", dict(protocolVersion=version, capabilities={},
                              clientInfo=dict(name="ivgobo-python", version="1")))
            if reply.get("protocolVersion") != version or reply["serverInfo"]["name"] != "ivgobo":
                raise Error("Incompatible IVGobo server")
            release = reply["serverInfo"].get("version", "").split("-")[0].split(".")
            self._job_ids = len(release) == 3 and all(n.isdigit() for n in release) and tuple(map(int, release)) >= (0,35,5)
            self._send(dict(jsonrpc="2.0", method="notifications/initialized"))
            return self
        except BaseException:
            self.close()
            raise

    def __exit__(self, *exc):
        self.close()

    def close(self):
        proc, self.process = self.process, None
        if proc is not None:
            try:
                proc.stdin.close()
            except BrokenPipeError:
                pass
            proc.stdout.close()
            try:
                proc.wait(timeout=20)
            except subprocess.TimeoutExpired:
                proc.terminate()
                proc.wait()

    def _send(self, message):
        if self.process is None:
            raise Error("Open the client with a with statement")
        data = json.dumps(message, ensure_ascii=False, allow_nan=False, separators=(",", ":")).encode()
        if len(data) > 4 * 1024 * 1024:
            raise Error("Request exceeds 4 MiB")
        self.process.stdin.write(data + b"\n")
        self.process.stdin.flush()
        self.sent += len(data) + 1

    def _rpc(self, method, params):
        self.requests += 1
        self._send(dict(jsonrpc="2.0", method=method, params=params, id=self.requests))
        line = self.process.stdout.readline()
        self.received += len(line)
        if not line:
            raise Error("IVGobo disconnected. Reconnect with the same project and check the run ID.")
        msg = json.loads(line)
        if msg.get("id") != self.requests or "error" in msg:
            raise Error(str(msg.get("error", "Invalid response ID")))
        return msg["result"]

    def call(self, name, **arguments):
        """Call any IVGobo tool. Images are returned as PNG bytes in 'png'."""
        if not name.startswith("ivgobo_"):
            name = "ivgobo_" + name
        reply = self._rpc("tools/call", dict(name=name, arguments=arguments))
        text = reply["content"][0]["text"]
        if reply.get("isError"):
            raise Error(text)
        result = json.loads(text)
        for block in reply["content"][1:]:
            if block["type"] == "image":
                result["png"] = base64.b64decode(block["data"], validate=True)
        return result

    def manage_project(self, operation="ensure", **options):
        """Ensure, list, inspect, create, open, save or close a document inside the workspace."""
        return self.call("project", operation=operation, **options)

    def activity(self, kind, state="running", *, activity_id=None, percent=None):
        """Optionally report external work to the viewer of an open project."""
        args = dict(kind=kind, state=state)
        if activity_id is not None:
            args["activity_id"] = activity_id
        if percent is not None:
            args["percent"] = percent
        return self.manage_project("activity", **args)

    def environment(self, *, guide=None):
        """Request live capabilities or only the bundled comparison with guide="iveditor"."""
        return self.call("environment", **({} if guide is None else {"guide": guide}))

    def text_paths(self, text, *, font=None, font_file=None, size=100, ligatures=True):
        """Shape one line using an installed PostScript name or a project TTF/OTF."""
        if font is not None and font_file is not None:
            raise ValueError("Choose font or font_file")
        face = {"fontFile": font_file} if font_file is not None else {"font": "Helvetica" if font is None else font}
        return self.call("text_paths", text=text, size=size, ligatures=ligatures, **face)

    def frame(self, file, frame, **crop):
        """Decode a zero-based movie frame, optionally cropped in native pixels."""
        return self.call("frame", file=file, frame=frame, **crop)["png"]

    def origin(self, file, frame=None):
        """Recover the original scene frame for a local output."""
        return self.call("origin", file=file, **({} if frame is None else {"frame": frame}))

    def media(self, file=None, **options):
        """Read one media page (offset, limit), a named revision or an audio window."""
        if file is not None:
            if "offset" in options or "limit" in options:
                raise ValueError("Use offset and limit only when listing media without file")
            return self.call("media", file=file, **options)
        offset = options.get("offset", 0)
        limit = options.get("limit", _MEDIA_LIMIT)
        if type(offset) is not int or not 0 <= offset <= _MEDIA_MAX_OFFSET:
            raise ValueError(f"offset must be an integer from 0 to {_MEDIA_MAX_OFFSET}")
        if type(limit) is not int or not 1 <= limit <= _MEDIA_LIMIT:
            raise ValueError(f"limit must be an integer from 1 to {_MEDIA_LIMIT}")
        page = self.call("media", **options)
        _check_media_page(page, offset, limit, allow_legacy=not options)
        return page

    def iter_media(self, *, offset=0, limit=_MEDIA_LIMIT):
        """Yield individual media entries lazily. Restart if the folder changes."""
        last_file = None
        while True:
            page = self.media(offset=offset, limit=limit)
            items = page["items"]
            if last_file is not None and (not items or any(item["file"] == last_file for item in items)):
                raise Error("Media listing changed. Restart from the first page.")
            if page["has_more"]:
                last_file = items[-1]["file"]
                offset = page["next_offset"]
            yield from items
            if not page["has_more"]:
                return

    def list_sources(self):
        return self.call("list")["files"]

    def models(self, **options):
        return self.call("models", **options)

    def read_page(self, file, offset=0, limit=32768, revision=None):
        pin = {} if revision is None else {"revision": revision}
        return self.call("read", file=file, offset=offset, limit=limit, **pin)

    def iter_source(self, file, limit=32768):
        offset, revision = 0, None
        while True:
            page = self.read_page(file, offset, limit, revision)
            yield page["html"]
            if not page["has_more"]:
                return
            offset, revision = page["next_offset"], page["revision"]

    def read(self, file, **options):
        return self.call("read", file=file, **options)["html"]

    def create(self, file, html):
        return self.call("create", file=file, html=html)

    def patch(self, file, to, before, after):
        return self.call("patch", file=file, to=to, before=before, after=after)

    def render(self, file, **options):
        self.last_job_id = options.setdefault("job", str(uuid.uuid4())) if self._job_ids else None
        reply = self.call("render", file=file, **options)
        self.last_job_id = reply.get("job", self.last_job_id)
        return reply

    def recent_jobs(self):
        return self.job("recent")["jobs"]

    def recent_runs(self):
        return self.call("run", operation="list")["runs"]

    def job(self, job, **options):
        return self.call("status", job=job, **options)

    def cancel_job(self, job):
        return self.call("cancel", job=job)

    def _submit(self, name, steps, run_id, options):
        self.last_run_id = uuid.uuid4().hex if run_id is None else run_id
        return self.call(name, steps=list(steps), run_id=self.last_run_id, **options)

    def preflight(self, steps, *, run_id=None, **options):
        return self._submit("execute", steps, run_id, dict(preflight=True, **options))

    def execute(self, steps, *, run_id=None, **options):
        return self._submit("execute", steps, run_id, options)

    def start(self, steps, *, run_id=None, **options):
        return self._submit("run", steps, run_id, dict(operation="start", **options))

    def status(self, run_id, *, details=False):
        return self.call("run", operation="status", run_id=run_id, details=details)

    def pause(self, run_id):
        return self.call("run", operation="pause", run_id=run_id)

    def resume(self, run_id):
        return self.call("run", operation="resume", run_id=run_id)

    def cancel(self, run_id):
        return self.call("run", operation="cancel", run_id=run_id)

    def result(self, run_id, step_id):
        return self.call("run", operation="result", run_id=run_id, step=step_id)

    def image(self, run_id, step_id, **crop):
        return self.call("run", operation="image", run_id=run_id, step=step_id, **crop)["png"]

    def wait(self, run_id, *, timeout=None, interval=0.25, progress=None, details=True):
        """Poll until stopped. Timing out does not cancel work."""
        if interval <= 0:
            raise ValueError("interval must be positive")
        deadline = None if timeout is None else time.monotonic() + timeout
        while True:
            state = self.status(run_id)
            if progress is not None:
                progress(state)
            if state["state"] not in ("running", "pausing", "cancelling"):
                return self.status(run_id, details=True) if details else state
            delay = interval if deadline is None else min(interval, deadline - time.monotonic())
            if delay <= 0:
                raise TimeoutError(run_id)
            time.sleep(delay)
