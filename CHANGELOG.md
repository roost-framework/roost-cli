# Changelog

## 3.12.0 — 2026-12-15

The development server reuses Swift Build between edits by default on
supported Swift 6.4 toolchains. New apps use Roost 4.2.0, which lets the
browser reconnect after 100 ms when the server restarts. Existing apps
can update swift-roost to 4.2.0 to get the faster reconnect.

- `roost server` and `roost build --watch` share the same defaults.
  The CLI bundles the build service with Swift 6.4.0 through 6.4.3.
  Linux also requires the SQLite and ncurses headers at install time.
  On other toolchains, including Swift 6.3, the CLI uses regular SwiftPM
  builds. Use `--no-persistent-build` to opt out of persistent builds.
- `roost server --migrate` runs pending migrations once with the server
  executable before starting the app.
- The watcher checks for edits every 200 ms, groups saves for 100 ms and
  picks up saves made during the initial build. Identical saves skip the
  restart unless the previous build failed.
- With regular SwiftPM builds the development server can reuse a previous
  roost build when inputs are unchanged. Local checkouts and `--verbose`
  still go through SwiftPM on startup.

## 3.11.0 — 2026-12-13

New applications use Roost 4.1.0, whose `RoostMigrations` plugin lists their
migrations from `Migrations/`.

- New apps list their migrations with swift-roost's `RoostMigrations` plugin:
  `var migrations: MigrationRegistry? { .discovered }` in App.swift. The
  generators only write the migration's file, named after its ID, and leave
  App.swift alone. Apps whose registry lists migrations by hand still get
  theirs added at `// roost:migrations`.
- `roost setup tailwind` installs Tailwind in an existing ESW project.
- `roost server` and `roost build --watch` read project defaults from
  `.env.development`. Exported variables take precedence.
- Live forms wait 300 ms, hide errors on untouched fields while typing and
  show all errors on submit. Generated tests check links and redirects.
- Generated Dockerfiles share a locked SwiftPM build cache between builds
  and exclude local environment files from the build context.

## 3.10.0 — 2026-12-13

New applications use Roost 4.0.0 with Nexus 3, Spectro 4.2 and ESW 1.16.

- Resource and context generators share one model changeset across create,
  update and live validation. Generated email writes use the same `save` path.
  Projects pinned to Roost 3.x retain compatible templates. Before the first
  build, the CLI checks the version in the generated `Package.swift`.
- ESW apps get editable `Core` components for both HTML and live pages.
  Auth and resource generators reuse them, including a native confirmation
  dialog before deletion. The opener requires HTML `commandfor` support.
  Existing component files are preserved.
- `roost build` shows the original template path for ESW diagnostics that
  use a build link to distinguish templates with the same filename.

- Generators that edit the same app wait for one another. Each migration gets
  its own version and registration in `App.swift`.
- Generated migrations use the same column names as Spectro for fields such
  as `oauth2Token` (`oauth2_token`).
- Generated forms offer “Not set”, “No” and “Yes” for an optional boolean.
  Editing another field preserves a stored `false`.
- Generated registration and email changes identify the `users_email_key`
  constraint. A duplicate address keeps its form error, and failures of other
  database constraints reach the caller.

## 3.9.0 — 2026-12-12

Generated apps move to swift-roost 3.6.0, whose live pages share one client, and
their templates no longer warn about values ESW doesn't render. A mistake in
roost's arguments is drawn as an error alert with what to try next.

- Generated templates no longer warn that `'appendEscaped' is deprecated`
  when they show a field ESW doesn't render as it is. ESW 1.14 outputs only
  strings, numbers, booleans, UUIDs and their optionals, and the show, index
  and live pages printed dates, data and arrays as they were, starting with
  the `Created:` line of every `show.esw`. They now write
  `post.createdAt.formatted(date: .abbreviated, time: .shortened)` for a date,
  `post.cover.base64EncodedString()` for data, as the form takes it, and
  `post.tags.joined(separator: ", ")` for an array, its elements formatted the
  same way. ESW 2.0 makes the warning an error. To fix a resource generated
  before, edit its `show.esw`, `index.esw` or `index.live.hesw` the same way.
