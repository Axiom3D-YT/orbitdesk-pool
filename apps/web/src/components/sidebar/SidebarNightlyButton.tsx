import { useAtomValue } from "@effect/atom-react";
import { EnvironmentId } from "@t3tools/contracts/baseSchemas";
import * as Atom from "effect/reactivity/Atom";
import { useGT } from "gt-react";
import { MoonIcon } from "lucide-react";
import { type MouseEvent as ReactMouseEvent, useEffect, useRef, useState } from "react";

import { SidebarMenuButton, SidebarMenuItem } from "~/components/ui/sidebar";
import { contextMenuSourceOf } from "~/contextMenuSource";
import { readLocalApi } from "~/localApi";
import { environmentIdsKey } from "~/state/environmentAtomList";
import { useEnvironments } from "~/state/environments";
import { environmentThreadShells } from "~/state/threads";

interface GitHubReleaseSummary {
  readonly tag_name: string;
  readonly published_at: string;
  readonly html_url: string;
  readonly draft?: boolean;
}

interface NightlyStatus {
  readonly hasNewNightly: boolean;
  readonly nightlyTag: string | null;
  readonly url: string;
}

const UPSTREAM_RELEASES_URL = "https://api.github.com/repos/pingdotgg/t3code/releases?per_page=5";
const FORK_RELEASES_URL =
  "https://api.github.com/repos/Axiom3D-YT/orbitdesk-pool/releases?per_page=5";
const ACTIONS_URL = "https://github.com/Axiom3D-YT/orbitdesk-pool/actions/workflows/orbitdesk.yml";
const POLL_INTERVAL_MS = 30 * 60 * 1000;

const isThreadRunning = (status: string) =>
  status === "preparing" || status === "starting" || status === "running";

const runningThreadCountAtom = Atom.family((environmentIds: string) =>
  Atom.make((get) =>
    environmentIds
      .split("\n")
      .filter((id) => id !== "")
      .reduce(
        (count, id) =>
          count +
          get(environmentThreadShells.environmentThreadsAtom(EnvironmentId.make(id))).filter(
            (thread) => isThreadRunning(thread.status),
          ).length,
        0,
      ),
  ).pipe(Atom.withLabel(`nightly-button-running-threads:${environmentIds}`)),
);

async function fetchReleases(url: string, signal?: AbortSignal): Promise<GitHubReleaseSummary[]> {
  const response = await fetch(url, {
    headers: { Accept: "application/vnd.github+json" },
    ...(signal ? { signal } : {}),
  });
  if (!response.ok) return [];
  const data: unknown = await response.json();
  return Array.isArray(data) ? (data as GitHubReleaseSummary[]) : [];
}

async function fetchNightlyStatus(signal?: AbortSignal): Promise<NightlyStatus | null> {
  try {
    const [upstream, fork] = await Promise.all([
      fetchReleases(UPSTREAM_RELEASES_URL, signal),
      fetchReleases(FORK_RELEASES_URL, signal),
    ]);

    const latestNightly = upstream.find((rel) => !rel.draft && /^v.+-nightly\./.test(rel.tag_name));
    const latestFork = fork.find((rel) => !rel.draft && rel.tag_name.startsWith("orbitdesk-"));
    if (!latestNightly) return null;

    const nightlyMs = Date.parse(latestNightly.published_at);
    const forkMs = latestFork ? Date.parse(latestFork.published_at) : 0;
    return {
      hasNewNightly: Number.isFinite(nightlyMs) && nightlyMs > forkMs,
      nightlyTag: latestNightly.tag_name,
      url: ACTIONS_URL,
    };
  } catch {
    return null;
  }
}

async function triggerRestart() {
  const bridge = window.desktopBridge;
  if (bridge) {
    try {
      const updateState = await bridge.getUpdateState();
      if (updateState.status === "downloaded") {
        await bridge.installUpdate();
        return;
      }
    } catch {
      // Fall through to plain relaunch if update state check fails.
    }
    if (bridge.relaunchApp) {
      await bridge.relaunchApp();
      return;
    }
  }
  window.location.reload();
}

