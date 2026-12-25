import * as NodeRuntime from "@effect/platform-node/NodeRuntime";
import * as NodeServices from "@effect/platform-node/NodeServices";
import * as Clock from "effect/Clock";
import * as Config from "effect/Config";
import * as Console from "effect/Console";
import * as Effect from "effect/Effect";
import * as FileSystem from "effect/FileSystem";
import * as Path from "effect/Path";
import * as Schema from "effect/Schema";
import * as Stream from "effect/Stream";
import * as Command from "effect/cli/Command";
import * as Flag from "effect/cli/Flag";
import * as ChildProcess from "effect/process/ChildProcess";
import * as ChildProcessSpawner from "effect/process/ChildProcessSpawner";

const encodeState = Schema.encodeEffect(Schema.fromJsonString(Schema.Unknown));
const sha = Schema.String.check(Schema.isPattern(/^[a-f0-9]{40}$/));
const build = Schema.Struct({ id: Schema.String.check(Schema.isPattern(/^\d{13}$/)), commit: sha });
const pendingSchema = Schema.fromJsonString(
  Schema.Struct({
    ...build.fields,
    upstream: sha,
    main: sha,
    published: sha,
    baseline: Schema.optional(build),
  }),
);
const releasesSchema = Schema.fromJsonString(Schema.Array(build));
const tests = [
  "packages/provider-core/src/server/usageLimits.test.ts",
  "packages/shared/src/accountPool",
  "apps/server/src/provider/ProviderPoolService.test.ts",
  "apps/server/src/orchestration-v2/ProviderPoolFailoverWorker.test.ts",
  "apps/server/src/orchestration-v2/ThreadMessageIntake.test.ts",
  "apps/server/src/provider/AntigravityProvider.test.ts",
  "apps/server/src/provider/Drivers/AntigravityDriver.test.ts",
  "apps/server/src/provider/antigravityUsageLimits.test.ts",
  "apps/server/src/provider/acp/AntigravityTurnOutcome.test.ts",
  "apps/web/src/providerInstances.pool.test.ts",
];

const execute = Effect.fn("pool.execute")(function* (
  cwd: string,
  command: string,
  args: string[],
  capture = false,
  allowed = [0],
) {
  const spawner = yield* ChildProcessSpawner.ChildProcessSpawner;
  return yield* Effect.scoped(
    Effect.gen(function* () {
      const child = yield* spawner.spawn(
        ChildProcess.make(command, args, {
          cwd,
          stdin: "ignore",
          stdout: capture ? "pipe" : "inherit",
          stderr: "inherit",
          env: { GIT_TERMINAL_PROMPT: "0", GIT_MERGE_AUTOEDIT: "no" },
          extendEnv: true,
        }),
      );
      const [out, code] = yield* Effect.all(
        [Stream.mkString(Stream.decodeText(child.stdout)), child.exitCode],
        { concurrency: 2 },
      );
      if (!allowed.includes(code))
        return yield* Effect.fail([command, ...args].join(" ") + " failed (" + code + ")");
      return { out: out.trim(), code: Number(code) };
    }),
  );
});
const git = (cwd: string, ...args: string[]) =>
  execute(cwd, "git", args, true).pipe(Effect.map((r) => r.out));
const clean = Effect.fn("pool.clean")(function* (cwd: string) {
  if (yield* git(cwd, "status", "--porcelain"))
    return yield* Effect.fail("Uncommitted files in " + cwd + ". Commit or stash your work first.");
});
const progress = Config.String("T3_POOL_PROGRESS").pipe(Config.withDefault("0"));
const report = Effect.fn("pool.report")(function* (stage: string) {
  if ((yield* progress) === "1") yield* Console.log("[pool-stage] " + stage);
});

