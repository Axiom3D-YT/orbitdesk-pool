#!/usr/bin/env node
// oxlint-disable t3code/no-global-process-runtime -- standalone Node CLI script runs outside Effect
import * as NodeChildProcess from "node:child_process";
import * as NodeFS from "node:fs";
import * as NodePath from "node:path";

const UPSTREAM_URL = "https://github.com/pingdotgg/t3code.git";
const UPSTREAM_REMOTE = "upstream";
const MAIN_BRANCH = "main";
const POOL_BRANCH = "pool-main";
const I18N_PATH_PATTERN = /(?:^|\/)src\/i18n\/translations\/[^/]+\.json$/;
const POOL_TEST_TARGETS = [
  "packages/shared/src/accountPool",
  "apps/server/src/provider/ProviderPoolService.test.ts",
  "apps/server/src/orchestration-v2/ProviderPoolFailoverWorker.test.ts",
  "apps/web/src/providerInstances.pool.test.ts",
];

const args = new Set(process.argv.slice(2));
const dryRun = args.has("--dry-run");
const continueRebase = args.has("--continue");
const skipTests = args.has("--skip-tests");
const skipInstall = args.has("--skip-install");

function git(gitArgs, options = {}) {
  return NodeChildProcess.execFileSync("git", gitArgs, {
    encoding: "utf8",
    stdio: options.stdio ?? "pipe",
  })?.trim();
}

function gitStatus(gitArgs) {
  return NodeChildProcess.spawnSync("git", gitArgs, { encoding: "utf8" });
}

function runPnpm(pnpmArgs) {
  const result = NodeChildProcess.spawnSync("pnpm", pnpmArgs, {
    stdio: "inherit",
    shell: process.platform === "win32",
  });
  if (result.status !== 0) {
    throw new Error(`pnpm ${pnpmArgs.join(" ")} failed with exit code ${result.status}`);
  }
}

function isRebaseInProgress() {
  const gitDir = git(["rev-parse", "--git-dir"]);
  return (
    NodeFS.existsSync(NodePath.join(gitDir, "rebase-merge")) ||
    NodeFS.existsSync(NodePath.join(gitDir, "rebase-apply"))
  );
}

function getConflictedFiles() {
  const out = git(["diff", "--name-only", "--diff-filter=U"]);
  return out ? out.split(/\r?\n/).filter(Boolean) : [];
}

function ensureUpstreamRemote() {
  const remotes = git(["remote"]).split(/\r?\n/).filter(Boolean);
  if (!remotes.includes(UPSTREAM_REMOTE)) {
    console.log(`Adding remote '${UPSTREAM_REMOTE}' -> ${UPSTREAM_URL}`);
    git(["remote", "add", UPSTREAM_REMOTE, UPSTREAM_URL], { stdio: "inherit" });
  }
}

function autoResolveI18nConflicts(conflicted) {
  const i18nFiles = conflicted.filter((file) => I18N_PATH_PATTERN.test(file));
  const codeFiles = conflicted.filter((file) => !I18N_PATH_PATTERN.test(file));
  if (i18nFiles.length > 0) {
    console.log(`Auto-resolving ${i18nFiles.length} i18n translation file(s) from upstream...`);
    git(["checkout", "--ours", "--", ...i18nFiles]);
    git(["add", "--", ...i18nFiles]);
  }
  return { i18nFiles, codeFiles };
}

function finishRebaseLoop(hadI18nConflicts) {
  let touchedI18n = hadI18nConflicts;
  while (isRebaseInProgress()) {
    const conflicted = getConflictedFiles();
    if (conflicted.length > 0) {
      const { i18nFiles, codeFiles } = autoResolveI18nConflicts(conflicted);
      if (i18nFiles.length > 0) touchedI18n = true;
      if (codeFiles.length > 0) {
        console.error("\nRebase paused on code conflicts:");
        for (const file of codeFiles) {
          console.error(`  - ${file}`);
        }
        console.error(
          "\nResolve these files, stage them with `git add`, then run:\n  pnpm run sync:upstream -- --continue",
        );
        process.exit(1);
      }
    }
    const cont = NodeChildProcess.spawnSync(
      "git",
      ["-c", "core.editor=true", "rebase", "--continue"],
      {
        stdio: "inherit",
      },
    );
    if (cont.status !== 0 && !isRebaseInProgress()) {
      throw new Error(`git rebase --continue failed with exit code ${cont.status}`);
    }
  }
  return touchedI18n;
}

