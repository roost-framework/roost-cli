#!/usr/bin/env python3
"""Exercise the generated app against an owned PostgreSQL database.

python3 scripts/check_generated_app.py --published-framework --release
Use --framework ../swift-roost --ecosystem .. to test the sibling checkouts.
Use --release to serve the optimized executable with ROOST_ENV=prod.
Use --published-framework alone or with --release to clear local dependency overrides.
Set ROOST_ESW_PATH to use only local ESW while checking released Spectro/Nexus.
Requires Swift 6.3+, PostgreSQL client tools on PATH, and a local Postgres server.
DB_HOST/DB_PORT/DB_USER/DB_PASSWORD configure the local test server. DB_NAME is
never reused: this script creates and drops a uniquely named database.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import getpass
import html
import http.cookiejar
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import socket
import subprocess
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid

ROOT = Path(__file__).resolve().parents[1]
# A reset token the server must leave out of its log.
UNKNOWN_RESET_TOKEN = "unknown-reset-token-" + uuid.uuid4().hex


def run(args, *, cwd=ROOT, env=None, log=None, succeeds=True):
    # Interleaved Swift Testing output can split a UTF-8 glyph in the combined log.
    result = subprocess.run([str(a) for a in args], cwd=cwd, env=env, encoding="utf-8", errors="replace",
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if log:
        Path(log).write_text(result.stdout)
    if (result.returncode == 0) != succeeds:
        raise RuntimeError(f"Command failed: {args}\n{result.stdout[-14000:]}")
    return result.stdout


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


class Browser:
    def __init__(self, base):
        self.base = base
        self.cookies = http.cookiejar.CookieJar()
        self.opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(self.cookies), NoRedirect())

    def request(self, path, *, method="GET", form=None, value=None, headers=None, status=200):
        headers = dict(headers or {})
        data = None
        if form is not None:
            data = urllib.parse.urlencode(form).encode()
            headers["Content-Type"] = "application/x-www-form-urlencoded"
            method = "POST" if method == "GET" else method
        if value is not None:
            data = json.dumps(value).encode()
            headers["Content-Type"] = "application/json"
        try:
            response = self.opener.open(urllib.request.Request(self.base + path, data=data, headers=headers, method=method), timeout=90)
        except urllib.error.HTTPError as error:
            response = error
        with response:
            body = response.read().decode()
            assert response.status == status, f"{method} {path}: expected {status}, got {response.status}\n{body[:3000]}"
            return body, response.headers

    def csrf(self, path):
        body, _ = self.request(path)
        match = re.search(r'name="_csrf_token" value="([^"]+)"', body)
        assert match, f"Missing CSRF field at {path}"
        return match[1]

    def register(self, email):
        token = self.csrf("/auth/register")
        self.request("/auth/register", form={"email": email, "password": "swift-roost-password", "_csrf_token": token}, status=303)


class LivePage:
    """Drives one live page as esw-live.js does: connect its stream, then post events."""

    def __init__(self, browser, path):
        self.browser = browser
        self.html, _ = browser.request(path)
        root = re.search(r'data-esw-live data-esw-id="[^"]+" data-esw-state="connecting" '
                         r'data-esw-stream="([^"]+)" data-esw-event="([^"]+)" data-esw-csrf="([^"]+)"', self.html)
        assert root, f"No live root at {path}\n{self.html[:3000]}"
        stream, self.event_url, self.csrf = (html.unescape(group) for group in root.groups())
        self.stream = browser.opener.open(urllib.request.Request(browser.base + stream), timeout=30)
        self.revision = self.update()["revision"]

    def update(self):
        for line in self.stream:
            if line.startswith(b"data:"):
                return json.loads(line[5:])
        raise AssertionError("Live stream closed before an update")

    def push(self, name, values, *, sender=None, status=200, unused=()):
        """Posts an event to this page, from another user's page and session when `sender` is given."""
        sender = sender or self
        event = {"id": str(uuid.uuid4()), "name": name, "values": {key: [value] for key, value in values.items()},
                 "baseRevision": self.revision, "unused": list(unused)}
        body, _ = sender.browser.request(self.event_url, method="POST", value=event, headers={"X-CSRF-Token": sender.csrf}, status=status)
        if status == 200:
            update = json.loads(body)
            self.revision = update["revision"]
            return json.dumps(update["render"])
        return body

    def close(self):
        self.stream.close()


