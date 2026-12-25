# Updating & Launching OrbitDesk Pool

OrbitDesk Pool is built on top of [T3 Code](https://github.com/pingdotgg/t3code) and [T3 Code Pool](https://github.com/S0yora/t3code-pool). Every day around **04:17 Europe/Rome**, [GitHub Actions](https://github.com/Axiom3D-YT/orbitdesk-pool/actions/workflows/orbitdesk.yml) merges upstream, runs tests, builds and smoke-tests a fresh Windows x64 package, and publishes verified builds as prereleases.

All Windows launcher, updater, packaging, and branding scripts live in [`orbitdesk/`](./orbitdesk/).

---

## Daily launch & update (recommended)

1. Close any running OrbitDesk Pool / T3 Code Pool window.
2. Run **[`orbitdesk\start-orbitdesk.bat`](./orbitdesk/start-orbitdesk.bat)** from this checkout.

It checks GitHub for the latest verified `orbitdesk-*` prerelease, verifies `OrbitDesk-Pool-win-x64.zip` against `SHA256SUMS`, snapshots `.t3\pool\userdata\statev2.sqlite` before switching versions, and launches `OrbitDesk Pool.exe` against your existing `.t3\pool` data folder (preserving your threads, projects, provider logins, and pools).

> **Important:** Always start via [`orbitdesk\start-orbitdesk.bat`](./orbitdesk/start-orbitdesk.bat) (not by double-clicking `OrbitDesk Pool.exe` directly), so `T3CODE_HOME` and `T3CODE_USER_DATA_DIR` stay pointed at `.t3\pool`.

### Useful flags

| Command                                         | What it does                                                            |
| ----------------------------------------------- | ----------------------------------------------------------------------- |
| `orbitdesk\start-orbitdesk.bat`                 | Update to latest verified prerelease (or fall back to cache) and launch |
| `orbitdesk\start-orbitdesk.bat --check`         | Check GitHub and local cache status without downloading or launching    |
| `orbitdesk\start-orbitdesk.bat --offline`       | Skip GitHub and launch the active cached build                          |
| `orbitdesk\start-orbitdesk.bat --rollback`      | Pin the previous cached verified build for the next launch              |
| `orbitdesk\start-orbitdesk.bat --latest`        | Clear a rollback/version pin and resume latest updates                  |
| `orbitdesk\start-orbitdesk.bat --version <ver>` | Install/launch and pin a specific `orbitdesk-<ver>` release             |
| `orbitdesk\start-orbitdesk.bat --download-only` | Download, verify, and unpack without launching                          |

---

## Rollback plan

- **Cloud releases:** Up to **3** verified versions are kept under `.t3\desktop-releases\`, and up to **3** SQLite online backups are kept under `.t3\pool-updates\snapshots\`.
  - Run `orbitdesk\start-orbitdesk.bat --rollback` to switch back to the previous cached build.
  - Rollback switches only the application binary—it never overwrites `statev2.sqlite` automatically so newer threads are never lost.
- **Local source builds:** Run [`orbitdesk\rollback-pool.bat`](./orbitdesk/rollback-pool.bat) to switch [`orbitdesk\start-pool.bat`](./orbitdesk/start-pool.bat) back to the previous verified worktree build.

---

## Local source updater (fallback / conflict recovery)

If a daily GitHub merge hits code conflicts, or you want to merge, verify, and build locally from source:

| Script                                                                   | Purpose                                                                           |
| ------------------------------------------------------------------------ | --------------------------------------------------------------------------------- |
| [`orbitdesk\check-updates.bat`](./orbitdesk/check-updates.bat)           | Fetch `pingdotgg/t3code` and preview merge conflicts without building             |
| [`orbitdesk\sync-upstream.bat`](./orbitdesk/sync-upstream.bat)           | Merge, test, build, smoke-test, and push in an isolated worktree                  |
| `orbitdesk\sync-upstream.bat --continue`                                 | Resume after resolving conflicts in the printed candidate worktree                |
| `orbitdesk\sync-upstream.bat --abort`                                    | Discard an unresolved pending merge                                               |
| [`orbitdesk\start-pool.bat`](./orbitdesk/start-pool.bat)                 | Launch the locally built desktop app against `.t3\pool`                           |
| [`orbitdesk\rollback-pool.bat`](./orbitdesk/rollback-pool.bat)           | Switch local source launches back to the previous verified build                  |
| [`orbitdesk\restore-pool-vault.ps1`](./orbitdesk/restore-pool-vault.ps1) | Restore `pool-hub-bundle.json` into a test or live home (`pnpm run restore:pool`) |

See [POOL.md](./POOL.md) for architecture notes and [Pool Vault Backup & Recovery](./docs/user/pool-recovery.md) before making major changes.