- The acceptance check generates a resource and a live page with a field of
  every type, and fails if the app's build warns that a template output doesn't
  conform to `ESWRenderable`.
- `roost migrate up --step 2` and `roost migrate up --all` say that `up`
  applies every pending migration, and give the command that rolls back:
  `roost migrate down --step 2`, or `roost migrate down --all`. They failed
  with `Unknown option '--step'` alone.
- On a terminal, a mistake in roost's arguments is drawn as the error alert
  its commands draw, with what to try next: the command that does what was
  asked, when roost knows it, and the command's `--help`. A mistyped command
  or option keeps its suggestion, `Did you mean '--step'?`. Through a pipe,
  roost prints ArgumentParser's text unchanged, as before.
- `roost routes --all` names the ESW client that every live page of a
  swift-roost 3.6.0 app loads from `/_live/assets/esw-live.js`: `ESW client`,
  where an endpoint of no page showed `? assets`. Like a page's own endpoints,
  it is left out without `--all`.

## 3.8.0 — 2026-12-11

Generated apps move to swift-roost 3.5.0 and ESW 1.14.0. Every command now looks like `roost migrate`: `roost routes` draws a table,
generators print their changes Rails-style with the next steps, and `roost
build`, `roost server` and `roost db` show their progress as steps.

- `roost routes` draws the routes in a table on a terminal, with each method
  in its colour (GET green, POST blue, PUT and PATCH amber, DELETE red), the
  `:parameters` of each path set apart, and a summary: `32 routes: 15 GET, 7
  POST, 5 PUT, 2 PATCH, 3 DELETE`. With an app on a swift-roost release that
  prints `App routes --format json` (3.5.0 and later), a Handler column names the
  controller action, `MonitorController#show`, the live page, `MonitorsLive
  live`, or `closure`. The three endpoints a live page adds under `_live/` are
  left out, and the summary says how many; `--all` lists them. An app on an
  earlier release, which prints text only, gets the table without handlers,
  its live pages found by their `_live/` paths. `roost routes monitors` keeps
  the routes whose path or handler contains `monitors`, ignoring case, and
  `--method POST`, which can be repeated, the routes with that method.
  Through a pipe, or with `--format text`, roost prints the app's own lines
  unchanged, as before, filtered when a filter is given; `--format json`
  prints the app's JSON Lines, or says that its swift-roost prints text only.
- Generators print each file as `  create  <path>`, with the verb in green and
  aligned as Rails and Phoenix print it, and `  update  Sources/<App>/App.swift`
  when they add routes, plugs or migrations to it, which they did without a
  word. Each file was a `✔ Success` alert of its own. They end with one alert
  that lists what to run next: `roost migrate` to create the table (or `roost
  db setup`), `roost routes posts`, `roost server` and the page to open, and
  `swift test`. `gen schema` and `gen context` printed nothing at the end;
  `gen dockerfile` prints `  skip    Dockerfile, which exists` where it
  printed a warning alert.
- `roost new` prints its files the same way, downloads Pico CSS or the
  Tailwind CLI under a progress step, and ends with `cd <App>`, `roost db
  setup` for an app with a database, and `roost server`.
- `roost build` builds under the progress step `roost migrate` shows, `✔ Built
  Shop [10.4s]`, with SwiftPM's step count beside the spinner, then lists the
  errors and warnings as before. A failed build ends with an error alert that
  says what to do next. Tailwind compiles under a step of its own, and only
  its errors are shown.
- `roost server` builds the app under that step too, then prints `[roost]
  Serving Shop at http://127.0.0.1:8080. Watching Sources/ for changes; Ctrl+C
  stops.` A rebuild prints which file changed and `[roost] Rebuilt Shop
  [4.9s]. Server restarted.`; it printed `Changed:`, `Rebuilding...`, `Build
  complete. (4.9s)` and `Server restarted.` on four lines.
