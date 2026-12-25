# Pool Vault Backup & Recovery

`pool-hub-bundle.json` is an **AES-256-GCM** encrypted snapshot (keyed with PBKDF2-SHA256, 120,000 iterations) of your `providerPools`, `providerInstances`, stored credentials, and Antigravity OAuth profile tokens. Nothing is uploaded to T3's servers; the file is written locally to your `userdata/` directory.

## 1. Create a snapshot

1. Open **Settings → Providers → Account Pools → Pool sync**.
2. Set **Mode** to **Hub (server)**.
3. Enter a unique **Sync token** and a strong **Vault passphrase** (never reuse your password manager's master password).
4. Enable **Pool sync** (with **Include account tokens** on) and click **Push vault**.
5. Locate `pool-hub-bundle.json` inside your T3 `userdata/` folder (e.g. `~\.t3\userdata\pool-hub-bundle.json`, or `~\.t3\dev\pool-hub-bundle.json` in dev).

## 2. Where to store the backup

Always keep the **Vault passphrase** in your password manager (e.g. **Bitwarden**) and store `pool-hub-bundle.json` separately:

- **Proton Drive** (5 GB free, zero-knowledge E2EE) — recommended for general file storage without item caps; gives two independent layers of encryption when paired with Bitwarden.
- **Ente Locker** (free tier up to 100 items, zero-knowledge E2EE) — convenient if you already use Ente for 2FA (same Ente account).
- **Bitwarden** — upload as a file attachment on Paid/Premium, or store the passphrase in Bitwarden and the file elsewhere on Free.
- **Standard Notes / Notesnook** (free E2EE notes) — alternative if you prefer pasting the JSON text into an encrypted note.
- **Google Drive / OneDrive / Private GitHub repo** — also safe because `pool-hub-bundle.json` is already AES-256-GCM encrypted before leaving your machine (as long as the **Vault passphrase** stays in Bitwarden).

## 3. Restore (or test recovery in isolation)

On Windows PowerShell (from the repo root, after `pnpm run build:desktop` has been run at least once):

```powershell
pnpm run restore:pool
```

Or run the script directly with options:

```powershell
# Isolated test in .t3\recovery-test (default)
powershell -ExecutionPolicy Bypass -File orbitdesk/restore-pool-vault.ps1

# Wipe the test directory first for a clean-slate test
powershell -ExecutionPolicy Bypass -File orbitdesk/restore-pool-vault.ps1 -Clean

# Restore into a specific T3 home (e.g. your live install at $env:USERPROFILE\.t3)
powershell -ExecutionPolicy Bypass -File orbitdesk/restore-pool-vault.ps1 -BaseDir "$env:USERPROFILE\.t3"
```

Once the window opens:

1. Go to **Settings → Providers → Account Pools → Pool sync**.
2. Set **Mode** to **Hub (server)**.
3. Enter your **Sync token** and **Vault passphrase**.
4. Turn on **Pool sync** and click **Pull vault**.

### Clean up an isolated test directory

```powershell
Remove-Item -Recurse -Force ".t3\recovery-test" -ErrorAction SilentlyContinue
```