export function SidebarNightlyButton() {
  const gt = useGT();
  const { environments } = useEnvironments();
  const environmentIds = environmentIdsKey(environments.map(({ environmentId }) => environmentId));
  const runningThreadCount = useAtomValue(runningThreadCountAtom(environmentIds));
  const [restartWhenIdle, setRestartWhenIdle] = useState(false);
  const restartTriggeredRef = useRef(false);

  const [status, setStatus] = useState<NightlyStatus>({
    hasNewNightly: false,
    nightlyTag: null,
    url: ACTIONS_URL,
  });

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- poll GitHub Releases API for new upstream nightly tags
  useEffect(() => {
    let active = true;
    const controller = new AbortController();

    const check = async () => {
      const next = await fetchNightlyStatus(controller.signal);
      if (active && next) setStatus(next);
    };

    void check();
    const timer = window.setInterval(() => void check(), POLL_INTERVAL_MS);
    return () => {
      active = false;
      controller.abort();
      window.clearInterval(timer);
    };
  }, []);

  // oxlint-disable-next-line t3code/no-unreasoned-state-sync -- relaunch app or reload once all running agents go idle
  useEffect(() => {
    if (!restartWhenIdle) {
      restartTriggeredRef.current = false;
      return;
    }
    if (runningThreadCount > 0 || restartTriggeredRef.current) return;
    restartTriggeredRef.current = true;
    void triggerRestart();
  }, [restartWhenIdle, runningThreadCount]);

  const handleContextMenu = async (event: ReactMouseEvent<HTMLButtonElement>) => {
    event.preventDefault();
    event.stopPropagation();
    const api = readLocalApi();
    if (!api) return;

    const restartWhenIdleLabel =
      runningThreadCount > 0
        ? gt`Restart when all agents are idle (${{ count: runningThreadCount }} running)`
        : gt`Restart when all agents are idle`;

    const action = await api.contextMenu.show(
      [
        {
          id: "open-actions",
          label: gt`Open OrbitDesk Actions`,
        },
        {
          id: "check-now",
          label: gt`Check nightly status now`,
        },
        {
          id: "restart-now",
          label: window.desktopBridge ? gt`Restart OrbitDesk now` : gt`Reload app now`,
          separatorBefore: true,
        },
        {
          id: "restart-when-idle",
          label: restartWhenIdleLabel,
          checked: restartWhenIdle,
        },
      ],
      { x: event.clientX, y: event.clientY },
      contextMenuSourceOf(event),
    );

    if (action === "open-actions") {
      window.open(status.url, "_blank", "noopener,noreferrer");
    } else if (action === "check-now") {
      const next = await fetchNightlyStatus();
      if (next) setStatus(next);
    } else if (action === "restart-now") {
      void triggerRestart();
    } else if (action === "restart-when-idle") {
      setRestartWhenIdle((prev) => !prev);
    }
  };

  const label = restartWhenIdle
    ? gt`Waiting for ${{ count: runningThreadCount }} running agents to go idle before restarting`
    : status.hasNewNightly
      ? gt`New upstream nightly out: ${{ tag: status.nightlyTag ?? "" }}`
      : status.nightlyTag
        ? gt`Up to date with nightly ${{ tag: status.nightlyTag }}`
        : gt`Upstream nightly status`;

  return (
    <SidebarMenuItem>
      <SidebarMenuButton
        size="icon"
        aria-label={label}
        tooltip={label}
        onClick={() => {
          window.open(status.url, "_blank", "noopener,noreferrer");
        }}
        onContextMenu={(event) => {
          void handleContextMenu(event);
        }}
      >
        <MoonIcon />
        {restartWhenIdle ? (
          <span
            aria-hidden
            className="absolute right-1 top-1 size-2 rounded-full bg-warning ring-2 ring-sidebar"
          />
        ) : status.hasNewNightly ? (
          <span
            aria-hidden
            className="absolute right-1 top-1 size-2 rounded-full bg-primary ring-2 ring-sidebar"
          />
        ) : null}
      </SidebarMenuButton>
    </SidebarMenuItem>
  );
}
