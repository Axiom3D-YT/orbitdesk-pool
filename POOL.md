# OrbitDesk Pool technical notes

Unofficial Windows desktop fork built on [pingdotgg/t3code](https://github.com/pingdotgg/t3code) and [S0yora/t3code-pool](https://github.com/S0yora/t3code-pool), adding multi-account provider pools, automatic rate-limit failover, sticky thread routing, Hub/Client sync, and automated Windows builds.

> For day-to-day launching, updating, and rollback, see **[UPDATE.md](./UPDATE.md)** and [`orbitdesk/`](./orbitdesk/).

## Architecture overview

- **Provider pools (`providerPools`)**
  - Groups multiple accounts of the same provider behind one pool ID.
  - Routing strategies: `least_used`, `round_robin`, `priority`.
  - Sticky threads keep an active thread pinned to its chosen account until a rate limit or error happens.
  - `ProviderPoolFailoverWorker` detects quota and rate-limit failures, puts the account on cooldown, and retries on the next healthy member.
- **UI and mobile**
  - Collapsible pool groups in Settings (`ProviderPoolSidebarGroups`).
  - Pooled accounts collapse into one pool entry in the web and mobile model pickers.
  - Translations for 10 locales (`en`, `ru`, `de`, `es`, `fr`, `ja`, `ko`, `pt-BR`, `sv`, `zh`).
- **Hub and Client sync (`providerPoolSync`)**
  - Live cooldowns and leases sync via `/api/pool-hub/report` and `/api/pool-hub/state` with Bearer token auth.
  - Encrypted vault bundles (AES-256-GCM + PBKDF2) sync via `/api/pool-hub/bundle` and persist on the Hub in `pool-hub-bundle.json`.
  - Cross-OS path sanitization (`mergePulledProviderInstances` in `apps/server/src/provider/ProviderPoolService.ts`) keeps local overrides (`binaryPath`, `homePath`, `shadowHomePath`, `configPath`, `executablePath`) and strips foreign-OS paths on pull.
- **Daily Windows builds (`.github/workflows/orbitdesk.yml`)**
  - Merges `pingdotgg/t3code`, runs pool/Antigravity tests and `check:changed` on Linux, applies independent branding (`orbitdesk/brand-pool.ps1`), packages a portable Windows x64 ZIP (`orbitdesk/package-pool-windows.ps1`), smoke-tests `OrbitDesk Pool.exe`, and publishes verified `orbitdesk-*` prereleases to `Axiom3D-YT/orbitdesk-pool`.

## Provider setup

- **Managed Codex** signs in through T3 Code. Choose **Existing CLI** to reuse a CLI setup instead. Use a separate profile for separate settings and sessions; shared sessions do not share sign-in credentials.
- Configure executable and profile paths only when you need an override. Sync preserves local overrides and ignores paths known to belong to another operating system.
- A pool only routes among enabled accounts for the same provider. An account on cooldown is not ready. The chat shows an account switch after the server reports it.

## Check the desktop app on macOS

On a Mac with the pinned Node and pnpm versions and Xcode 26, run:

```bash
pnpm run check:desktop:mac
```

This builds a temporary unsigned DMG, opens the app, and checks its bundled CLI. Use `pnpm run check:desktop:mac --dmg /path/to/your.dmg` to check a package you already built. Linux checks do not replace this test.

## Stable release review

On the fork, run **Release** from the default branch with `channel=stable`, an unused version and `stage_draft=true`. Inspect the stable draft, both macOS launch checks and all update manifests before publishing it as latest. Preview artifacts are not stable releases.

## Android signing secrets

Repository secrets used by `.github/workflows/release.yml`:

- `ANDROID_KEYSTORE_BASE64`
- `ANDROID_KEYSTORE_PASSWORD`
- `ANDROID_KEY_ALIAS`
- `ANDROID_KEY_PASSWORD`

## Updating from upstream on Windows

For normal daily use, download verified cloud builds via `orbitdesk\start-orbitdesk.bat` (see [UPDATE.md](./UPDATE.md)). For local source builds and conflict recovery:

Run `orbitdesk\check-updates.bat` for a fetch and merge preview. It doesn't build or publish anything.

Run `orbitdesk\sync-upstream.bat` from a clean `pool-main` checkout when you want to update and publish locally. It fetches pingdotgg/main, merges into a detached sibling worktree, installs frozen dependencies, runs pool and Antigravity tests, checks changes, builds desktop and opens a seeded test thread in an isolated profile. The first upgrade also builds the previous revision for rollback. Allow disk space for several checkouts. The updater pushes main and pool-main together to Axiom3D-YT/orbitdesk-pool without force, then fast-forwards local branches and records the verified build.

Interactive syncs show two progress bars. The first estimates the whole run, including the rollback build when required. The second shows the active task, elapsed time and the current check. Git reports checkout progress directly. A tilde marks time-based estimates for other tasks. An overdue task stays below 100% until it finishes. Redirecting output keeps a plain log.

### If the update stops

- Read the console or the timestamped log in `.t3/pool-updates/logs`. A conflict leaves the live checkout alone. In the printed candidate directory, inspect `git status`, resolve each file, and stage the resolutions with `git add`. Review any resolution Git reused. Preserve pool translations when resolving locale files.
- From the original checkout, run `orbitdesk\sync-upstream.bat --continue`. It finishes the pending merge and reruns verification against the pinned revision. For fixes after the merge commit, commit the edits in the candidate before continuing.
- To discard an unresolved merge, run `orbitdesk\sync-upstream.bat --abort`. This discards in-progress resolutions. Save any edits you want first. A committed candidate is retained under `refs/pool-recovery/<id>`. Aborting never undoes a successful push. If interrupted after the atomic push, use `--continue` to finish local activation.
- If the fork moved independently, reconcile the branch histories before starting over. Never force-push to get around a rejected update.

### Launch and rollback

Close the old app and run `orbitdesk\start-pool.bat` (or `orbitdesk\start-orbitdesk.bat` for cloud prereleases). After the first successful local sync `orbitdesk\start-pool.bat` launches the selected build from the retained worktrees, even if the development checkout has changed. Keep these worktrees in place. The original checkout's `.t3/pool` remains the data home.

`orbitdesk\rollback-pool.bat` switches the next local source launch to the previous verified build (or `orbitdesk\start-orbitdesk.bat --rollback` for cached cloud builds). Run it again to switch back. It changes neither Git history nor user data. The launcher snapshots the SQLite database before switching builds and keeps three snapshots under `.t3/pool-updates/snapshots`. Treat these as private. Older builds may be incompatible with newer schemas. Database restore is deliberately manual because it would discard newer work. Keep a separate vault backup as described in [pool recovery](docs/user/pool-recovery.md).