def check_confirmation(page, record, title):
    """Cancel and the opener cannot submit the destructive form."""
    dialog_id = f"confirm-delete-{record}"
    opener = re.search(r'<button [^>]*command="show-modal"[^>]*>', page)
    assert opener and f'commandfor="{dialog_id}"' in opener[0] and 'type="button"' in opener[0]
    dialog = re.search(rf'<dialog id="{dialog_id}"[^>]*>(.*?)</dialog>', page, re.S)
    assert dialog and f'aria-labelledby="{dialog_id}-title"' in dialog[0]
    assert f'id="{dialog_id}-title"' in dialog[1] and title in dialog[1]
    assert f'command="close" commandfor="{dialog_id}"' in dialog[1].split("<form", 1)[0]
    assert 'name="_csrf_token"' in dialog[1] and 'name="_method" value="DELETE"' in dialog[1]
    assert '<button type="submit">' in dialog[1]


def check_live(alice, bob, path, prefix, field):
    """A scoped `roost gen live` index: validation, create, broadcast, ownership, and delete without reloads."""
    page = LivePage(alice, path)
    tab = LivePage(alice, path)
    assert "be blank" not in page.push("validate", {field: ""}, unused=[field])
    assert "be blank" in page.push("validate", {field: ""})
    # A successful preview never authorizes a different submission.
    assert "be blank" not in page.push("validate", {field: "Preview only"})
    assert "be blank" in page.push("save", {field: "   "}, unused=[field])
    assert "Live &lt;row&gt;" in page.push("save", {field: "Live <row>"})
    # The context broadcast the write, so the user's other tab updates without a reload.
    assert "Live &lt;row&gt;" in json.dumps(tab.update()["render"]), "The user's other live page didn't update"
    tab.close()
    reloaded, _ = alice.request(path)
    row_ids = re.findall(rf'id="{prefix}-([0-9A-Fa-f-]{{36}})"', reloaded)
    assert len(row_ids) == 1, "Only the valid submission should have created a row"
    row_id = row_ids[0]
    check_confirmation(reloaded, f"{prefix}-{row_id}", "Live &lt;row&gt;")
    theirs = LivePage(bob, path)
    assert row_id not in theirs.html, "Another user's live page listed the row"
    page.push("delete", {"id": row_id}, sender=theirs, status=403)
    page.push("delete", {"id": row_id})
    assert row_id not in alice.request(path)[0]
    page.close()
    theirs.close()


