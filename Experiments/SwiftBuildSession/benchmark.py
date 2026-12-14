#!/usr/bin/env python3
"""Compare warm SwiftPM builds with a retained Swift Build session on disposable Roost sources."""
import argparse
import json
import os
from pathlib import Path
import select
import statistics
import subprocess
import tempfile
import time

HERE = Path(__file__).resolve().parent


def inputs(root):
    # Only content edits to existing app/library sources can use a retained plan.
    # SwiftPM must see structural changes, plugins, manifests and other resources.
    paths = [root / "Package.swift", root / "Package.resolved"]
    paths.extend((root / "Plugins").rglob("*"))
    paths.extend((root / "Sources").rglob("*"))
    snapshot = {}
    for path in paths:
        if path.is_file():
            source = path.is_relative_to(root / "Sources") and path.suffix in {".swift", ".esw"}
            snapshot[path] = None if source else path.stat().st_mtime_ns
    return snapshot


class Session:
    def __init__(self, worker, toolchain, root, command, env, errors):
        self.worker, self.toolchain = worker, toolchain
        self.root, self.command, self.env = root, command, env
        self.errors = errors
        self.process = None
        self.snapshot = None

    def close(self):
        if self.process is not None:
            process, self.process = self.process, None
            try:
                process.communicate(timeout=30)
            except subprocess.TimeoutExpired:
                process.kill()
                process.communicate()
                raise
            if process.returncode:
                raise RuntimeError(f"Swift Build exited with status {process.returncode}")

    def swiftpm(self, expect_success=True):
        self.close()
        result = subprocess.run(self.command, cwd=self.root, env=self.env, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, timeout=600)
        if (result.returncode == 0) != expect_success:
            raise RuntimeError(result.stdout[-3000:])
        return result.stdout

    def start(self):
        cache = self.root / ".build"
        data = cache / "out/Intermediates.noindex/XCBuildData"
        plan = (data / "prior-build-descriptions.txt").read_text().splitlines()[-1]
        request = data / f"{plan}.xcbuilddata/build-request.json"
        targets = json.loads(request.read_text())["configuredTargets"]
        if len(targets) != 1 or not targets[0]["guid"].endswith(self.command[-1]):
            raise RuntimeError(f"Unexpected SwiftPM plan in {request}")
        self.snapshot = inputs(self.root)
        self.process = subprocess.Popen(
            [self.worker, "--roost-build-session", self.toolchain, cache / "manifest.pif", request],
            cwd=self.root, env=self.env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=self.errors, text=True,
        )
        self.expect("ready")

    def expect(self, message):
        if not select.select([self.process.stdout], [], [], 600)[0]:
            raise TimeoutError(f"Swift Build did not reply with {message!r} in 600s")
        response = self.process.stdout.readline().strip()
        if response != message:
            self.errors.seek(0)
            raise RuntimeError(f"Expected {message}, got {response!r}. " + self.errors.read()[-3000:])

    def build(self, expect_success=True):
        if self.process is None or inputs(self.root) != self.snapshot:
            output = self.swiftpm(expect_success)
            if expect_success:
                self.start()
            return output
        self.process.stdin.write("build\n")
        self.process.stdin.flush()
        self.expect("ok" if expect_success else "failed")
        return None


def measure(session, edits, artifact, count):
    for mode in ("swiftpm", "session"):
        build = session.swiftpm if mode == "swiftpm" else session.build
        session.swiftpm()
        start = time.monotonic()
        if mode == "session":
            session.start()
        build()
        print(f"{mode} warm-up {time.monotonic() - start:.2f}s", flush=True)
        for label, path, original, marker in edits:
            samples = []
            text = path.read_text() if path else None
            if path and text.count(original) != 1:
                raise RuntimeError(f"Expected one occurrence of {original!r} in {path}")
            for index in range(count):
                changed = index % 2 == 0
                if path:
                    path.write_text(text.replace(original, marker) if changed else text)
                start = time.monotonic()
                build()
                samples.append(time.monotonic() - start)
                # A successful reply alone is insufficient. Verify the actual linked output.
                if path and (marker.encode() in artifact.read_bytes()) != changed:
                    raise RuntimeError(f"Stale {artifact.name} after editing {path.name}")
            print(f"{mode:8} {label:12} {statistics.median(samples):.3f}s median", flush=True)


