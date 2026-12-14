# Reusing a Swift Build session

The experimental `--persistent-build` flag keeps Swift Build alive between
edits. The helper is a standalone package so the CLI and generated apps keep
their Swift 6.3 compatibility.

## Try it in an app

Use macOS 15 or later and the Swift.org Swift 6.4.0 release toolchain.
From the `roost-cli` checkout, build the CLI and helper once, then start
the server in your app.

```sh
swift build --product roost
swift build --package-path Experiments/SwiftBuildSession --force-resolved-versions -c release
export PATH="$PWD/.build/debug:$PATH"
cd /path/to/your/app
roost server --persistent-build
```

`roost build --watch --persistent-build` does the same thing. The CLI finds
the helper in its checkout or beside the `roost` executable. Look for
`Persistent Swift Build session ready.` in the startup log.

The first launch builds the app and its dependencies in `.build/roost/session`.
Allow a few GB for this separate cache. It leaves the usual app binary and
build stamp available to migrations and tests. Starting a second server,
using `--verbose`, selecting another toolchain or missing the helper selects
the normal SwiftPM path.

Swift and ESW saves under `Sources/` trigger a build. The server also watches
local sources selected with `ROOST_FRAMEWORK_PATH`, `ROOST_ECOSYSTEM_PATH`
and `ROOST_ESW_PATH`. Each rebuild checks the saved plan against the app
and local package inputs. Adding or removing files requires another SwiftPM
build. A compiler error leaves the previous server running. If the helper
exits, the CLI retries through SwiftPM and keeps using SwiftPM until restart.

Restart the server after changing the toolchain, environment or package
configuration. Use the regular server for custom source layouts or build
plugins whose inputs are outside the tracked directories.

## Run the benchmark

Use macOS, the Swift.org Swift 6.4.0 release toolchain and Python 3.9 or newer.
From `roost-cli`, with `swift-roost` checked out beside it, run

```sh
python3 Experiments/SwiftBuildSession/benchmark.py
```

Use `--checkout /path/to/swift-roost` for another trusted checkout and
`--samples 6` for more repetitions. Choose an even number so every change is
reverted. The script archives the framework's committed `HEAD` into a temporary
directory, points its example at that copy and uses published companion packages.
It needs several GB of temporary space. It runs without a browser or database.

The first run also builds Swift Build from source in release mode. That took
about 3½ minutes here. The script reports warm-up separately and excludes
dependency resolution, initial builds and worker startup from the medians.

## What it measures

Both paths use Swift Build. The baseline runs `swift build --product RoostExample`
or `swift build --target Roost` on each iteration. For the other path, SwiftPM
prepares the same product or target once. The worker loads the saved workspace
and reuses the exact [build description ID](https://github.com/swiftlang/swift-build/blob/swift-6.4.0-RELEASE/Sources/SwiftBuild/SWBBuildRequest.swift#L309-L313)
in a single session. Planning again from the workspace alone triggered a
dependency rebuild during testing.

Each measured edit alternates between adding and removing a unique string.
The driver checks the executable or object file after every build, outside
the timed interval. It also checks a compiler error and its correction, an
invalid new file, its correction and removal, and a final ordinary SwiftPM build.
The time to scan the inputs is included in the session measurements.

### Local results

Medians in seconds from four warm runs per case on an Apple M3 Ultra with
Swift 6.4.0, `swift-roost` at `dfb3df7` and `roost-cli` at `1c3e016`.

| Build | SwiftPM per edit | Persistent session |
| --- | ---: | ---: |
| Example, unchanged | 3.575 | 0.059 |
| Example, Swift controller | 4.791 | 1.268 |
| Example, ESW layout | 4.789 | 1.253 |
| Framework, unchanged | 3.307 | 0.057 |
| Framework, Swift controller | 4.418 | 1.165 |

A separate end-to-end check compared `./dev` with `./dev --persistent-build`
using the local debug CLI, the sibling framework, a disposable PostgreSQL
database and headless Chrome. Each run alternated four edits to the login
page title with four edits to the layout's skip link. From saving the file
to reading the expected text in Chrome, the medians were 5.94 s → 2.35 s
for Swift and 5.89 s → 2.34 s for ESW. The standalone benchmark above only
reproduces the build timings.

## Limits

- The worker reads SwiftPM's internal `.build/manifest.pif`,
  `prior-build-descriptions.txt` and `build-request.json`. Their format and
  location can change. The toolchain check and dependency pins deliberately
  limit this experiment to the tested release.
- The driver discards the session when files appear or disappear under
  `Sources`, or when it detects changes to manifests, the lockfile, plugins
  or other resources. A new Swift file was silently skipped without this check.
  Only existing Swift and ESW content edits in the two fixtures were timed.
- The server reserves its build directory with a lock. Let regular SwiftPM
  commands use their default scratch path. Stop the server before deleting
  caches or running `swift package clean`.