def check_http(base):
    alice, bob = Browser(base), Browser(base)
    alice.request("/css/app.css")
    alice.request("/todos", status=303)
    token = alice.csrf("/auth/register")
    invalid, _ = alice.request("/auth/register", form={"email": "invalid", "password": "short", "_csrf_token": token}, status=422)
    assert 'value="invalid"' in invalid and "valid email" in invalid
    assert invalid.count("<main") == 1 and invalid.count("</main>") == 1
    alice.register("alice@example.test")
    visitor = Browser(base)
    register_token = visitor.csrf("/auth/register")
    duplicate, _ = visitor.request("/auth/register",
        form={"email": "Alice@example.test", "password": "swift-roost-password", "_csrf_token": register_token}, status=422)
    assert "Email is already taken" in duplicate
    token = alice.csrf("/todos/new")
    alice.request("/api/todos", method="POST", value={"title": "Bypass", "done": False}, status=403)
    invalid, _ = alice.request("/todos", form={"title": "", "done": "true", "_csrf_token": token}, status=422)
    assert "role=\"alert\"" in invalid and "checked" in invalid and "be blank" in invalid
    invalid_json, _ = alice.request("/api/todos", method="POST", value={"title": "   ", "done": False},
                                    headers={"X-CSRF-Token": token, "Accept": "application/json"}, status=422)
    assert json.loads(invalid_json)["fieldErrors"]["title"] == ["can't be blank"], invalid_json
    _, headers = alice.request("/todos", form={"title": "Walk <Swift> & +", "approved": "false", "_csrf_token": token}, status=303)
    location = headers["Location"]
    todo_id = location.rsplit("/", 1)[1]
    shown, _ = alice.request(location)
    assert "Walk &lt;Swift&gt; &amp; +" in shown and "Todo created" in shown
    check_confirmation(shown, "todo-" + todo_id, "Walk &lt;Swift&gt; &amp; +")
    again, _ = alice.request(location)
    assert "Todo created" not in again, "Flash must be consumed once"
    rows = json.loads(alice.request("/api/todos")[0])
    assert len(rows) == 1 and rows[0]["done"] is False
    invalid_edit, _ = alice.request("/api/todos/" + todo_id, method="PUT", value={"title": "   ", "done": True},
                                    headers={"X-CSRF-Token": token, "Accept": "application/json"}, status=422)
    assert json.loads(invalid_edit)["fieldErrors"] == json.loads(invalid_json)["fieldErrors"]
    assert json.loads(alice.request("/api/todos/" + todo_id)[0]) == rows[0], "A rejected edit changed the row"
    changed = json.loads(alice.request("/api/todos/" + todo_id, method="PUT",
        value={"title": "Updated", "done": True}, headers={"X-CSRF-Token": token}, status=200)[0])
    assert changed["id"].lower() == todo_id.lower() and changed["done"] is True
    assert len(json.loads(alice.request("/api/todos")[0])) == 1, "Update inserted an extra row"
    token = alice.csrf(location + "/edit")
    edit, _ = alice.request(location + "/edit")
    control = re.search(r'<select[^>]* name="approved"[^>]*>(.*?)</select>', edit, re.S)
    assert control and re.search(r'<option value="false" +selected', control[1]), edit
    for value, expected in (("false", False), ("true", True), ("", None)):
        alice.request(location, form={"_method": "PUT", "title": "Edited", "approved": value, "_csrf_token": token}, status=303)
        saved = json.loads(alice.request("/api/todos/" + todo_id)[0])
        assert saved.get("approved") is expected, saved
    row = json.loads(alice.request("/api/todos/" + todo_id)[0])
    assert row["title"] == "Edited" and row["done"] is False
    # Second resource proves namespaced index/new/edit/show templates coexist.
    note_token = alice.csrf("/notes/new")
    _, note_headers = alice.request("/notes", form={"body": "Second resource", "oauth2Token": "client-token", "_csrf_token": note_token}, status=303)
    assert "client-token" in alice.request(note_headers["Location"])[0]
    # A bare @Resource controller with an irregular plural runs on the framework's conventions.
    category_token = alice.csrf("/categories/new")
    alice.request("/categories", form={"name": "", "_csrf_token": category_token}, status=422)
    _, category_headers = alice.request("/categories", form={"name": "Reading", "_csrf_token": category_token}, status=303)
    shown, _ = alice.request(category_headers["Location"])
    assert "Reading" in shown and "Category created" in shown
    assert "Reading" in alice.request("/categories")[0]
    bob.register("bob@example.test")
    check_live(alice, bob, "/tasks", "task", "title")
    bob_token = bob.csrf("/todos/new")
    assert json.loads(bob.request("/api/todos")[0]) == []
    bob.request(location, status=404)
    bob.request(location + "/edit", status=404)
    bob.request("/api/todos/" + todo_id, status=404)
    bob.request("/api/todos/" + todo_id, method="PUT", value={"title": "Stolen", "done": True}, headers={"X-CSRF-Token": bob_token}, status=404)
    bob.request("/api/todos/" + todo_id, method="DELETE", headers={"X-CSRF-Token": bob_token}, status=404)
    bob.request(location, form={"_method": "PUT", "title": "Stolen", "_csrf_token": bob_token}, status=404)
    bob.request(location, form={"_method": "DELETE", "_csrf_token": bob_token}, status=404)
    assert json.loads(alice.request("/api/todos/" + todo_id)[0])["title"] == "Edited"
    _, bob_headers = bob.request("/todos", form={"title": "Bob's Todo", "userId": row["user_id"], "user_id": row["user_id"], "_csrf_token": bob_token}, status=303)
    assert len(json.loads(bob.request("/api/todos")[0])) == 1
    assert len(json.loads(alice.request("/api/todos")[0])) == 1
    bob.request(bob_headers["Location"], form={"_method": "DELETE", "_csrf_token": bob_token}, status=303)
    assert json.loads(bob.request("/api/todos")[0]) == []
    alice.request("/auth/logout", form={"_method": "DELETE", "_csrf_token": token}, status=303)
    alice.request("/todos", status=303)
    # Revoked token must not authenticate again; a fresh login still works.
    token = alice.csrf("/auth/login")
    alice.request("/auth/login", form={"email": "alice@example.test", "password": "wrong", "_csrf_token": token}, status=422)
    alice.request("/auth/login", form={"email": "alice@example.test", "password": "swift-roost-password", "_csrf_token": token}, status=303)
    alice.request(location)
    # Password reset answers alike for an unknown address. The generated tests follow the mailed link.
    reset = Browser(base)
    token = reset.csrf("/auth/reset")
    _, known = reset.request("/auth/reset", form={"email": "alice@example.test", "_csrf_token": token}, status=303)
    _, unknown = reset.request("/auth/reset", form={"email": "nobody@example.test", "_csrf_token": token}, status=303)
    assert known["Location"] == unknown["Location"] == "/auth/login"
    _, rejected = reset.request("/auth/reset/password?token=" + UNKNOWN_RESET_TOKEN, status=303)
    assert rejected["Location"] == "/auth/reset"
    print("HTTP: auth, CSRF, flash, forms, JSON, updates, two-user isolation, second resource, live page and password reset passed.", flush=True)