function postUpdateVerification(oldBase, newBase, touchedI18n) {
  if (!skipInstall && oldBase && newBase && oldBase !== newBase) {
    const lockChanged =
      gitStatus(["diff", "--quiet", oldBase, newBase, "--", "pnpm-lock.yaml"]).status !== 0;
    if (lockChanged) {
      console.log("\npnpm-lock.yaml changed upstream; running `pnpm install`...");
      runPnpm(["install"]);
    }
  }

  if (touchedI18n) {
    console.log("\nRegenerating i18n translation catalogs...");
    runPnpm(["exec", "vp", "run", "-r", "i18n:generate"]);
    const dirtyI18n = git(["status", "--porcelain", "--", "apps/*/src/i18n/translations"]);
    if (dirtyI18n) {
      git(["add", "--", "apps/*/src/i18n/translations"]);
      git(["commit", "-m", "chore(i18n): regenerate translations after upstream sync"], {
        stdio: "inherit",
      });
    }
  }

  if (!skipTests) {
    console.log("\nRunning pool unit tests...");
    runPnpm(["exec", "vp", "test", "run", ...POOL_TEST_TARGETS]);
  }
}

function main() {
  if (continueRebase) {
    if (!isRebaseInProgress()) {
      console.log("No rebase in progress.");
      return;
    }
    const touchedI18n = finishRebaseLoop(false);
    postUpdateVerification(null, null, touchedI18n);
    console.log("\nUpstream sync complete.");
    return;
  }

  if (isRebaseInProgress()) {
    console.error("A rebase is already in progress. Run `pnpm run sync:upstream -- --continue`.");
    process.exit(1);
  }

  if (!dryRun && git(["status", "--porcelain"])) {
    console.error("Working tree has uncommitted changes. Commit or stash them before syncing.");
    process.exit(1);
  }

  ensureUpstreamRemote();
  console.log(`Fetching ${UPSTREAM_REMOTE}/${MAIN_BRANCH}...`);
  git(["fetch", UPSTREAM_REMOTE, MAIN_BRANCH], { stdio: "inherit" });

  const upstreamSha = git(["rev-parse", `${UPSTREAM_REMOTE}/${MAIN_BRANCH}`]);
  const currentBase = git(["merge-base", POOL_BRANCH, `${UPSTREAM_REMOTE}/${MAIN_BRANCH}`]);
  const behindCount = Number(
    git(["rev-list", "--count", `${POOL_BRANCH}..${UPSTREAM_REMOTE}/${MAIN_BRANCH}`]),
  );

  if (behindCount === 0) {
    console.log(
      `${POOL_BRANCH} is already up to date with ${UPSTREAM_REMOTE}/${MAIN_BRANCH} (${upstreamSha.slice(0, 9)}).`,
    );
    return;
  }

  console.log(
    `${UPSTREAM_REMOTE}/${MAIN_BRANCH} is ${behindCount} commit(s) ahead (${upstreamSha.slice(0, 9)}).`,
  );

  if (dryRun) {
    const tree = gitStatus([
      "merge-tree",
      "--write-tree",
      `--merge-base=${currentBase}`,
      `${UPSTREAM_REMOTE}/${MAIN_BRANCH}`,
      POOL_BRANCH,
    ]);
    if (tree.status === 0) {
      console.log("Dry run: rebase should apply cleanly with zero conflicts.");
    } else {
      const conflicts = (tree.stdout + "\n" + tree.stderr)
        .split(/\r?\n/)
        .filter((line) => line.startsWith("CONFLICT"));
      const codeConflicts = conflicts.filter((line) => !I18N_PATH_PATTERN.test(line));
      console.log(
        `Dry run: ${conflicts.length} conflict(s) predicted (${conflicts.length - codeConflicts.length} auto-resolvable i18n, ${codeConflicts.length} code):`,
      );
      for (const line of codeConflicts) {
        console.log(`  ${line}`);
      }
    }
    return;
  }

  // Enable git rerere so resolved conflicts are remembered across future updates.
  git(["config", "rerere.enabled", "true"]);

  const timestamp = new Date().toISOString().replace(/[:.]/g, "-").slice(0, 19);
  const backupBranch = `backup/pool-main-${timestamp}`;
  git(["branch", backupBranch, POOL_BRANCH]);
  console.log(`Created backup branch '${backupBranch}'.`);

  const currentBranch = git(["branch", "--show-current"]);
  if (currentBranch === MAIN_BRANCH) {
    git(["reset", "--hard", `${UPSTREAM_REMOTE}/${MAIN_BRANCH}`], { stdio: "inherit" });
    git(["checkout", POOL_BRANCH], { stdio: "inherit" });
  } else {
    git(["branch", "-f", MAIN_BRANCH, `${UPSTREAM_REMOTE}/${MAIN_BRANCH}`]);
    if (currentBranch !== POOL_BRANCH) {
      git(["checkout", POOL_BRANCH], { stdio: "inherit" });
    }
  }

  console.log(`Rebasing ${POOL_BRANCH} onto ${MAIN_BRANCH} (${upstreamSha.slice(0, 9)})...`);
  const rebase = NodeChildProcess.spawnSync("git", ["rebase", MAIN_BRANCH], { stdio: "inherit" });
  const touchedI18n = rebase.status !== 0 ? finishRebaseLoop(false) : false;

  postUpdateVerification(currentBase, upstreamSha, touchedI18n);
  console.log(
    `\nSuccessfully updated ${POOL_BRANCH} onto ${MAIN_BRANCH} (${upstreamSha.slice(0, 9)}).`,
  );
}

main();