def validate(session, path):
    text = path.read_text()
    invalid = '\nlet roostProbeFailure: Int = "expected-error"\n'
    path.write_text(text + invalid)
    session.build(False)
    path.write_text(text)
    session.build()
    new = path.with_name("RoostProbeAddition.swift")
    if new.exists():
        raise RuntimeError(f"{new} already exists")
    new.write_text(invalid)
    output = session.build(False)
    if not output or new.name not in output:
        raise RuntimeError("SwiftPM did not diagnose the new file")
    new.write_text("struct RoostProbeAddition {}\n")
    session.build()
    new.unlink()
    if session.build() is None:
        raise RuntimeError("A removed file did not invalidate the plan")
    session.build()
    session.swiftpm()
    print("Error, correction, file addition, removal and return to SwiftPM passed.", flush=True)


def run(repo, worker, toolchain, count):
    env = {k: v for k, v in os.environ.items() if not k.startswith("ROOST_")}
    app = repo / "examples/Roost"
    for root, command, artifact, changes in [
        (app, ["--product", "RoostExample"], "RoostExample", [
            ("controller", "RoostExample/Controllers/PageController.swift", "/auth/login", "/auth/login?roost-benchmark=swift"),
            ("template", "RoostExample/Views/layout.esw", "Skip to content", "Roost benchmark template marker"),
        ]),
        (repo, ["--target", "Roost"], "Roost.o", [
            ("framework", "Roost/Controllers/Controller.swift", "roost.action", "roost.benchmark.action"),
        ]),
    ]:
        print("Measuring", command[-1], flush=True)
        environment = dict(env, ROOST_FRAMEWORK_PATH=str(repo)) if root == app else env
        edits = [("no-op", None, None, None)]
        edits += [(label, root / "Sources" / path, original, marker) for label, path, original, marker in changes]
        with tempfile.TemporaryFile(mode="w+") as errors:
            session = Session(worker, toolchain, root, ["swift", "build", *command], environment, errors)
            try:
                measure(session, edits, root / ".build/debug" / artifact, count)
                validate(session, edits[1][1])
            finally:
                session.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--checkout", type=Path, default=HERE.parents[2] / "swift-roost")
    parser.add_argument("--samples", type=int, default=4)
    args = parser.parse_args()
    if args.samples < 2 or args.samples % 2:
        parser.error("--samples must be even and at least 2")
    info = json.loads(subprocess.check_output(["swift", "-print-target-info"]))
    tags = {f"swift-6.4.{patch}-RELEASE" for patch in range(4)}
    if info.get("swiftCompilerTag") not in tags or info["target"]["platform"] not in {"macosx", "linux"}:
        parser.error("Use a supported Swift 6.4 release on macOS or Linux")
    toolchain = Path(info["paths"]["runtimeResourcePath"]).parents[2]
    cli = HERE.parents[1]
    worker = cli / ".build/release/roost"
    subprocess.run(["swift", "build", "-c", "release", "--product", worker.name], cwd=cli, check=True)
    with tempfile.TemporaryDirectory(prefix="roost-benchmark-") as directory:
        repo = Path(directory).resolve() / "swift-roost"
        repo.mkdir()
        archive = repo.parent / "sources.tar"
        subprocess.run(["git", "archive", "-o", archive, "HEAD"], cwd=args.checkout, check=True)
        subprocess.run(["tar", "-xf", archive], cwd=repo, check=True)
        run(repo, worker, toolchain, args.samples)


if __name__ == "__main__":
    main()