def prepare(cli, workspace):
    app = workspace / "TodoWorkshop"
    run([cli, "new", "TodoWorkshop"], cwd=workspace, log=workspace / "generate.log")
    components = app / "Sources/TodoWorkshop/Views/Components/CoreComponents.swift"
    original = components.read_text()
    assert "enum Core" in original
    components.unlink()  # An existing ESW project predating the shared components.
    run([cli, "gen", "auth"], cwd=app)
    assert components.read_text() == original
    customized = original + "\n// local edit\n"
    components.write_text(customized)
    run([cli, "gen", "resource", "Todo", "title:string", "done:bool", "approved:bool:optional", "--both", "--scope", "user_id"], cwd=app)
    # Both processes edit App.swift and allocate migration versions in the same project.
    with ThreadPoolExecutor(max_workers=2) as pool:
        futures = [pool.submit(run, [cli, "gen", "resource", *fields], cwd=app) for fields in
                   (["Note", "body:text", "oauth2Token:string?"], ["Category", "name:string", "--bare"])]
        for future in futures:
            future.result()
    # The RoostMigrations plugin lists the migration files, so App.swift keeps `.discovered` and nothing else.
    registry = (app / "Sources/TodoWorkshop/App.swift").read_text()
    assert "var migrations: MigrationRegistry? { .discovered }" in registry and "CreateNotes()" not in registry
    migrations = [path.name for path in (app / "Sources/TodoWorkshop/Migrations").glob("*.swift")]
    assert any(name.endswith("_create_notes.swift") for name in migrations)
    assert any(name.endswith("_create_categories.swift") for name in migrations)
    versions = [name.split("_")[0] for name in migrations]
    assert len(versions) == len(set(versions))
    run([cli, "gen", "live", "Task", "title:string", "--scope", "user_id"], cwd=app)
    # A field of every type, a date, data and an array first, where the list and the live page show them.
    # Their templates must output each one through a value ESW renders, which the build checks.
    every_type = ["starts_at:date", "poster:data?", "tags:string[]", "title:string", "body:text?", "seats:int",
                  "price:double", "published:bool", "approved:bool?", "token:uuid", "meta:json", "ends_at:date?", "files:data[]",
                  "scores:double[]", "sessions:date[]", "category:reference?"]
    run([cli, "gen", "resource", "Event", *every_type], cwd=app)
    run([cli, "gen", "live", "Meetup", *every_type], cwd=app)
    for context in ("Notes", "Tasks", "Todos"):
        source = (app / f"Sources/TodoWorkshop/Contexts/{context}Context.swift").read_text()
        assert source.count(".save(Self.changeset(") == 2, source
    live = (app / "Sources/TodoWorkshop/Live/TasksLive.swift").read_text()
    assert "TasksContext.changeset(changes).requireValid()" in live, live
    assert components.read_text() == customized
    model = app / "Sources/TodoWorkshop/Models/Todo.swift"
    before = model.read_bytes()
    result = run([cli, "gen", "resource", "Todo", "title:string"], cwd=app, succeeds=False)
    assert "Refusing to overwrite" in result and model.read_bytes() == before
    (app / "Tests/TodoWorkshopTests/DatabaseWorkflowTests.swift").write_text((ROOT / "scripts/fixtures/DatabaseWorkflowTests.swift").read_text())
    return app


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--framework", type=Path, help="Use a local swift-roost checkout")
    parser.add_argument("--ecosystem", type=Path)
    parser.add_argument("--published-framework", action="store_true",
                        help="Use published Roost with all local dependency overrides removed")
    parser.add_argument("--work-dir", type=Path,
                        help="Keep the app and logs here; without it, a temporary workspace is removed after a passing run")
    parser.add_argument("--prepare-only", action="store_true")
    parser.add_argument("--release", action="store_true", help="Also build and exercise the optimized release executable")
    parser.add_argument("--reuse", action="store_true", help="Resume a previously prepared, owned fixture while debugging")
    options = parser.parse_args()
    if options.published_framework and (options.framework or options.ecosystem or options.reuse):
        parser.error("--published-framework requires a fresh fixture without --framework, --ecosystem or --reuse")
    if options.ecosystem:
        os.environ["ROOST_ECOSYSTEM_PATH"] = str(options.ecosystem.resolve())
    if options.published_framework:
        for key in ("ROOST_FRAMEWORK_PATH", "ROOST_ESW_PATH", "ROOST_ECOSYSTEM_PATH"):
            os.environ.pop(key, None)
    if options.framework:
        os.environ["ROOST_FRAMEWORK_PATH"] = str(options.framework.resolve())
    workspace = (options.work_dir or Path(tempfile.mkdtemp(prefix="roost-acceptance-"))).resolve()
    workspace.mkdir(parents=True, exist_ok=True)
    print(f"Acceptance workspace: {workspace}", flush=True)
    run(["swift", "build", "--product", "roost"], log=workspace / "cli-build.log")
    binary_dir = Path(run(["swift", "build", "--show-bin-path"]).strip().splitlines()[-1])
    cli = binary_dir / "roost"
    app = workspace / "TodoWorkshop" if options.reuse else prepare(cli, workspace)
    if options.prepare_only:
        return
    build = run(["swift", "build"], cwd=app, log=workspace / "app-build.log")
    assert not any("#fileID" in line and "warning:" in line for line in build.splitlines()), \
        "Repeated template names caused Swift #fileID warnings. See app-build.log."
    unrenderable = [line for line in build.splitlines() if "must conform to ESWRenderable" in line]
    assert not unrenderable, "A generated template outputs a value ESW doesn't render:\n" + "\n".join(unrenderable)
    pins = {pin["identity"]: pin["state"] for pin in json.loads((app / "Package.resolved").read_text())["pins"]}
    if options.published_framework:
        for package in ("swift-roost", "spectro", "nexus", "esw"):
            state = pins[package]
            assert "version" in state, f"Expected a released {package}, resolved {state}"
            print(f"Published {package} {state['version']} resolved at {state['revision']}.", flush=True)
    print("Generated SwiftPM app compiled.", flush=True)
    env = dict(os.environ)
    # A connection URL takes precedence over the local scratch database's name and host.
    env.pop("DATABASE_URL", None)
    env.pop("ROOST_TEST_DATABASE_URL", None)
    env.update(DB_HOST=env.get("DB_HOST", "localhost"), DB_PORT=env.get("DB_PORT", "5432"),
               DB_USER=env.get("DB_USER", getpass.getuser()), DB_PASSWORD=env.get("DB_PASSWORD", ""),
               DB_NAME="roost_acceptance_" + uuid.uuid4().hex[:16])
    env["ROOST_TEST_DB_NAME"] = env["DB_NAME"]
    pg_env = dict(env, PGHOST=env["DB_HOST"], PGPORT=env["DB_PORT"], PGUSER=env["DB_USER"], PGPASSWORD=env["DB_PASSWORD"])
    assert env["DB_HOST"] in ("localhost", "127.0.0.1", "::1"), "Acceptance databases must be local"
    server = None
    try:
        run([cli, "db", "setup"], cwd=app, env=env, log=workspace / "db-setup.log")
        run([cli, "migrate", "status"], cwd=app, env=env, log=workspace / "migration-status.log")
        routes = run([cli, "routes"], cwd=app, env=env, log=workspace / "routes.log")
        assert re.search(r"^GET +/todos/:id/edit$", routes, re.M), routes
        run(["swift", "test"], cwd=app, env=env, log=workspace / "app-tests.log")
        print("Generated tests and transaction rollback passed.", flush=True)
        configuration = "release" if options.release else "debug"
        if options.release:
            run(["swift", "build", "-c", "release", "--product", "TodoWorkshop"], cwd=app, env=env, log=workspace / "release-build.log")
        executable = Path(run(["swift", "build", "-c", configuration, "--show-bin-path"], cwd=app).strip().splitlines()[-1]) / "TodoWorkshop"
        runtime = app
        if options.release:
            # Exercise the same payload and working directory as the Dockerfile.
            # This catches accidental dependence on sources or the build tree.
            runtime = Path(tempfile.mkdtemp(prefix="release-", dir=workspace))
            shutil.copy2(executable, runtime / "app")
            shutil.copytree(app / "Public", runtime / "Public", dirs_exist_ok=True)
            # A new app's migrations are Swift, compiled into the binary; an app without a registry reads SQL files.
            if (app / "Sources/Migrations").exists():
                shutil.copytree(app / "Sources/Migrations", runtime / "Sources/Migrations", dirs_exist_ok=True)
            executable = runtime / "app"
            env["ROOST_ENV"] = "prod"
        with socket.socket() as probe:
            probe.bind(("127.0.0.1", 0))
            port = probe.getsockname()[1]
        # Links in emails need the public address in production, and session cookies their key.
        env.update(ROOST_HOST="127.0.0.1", ROOST_PORT=str(port), ROOST_URL=f"http://127.0.0.1:{port}",
                   ROOST_SECRET_KEY_BASE=secrets.token_urlsafe(48))
        with (workspace / "server.log").open("w") as output:
            server = subprocess.Popen([str(executable)], cwd=runtime, env=env, stdout=output, stderr=subprocess.STDOUT)
            for _ in range(100):
                try:
                    urllib.request.urlopen(f"http://127.0.0.1:{port}/", timeout=1).close()
                    break
                except (OSError, urllib.error.URLError):
                    if server.poll() is not None:
                        raise RuntimeError((workspace / "server.log").read_text())
                    time.sleep(0.1)
            check_http(f"http://127.0.0.1:{port}")
        log = (workspace / "server.log").read_text()
        assert "GET /auth/reset/password" in log and UNKNOWN_RESET_TOKEN not in log, "The request log holds a reset token"
        run([executable, "migrate", "down", "--step", "2"], cwd=runtime, env=env, log=workspace / "rollback.log")
        status = run([executable, "migrate", "status"], cwd=runtime, env=env, log=workspace / "rollback-status.log")
        # Roost 2.6 prints "  Pending  <id>  <name>"; with Spectro 4 the line is "<id>  pending".
        assert len(re.findall(r"^ *Pending |^\S+ +pending *$", status, re.M)) == 2, status
        run([executable, "migrate", "up"], cwd=runtime, env=env, log=workspace / "remigrate.log")
        print("Compiled app migration rollback and reapply passed.", flush=True)
    finally:
        if server is not None:
            server.terminate()
            try:
                server.wait(timeout=10)
            except subprocess.TimeoutExpired:
                server.kill()
                server.wait()
        run(["dropdb", "--force", "--if-exists", env["DB_NAME"]], env=pg_env)
    if options.work_dir:
        print("Acceptance passed; owned database removed. Logs remain in the workspace.", flush=True)
    else:
        # A built app takes several gigabytes; a failed run keeps its workspace for the logs.
        shutil.rmtree(workspace)
        print("Acceptance passed; owned database and temporary workspace removed.", flush=True)


if __name__ == "__main__":
    main()
