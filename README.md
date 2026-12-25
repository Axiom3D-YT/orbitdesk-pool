<p align="center"><img src="./branding/orbit.svg" width="88" alt="OrbitDesk Pool"></p>

# OrbitDesk Pool

**Unofficial Windows desktop fork built on top of [T3 Code](https://github.com/pingdotgg/t3code) and [T3 Code Pool](https://github.com/S0yora/t3code-pool).** This project is independent of T3 Tools, Inc. It is not affiliated with, maintained by, or endorsed by T3 Tools, Inc.

> **Quick start & updates:** See **[UPDATE.md](./UPDATE.md)** or launch **[`orbitdesk\start-orbitdesk.bat`](./orbitdesk/start-orbitdesk.bat)** (all launcher, updater, and packaging scripts live in [`orbitdesk/`](./orbitdesk/)).

## Why this exists

T3 Code moves fast upstream, and T3 Code Pool adds multi-account pooling, automatic quota failover, and encrypted device sync on top of it. Keeping a personal Windows fork merged, verified, and rebuilt locally every day is slow and fragile — so OrbitDesk Pool exists to sit on top of both:

- **Built on T3 Code + T3 Code Pool.** Keeps upstream fixes and features flowing in while preserving multi-account pools, sticky threads, and failover.
- **Semi-reliable automated updater.** A daily GitHub Actions workflow merges `pingdotgg/t3code`, runs pool and changed-file checks, builds and smoke-tests the Windows x64 package in the cloud, and publishes only verified builds — while [`orbitdesk\start-orbitdesk.bat`](./orbitdesk/start-orbitdesk.bat) downloads, verifies SHA-256 checksums, and falls back to cached local builds if GitHub or a merge is unavailable.
- **Rollback plan always ready.** Before switching versions, [`orbitdesk\start-orbitdesk.bat`](./orbitdesk/start-orbitdesk.bat) snapshots `statev2.sqlite` (keeping the newest 3 backups) and caches up to 3 verified builds under `.t3\desktop-releases\`. Running `orbitdesk\start-orbitdesk.bat --rollback` (or [`orbitdesk\rollback-pool.bat`](./orbitdesk/rollback-pool.bat) for local source builds) switches back immediately without touching your data.

## Windows x64

The [daily workflow](https://github.com/Axiom3D-YT/orbitdesk-pool/actions/workflows/orbitdesk.yml) checks upstream around 04:17 Europe/Rome. Only successful builds are eligible for [prerelease distribution](https://github.com/Axiom3D-YT/orbitdesk-pool/releases). Packages are unsigned. The ZIP contains the EXE and its runtime files. Keep them together.

To keep your existing Pool setup, close the running desktop app and use **[`orbitdesk\start-orbitdesk.bat`](./orbitdesk/start-orbitdesk.bat)** from the same checkout as [`orbitdesk\start-pool.bat`](./orbitdesk/start-pool.bat). Keep the checkout and its hidden data folders in place. Launching the executable directly may open a different profile. Back up your [pool vault](./docs/user/pool-recovery.md) before switching builds.

The launcher keeps the existing local database, provider profiles and desktop storage paths. Projects still refer to their original folders. A different Windows account or computer may require signing in again. Cloud builds only use repository code and test fixtures.

## How it works

Each pool sits in front of two or more accounts of the same provider (Codex, Antigravity, Claude, and others).

- **Routing strategy.** Choose how new threads pick an account: **Least used**, **Earliest reset**, **Round robin**, or **Priority**.
- **Sticky threads.** A thread stays on the same account across turns so session state and context do not reset.
- **Auto-failover.** When an account hits a rate limit or quota error, it goes on cooldown and the turn automatically switches to the next ready account.
- **Clean picker & sidebar.** Pooled accounts collapse into an expandable group in **Settings / Providers** (with live ready/total counts) and appear as a single entry in the chat model picker across desktop, web, and mobile.

## Device sync

If you run OrbitDesk Pool on more than one machine, set one server (such as a Linux VM or home server) as a **Hub** and connect your laptops or desktops as **Clients**.

- **Shared cooldowns.** When an account hits a limit on one machine, the other machines know immediately and skip it.
- **Encrypted vault.** Push pools and optional credentials from your main machine and pull them on another. Bundles are encrypted with AES-256-GCM before leaving your device.
- **Cross-OS safe.** Pulling between Windows, macOS, and Linux keeps local binary and config paths intact instead of overwriting them with paths from another OS.
- **Backup & recovery.** Snapshot your encrypted pools and Antigravity logins into `pool-hub-bundle.json` and restore onto any install with `pnpm run restore:pool` — see [Pool Vault Backup & Recovery](./docs/user/pool-recovery.md).

## Quick setup

### Create a pool

1. Sign in to two or more accounts of the same provider in **Settings / Providers**.
2. Scroll to **Account pools**, click **Add pool**, pick a routing strategy, and select the accounts to include.
3. Choose the pool in the chat model picker.

Pooled accounts collapse into a single expandable group in **Settings / Providers** with a live ready/total counter (`1/4`), keeping unpooled providers separate:

### Sync across machines (optional)

1. On your server, open **Settings / Providers / Pool sync**, turn on **Sync across devices**, set **Role** to **Hub**, and set a sync token and vault passphrase under **Advanced**.
2. On your desktop or laptop, enable sync, set **Role** to **Client**, enter the **Hub URL**, and use the same token and passphrase.
3. Click **Push vault** on your main machine, then **Pull vault** on your other machines.

## More info

- [Update, launch & rollback guide](./UPDATE.md)
- [Technical notes](./POOL.md)
- [Upstream T3 Code documentation](./docs/README.md)

[MIT license](./LICENSE) · [Upstream trademark policy](./TRADEMARK.md)