- `roost db` draws the app's lines as steps on a terminal, `✔︎ Created
  database shop_dev`, and the migrations `setup` and `reset` run as `roost
  migrate` draws them. Through a pipe it prints the app's output unchanged.
- `roost migrate status` draws pending migrations in amber, as its summary
  counts them; Noora drew them in red.
- `gen resource` and `gen html` write the form once, in `form.esw`, beside a
  `<Model>Form` component that `new.esw` and `edit.esw` call:
  `<.todo-form values={values} errors={errors} action="/todos" method="post"
  submit="Create Todo" />`, like the `<.todo_form>` Phoenix 1.7 generates.
  Each page had its own copy of the fields, so a change to the form had to be
  made twice.
- The generated edit view fills its form with `FormValues(todo,
  TodosContext.permitted)`, from swift-roost 3.5.0, which reads every
  permitted field from the record. It listed each field by hand, so a field
  added to `permitted` and to the form but not to that list showed empty on the
  edit page, and saving the page set it to `nil` without an error.
- A generator that can't save App.swift fails with the lines to add to it by
  hand, after the files it wrote: `Couldn't save Sources/Shop/App.swift: …
  Add these lines to it: AddSlugToPosts()    (before // roost:migrations)`.
  It failed with the system's error alone, so nothing said that the new
  migration or routes weren't registered, and through a pipe the error came
  before the files' lines.
- Generated apps depend on swift-roost 3.5.0 or later, for `FormValues` and
  the routes' handlers, and on ESW 1.14.0 or later.

## 3.7.1 — 2026-12-11

Generated apps move to swift-roost 3.4.0, which accepts file uploads, builds a
resource's paths with `path(_:)`, sends email attachments, and gives jobs a
priority and a delay.

- Generated apps depend on swift-roost 3.4.0 or later.

## 3.7.0 — 2026-12-11

`roost migrate` takes its commands and options from roost, with help of its
own, and builds the app only when it changed. `roost migrate convert` moves an
app's SQL migrations to a registry. A mistyped command gets a suggestion, and
`roost completion` prints the shell completion script. `roost gen auth`
confirms emails and writes a settings page, and the page of `roost gen live`
updates when its list changes elsewhere. Generated apps still need swift-roost
3.3.0.

- A mistyped command is answered with the closest one, and exits 64:
  `roost migrations` prints `Unknown command 'migrations'. Did you mean
  'migrate'?`, with or without `--help`. `roost gen resorce` suggests
  `resource`, and `roost migrate rolback` suggests `rollback`. `roost
  migrations --help` printed roost's help as if nothing were wrong.
- `roost migrate` has its own commands: `up`, the default, `down`,
  `rollback`, the same as `down` as in Ecto, `status`, `plan` and `convert`.
  roost checks their options before building anything, and names the closest
  one to an unknown option, as `--step` for `--stpe`. `roost migrate --help`,
  `roost migrate help down` and `roost migrate down --help` describe roost's
  commands without building the app or starting its database. They passed
  everything to the app, which built first, then printed Spectro's help for a
  command named `migrations`, where `down` without `--step` rolls back every
  migration. `roost migrate rollback --step=1` failed with `Unknown option
  '--step'`.
- `down` and `rollback` roll back the newest migration, `--step N` the newest
  N and `--all` every one, as before.
- `--format text` or `--format json` prints the app's own output instead of
  drawing it, through `SPECTRO_MIGRATION_FORMAT`, which an app without a
  registry reads too. `--username`, `--password` and `--database` pass to the
  app; without a registry, which doesn't take them, roost names the variable
  to set instead. `plan` needs a registry, and starts no database.
- `roost migrate`, `roost db` and `roost routes` build the app only when
  Package.swift, Package.resolved, or a file or folder under `Sources/` is
  newer than roost's last build of it, recorded in `.build/roost/<App>.stamp`.
  A second `roost migrate status` takes a fraction of a second, where each
  run built the app for 5 to 12 seconds. With `ROOST_ECOSYSTEM_PATH`,
  `ROOST_FRAMEWORK_PATH` or `ROOST_ESW_PATH` set, a dependency given by a
  `path:`, or a `Packages/` folder from `swift package edit`, they build every
  time. A `swift build` run by hand makes the next one build again. `--build`
  builds anyway.
- `roost db` and `roost routes` build quietly, with a progress step after two
  seconds, as `roost migrate` does; they ran `swift run`. A failed build
  shows its errors as `roost build` does, where `roost migrate` printed all
  of SwiftPM's output.
- `roost migrate convert` moves an app without a registry, such as one created
  by roost 3.4.0 or earlier, to one, as the 3.5.0 upgrade note describes: it
  moves the SQL files, unchanged, from `Sources/Migrations/` to
  `Sources/<App>/Migrations/SQL/`, removes `Sources/Migrations/`, adds
  `resources: [.copy("Migrations/SQL")]` to the app's target in Package.swift
  and declares `var migrations: MigrationRegistry?` in App.swift, with
  `SQLMigrations(bundle: .module, directory: "SQL")` and the
  `// roost:migrations` marker. It prints each change, then builds the app
  and checks that `App migrate plan` lists the same IDs; if the app doesn't
  build or the IDs differ, it puts every file back. It refuses an app with a
  registry, a file in `Sources/Migrations/` that isn't an SQL migration, a
  non-empty `Sources/<App>/Migrations/SQL/`, or an App.swift or Package.swift
  it can't edit safely, and says what to add by hand. `--dry-run` prints the
  changes only.
- A generator that writes an SQL migration, in an app without a registry,
  adds `This app keeps SQL migrations. Run 'roost migrate convert' to write
  them in Swift.`
- `roost completion zsh`, `bash` or `fish` prints the completion script, and
  its help says where to put it. Without a shell, it uses `$SHELL`'s.
  `roost --generate-completion-script` still works.
- roost needs swift-argument-parser 1.4.0 or later.
- `roost gen auth` confirms emails and writes a settings page, like
  `mix phx.gen.auth`. Registration emails a confirmation link whose page
  confirms the account with a button, so a mail scanner confirms nothing;
  `/auth/confirm/new` sends another. `/auth/settings` changes the email,
  through a link sent to the new address, or the password, which ends every
  other session; both ask for the current password. `User` gains
  `confirmedAt`. The generated tests cover confirmation and settings, and
  share their helpers in `AuthTestSupport.swift`. An app that already ran
  `gen auth` keeps its files.
- The live page of `roost gen live` updates when its list changes elsewhere:
  its context broadcasts each create, update and delete to a topic of the
  list, the user's own for a `--scope` resource, and the page listens to it
  and reloads the list. A write from a controller, a job or another tab
  showed only after a reload.

## 3.6.0 — 2026-12-11

Generated apps keep their sessions in an encrypted cookie, so a developer
stays signed in across the restarts of `roost server`. Generated apps move to
swift-roost 3.3.0.

- Generated apps keep their sessions in an encrypted cookie, with swift-roost
  3.3.0's `CookieSessionStore`, where they used `MemorySessionStore`. A
  developer stays signed in across the restarts of `roost server`, which
  signed them out after each change. In production the app needs
  `ROOST_SECRET_KEY_BASE`, at least 32 random bytes such as the output of
  `openssl rand -base64 48`, and stops at launch without it.
- `gen dockerfile` names `ROOST_SECRET_KEY_BASE` among the settings for an app
  whose sessions live in a cookie.
- Generated apps depend on swift-roost 3.3.0 or later.
- `scripts/check_generated_app.py` removes its temporary workspace after a
  passing run. Each run left its built app and logs, about 3.7 GB, in the
  temporary folder. A failed run, or one given `--work-dir`, keeps them.

## 3.5.0 — 2026-12-10

New apps write their migrations in Swift. `roost new` declares a migration
registry in App.swift, and the generators write Swift migrations to
`Sources/<App>/Migrations/` and add them to it. Apps without a registry keep
their SQL migrations, and the generators keep writing SQL for them.

- `roost new` declares `var migrations: MigrationRegistry?` in App.swift, with
  a `// roost:migrations` marker inside the registry, and creates
  `Sources/<App>/Migrations/`. It created `Sources/Migrations/`.
- In an app whose App.swift declares a registry, `gen migration
  AddSlugToPosts` writes `struct AddSlugToPosts: Migration` with the ID
  `<epoch seconds>_add_slug_to_posts` and an empty `change`, and adds
  `AddSlugToPosts()` to the registry; `add_slug_to_posts` names the same
  migration. Spectro refuses to plan an empty migration, so `roost migrate`
  fails until you fill it in. A name that one of the migration DSL's types
  has, such as `CreateTable`, is refused, and so is the name of a migration
  already there.
- `gen schema`, `gen resource`, `gen html`, `gen json`, `gen live` and
  `gen auth` write the migrations that create their tables in Swift, with
  `CreateTable` and `CreateIndex`, and add them to the registry. The tables
  are those the SQL migrations create: the same columns, types, defaults,
  constraints and index names. A `double` column is `.named("numeric")`, an
  unconstrained `NUMERIC`, and the timestamps default to `NOW()`, as in SQL.
  The unique email of `users` is added with `AlterTable`, which names the
  constraint `users_email_key` as `UNIQUE` did. IDs keep the order the SQL
  filenames gave: a table is created before those that reference it.
- An app without a registry, found by reading App.swift, gets SQL files in
  `Sources/Migrations/` from every generator, as before.
- `roost server`, `roost migrate` and `roost db` start the app's Postgres
  container for an app with a registry, and `gen dockerfile` lists its
  database steps. Both looked for `Sources/Migrations/` only.
- The Dockerfile from `gen dockerfile` copies the binary's resource bundles
  into the image, where a registry finds the SQL it bundles with
  `SQLMigrations(bundle: .module, directory:)`.
- The preview of `roost gen` shows the Swift migration in an app with a
  registry, and the list of generators describes `migration` as "an empty
  migration", not "an empty SQL file".

### Upgrade

Existing apps keep their SQL migrations in `Sources/Migrations/`, and
`roost gen` keeps writing SQL there; nothing changes until you declare a
registry. To move an app to one (swift-roost 2.3.0 or later):

1. Move the SQL files, unchanged, to `Sources/<App>/Migrations/SQL/`, delete
   the empty `Sources/Migrations/`, and bundle the files: add
   `resources: [.copy("Migrations/SQL")]` to the app's executable target in
   Package.swift. Their IDs stay the same, so a database that applied them
   doesn't run them again.
2. List them in App.swift, with the marker the generators add their
   migrations at:

   ```swift
   var migrations: MigrationRegistry? {
       MigrationRegistry {
           SQLMigrations(bundle: .module, directory: "SQL")
           // roost:migrations
       }
   }
   ```

   Keep the `?`: without it, the property doesn't implement the requirement
   and `App migrate` keeps running `Sources/Migrations/`.
3. Write new changes in Swift: `roost gen migration` and the generators now
   write them, after the SQL history. Run `App migrate plan` to see the SQL
   of every migration. A release binary reads the bundled SQL from its
   resource bundle, `<Package>_<App>.resources`, which must sit beside it.

## 3.4.0 — 2026-12-10

`roost gen` offers the generators and asks for what each needs, with the
fields in a table and a preview of the files before it writes them, and
`gen live` routes its page with `live(...)`. Generated apps move to
swift-roost 3.2.0.

- Generated apps depend on swift-roost 3.2.0 or later.
- `roost gen` alone offers the generators in a list filtered by typing, and
  runs the one chosen. It printed the help.
- `gen live`, `gen html`, `gen json` and `gen context` ask for the model, its
  fields and their options when run without a model name, as `gen schema` and
  `gen resource` did, and `gen migration` asks for its name.
- Each stage of those questions starts with the command and its steps, the
  current one marked: `roost gen live  Model › [Fields] › Options › Preview`.
- The fields appear as a table after each one. Once you stop adding them, you
  can add another, change one's type, or remove one before going on.
- Before asking to generate, the preview lists the files to write, the routes
  added to App.swift and the migration's SQL, with the one-line command. A
  generator that can't run, because a file already exists or the app has no
  layout, says so there and asks nothing more.
- `roost gen live` routes the page with `live("/tasks", TasksLive())`, inside
  a `requireAuth()` scope for a `--scope` resource. It wrote a `LiveRoute` by
  hand, which the app didn't run as its own and which no broadcast reached, so
  a context or a job could not update an open page. The controller is
  `@Resource(except: [.index])`, without the `index` action that rendered the
  page, and nothing is added to `services`. Generated live pages need
  swift-roost 3.1.0 or later.

## 3.3.0 — 2026-12-10

`roost build` and `roost server` show a failed build as its errors, and
`roost server` colours the app's log. Generated apps move to swift-roost
3.1.0.

- Generated apps depend on swift-roost 3.1.0 or later, which reads
  `DATABASE_URL` and connects to PostgreSQL over TLS.
- `roost build` and `roost server` read what `swift build` prints and show the
  compiler's diagnostics alone: each error with its file, line and code
  excerpt, then the warnings in the app's own code, then a count such as
  `2 errors, 1 warning`. Paths are relative to the app. SwiftPM's progress,
  the compiler command lines it prints after a failure, and warnings from
  dependencies are left out. `--verbose` hands the terminal back to
  `swift build`, which prints all of it. A failure without a compiler
  diagnostic, such as a linker error, shows the end of the output.
- On a terminal with colours, `roost server` colours the app's log: the level
  of each swift-log line, with debug lines dimmed, and the status of each
  request line, green for 2xx, yellow for 4xx and red for 5xx. The app writes
  to a pseudo-terminal for this, so it still sees a terminal. Through a pipe,
  or with `NO_COLOR` set, the app's output passes through unchanged.
- The `[roost]` lines of `roost server` use the colours of the other commands:
  the prefix in orange, a failed build in red and a finished one in green.
- `gen dockerfile` ends with commands that work: the image name is in
  lowercase, which Docker requires, and the steps name the settings the app
  needs in production and the `db setup` to run before the first start. They
  appear as the takeaways of the result, where an empty "Next steps:" came
  first.
- `roost server` says which swift-roost the app builds against, a release or
  a checkout: a terminal without `ROOST_FRAMEWORK_PATH` went back to the
  release without a word.
- `gen auth` and `gen resource` end by naming `roost db setup` for an app
  whose database doesn't exist yet, as well as `roost migrate`.
- A reference takes a `:cascade` modifier: `roost gen schema Check
  monitor:reference:cascade` writes `ON DELETE CASCADE`, so deleting a monitor
  deletes its checks. Without it, as before, PostgreSQL refuses to delete a
  record that others point to. The questions of `gen schema` and
  `gen resource` ask which one a reference wants.
- A modifier the generators don't know, such as a misspelt `:cascad`, is an
  error. It was ignored.
- The README documents `name:type:optional`, which means the same as
  `name:type?` and needs no quotes in zsh.
- `roost server`, `roost migrate`, and `roost db` start no container when
  `DATABASE_URL` is set and the app is on swift-roost 3.1.0 or later, which
  connects to that URL. An app on an older framework ignores the variable, so
  it keeps its container.

## 3.2.0 — 2026-12-10

`roost migrate` draws each migration as it runs. Generated apps move to
swift-roost 3.0.0.

- Generated apps depend on swift-roost 3.0.0 or later, which requires Spectro
  4.1, and on ESW 1.9.0 or later.
- `gen auth` ends the login and registration actions with
  `conn.redirectAfterLogin()`, new in swift-roost 3.0.0: someone `requireAuth()`
  sent to the login page returns to the page they asked for, and anyone else
  goes to the app's `signedInPath`, `/` by default. The actions redirected to
  `/`.
- A context generated without `--scope` reads a record with `repo.getOrFail`,
  whose error swift-roost 3.0.0 answers with a 404, where it threw an HTTP
  error itself.
- `roost migrate` builds the app quietly and runs its executable directly, so
  SwiftPM's output no longer comes first; it is printed only when the build
  fails. On a terminal, with an app on swift-roost 3.0.0 or later, `up` and
  `down` show each migration as it runs and a summary, and `status` draws a
  table. The app's standard error is then printed when it exits. Through a
  pipe or in a file, and with an app on an older swift-roost, the app's text
  passes through unchanged. Ctrl+C reaches the app, and `roost migrate` exits
  with the app's status.

### Upgrade

An existing app keeps working with this release on the swift-roost it has. To
move it to swift-roost 3.0.0, change `from:` in its `Package.swift` and follow
the upgrade notes in swift-roost's
[changelog](https://github.com/roost-framework/swift-roost/blob/3.0.0/CHANGELOG.md).

## 3.1.0 — 2026-12-10

Generated resources use swift-roost's `@Resource` macro. Generated apps depend
on swift-roost 2.6.0 or later and ESW 1.7.0 or later.

- `roost gen schema` and `roost gen resource` without a model name ask for it
  in the terminal, then for each field: its name, its type from a list you
  filter by typing, whether it is required, optional or a list, and the model
  a reference points to. The list puts first the type a name suggests, such
  as a reference for `monitor_id` or a date for `checked_at`. `gen resource`
  also asks what to serve, whether to write out the controller's actions, and,
  when the app has a `User` model, whether to scope it to the signed-in user.
  Before generating, it shows the columns and the one-line command, quoted for
  the shell, that does the same. Without a terminal, a missing model name is
  an error, as before. roost-cli now needs Noora 0.55.0 or later.
- `roost gen html`, `gen resource` and `gen live` write a `@Resource`
  controller. Its seven actions are written out as the conventions run them,
  so you can read and change them: change a method to replace its convention,
  or delete it to go back to the convention. `--bare` writes an empty
  `@Resource` struct that leaves every action to the conventions.
- The generated context is a `ResourceContext`: `list()`, `get(_:)`,
  `create(_:)`, `update(_:with:)` and `delete(_:)`, with the fields a request
  may set in `permitted` and its rules in `validate(_:)`. A scoped context
  reaches its records through a `ScopedRepo` and finds the signed-in user in
  `init(_ conn:)`. The JSON controller and the live page call the same
  context. `Create<Model>Input` and the controllers' `currentUserID` helper
  are gone. A context scoped to an owner other than the user, from `gen
  context` or `--model-only`, has no `init(_ conn:)` and conforms to
  `ResourceContext` once you add one.
- Page titles and flash messages name a multi-word resource in words, as
  `@Resource` does, so `BlogPost` reads "Blog post".
- A word that ends in `us` is pluralized with `es`, as in swift-roost, so
  `Bus` gives `Buses` instead of `Bi`.
- `roost gen auth` also writes a password reset by email:
  `ResetPasswordController` at `/auth/reset`, its two views, a
  `UserNotifier` that sends the link through `conn.mailer`, and
  `ResetPasswordTests`, which follows the link from `app.mailbox`. The request
  answers the same way whether or not the account exists. The token is random,
  stored hashed with the address it was sent to, and expires after an hour.
  Setting the password deletes every token of the user, so existing sessions
  end. The link travels in the query string, which the request log leaves out.
  Set the sender's address in `Notifiers/UserNotifier.swift`, and `ROOST_URL`
  in production, where links in emails need it. The generated tests use the
  test database: run `ROOST_ENV=test roost db setup` first.

### Upgrade

An existing app keeps its contexts and controllers, which still compile. To
adopt `@Resource` for a resource, rewrite its context to the new shape, as
`roost gen context` writes it, and replace its controller with a `@Resource`
struct.

Authentication generated by an earlier release keeps working and needs no
migration. `roost gen auth` refuses to overwrite its files, so to add the
password reset, generate auth in a scratch app with this release and copy
`Controllers/ResetPasswordController.swift`, `Notifiers/UserNotifier.swift`,
`Views/auth/reset_*.esw`, `Views/auth/Reset*View.swift` and
`Tests/<App>Tests/ResetPasswordTests.swift`, the four `/reset` routes in
`Routes/AuthRoutes.swift`, and the new functions of
`Contexts/AccountsContext.swift`, including its `store` function, which now
records a token's context and address.

## 3.0.1 — 2026-10-22

- Generated apps depend on swift-roost 2.5.0 or later and support macOS 15 or
  later, as swift-roost 2.5.0 requires. With roost 3.0.0, `roost new` on macOS
  made an app that failed to resolve once swift-roost 2.5.0 was out.

### Upgrade

On macOS, an app generated by an earlier release builds with swift-roost 2.5.0
once its `Package.swift` says `.macOS(.v15)`.

## 3.0.0 — 2026-10-21

Database and route commands that run through the app, like `mix ecto.setup`
and `mix phx.routes`, live resources, and a dev Postgres in a container.
`roost spectro` is removed. Generated apps depend on swift-roost 2.4.0 or later.

- `roost db setup|create|drop|seed|reset` manages the app's database with its
  own configuration, like `mix ecto.setup` and friends: `setup` creates the
  database, migrates it, and runs `Seeds/<env>.sql` when it exists. `roost
  routes` lists the app's routes, like `mix phx.routes`. Both need swift-roost
  2.4.0 or later and stop with an upgrade hint on an app that resolved an older
  release.
- `roost gen live` generates an HTML resource whose index is a live page, like
  `mix phx.gen.live`: the list, a create form validated as you type, and delete,
  without page reloads. Show, new, and edit stay ordinary pages, and the live
  forms post to the controller without JavaScript. `--scope user_id` checks the
  page's owner on every event. It needs swift-roost 2.3.0 or later.
- `roost new` declares `services` in App.swift with a `// roost:services`
  marker, where `roost gen live` registers live pages. For an older app, the
  generator says what to add.
- `roost gen html` and `roost gen json` no longer crash with "Can't read a
  value from a parsable argument definition".
- Lines that generators add to App.swift take the marker's indentation.
- `roost migrate` passes its arguments to the app's migrate command, so `roost
  migrate down --step 2` and `roost migrate down --all` work, with swift-roost
  2.4.0 or later.
- **Breaking:** `roost spectro` is removed. It ran Spectro's own CLI, which
  didn't read the app's configuration: without `DB_NAME`, `roost spectro
  migrate` used the `postgres` maintenance database, so `status` showed applied
  migrations as pending and `up` applied them there. Use `roost db
  create|drop` and `roost migrate up|down|status`, which run through the app.
  `roost new` no longer enables swift-roost's `RichTerminal` trait, which only
  served `roost spectro`; apps that enable it still build.
- `roost server`, `roost migrate`, and `roost db` run the app's Postgres in
  a container, `roost-<app>-db`, with Apple's `container` or Docker, instead of
  the Postgres installed on the host. An explicit `DB_HOST` keeps the old
  behavior.
- `roost server` moves to the next free port when 8080 is taken and no port was
  given.
- `roost new` suggests `roost server` instead of `swift run`.

## 2.1.1

- `roost new` writes apps that depend on swift-roost 2.1.3 or later with its
  `RichTerminal` trait, so `roost spectro` shows Spectro's colors, spinners,
  and styled tables again. Remove `"RichTerminal"` from `roostTraits` in the
  generated `Package.swift` to skip downloading Noora.
- `roost new --tailwind` generates a working Tailwind v4 setup: `@import
  "tailwindcss";` in `Public/css/input.css` and no `tailwind.config.js`.
  Earlier projects compiled an almost empty stylesheet because the generated
  v3 setup is ignored by v4. The Tailwind binary is pinned to v4.3.3, and
  `roost server` and `roost build` warn when `input.css` still uses the v3
  `@tailwind` directives.

## 2.1.0

The first release of the `roost` CLI as its own package. It previously shipped
inside swift-roost, which made `mint install` resolve the framework's whole
dependency graph.

- Install with `mint install roost-framework/roost-cli@2.1.0`.
- Generated apps depend on swift-roost 2.1.0 and ESW 1.6.0.
- `roost gen resource` generates controllers instead of closure routes:
  `TodoController` for HTML and `TodoAPIController` for JSON, registered with
  `resources(...)`. Scoped HTML controllers run `requireAuth()` as a controller
  plug. Actions decode input with `conn.permit`, so only the input type's
  fields can be set.
- `roost gen auth` generates `RegistrationController` and `SessionController`,
  with their routes in `Routes/AuthRoutes.swift`.
- `roost new` generates a `PageController` for `/` and logs requests with
  `roost_requestLogger()`.
- `roost spectro <arguments>` runs the `spectro` executable from the app's own
  dependencies.
