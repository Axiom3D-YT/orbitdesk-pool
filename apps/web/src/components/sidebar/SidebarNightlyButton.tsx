import { useGT } from "gt-react";
import { MoonIcon } from "lucide-react";
import { useEffect, useState } from "react";

import { SidebarMenuButton, SidebarMenuItem } from "~/components/ui/sidebar";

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

async function fetchReleases(url: string, signal: AbortSignal): Promise<GitHubReleaseSummary[]> {
  const response = await fetch(url, {
    headers: { Accept: "application/vnd.github+json" },
    signal,
  });
  if (!response.ok) return [];
  const data: unknown = await response.json();
  return Array.isArray(data) ? (data as GitHubReleaseSummary[]) : [];
}

export function SidebarNightlyButton() {
  const gt = useGT();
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
      try {
        const [upstream, fork] = await Promise.all([
          fetchReleases(UPSTREAM_RELEASES_URL, controller.signal),
          fetchReleases(FORK_RELEASES_URL, controller.signal),
        ]);
        if (!active) return;

        const latestNightly = upstream.find(
          (rel) => !rel.draft && /^v.+-nightly\./.test(rel.tag_name),
        );
        const latestFork = fork.find((rel) => !rel.draft && rel.tag_name.startsWith("orbitdesk-"));
        if (!latestNightly) return;

        const nightlyMs = Date.parse(latestNightly.published_at);
        const forkMs = latestFork ? Date.parse(latestFork.published_at) : 0;
        setStatus({
          hasNewNightly: Number.isFinite(nightlyMs) && nightlyMs > forkMs,
          nightlyTag: latestNightly.tag_name,
          url: ACTIONS_URL,
        });
      } catch {
        // Ignore transient network or rate-limit errors.
      }
    };

    void check();
    const timer = window.setInterval(() => void check(), POLL_INTERVAL_MS);
    return () => {
      active = false;
      controller.abort();
      window.clearInterval(timer);
    };
  }, []);

  const label = status.hasNewNightly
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
      >
        <MoonIcon />
        {status.hasNewNightly ? (
          <span
            aria-hidden
            className="absolute right-1 top-1 size-2 rounded-full bg-primary ring-2 ring-sidebar"
          />
        ) : null}
      </SidebarMenuButton>
    </SidebarMenuItem>
  );
}