const verify = Effect.fn("pool.verify")(function* (cwd: string, base: string, artifacts: string) {
  yield* clean(cwd);
  const pnpm = (...args: string[]) => execute(cwd, "pnpm", args).pipe(Effect.timeout("45 minutes"));
  yield* report("Install dependencies");
  yield* pnpm("install", "--frozen-lockfile");
  yield* report("Pool and Antigravity tests");
  yield* pnpm("exec", "vp", "test", "run", ...tests);
  yield* report("Changed-file checks");
  yield* pnpm("exec", "vp", "run", "check:changed", base, "--concurrency", "1");
  yield* report("Build desktop");
  yield* pnpm("run", "build:desktop");
  yield* report("Desktop launch test");
  const electron = yield* execute(
    cwd,
    "node",
    ["apps/desktop/scripts/ensure-electron-runtime.mjs"],
    true,
  );
  yield* execute(cwd, "node", [
    "scripts/smoke-desktop-app.ts",
    "--executable",
    electron.out.split(/\r?\n/).at(-1)!,
    "--app",
    "apps/desktop",
    "--artifacts-dir",
    artifacts,
  ]).pipe(Effect.timeout("5 minutes"));
  yield* clean(cwd);
});

export const update = Effect.fn("pool.update")(function* (root: string, mode: string) {
  const fs = yield* FileSystem.FileSystem;
  const path = yield* Path.Path;
  const dir = path.join(root, ".t3", "pool-updates");
  const pending = path.join(dir, "pending.json");
  const history = path.join(dir, "releases.json");
  const lock = path.join(dir, "sync.lock");
  const location = (id: string) => path.join(path.dirname(root), "t3-pool-" + id);
  yield* fs.makeDirectory(dir, { recursive: true });
  yield* Effect.acquireRelease(
    fs
      .makeDirectory(lock)
      .pipe(
        Effect.mapError(
          () =>
            "Cannot acquire " + lock + ". Check for an active update before removing a stale lock.",
        ),
      ),
    () => fs.remove(lock).pipe(Effect.orDie),
  );
  const save = Effect.fn("pool.save")(function* (file: string, value: unknown) {
    yield* fs.writeFileString(file + ".tmp", yield* encodeState(value));
    yield* fs.rename(file + ".tmp", file);
  });
  let releases = (yield* fs.exists(history))
    ? yield* Schema.decodeEffect(releasesSchema)(yield* fs.readFileString(history))
    : [];
  const validate = Effect.fn("pool.validate")(function* (id: string) {
    const cwd = location(id);
    if (
      !(yield* fs.exists(path.join(cwd, ".git"))) ||
      (yield* git(cwd, "rev-parse", "--path-format=absolute", "--git-common-dir")) !==
        (yield* git(root, "rev-parse", "--path-format=absolute", "--git-common-dir")) ||
      (yield* git(cwd, "branch", "--show-current"))
    )
      return yield* Effect.fail("Unexpected worktree at " + cwd);
    return cwd;
  });
  const remove = Effect.fn("pool.remove")(function* (id: string) {
    const cwd = yield* validate(id);
    if (yield* fs.exists(path.join(cwd, ".t3", "pool")))
      return yield* Effect.fail("Worktree contains pool data.");
    yield* git(root, "worktree", "remove", cwd);
  });
  if (mode === "rollback") {
    const [active, previous, ...older] = releases;
    if (!active || !previous)
      return yield* Effect.fail("No earlier verified build. No changes made.");
    const cwd = yield* validate(previous.id);
    yield* clean(cwd);
    if (
      (yield* git(cwd, "rev-parse", "HEAD")) !== previous.commit ||
      !(yield* fs.exists(path.join(cwd, "apps/desktop/dist-electron/main.cjs")))
    )
      return yield* Effect.fail("Previous build changed or missing.");
    yield* save(history, [previous, active, ...older]);
    return yield* Console.log(
      "Next launch uses " +
        previous.commit +
        ". Database and Git branches are unchanged. Run rollback again to switch back.",
    );
  }
  const attempt = (yield* fs.exists(pending))
    ? yield* Schema.decodeEffect(pendingSchema)(yield* fs.readFileString(pending))
    : undefined;
  if (mode === "abort") {
    if (!attempt) return yield* Effect.fail("No pending update.");
    const cwd = location(attempt.id);
    if (yield* fs.exists(cwd)) {
      yield* validate(attempt.id);
      if (releases.some((r) => r.id === attempt.id))
        return yield* Effect.fail("Already activated. Use --continue.");
      const head = yield* git(cwd, "rev-parse", "HEAD");
      if (head !== attempt.commit)
        yield* git(root, "update-ref", "refs/pool-recovery/" + attempt.id, head);
      const mergePath = yield* git(
        cwd,
        "rev-parse",
        "--path-format=absolute",
        "--git-path",
        "MERGE_HEAD",
      );
      if (yield* fs.exists(mergePath)) yield* git(cwd, "merge", "--abort");
      yield* remove(attempt.id);
    }
    if (attempt.baseline && !releases.some((r) => r.id === attempt.baseline?.id)) {
      yield* remove(attempt.baseline.id).pipe(
        Effect.catch(() => Console.warn("Retained rollback checkout.")),
      );
    }
    yield* fs.remove(pending);
    return yield* Console.log("Candidate abandoned. Published refs are unchanged.");
  }
  if (mode === "continue" && !attempt) return yield* Effect.fail("No pending update.");
  if (attempt && mode === "sync")
    return yield* Effect.fail(
      "Pending update at " + location(attempt.id) + ". Use --continue or --abort.",
    );
  const dashboard = (yield* progress) === "1" && mode !== "check";
  if (dashboard) {
    yield* Console.log(
      "[pool-plan] " + (releases.length || attempt?.baseline ? "single" : "double"),
    );
    yield* Effect.forkScoped(
      Effect.forever(Effect.sleep("1 second").pipe(Effect.andThen(Console.log("[pool-tick]")))),
    );
  }
  for (const [remote, repo] of [
    ["origin", "Axiom3D-YT/orbitdesk-pool"],
    ["upstream", "pingdotgg/t3code"],
  ] as const) {
    for (const flags of [[], ["--push"]]) {
      const url = yield* git(root, "remote", "get-url", ...flags, "--all", remote);
      if (
        !["https://github.com/" + repo, "git@github.com:" + repo].includes(
          url.replace(/\.git$/, ""),
        )
      )
        return yield* Effect.fail("Unexpected " + remote + " URL. Check git remote -v.");
    }
  }
  yield* git(root, "fetch", "--no-tags", "upstream", "refs/heads/main:refs/remotes/upstream/main");
  yield* git(
    root,
    "fetch",
    "--no-tags",
    "origin",
    "refs/heads/main:refs/remotes/origin/main",
    "refs/heads/pool-main:refs/remotes/origin/pool-main",
  );
  const ref = (name: string) => git(root, "rev-parse", name);
  const head = yield* ref("refs/heads/pool-main");
  const main = yield* ref("refs/heads/main");
  const upstream = attempt?.upstream ?? (yield* ref("refs/remotes/upstream/main"));
  const published = attempt?.published ?? (yield* ref("refs/remotes/origin/pool-main"));
  if (mode === "check") {
    const target = yield* ref("refs/remotes/upstream/main");
    yield* Console.log(
      "Upstream commits missing from pool-main: " +
        (yield* git(root, "rev-list", "--count", head + ".." + target)),
    );
    yield* Console.log(yield* git(root, "log", "-10", "--oneline", head + ".." + target));
    const tree = yield* execute(
      root,
      "git",
      ["merge-tree", "--write-tree", head, target],
      true,
      [0, 1],
    );
    return yield* Console.log(
      tree.code
        ? "Conflicts predicted:\n" + tree.out
        : "Clean merge predicted. Build and tests have not run.",
    );
  }
  const preflight = Effect.fn("pool.preflight")(function* () {
    if (
      (yield* git(root, "branch", "--show-current")) !== "pool-main" ||
      (yield* ref("HEAD")) !== head ||
      (yield* ref("refs/heads/main")) !== main
    )
      return yield* Effect.fail("Expected unchanged pool-main checkout and main ref.");
    yield* clean(root);
    for (const name of [
      "MERGE_HEAD",
      "CHERRY_PICK_HEAD",
      "REVERT_HEAD",
      "rebase-merge",
      "rebase-apply",
      "sequencer",
      "BISECT_LOG",
    ]) {
      if (
        yield* fs.exists(
          yield* git(root, "rev-parse", "--path-format=absolute", "--git-path", name),
        )
      )
        return yield* Effect.fail("Finish existing Git operation first: " + name);
    }
    if (
      (yield* git(root, "worktree", "list", "--porcelain"))
        .split(/\r?\n/)
        .includes("branch refs/heads/main")
    )
      return yield* Effect.fail("main is checked out elsewhere.");
  });
  yield* preflight();
  yield* git(root, "merge-base", "--is-ancestor", main, upstream);
  yield* git(root, "merge-base", "--is-ancestor", "origin/main", upstream);
  const id = attempt?.id ?? String(yield* Clock.currentTimeMillis);
  const cwd = location(id);
  if (!attempt) {
    yield* git(root, "merge-base", "--is-ancestor", "origin/pool-main", head);
    if (
      releases[0]?.commit === head &&
      main === upstream &&
      (yield* ref("origin/pool-main")) === head &&
      (yield* ref("origin/main")) === main &&
      (yield* execute(root, "git", ["merge-base", "--is-ancestor", upstream, head], true, [0, 1]))
        .code === 0
    )
      return yield* Console.log("Already verified and published.");
    yield* report("Prepare checkout");
    yield* git(root, "worktree", "add", "--detach", cwd, head);
    yield* save(pending, { id, commit: head, upstream, main, published });
    yield* Console.log("Isolated candidate: " + cwd);
    yield* execute(
      cwd,
      "git",
      [
        "-c",
        "rerere.enabled=true",
        "-c",
        "rerere.autoupdate=false",
        "merge",
        "--no-ff",
        "--no-edit",
        upstream,
      ],
      false,
      [0, 1],
    );
  }
  yield* report("Merge and validate");
  yield* validate(id);
  const conflicts = yield* git(cwd, "diff", "--name-only", "--diff-filter=U");
  if (conflicts)
    return yield* Effect.fail(
      "Resolve and git add these files in " +
        cwd +
        " then run orbitdesk\\sync-upstream.bat --continue, or discard the attempt with orbitdesk\\sync-upstream.bat --abort.\n" +
        conflicts,
    );
  const mergePath = yield* git(
    cwd,
    "rev-parse",
    "--path-format=absolute",
    "--git-path",
    "MERGE_HEAD",
  );
  if (yield* fs.exists(mergePath)) {
    if ((yield* git(cwd, "rev-parse", "MERGE_HEAD")) !== upstream)
      return yield* Effect.fail("Unexpected merge target.");
    yield* git(cwd, "diff", "--exit-code");
    yield* git(cwd, "diff", "--cached", "--check");
    yield* git(cwd, "-c", "rerere.enabled=true", "commit", "--no-edit");
  }
  const candidate = yield* git(cwd, "rev-parse", "HEAD");
  const original = attempt?.commit ?? head;
  if (
    (head !== original && head !== candidate) ||
    (attempt && main !== attempt.main && main !== upstream)
  )
    return yield* Effect.fail("Local branches moved during update. Inspect before restarting.");
  for (const ancestor of [original, upstream, "origin/pool-main"])
    yield* git(root, "merge-base", "--is-ancestor", ancestor, candidate);
  // Compare the entire outgoing delta, including upstream changes and unpublished local fixes.
  yield* verify(cwd, published, path.join(dir, id));
  // On the first upgrade there is no recorded build to roll back to.
  if (attempt?.baseline && !releases.length) {
    const previous = yield* validate(attempt.baseline.id);
    yield* clean(previous);
    if (
      (yield* git(previous, "rev-parse", "HEAD")) !== original ||
      !(yield* fs.exists(path.join(previous, "apps/desktop/dist-electron/main.cjs")))
    )
      return yield* Effect.fail("Rollback build changed. Abort and restart the sync.");
    releases = [attempt.baseline];
  } else if (!releases.length && candidate !== original) {
    const baseline = String(yield* Clock.currentTimeMillis);
    const previous = location(baseline);
    yield* Console.log("Preparing the first rollback build at " + previous);
    yield* git(root, "worktree", "add", "--detach", previous, original);
    yield* verify(previous, published, path.join(dir, baseline)).pipe(
      Effect.onError(() =>
        remove(baseline).pipe(Effect.catch(() => Console.warn("Retained " + previous))),
      ),
    );
    const fallback = { id: baseline, commit: original };
    releases = [fallback];
    yield* save(pending, { id, commit: original, upstream, main, published, baseline: fallback });
  }
  yield* preflight();
  if ((yield* git(cwd, "rev-parse", "HEAD")) !== candidate)
    return yield* Effect.fail("Candidate changed during verification.");
  yield* git(root, "update-ref", "refs/pool-backups/" + id, original);
  if (dashboard) yield* Console.log("[pool-final] Publish both branches");
  yield* execute(root, "git", [
    "push",
    "--atomic",
    "origin",
    upstream + ":refs/heads/main",
    candidate + ":refs/heads/pool-main",
  ]);
  yield* preflight();
  if (dashboard) yield* Console.log("[pool-final] Activate and clean up");
  yield* git(root, "merge", "--ff-only", candidate);
  yield* git(root, "update-ref", "refs/heads/main", upstream, main);
  const builds = [{ id, commit: candidate }, ...releases.filter((r) => r.id !== id)];
  yield* save(history, builds.slice(0, 3));
  yield* fs.remove(pending);
  for (const old of builds.slice(3)) {
    yield* Effect.gen(function* () {
      const oldDir = yield* validate(old.id);
      if ((yield* git(oldDir, "rev-parse", "HEAD")) !== old.commit)
        return yield* Effect.fail("Changed checkout.");
      yield* remove(old.id);
    }).pipe(
      Effect.catch(() => Console.warn("Retained busy or modified worktree " + location(old.id))),
    );
  }
  const backups = yield* git(
    root,
    "for-each-ref",
    "--sort=-refname",
    "--format=%(refname)",
    "refs/pool-backups/",
  );
  for (const backup of backups
    .split(/\r?\n/)
    .filter((name) => /^refs\/pool-backups\/\d{13}$/.test(name))
    .slice(3)) {
    yield* git(root, "update-ref", "-d", backup);
  }
  yield* Console.log(
    "Verified and published " + candidate + ". Restart with orbitdesk\\start-pool.bat.",
  );
});

const command = Command.make(
  "sync-upstream",
  {
    check: Flag.Boolean("dry-run").pipe(Flag.withDefault(false)),
    resume: Flag.Boolean("continue").pipe(Flag.withDefault(false)),
    abort: Flag.Boolean("abort").pipe(Flag.withDefault(false)),
    rollback: Flag.Boolean("rollback").pipe(Flag.withDefault(false)),
  },
  ({ check, resume, abort, rollback }) =>
    Effect.gen(function* () {
      if ([check, resume, abort, rollback].filter(Boolean).length > 1)
        return yield* Effect.fail("Choose one operation.");
      const path = yield* Path.Path;
      yield* update(
        path.resolve("."),
        check ? "check" : resume ? "continue" : abort ? "abort" : rollback ? "rollback" : "sync",
      );
    }).pipe(Effect.scoped),
);
if (import.meta.main)
  Command.run(command, { version: "1.0.0" }).pipe(
    Effect.provide(NodeServices.layer),
    NodeRuntime.runMain,
  );
