# Contributing

This is a pre-alpha project under active development, and there is no formal
process yet. Issues and pull requests are welcome; the tracker holds the
detailed scopes and [docs/ROADMAP.md](docs/ROADMAP.md) holds the ordering.

Everything below is the operational knowledge you need to get a green checkout.

## Prerequisites

### Flutter 3.47.1 — exactly

The root [pubspec.yaml](pubspec.yaml) pins an exact Flutter version, not a range:

```yaml
environment:
  sdk: ^3.13.0
  flutter: 3.47.1
```

**This means `flutter pub get` fails on any other version, newer stables
included.** That is deliberate: CI installs exactly this release, through the
digest in [tool/flutter_sdk.sha256](tool/flutter_sdk.sha256), so a moving
constraint would let local and CI silently diverge. A resolve error here is the
pin working, not a bug — check `flutter --version` first.

Use [fvm](https://fvm.app) or your own version manager to keep 3.47.1 available.

### Bumping the toolchain

Every package repeats the constraint, and CI installs the release by its
digest, so a bump touches three things:

```bash
# 1. edit the root environment: block, then
dart run tool/check_sdk_constraints.dart --fix
# 2. replace tool/flutter_sdk.sha256 with the new release's line (below)
# 3. re-render the golden baselines in the container
melos run goldens:update --no-select
```

`--fix` propagates the new values to every workspace pubspec and preserves the
comments in each `environment:` block. Then `flutter pub get` to re-resolve.

[tool/flutter_sdk.sha256](tool/flutter_sdk.sha256) is one `sha256sum -c` line:
the sha256 of `flutter_linux_<version>-stable.tar.xz`, two spaces, and that file
name. Take both from
[releases_linux.json](https://storage.googleapis.com/flutter_infra_release/releases/releases_linux.json)
(the release's `sha256` and the file name in its `archive`). CI and the golden
container download exactly that archive and refuse one that doesn't match, and
`check_sdk_constraints` fails while the file names a different version than the
pin (#159, #426). It never rewrites the file for you.

A new Flutter can move the golden renders, so commit the refreshed `goldens/ci/`
PNGs from step 3 in the same PR. See [Goldens](#goldens).

Never hand-edit the per-package constraints. The whole point of
[tool/check_sdk_constraints.dart](tool/check_sdk_constraints.dart) is that they
cannot drift: it enforces that every package's `sdk` matches the root verbatim,
that a package pulling from the Flutter SDK declares `flutter: ">=<root pin>"`,
and that one which does not declares no `flutter:` key at all. CI runs it on
every PR.

This exists because `flutter create` leaves `flutter: ">=3.0.0"` behind, and pub
can never fail on it — the Dart floor already excludes every Flutter that old, so
the constraint is inert. 17 packages had drifted that way before #153.

### Releasing

The root [pubspec.yaml](pubspec.yaml) holds the client's one version, build
number included, and every app under `apps/` declares the same string. Each
platform takes its version from its app's pubspec.

**Nobody edits `version:`.** The `release` job in CI does it (#419). Every
`feat` or `fix` merged to master is released: `feat` is a minor release,
`fix` and `perf` are patch releases, and a breaking change is a minor release
while the major version is 0. Every other commit type releases nothing, so a
`docs` or `chore` merge leaves the version where it is. That includes the
commit GitHub's Revert button makes: it reverts a PR's merge commit, and
semantic-release doesn't read a merge's revert as a revert. When a revert
should ship, give its commit a `fix:` subject, such as
`fix: revert "feat: add x"`. The job commits `chore(release): X.Y.Z` with the
four pubspecs straight to master and tags `vX.Y.Z`. That commit's own CI run
builds and publishes the release. Remove the breaking-is-minor rule from
[.releaserc.json](.releaserc.json) when the version reaches `1.0.0`, so a
breaking change then means a major release.

A release is cut from a tested commit: the job waits for every gate. A run
that is behind master releases nothing, and the next run's release covers its
commits.

**The first release, once.** The job counts commits from the last `vX.Y.Z` tag
in master's history, so until one exists it does nothing, and `0.1.0` is
tagged by hand:

1. Merge the PR that sets `0.1.0` (the one that added this section).
2. `git tag v0.1.0 <merge commit> && git push origin v0.1.0`.
3. Once that commit's CI run has finished, re-run its `Release tag` job. That
   re-runs `publish-web` and `github-release` after it, so they write the
   `0.1.0` image tag and the Release. Do it every time, not only when
   `publish-web` has already run: `Release tag` needs only `generate`, so it
   finishes some minutes after the merge, while `publish-web` waits for every
   gate and takes far longer. A tag pushed in between is too late for
   `Release tag`, which found nothing, and `publish-web` still uses that
   result. GitHub only lets you re-run a job once the whole run has
   finished. The re-run is safe even if the tag was seen the first time: an
   existing `0.1.0` image tag naming the same digest is reused, and an
   existing Release is left alone. Re-running `publish-web` alone would not do
   it: a re-run reuses the outputs of the jobs it needs from the earlier
   attempt, and `Release tag`'s was empty.

**Recovery.**

- A release commit whose tag never arrived publishes no `X.Y.Z`. Push the tag
  by hand on that commit, and re-run that commit's `Release tag` job for the
  same reason as above.
- A `release` job that fails with a credentials error means #826's App or its
  secrets are missing: the `release` environment needs the
  `RELEASE_APP_CLIENT_ID` variable and the `RELEASE_APP_PRIVATE_KEY` secret.
- A `release` job whose push master rejects has one of two causes, and the
  error says which. `GH013` or "rule violations" means the App is not a bypass
  actor on the "Protect master" ruleset (#826): the release commit goes
  straight to master without a PR, and the ruleset's pull_request rule blocks
  that unless the App may bypass it. A rejection as non-fast-forward, or
  "fetch first", means a merge landed between semantic-release's up-to-date
  check and its push. There is nothing to do: the next run releases both
  merges.

**Build numbers.** The `+1` committed in the pubspecs is what local and web
builds report. CI builds only Android, and numbers each Android build by the
commits on master's first-parent line, so each build's number is higher than
the last. An iOS, macOS, Windows or Linux build made elsewhere takes the `+1`
unless it passes `--build-number` itself, and App Store Connect refuses a
second upload of one version with the same build number. Never set a
version in a native project, such as Xcode's General tab or
`build.gradle.kts`. The check (`dart run tool/check_sdk_constraints.dart`)
fails if an app's version differs from the root's, and if an Android, iOS,
macOS or Windows manifest stops taking its version from Flutter (#73). The
comment on the root `version:` says which values it accepts.

### melos

```bash
dart pub global activate melos ^8.5.0
```

**Pass the constraint.** A bare `dart pub global activate melos` installs the
current latest, which may be a major ahead of the root's `melos: ^8.5.0`. Keep
the globally activated CLI on the same major as the declared dev dependency —
melos relaunches the workspace-local version, but a mismatched global CLI is
still the first thing to check when a script behaves oddly.

Melos 8 made `run` and `exec` mutually exclusive in a script: the command for
an exec script now lives under `exec.command`. No script here needs that
migration — every one uses `run:` with an explicit `melos exec` invocation and
`packageFilters`, never an `exec:` key, and melos only rejects the combination
when both are present.

Configuration lives under the `melos:` key in the root `pubspec.yaml` — there is
no `melos.yaml`.

## First run

```bash
flutter pub get
melos run generate
melos run test --no-select
```

**`melos run generate` is required, not optional.** Generated code is gitignored
and never committed, so a fresh checkout has none of it and both analysis and
tests fail with unresolved symbols until it exists. That covers `*.g.dart`,
`*.freezed.dart`, and the gen-l10n localizations.

Generation is staged, and the order matters:

1. **`generate:i18n`** — `flutter gen-l10n` in each package owning an `l10n.yaml`
   (`app_shell` and the eight `features/*` packages). These must exist first.
2. **`generate:build`** — one workspace-wide `build_runner` pass
   (`--workspace`), so the builders compile once rather than per package.

`melos run generate` runs both in order. `melos run clean:generated` deletes the
output if you need to start over.

## Scripts

Run `melos run` with no arguments to list everything. The ones worth knowing:

| Script | What it does |
| --- | --- |
| `generate` | Staged codegen — l10n, then build_runner. Required on a fresh checkout. |
| `analyze` | `flutter analyze` on Flutter packages |
| `analyze:dart` | `dart analyze --fatal-infos` on pure-Dart packages |
| `format` | `dart format` over every tracked `.dart` file |
| `format:check` | Fail if any tracked Dart source is unformatted. Mirrors CI. |
| `test` | All non-golden tests in every package with tests. Mirrors CI. |
| `test:goldens` | Golden tests only, against the committed baselines |
| `goldens:update` | Regenerate golden baselines after an intended visual change |
| `check:constraints` | Verify the workspace invariants: SDK constraints, `publish_to`, the client version, the Flutter release digest, that no native app reaches a web implementation, and that every package's `analysis_options.yaml` includes the root one and changes none of its rules |
| `check:palette` | Re-derive the palette and check its contrast and hue targets |
| `check:test-files` | Fail on a `test/` suite not named `*_test.dart`. Mirrors CI. |
| `check:a11y-audit` | Fail on a `*_screen.dart` with no `group('accessibility audit')` naming it in its package's tests (#50); prints the exempt screens. Mirrors CI. |
| `check:decision-codes` | Fail on a decision code (`Dn`, or a decision cited by number) in a Dart, Markdown or YAML file; cite the issue alone (#377). Mirrors CI. |
| `schema:dump` | Refresh the committed Drift schema snapshots |
| `web` / `web:proxy` / `web:server` | Web dev server, dev proxy, or both together |
| `build-web` | The release web build the published image ships: the drift fetch, then `tool/build_web.dart`, which CI's `build-web` job also runs |
| `build-mobile-android` | The Android release APK, through `tool/build_android.dart`, which CI's `build-android` job also runs: one universal APK, checked for its package, the INTERNET permission and its signer, beside its checksum |
| `mobile` / `desktop-macos` / `desktop-linux` / `desktop-windows` | Run an app |

Three scripts assume a POSIX shell and will not run under cmd or PowerShell:
`run-all` (job control, `case`, `uname`), `web:server` (`trap`, job control), and
`clean:generated` (`find`). On Windows, start the apps in separate terminals and
delete generated files by hand. Everything else is portable.

Any script with a `packageFilters:` block — `analyze`, `analyze:dart`, `test`,
`test:goldens`, `goldens:update` — prompts you to pick a package first. Press
Enter to take the default and run all of them. In a non-interactive shell that
prompt cannot be drawn and melos crashes on it, so scripts and CI need the flag:

```bash
melos run test --no-select
```

Melos classifies packages by dependency, not directory, which is why `analyze`
and `analyze:dart` are split: `flutter analyze` cannot run on a pure-Dart package
and `dart analyze` cannot resolve a Flutter one. A package that gains a Flutter
dependency moves between the two sets automatically.

Both analysis paths treat infos as fatal — `flutter analyze` does so by default,
and `analyze:dart` passes `--fatal-infos` to match. Silence a genuinely
acceptable diagnostic at the source with an `// ignore:` and a reason rather than
loosening the gate.

## Testing

Tests live in each package's `test/` directory. CI runs one job per package so a
failure names the package directly.

```bash
melos run test --no-select               # everything except goldens
cd packages/core/models && flutter test  # one package
```

### Goldens

Golden tests carry the `golden` tag and are excluded from `melos run test`, which
mirrors CI's `test` job. Run them deliberately:

```bash
melos run test:goldens --no-select     # compare against committed baselines
melos run goldens:update --no-select   # rewrite baselines after an intended change
```

Both run [tool/goldens.dart](tool/goldens.dart), which runs the golden suites in
a Linux container (`dart run tool/goldens.dart [--update]` is the same thing).
**Docker is required.** The first run builds the image, which takes minutes, and
longer under emulation on Apple silicon. Later runs reuse it until the toolchain
or the image changes.

The container owns the baselines (#159). Even Ahem-rendered goldens anti-alias
shape edges differently on macOS, so a host `flutter test --tags golden` on a Mac
fails against the committed PNGs by design. CI's `goldens` job runs the same
command you do. When a comparison fails, the diff images land in each package's
`test/goldens/failures/` (gitignored), and CI uploads them as the
`golden-failures` artifact.

Only `test/**/goldens/ci/` is committed. The per-host `goldens/<platform>/`
output is gitignored, and the platform variant is disabled in each package's
`flutter_test_config.dart`; see the comment there for why.

Commit only the `ci/` PNGs.

The wrapper runs only the packages that own files under `test/goldens/`, tracked
or untracked but not ignored — `ui_tokens` and `ui` (`packages/ui/widgets`)
today. If you add goldens to another package, put them under `test/goldens/` or
the run will skip it. Running
every package with a `test/` instead would fail: `flutter test --tags golden`
exits 79 ("no tests ran") in a package with no golden-tagged tests.

### Drift schemas

After changing a Drift schema, refresh the committed snapshots and commit the
JSON:

```bash
melos run schema:dump
```

CI diffs the snapshots against a fresh dump and fails if they are stale.
`melos run schema:migrations` generates migration scaffolding.

### Analytics catalog snapshot

`packages/core/analytics/test/catalog_snapshot.json` records every analytics
event's name, property keys, value kinds and token vocabularies. Renaming an
event, adding a property, or adding a member to an enum that a token draws from
fails `catalog_governance_test` until the snapshot is refreshed. From
`packages/core/analytics`:

```bash
UPDATE_ANALYTICS_CATALOG=1 flutter test --no-pub test/catalog_governance_test.dart
```

Review the JSON diff and commit it in the same change.

## What CI gates

[.github/workflows/ci.yaml](.github/workflows/ci.yaml) runs on every PR and on
pushes to `master`, in twelve jobs:

| Job | Gate |
| --- | --- |
| `constraints` | `check_sdk_constraints.dart --self-test`; `dart test tool/test`, which holds its exit-code suite and the tests of the scripts' shared helpers under `tool/src/` and the Linux desktop install script test; then the real check |
| `palette` | `derive_palette.dart` re-derives the palette; every contrast target and the ember/error hue separation must hold |
| `goldens` | `tool/goldens.dart` compares every golden suite against the committed `goldens/ci/` baselines in the golden container; diffs are uploaded on failure |
| `format` | `dart format --set-exit-if-changed` over the workspace source |
| `test-files` | `check_test_files.dart --self-test`, then the real check; then the same pair for `check_a11y_audit.dart`, the accessibility-audit coverage check (#50); then the same pair for `check_decision_codes.dart` (#377) |
| `generate` | Codegen succeeds; Drift schema snapshots are not stale. Publishes generated sources as an artifact the later jobs restore. |
| `analyze` | One root `dart analyze --fatal-infos .` across the workspace |
| `discover-tests` | Builds the test matrix by finding `test/` directories, and splits the slowest packages into shards. Says whether a release commit can skip its tests |
| `test` | One job per package, or one per shard of a slow one, golden tags excluded (the `goldens` job runs those) |
| `test-web` | The browser-only (`@TestOn('browser')`) suites in Chrome, for the packages that have them |
| `build-web` | The release web build succeeds, its drift runtime files match their committed checksums, it holds no dotfile, and the files the app boots from are present |
| `build-android` | The release APK builds, debug-signed, as `com.boardgamesempire.app`, with the INTERNET permission and a signature that verifies |

On a release commit, `test` and `test-web` pass without testing. The commit
changes nothing but version lines, and its parent's run has just passed the
same suites. `discover-tests` checks both, what the commit changed and that
the parent passed `Gates`, and the tests run when either check fails.

On a push to `master`, more jobs run. Once all twelve have passed:
`release-android` signs the APK with the release key, from the
`android-release` environment, and uploads it as the `android-apk` artifact;
[docs/dev/android-signing.md](docs/dev/android-signing.md) covers the key.
`publish-web` publishes the web build as an image. [docs/dev/web-image.md](docs/dev/web-image.md)
covers its tags and contents. `release` runs semantic-release from the
`release` environment: when the commits since the last tag include a `feat`
or `fix`, it commits the new version and tags it (see [Releasing](#releasing)).

Four more jobs concern a release. `release-tag` runs on every push to
`master` and looks up the `vX.Y.Z` tag that names the commit; it finds one only
on a release commit. `publish-web` gives the image that version's tag only when
`release-tag` found one. `github-release` creates that tag's pre-release once
the image is published, and does nothing on a commit that carries no tag.
`attach-android` then attaches `bge-X.Y.Z-android-universal.apk` and its
`.sha256` to that Release (#785). They are the `android-apk` artifact of the
same run, built by `release-android`, so a release's APK is the tested
commit's, not a rebuild. If `release-android` or `github-release` fails, the
Release stands without the APK: use "Re-run failed jobs", which runs the failed
jobs and `attach-android` after them. `release-android` restores the run's
`generated-sources`, which are kept one day, so after a day use "Re-run all
jobs", which generates and builds again. Re-running `attach-android` alone works
while `android-apk` is kept, 7 days; after that it needs "Re-run all jobs" too.

CI deliberately does **not** use melos — it reimplements the equivalents inline
so a broken melos script cannot take the build down with it. If you change a
melos script that has a CI counterpart, change both.

Every action in the workflows is pinned to a full commit SHA, with its release
as a trailing comment (`actions/checkout@<sha> # v4.4.0`), because a tag can be
moved to new code and a SHA cannot. Pin a new action the same way.
[.github/renovate.json](.github/renovate.json) has Renovate move each pin and
its comment together. The one exception is the bug agent's shared workflow,
which [.github/workflows/bug-agent.yml](.github/workflows/bug-agent.yml) calls
at BoardGamesEmpire/automation's `master`, and Renovate leaves alone (#849). A
change pushed to automation's `master` applies here without review in this
repository. A pin would freeze the workflow's jobs, their permissions and which
steps receive the secrets, but not the prompts and scripts it reads from
`master` whatever ref the caller names, which receive the API key and the app's
short-lived token. The npm packages `release` runs are pinned in
[tool/release/package.json](tool/release/package.json), with every transitive
version in its lockfile. The job installs them with `npm ci --ignore-scripts`
before the App token exists, and Renovate updates both files together, only
once a release is three days old. [tool/release/.npmrc](tool/release/.npmrc)
sets the same age for transitive versions and turns off install scripts, so
regenerate the lockfile from inside that directory.

## Conventions

- **No hardcoded user-facing strings.** Every user-visible string comes from an
  ARB-backed localizations class, and template keys need an `@key` description —
  the coverage test hard-fails without one.
- **No literal colors, spacing, type, or radii at call sites.** All of them
  come from `ui_tokens` — use `const BgeGap.md()` for spacing,
  `Theme.of(context).colorScheme` for color, `Theme.of(context).textTheme` for
  type. This is enforced by
  `packages/ui/tokens/test/design_system_enforcement_test.dart` (it runs in
  `melos run test`), not by review. See
  [docs/design/STYLE_GUIDE.md](docs/design/STYLE_GUIDE.md) for the rules and
  [packages/ui/tokens/README.md](packages/ui/tokens/README.md) for the contrast
  guarantees.

  The heading used to say "no literal **colors**" while the body listed spacing
  too (#165). It means all of them.
- **Apps stay thin.** Behaviour belongs in `app_shell` or a feature package, not
  in `apps/*/lib/main.dart`.
- **Cite the issue, not the decision.** Source comments, test names, commit
  messages and READMEs cite `#NNN` alone. A decision code like `Dn`, or a
  decision cited by its number in prose, is a lookup key into a tracker
  comment the reader isn't in. Decisions are recorded as `### Dn` in issue
  comments, and that's where the codes belong.
  Dart, Markdown and YAML files are checked by
  `tool/check_decision_codes.dart` (#377).
- **Platform differences go behind an interface**, as paired implementations
  (`drift_storage` ↔ `web_storage`), not conditionals in feature code.
- **A bloc's operation handler uses `transformer: droppable()`,** which drops a
  repeat while one is in flight, rather than an `if (state is …Submitting)
  return;` guard. Handlers that must not be dropped by a running operation,
  such as clearing a failure, are separate registrations (#196). A state guard
  stays where `droppable()`, which sees only its own handler's run, can't
  express the rule: a busy flag several handlers share or one kept per item
  (`EventActionsBloc`, `HouseholdMemberActionsBloc`), or a state that outlives
  the run, such as a leave already accepted (`LeaveHouseholdBloc`).
- Analysis uses one rule set for every package: the root `analysis_options.yaml`, which is [very_good_analysis](https://pub.dev/packages/very_good_analysis) with `public_member_api_docs` and `one_member_abstracts` off. Each package's `analysis_options.yaml` includes it and changes none of its rules (checked by `tool/check_sdk_constraints.dart`).

Commit messages follow [Conventional Commits](https://www.conventionalcommits.org)
(`fix(tool):`, `chore(pubspec):`, `feat(auth):`), and reference the issue they
close.
