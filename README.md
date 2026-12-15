# roost

The command-line tool for the [Roost](https://github.com/roost-framework/swift-roost)
web framework. It creates apps, generates code, runs the development server, and
fronts the tools of Roost's companion libraries.

## Install

You need Swift 6.3 or later on macOS 15+ or Linux.
For persistent builds, install the CLI with Swift 6.4.0 through 6.4.3.
On Ubuntu, install `libsqlite3-dev` and `libncurses-dev` first.

```sh
brew install mint
mint install roost-framework/roost-cli@3.12.0
roost --version
```

Mint links `roost` into `~/.mint/bin`; add that directory to your `PATH`.

Without Mint, for example on Linux, build from a checkout and copy
`.build/release/roost` to a directory on your `PATH`:

```sh
git clone --branch 3.12.0 --depth 1 https://github.com/roost-framework/roost-cli.git
cd roost-cli
swift build -c release --product roost
```

## Use

```sh
roost new TodoApp
cd TodoApp
roost gen auth
roost gen resource Todo title:string done:bool --both --scope user_id
roost db setup
roost routes
roost server --port 8080
```

`roost db setup` creates the app's database, runs its migrations, and runs
`Seeds/dev.sql` when it exists, like `mix ecto.setup`. `roost db` also takes
`create`, `drop`, `seed`, and `reset` (drop, then setup); `ROOST_ENV=test roost
db setup` prepares the test database. `roost routes` lists every route, like
`mix phx.routes`. Both run the app's own executable, so they use exactly the
server's configuration; they need swift-roost 2.4.0 or later in the app.

On a terminal, `roost routes` draws a table with each route's method, its path
and, from swift-roost 3.5.0, the controller action or live page
that handles it (`MonitorController#show`, `MonitorsLive live`, `closure`). The
client, stream and event endpoints that a live page adds under `_live/` are
folded into the page; `--all` lists them. `roost routes monitors` keeps the
routes whose path or handler contains `monitors`, and `--method POST` the POST
routes. Through a pipe, or with `--format text`, it prints the app's own
`METHOD  PATH` lines unchanged, and `--format json` the app's JSON Lines.

Generators print each file they write, Rails-style (`  create  <path>`, and
`  update  Sources/<App>/App.swift` when they register routes or migrations),
then what to run next. `roost new`, `roost build` and `roost server` build the
app under the same progress step as `roost migrate` (`✔ Built Shop [10.4s]`),
and `roost db` draws its steps and the migrations `setup` runs. Off a terminal,
or with `NO_COLOR` set, output has no colours.
`roost migrate` runs the app's migrations the same way: `roost migrate` applies
the pending ones, `status` lists them, `down` (or `rollback`, as in Ecto) rolls
back the newest, `down --step 2` the two newest and `down --all` every one, and
`plan` prints their SQL without a database. roost checks the options before
building anything, and `roost migrate --help` or `roost migrate down --help`
describe them. On a terminal, with an app on swift-roost 3.0.0 or later,
`roost migrate` draws each migration as it runs and `status` as a table;
through a pipe, or with `--format text` or `--format json`, it prints the app's
own output.

Run `roost server` to watch for edits. On supported Swift 6.4 toolchains
the CLI keeps Swift Build running between saves. It builds the app once
in `.build/roost/session` so tests and other commands can use the regular
SwiftPM cache. Use `roost server --migrate` to apply pending migrations
with that same executable before serving. Migrations only run at startup.
`roost build --watch` supports the same options.

`roost migrate`, `roost db`, `roost routes` and servers using regular SwiftPM
builds reuse the last successful roost build when Package.swift,
Package.resolved and `Sources/` are unchanged. Local package checkouts
require another build. To force a regular build, run `roost build`, start
the server with `--verbose`, or pass `--build` to migrate, db or routes.

A new app writes its migrations in Swift, with Spectro's migration DSL. They
live in `Sources/<App>/Migrations/`, one per file named after its ID, as in
Rails. swift-roost's `RoostMigrations` plugin lists them, so App.swift only
declares `var migrations: MigrationRegistry? { .discovered }`, which
`App migrate` runs. `roost gen migration AddSlugToPosts` writes
`<epoch seconds>_add_slug_to_posts.swift` there, declaring
`struct AddSlugToPosts: Migration` with an empty `change`; the next build lists
it. Spectro refuses to plan an empty migration, so fill it in before running
`roost migrate`. In an app created by roost 3.10.0 or earlier, whose registry
lists migrations by hand, the generators add theirs at `// roost:migrations`. The
generators that create a table write its migration the same way, with
`CreateTable` and `CreateIndex`. `App migrate plan` prints the SQL of every
migration without connecting to a database. An app without a registry, such as
one created by roost 3.4.0 or earlier, keeps its SQL migrations in
`Sources/Migrations/`, and the generators keep writing SQL there.
`roost migrate convert` moves such an app to a registry: it moves the SQL
files, unchanged, to `Sources/<App>/Migrations/SQL/`, bundles them in
Package.swift, lists them in App.swift with
`SQLMigrations(bundle: .module, directory: "SQL")`, then builds the app and
checks that the registry lists the same migrations, putting everything back if
not. The IDs stay the same, so a database that applied them doesn't run them
again. `--dry-run` prints the changes without making them.

`roost server`, `roost migrate`, and `roost db` run the app's Postgres 18
in its own container, `roost-<app>-db`, with Apple's `container` when it is
installed and Docker otherwise. It listens on 127.0.0.1 at a port derived from
the app name, printed at startup. macOS blocks the ports Apple's `container`
publishes until you allow `container-runtime-linux` in System Settings >
Privacy & Security > Local Network. Run tests against it with
`DB_HOST=127.0.0.1 DB_PORT=<port> swift test`. Delete the container to start
over: `container rm -f roost-todoapp-db` or `docker rm -fv roost-todoapp-db`.
Set `DB_HOST` to use a Postgres you run yourself. `DATABASE_URL` does the same
for an app on swift-roost 3.1.0 or later, the first release that reads it. Set
`ROOST_CONTAINER_RUNTIME=docker` to pick the runtime. Apps created with
`--no-db` get no container. Without `--port` or `ROOST_PORT`, `roost server`
moves to the next free port when 8080 is taken.

`roost build` and `roost server` show a build's errors without SwiftPM's own
output: each error with its file, line and code excerpt, then the warnings in
your code and a count. `--verbose` shows everything `swift build` prints,
warnings from dependencies included. On a terminal, `roost server` colours the
app's log by level, and each request line by its status.

`roost gen resource` writes a model, a context, a migration, ESW views, and
controllers: `TodoController` for HTML and `TodoAPIController` for JSON. It
registers them in `App.swift` as `resources("/todos", TodoController.self)`.
Actions decode input with `conn.permit(TodosContext.permitted)`, so only the
fields the context declares in `permitted` can be set. `roost gen auth` writes `RegistrationController`, `SessionController`,
`ConfirmationController`, `ResetPasswordController` and `SettingsController`,
routed from `Routes/AuthRoutes.swift`. Registration mails a confirmation link,
the password reset a reset link, and a new email from `/auth/settings` a link
to the new address, all through `conn.mailer`, from the sender written in
`Notifiers/UserNotifier.swift`; in production, set `ROOST_URL` so the links
name the app's public address. The generated tests walk each emailed flow
against the test database.

`roost gen live Task title:string --scope user_id` writes the same HTML resource,
but its index is a live page, like `mix phx.gen.live`: the list, a create form
validated as you type, and delete, without page reloads. Show, new, and edit stay
ordinary pages, and the live forms post to `TaskController` when JavaScript is
unavailable. App.swift's `routes` serve the page, `Live/TasksLive.swift`, with
`live("/tasks", TasksLive())`, so the app runs it. `TasksContext` broadcasts
each write to the page's topic, so every open page of the list updates,
whether the write comes from a page, a controller or a job. The controller
is `@Resource(except: [.index])`: the page is the list. Generated live pages
need swift-roost 3.1.0 or later.

Fields are `name:type`, with the types `string`, `text`, `int`, `double`,
`bool`, `date`, `uuid`, `json`, `data`, and `reference`. Add `?` for a column
that can be NULL and `[]` for a Postgres array, and quote them in zsh:
`'latency_ms:int?'`. `latency_ms:int:optional` means the same and needs no
quotes. Add `:cascade` to a reference, as in `monitor:reference:cascade`, to
delete a record with the one it points to; without it, PostgreSQL refuses to
delete a record that others point to.

Run `roost gen` alone to choose a generator from a list you filter by typing,
or run `gen resource`, `live`, `html`, `json`, `schema` or `context` without a
model name. Each then asks for what it needs, and says at every stage where it
is, as in `roost gen live  Model › [Fields] › Options › Preview`:

- the model, then each field's name, its type from a list you filter by
  typing, whether it is required or a list, the model a reference points to,
  and what deleting that model's record does;
- the fields appear as a table after each one, and once you stop adding them
  you can add another, change one's type, or remove one;
- `gen resource` asks what the resource serves, it and `gen html` ask whether
  to write out the controller's actions, and, when the app has a `User` model,
  `gen resource`, `gen live` and `gen context` ask whether each record belongs
  to the signed-in user;
- before writing anything, the preview lists the files, the routes added to
  App.swift, the migration, in Swift or in SQL, and the one-line command that
  generates the same files. A generator that can't run, because a file
  already exists for instance, says so there.

`gen migration` asks for its name.

Spectro, Nexus, and ESW arrive through SwiftPM as the app's own dependencies;
there is nothing else to install. ESW compiles templates through its build
plugin during `swift build`.

A mistyped command gets the closest one: `roost migrations` answers
`Unknown command 'migrations'. Did you mean 'migrate'?`.

`roost completion` prints the script that completes roost's commands, the
generators and their options when you press Tab:

```sh
# zsh, in ~/.zshrc after compinit
source <(roost completion zsh)
# bash, in ~/.bashrc
source <(roost completion bash)
# fish
roost completion fish > ~/.config/fish/completions/roost.fish
```

Run `roost <command> --help` for options. The
[framework documentation](https://github.com/roost-framework/swift-roost#readme)
covers the generated code and the full workflow.

## Development defaults

On the development branch, `roost server` and `roost build --watch` read
`.env.development` at the project root on startup. Restart after editing.
For example, commit these non-secret defaults for the team.

```text
# Mailpit on a developer machine
ROOST_SMTP_URL=smtp://127.0.0.1:1025
ROOST_PORT=8081
```

Use one `KEY=value` per line. Values are literal, including quotes, `#` and
`$`. The shell environment wins, and `--port` overrides both. Keep secrets
outside this file. The CLI passes defaults to the server and checks
`DB_HOST` and `DATABASE_URL` before starting development Postgres. Separate
`roost db` and `roost migrate` commands use the shell environment, so export
shared database settings there. Generated Docker contexts exclude `.env.*`.

## Add Tailwind to an existing app

Run `roost setup tailwind` in the project. It downloads the same standalone
Tailwind CLI as `roost new --tailwind`, creates `Public/css/input.css` if
missing, and switches the generated layout from Pico to `/css/app.css`.
The first setup copies custom styles from `app.css` into a new input file.
An existing input file is preserved. Review custom Pico links and keep
your edits in the input file. `roost build` and `roost server` regenerate
`app.css`. Repeat setup to restore the executable after deleting `.build`.

Before building a Docker image, compile Tailwind so `Public/css/app.css` is
current. Use BuildKit for the generated Dockerfile. Package resolution and
the release build mount the same locked `/app/.build` cache. The build copies
the binary, bundles and public files into `/release` while the mount exists.
A clean builder has to compile the dependencies once.

## Check generated links and forms

`roost gen live` waits 300 ms before validating a change. It shows errors
only on fields the user has touched, then checks every field on submit.
ESW's default for a hand-written form remains 150 ms.

`roost new`, `gen auth` and `gen live` include `app.unroutedLinks(in:)`
checks. Run them with `swift test` against the test database after setup.
The helper checks links, form methods and redirects in the responses the
test visits. Add checks for populated rows and custom navigation. For a
scoped page without generated auth helpers, the test checks the sign-in
redirect. Add the app's own sign-in fixture to check the private page.

## Model changesets

For a generated resource, edit the context's `permitted` list to control what
the browser or JSON client can send. Add model rules in one place.

```swift
static func changeset(_ changes: Changes<Todo>, for record: Todo? = nil) throws -> ModelChangeset<Todo> {
    try changes.changeset(for: record)
        .validateRequired(\.title)
        .validateLength(\.title, max: 160)
}
```

Create and update call `save` on the repository, including with `--scope`.
Update loads the record before validating and checks ownership again when
writing. Live validation calls `TodosContext.changeset(changes).requireValid()`.
Database constraints run on save.

New apps use Roost 4.2.0 and Spectro 4.2. Projects pinned to Roost 3.x
keep `validate(_:)`. Before the first build the CLI reads the version from
the generated `Package.swift`. Generating new files leaves existing contexts
alone. Review the [Roost upgrade notes](https://github.com/roost-framework/swift-roost/releases/tag/4.0.0)
before changing the framework's major version.

## App components

`roost new` puts the ESW components in
`Sources/<App>/Views/Components/CoreComponents.swift`. Edit this file to
change the buttons, flash messages, cards, badges, tables, dialogs and
confirmations across your app. `gen auth`, `gen html`, `gen resource` and
`gen live` add it when missing and leave your changes in place. API-only
generators and `new --no-esw` skip it.

In either an HTML or a live template, use a unique, stable dialog ID.
The opener and Cancel use native HTML button commands. They work without
JavaScript in browsers that support `commandfor`.

```html
<Core.button command="show-modal" commandfor="help">Help</Core.button>
<Core.modal id="help" title="Keyboard shortcuts">
    <p>Press Escape to close this window.</p>
</Core.modal>
```

`Core.button` defaults to `type="button"`. For a destructive action,
put the whole form inside the confirmation. Roost supplies the CSRF
token and method override when the page renders through `conn.render`.

```html
<Core.confirmation id="clear-drafts" label="Clear drafts" title="Clear all drafts?">
    <.form action="/drafts" method="delete">
        <Core.button type="submit">Clear drafts</Core.button>
    </.form>
</Core.confirmation>
```

HTML and live forms share Roost's `<.input>` and `<.textarea>` controls.
`Core.optionalBoolean` keeps the empty, false and true choices distinct.

## Develop

Use Swift 6.4 or later for local development. `roost server` and
`roost build --watch` use SwiftPM's default build system. The CLI and
generated apps still support Swift 6.3.

The CLI includes [persistent builds](Experiments/SwiftBuildSession/README.md)
when built with a supported Swift 6.4 release. Building from source for the
first time takes several minutes. On Ubuntu, the optional build service
needs `libsqlite3-dev` and `libncurses-dev` at CLI build time. An unsupported
toolchain or missing development headers selects the regular SwiftPM path.
Use `roost server --no-persistent-build` to select that path explicitly.

Run `swift test` for the CLI. To test a generated app with the published
packages, start PostgreSQL locally, put its client tools on your
path and run the following from the CLI checkout.

```sh
python3 scripts/check_generated_app.py --published-framework --release
```

To test local sources, replace `--published-framework` with
`--framework ../swift-roost --ecosystem ..`. Use sibling directories named `swift-roost`, `Spectro`, `Nexus` and `esw`
(lowercase on Linux). `--ecosystem ..` selects the companion checkouts during
both generation and compilation. `--framework` alone does not set that option.

The script creates a database, runs the generated tests in debug and, with
`--release`, serves the optimized executable with `ROOST_ENV=prod` from a
separate directory. It checks that invalid edits leave stored values intact,
that live submission revalidates the input and that a second user cannot edit
the first user's rows. It also rolls migrations back and reapplies them.
The script drops its database at the end. Use `--work-dir` with a fresh path
to keep the generated app and diagnostic logs after success.
