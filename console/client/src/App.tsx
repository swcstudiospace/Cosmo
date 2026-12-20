import { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState, type CSSProperties, type FormEvent, type ReactNode } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { SafeAreaTopScrim } from "@hatch/space-sdk/client";
import { actionFields } from "@hatch/space-sdk/fields" with { type: "macro" };
import type { Actions } from "../../server/src/actions";
import { api, type ApiResponse } from "./api";

const FIELDS = actionFields<typeof Actions>();

type TaskSummary = ApiResponse<typeof api, "listTasks">["tasks"][number];
type TaskDetailData = ApiResponse<typeof api, "getTask">;
type Wave = TaskDetailData["waves"][number];
type Entry = TaskDetailData["entries"][number];
type WaveStatus = Wave["status"];
type TaskStatus = TaskSummary["status"];
type FleetDigestData = ApiResponse<typeof api, "getFleetDigest">["digest"];
type DigestPeriod = "today" | "last24h";
type EvidenceItem = Entry["evidence"][number];
type EvidenceKind = EvidenceItem["kind"];
type VerificationReport = ApiResponse<typeof api, "runVerification">["report"];
type VerificationClaim = VerificationReport["claims"][number];
type DecisionItem = ApiResponse<typeof api, "listDecisions">["decisions"][number];
type ProbeStatusData = ApiResponse<typeof api, "getProbeStatus">;
type ProbeData = NonNullable<ProbeStatusData["latest"]>;
type ProbeCheckItem = ProbeData["checks"][number];
type StatusPageData = ApiResponse<typeof api, "getStatusPage">["page"];
type BridgeChannel = ApiResponse<typeof api, "getBridgeStatus">["channels"][number];
type SubscriptionItem = ApiResponse<typeof api, "listSubscriptions">["subscriptions"][number];
type SubscriptionFeedData = ApiResponse<typeof api, "getSubscriptionFeed">;
type PostmortemData = ApiResponse<typeof api, "generatePostmortem">["postmortem"];
type PatternClusterItem = ApiResponse<typeof api, "minePatterns">["clusters"][number];
type PatternsData = ApiResponse<typeof api, "minePatterns">;
type DashboardItem = ApiResponse<typeof api, "listDashboards">["dashboards"][number];
type DashboardWidgetKind = DashboardItem["widgets"][number];
type ApiSurfaceData = ApiResponse<typeof api, "getApiSurface">["surface"];
type ProgrammePackData = ApiResponse<typeof api, "getProgrammePack">["pack"];
type TemplateItem = ApiResponse<typeof api, "listTemplates">["templates"][number];
type TemplateShapeKind = TemplateItem["shape"];
type SelfAuditData = ApiResponse<typeof api, "runSelfAudit">["report"];
type BusStatsData = ApiResponse<typeof api, "getBusStats">;
type TransportStatusData = ApiResponse<typeof api, "getTransportStatus">;
type TransportStatusRecordItem = Extract<
  TransportStatusData,
  { recorded: true }
>["status"];
type SlashLibraryData = ApiResponse<typeof api, "getSlashLibrary">;
type SlashLibraryRecordItem = Extract<
  SlashLibraryData,
  { recorded: true }
>["library"];
type SlashLibrarySourceItem = SlashLibraryRecordItem["sources"][number];
type VendoredRegistriesData = ApiResponse<typeof api, "getVendoredRegistries">;
type VendoredRegistryItem = VendoredRegistriesData["registries"][number];
type ToolStatusData = ApiResponse<typeof api, "getToolStatus">;
type ToolStatusItem = ToolStatusData["tools"][number];
type ToolStatusKind = ToolStatusItem["effectiveStatus"];
type SwarmStatusData = ApiResponse<typeof api, "getSwarmStatus">;
type SwarmCorrelationItem = SwarmStatusData["correlations"][number];
type SwarmSnapshotItem = SwarmCorrelationItem["latest"];
type SwarmLinkItem = ApiResponse<typeof api, "listSwarmLinks">["links"][number];
type RepoTreeData = ApiResponse<typeof api, "getRepoTree">;
type RepoTreeItem = NonNullable<RepoTreeData["tree"]>;
type RepoTreeEntryItem = RepoTreeItem["entries"][number];
type RepoFileData = ApiResponse<typeof api, "getRepoFile">;
type RepoFileItem = Extract<RepoFileData, { recorded: true }>["file"];
type TerminalRequestsData = ApiResponse<typeof api, "listTerminalRequests">;
type TerminalRequestItem = TerminalRequestsData["requests"][number];
type TerminalStatusKind = TerminalRequestItem["status"];
type CiStatusData = ApiResponse<typeof api, "getCiStatus">;
type CiGroupItem = CiStatusData["groups"][number];
type CiSnapshotItem = CiGroupItem["latest"];
type UpliftSessionsData = ApiResponse<typeof api, "listUpliftSessions">;
type UpliftSessionItem = UpliftSessionsData["sessions"][number];
type UpliftGraphData = ApiResponse<typeof api, "getUpliftGraph">;
type UpliftSnapshotItem = NonNullable<UpliftGraphData["snapshot"]>;
type UpliftNodeItem = UpliftSnapshotItem["nodes"][number];
type SubstrateLinkItem = ApiResponse<typeof api, "listSubstrateLinks">["links"][number];
type SubstrateEventsData = ApiResponse<typeof api, "getSubstrateEvents">;
type SubstrateEventItem = SubstrateEventsData["events"][number];
type LaneStatusData = ApiResponse<typeof api, "getLaneStatus">;
type LaneQueueItem = LaneStatusData["queues"][number];
type BusSchemaData = ApiResponse<typeof api, "getEventSchema">;
type BusEventItem = ApiResponse<typeof api, "readEvents">["events"][number];
type DeadLetterItem = ApiResponse<typeof api, "getDeadLetters">["deadLetters"][number];
type BusHealthData = ApiResponse<typeof api, "getBusHealth">;
type ConsumerItem = BusHealthData["consumers"][number];
type ConsumerRuleItem = ApiResponse<typeof api, "listConsumerRules">["rules"][number];
type RunConsumersData = ApiResponse<typeof api, "runConsumers">;
type VoiceBriefingData = ApiResponse<typeof api, "getVoiceBriefingScript">;
type IssueTreeData = ApiResponse<typeof api, "getIssueTree">;
type IssueTreeItem = Extract<IssueTreeData, { recorded: true }>["tree"];
type IssueTreeNodeItem = IssueTreeItem["issues"][number];

type ListView =
  | "programmes"
  | "board"
  | "fleet"
  | "telemetry"
  | "search"
  | "enterprise"
  | "timeline"
  | "anomalies"
  | "dependencies"
  | "approvals"
  | "budgets"
  | "digest"
  | "verify"
  | "decisions"
  | "health"
  | "bushealth"
  | "bridges"
  | "subscriptions"
  | "patterns"
  | "dashboards"
  | "templates"
  | "commands"
  | "uplift"
  | "ide"
  | "api";

// — Wave 23: view preferences, keyboard shortcuts, focus mode ————————————
// Wave 24 adds timeMode to the same persisted prefs: entry times render
// absolute ("17 Dec, 4:28 pm") or relative ("12m ago") app-wide.
type Density = "comfortable" | "dense";
type FontSize = "s" | "m" | "l";
type TimeMode = "absolute" | "relative";
type ViewPrefs = { density: Density; fontSize: FontSize; timeMode: TimeMode };

// True when a key event lands in a text field: navigation shortcuts stay
// silent there (Escape and Cmd/Ctrl+K are handled before this check).
function isTypingTarget(target: EventTarget | null): boolean {
  if (!(target instanceof HTMLElement)) return false;
  const tag = target.tagName;
  return tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT" || target.isContentEditable;
}

// The g-chord view-jump map. The shortcuts overlay renders this same list,
// so the documentation cannot drift from the behaviour.
const G_JUMPS: { key: string; view: ListView; label: string }[] = [
  { key: "f", view: "fleet", label: "Fleet" },
  { key: "t", view: "programmes", label: "Programmes (task list)" },
  { key: "b", view: "board", label: "Board" },
  { key: "h", view: "health", label: "Health" },
  { key: "a", view: "approvals", label: "Approvals" },
  { key: "d", view: "digest", label: "Digest" },
  { key: "e", view: "enterprise", label: "Enterprise" },
  { key: "s", view: "search", label: "Search" },
];

const VIEW_PREFS_KEY = "ath-view-prefs-v1";

function loadViewPrefs(): ViewPrefs {
  // Default density is dense (Wave 23 terminal treatment). Preferences
  // persist in this browser's local storage when it is available; where
  // it is not (private mode, blocked storage) they live in component
  // state for the session only — the Display control says which.
  try {
    const raw = window.localStorage.getItem(VIEW_PREFS_KEY);
    if (raw) {
      const parsed = JSON.parse(raw) as Partial<ViewPrefs>;
      return {
        density: parsed.density === "comfortable" ? "comfortable" : "dense",
        fontSize:
          parsed.fontSize === "s" || parsed.fontSize === "l" ? parsed.fontSize : "m",
        timeMode: parsed.timeMode === "relative" ? "relative" : "absolute",
      };
    }
  } catch {
    // fall through to defaults
  }
  return { density: "dense", fontSize: "m", timeMode: "absolute" };
}

function viewPrefsPersist(): boolean {
  try {
    const probe = `${VIEW_PREFS_KEY}-probe`;
    window.localStorage.setItem(probe, "1");
    window.localStorage.removeItem(probe);
    return true;
  } catch {
    return false;
  }
}

const EVIDENCE_KINDS: EvidenceKind[] = ["receipt", "ci", "pr", "link", "other"];
const EVIDENCE_KIND_LABELS: Record<EvidenceKind, string> = {
  receipt: "Receipt",
  ci: "CI",
  pr: "PR",
  link: "Link",
  other: "Other",
};

const WAVE_STATUSES: WaveStatus[] = ["pending", "running", "done", "blocked"];

function statusColor(status: TaskStatus | WaveStatus): string {
  switch (status) {
    case "done":
      return "var(--accent)";
    case "running":
      return "var(--warn)";
    case "blocked":
      return "var(--danger)";
    default:
      return "var(--dim)";
  }
}

function formatTime(iso: string): string {
  return new Date(iso).toLocaleString("en-AU", {
    day: "numeric",
    month: "short",
    hour: "numeric",
    minute: "2-digit",
  });
}

// — Wave 24: entry timestamps, absolute or relative ———————————————————————
// The mode rides the Wave 23 view prefs through context so every entry
// surface (thread, call tree, hover cards) reads the same setting without
// prop drilling. Relative labels are minute-grained and re-render on the
// views' own poll/push refresh cadence.
const TimeModeContext = createContext<TimeMode>("absolute");

function formatRelativeTime(iso: string): string {
  const then = new Date(iso).getTime();
  const diffMs = Date.now() - then;
  if (Number.isNaN(then)) return formatTime(iso);
  // A far-future timestamp is clock skew, not "just now" (PR #135
  // review F-72): show the absolute time so the skew is visible.
  if (diffMs < -45_000) return formatTime(iso);
  if (diffMs < 45_000) return "just now";
  const minutes = Math.floor(diffMs / 60_000);
  if (minutes < 60) return `${Math.max(1, minutes)}m ago`;
  const hours = Math.floor(minutes / 60);
  if (hours < 24) return `${hours}h ago`;
  const days = Math.floor(hours / 24);
  if (days < 7) return `${days}d ago`;
  return formatTime(iso);
}

function formatEntryTime(iso: string, mode: TimeMode): string {
  return mode === "relative" ? formatRelativeTime(iso) : formatTime(iso);
}

function formatClock(date: Date): string {
  return date.toLocaleTimeString("en-AU", { hour: "numeric", minute: "2-digit", second: "2-digit" });
}

function formatAgeMinutes(minutes: number): string {
  if (minutes < 60) return `${minutes}m`;
  const h = Math.floor(minutes / 60);
  const m = minutes % 60;
  return `${h}h ${m}m`;
}

type Liveness = TaskSummary["liveness"];

function livenessColor(state: Liveness["state"]): string {
  switch (state) {
    case "live":
      return "var(--accent)";
    case "feed-dark":
      return "var(--warn)";
    case "stalled":
      return "var(--danger)";
    default:
      return "var(--dim)";
  }
}

function livenessLabel(state: Liveness["state"]): string {
  switch (state) {
    case "live":
      return "LIVE";
    case "quiet":
      return "QUIET";
    case "feed-dark":
      return "FEED DARK";
    case "stalled":
      return "STALLED";
    default:
      return "N/A";
  }
}

type TrackerSync = TaskSummary["trackerSync"];

function TrackerConflictBadge({ trackerSync }: { trackerSync: TrackerSync }) {
  if (!trackerSync || trackerSync.verdict !== "conflict") return null;
  return (
    <p className="mt-2">
      <span
        className="inline-flex items-center gap-1.5 rounded-full px-2.5 py-1 text-xs font-bold"
        style={{ background: "var(--danger)", color: "#2b0606" }}
        role="status"
        aria-label="Tracker conflict"
      >
        CONFLICT
      </span>
      <span className="ml-2 text-xs text-[var(--dim)]">External tracker drift detected</span>
    </p>
  );
}

function ExternalTrackersPanel({ trackerSync }: { trackerSync: TrackerSync }) {
  if (!trackerSync) return null;
  const isConflict = trackerSync.verdict === "conflict";
  const isInSync = trackerSync.verdict === "in-sync";
  return (
    <div
      className="mt-3 rounded-[var(--radius)] border px-3.5 py-2.5"
      style={{
        background: "var(--surface)",
        borderColor: isConflict ? "var(--danger)" : "var(--border)",
      }}
      role="status"
      aria-label={`External trackers: ${trackerSync.verdict}`}
    >
      <p className="flex flex-wrap items-center gap-x-2.5 gap-y-1 text-sm">
        <span className="font-bold">External trackers</span>
        {isConflict ? (
          <span
            className="inline-flex items-center rounded-full px-2.5 py-0.5 text-xs font-bold"
            style={{ background: "var(--danger)", color: "#2b0606" }}
          >
            CONFLICT
          </span>
        ) : isInSync ? (
          <span
            className="inline-flex items-center rounded-full px-2.5 py-0.5 text-xs font-semibold"
            style={{ color: "var(--accent)", border: "1px solid var(--accent)" }}
          >
            in sync
          </span>
        ) : (
          <span
            className="inline-flex items-center rounded-full px-2.5 py-0.5 text-xs font-semibold text-[var(--dim)]"
            style={{ border: "1px solid var(--border)" }}
          >
            {trackerSync.verdict}
          </span>
        )}
        <span className="text-xs text-[var(--dim)]">
          Last checked {formatTime(trackerSync.checkedAt)}
        </span>
      </p>
      <div className="mt-2 flex flex-wrap gap-2">
        {trackerSync.linear ? (
          trackerSync.linear.url ? (
            <a
              href={trackerSync.linear.url}
              target="_blank"
              rel="noreferrer"
              className="inline-flex items-center gap-1.5 rounded-full border px-2.5 py-1 text-[13px] font-medium"
              style={{ borderColor: "var(--border)", background: "var(--surface-2)", color: "var(--text)" }}
              aria-label={`Linear issue ${trackerSync.linear.issueId}, status ${trackerSync.linear.status}`}
            >
              Linear · {trackerSync.linear.issueId} · {trackerSync.linear.status}
              {trackerSync.linear.statusType ? ` (${trackerSync.linear.statusType})` : ""}
            </a>
          ) : (
            <span
              className="inline-flex items-center gap-1.5 rounded-full border px-2.5 py-1 text-[13px] font-medium"
              style={{ borderColor: "var(--border)", background: "var(--surface-2)" }}
            >
              Linear · {trackerSync.linear.issueId} · {trackerSync.linear.status}
              {trackerSync.linear.statusType ? ` (${trackerSync.linear.statusType})` : ""}
            </span>
          )
        ) : (
          <span className="inline-flex items-center rounded-full border px-2.5 py-1 text-[13px] text-[var(--dim)]" style={{ borderColor: "var(--border)" }}>
            Linear · not linked
          </span>
        )}
        {trackerSync.notion ? (
          trackerSync.notion.url ? (
            <a
              href={trackerSync.notion.url}
              target="_blank"
              rel="noreferrer"
              className="inline-flex items-center gap-1.5 rounded-full border px-2.5 py-1 text-[13px] font-medium"
              style={{ borderColor: "var(--border)", background: "var(--surface-2)", color: "var(--text)" }}
              aria-label={`Notion page ${trackerSync.notion.title}`}
            >
              Notion · {trackerSync.notion.title}
            </a>
          ) : (
            <span
              className="inline-flex items-center gap-1.5 rounded-full border px-2.5 py-1 text-[13px] font-medium"
              style={{ borderColor: "var(--border)", background: "var(--surface-2)" }}
            >
              Notion · {trackerSync.notion.title}
            </span>
          )
        ) : (
          <span className="inline-flex items-center rounded-full border px-2.5 py-1 text-[13px] text-[var(--dim)]" style={{ borderColor: "var(--border)" }}>
            Notion · not linked
          </span>
        )}
      </div>
      {trackerSync.note && (
        <p className="mt-2 text-[13px] text-[var(--dim)]">{trackerSync.note}</p>
      )}
    </div>
  );
}

// Amber / red staleness badges for the task list. "live" tasks keep the
// existing pulsing current-activity indicator, so they get no badge here.
function LivenessBadge({ liveness }: { liveness: Liveness }) {
  if (liveness.state !== "feed-dark" && liveness.state !== "stalled") return null;
  const isStalled = liveness.state === "stalled";
  return (
    <p className="mt-2">
      <span
        className="inline-flex items-center gap-1.5 rounded-full px-2.5 py-1 text-xs font-bold"
        style={{
          background: isStalled ? "var(--danger)" : "var(--warn)",
          color: isStalled ? "#2b0606" : "#241a02",
        }}
        role="status"
      >
        {isStalled ? "STALLED" : "FEED DARK"} · {formatAgeMinutes(liveness.ageMinutes)} since last
        activity
      </span>
    </p>
  );
}

function formatDuration(ms: number): string {
  if (ms < 1000) return `${ms}ms`;
  const s = Math.floor(ms / 1000);
  if (s < 60) return `${s}s`;
  const m = Math.floor(s / 60);
  const rem = s % 60;
  if (m < 60) return `${m}m ${rem}s`;
  const h = Math.floor(m / 60);
  return `${h}h ${m % 60}m`;
}

type TelemetryResponse = ApiResponse<typeof api, "getTelemetry">;
type TaskTelemetry = NonNullable<TelemetryResponse["task"]>;
type FleetData = NonNullable<TelemetryResponse["fleet"]>;

function formatErrorRate(rate: number | null): string {
  if (rate === null) return "—";
  return `${(rate * 100).toFixed(1)}%`;
}

function formatSpanHours(hours: number): string {
  if (hours <= 0) return "0h";
  if (hours < 1) return `${Math.round(hours * 60)}m`;
  return `${hours.toFixed(1)}h`;
}

function TelemetryPanel({ telemetry }: { telemetry: TaskTelemetry }) {
  const tc = telemetry.toolCalls;
  return (
    <div
      className="mt-3 rounded-[var(--radius)] border px-3.5 py-3"
      style={{ background: "var(--surface)", borderColor: "var(--border)" }}
      role="region"
      aria-label="Telemetry"
    >
      <p className="flex flex-wrap items-center gap-x-2.5 gap-y-1 text-sm">
        <span className="font-bold">Telemetry</span>
        <span className="text-xs text-[var(--dim)]">
          Computed from the logged entry record
        </span>
      </p>

      <div className="mt-3 grid grid-cols-2 gap-3 sm:grid-cols-4">
        <div>
          <p className="text-xs text-[var(--dim)]">Tool calls</p>
          <p className="mt-0.5 text-base font-semibold tabular-nums">{tc.total}</p>
          <p className="text-xs text-[var(--dim)]">
            <span style={{ color: "var(--accent)" }}>{tc.ok} ok</span>
            {" · "}
            <span style={{ color: tc.error > 0 ? "var(--danger)" : "var(--dim)" }}>{tc.error} error</span>
            {" · "}
            <span style={{ color: tc.running > 0 ? "var(--warn)" : "var(--dim)" }}>{tc.running} running</span>
          </p>
        </div>
        <div>
          <p className="text-xs text-[var(--dim)]">Error rate</p>
          <p className="mt-0.5 text-base font-semibold tabular-nums">{formatErrorRate(telemetry.errorRate)}</p>
          <p className="text-xs text-[var(--dim)]">
            {telemetry.errorRate === null ? "no completed calls" : "of completed calls"}
          </p>
        </div>
        <div>
          <p className="text-xs text-[var(--dim)]">Total duration</p>
          <p className="mt-0.5 text-base font-semibold tabular-nums">
            {tc.totalDurationMs > 0 ? formatDuration(tc.totalDurationMs) : "—"}
          </p>
          <p className="text-xs text-[var(--dim)]">
            avg {tc.avgDurationMs !== null ? formatDuration(tc.avgDurationMs) : "—"}
            {tc.maxDurationMs !== null ? ` · max ${formatDuration(tc.maxDurationMs)}` : ""}
          </p>
        </div>
        <div>
          <p className="text-xs text-[var(--dim)]">Waves</p>
          <p className="mt-0.5 text-base font-semibold tabular-nums">
            {telemetry.waves.done}/{telemetry.waves.total}
          </p>
          <p className="text-xs text-[var(--dim)]">done / total</p>
        </div>
      </div>

      <div className="mt-3 grid grid-cols-2 gap-3 border-t pt-3 sm:grid-cols-4" style={{ borderColor: "var(--border)" }}>
        <div>
          <p className="text-xs text-[var(--dim)]">Entries</p>
          <p className="mt-0.5 text-sm font-medium tabular-nums">{telemetry.entriesTotal} total</p>
          <p className="text-xs text-[var(--dim)]">
            {telemetry.updatesCount} updates · {telemetry.repliesCount} replies · {telemetry.statusChangesCount} status changes
          </p>
        </div>
        <div>
          <p className="text-xs text-[var(--dim)]">Activity span</p>
          <p className="mt-0.5 text-sm font-medium tabular-nums">{formatSpanHours(telemetry.activeSpanHours)}</p>
          <p className="text-xs text-[var(--dim)]">
            {telemetry.firstActivityAt ? formatTime(telemetry.firstActivityAt) : "—"} →{" "}
            {telemetry.lastActivityAt ? formatTime(telemetry.lastActivityAt) : "—"}
          </p>
        </div>
        <div>
          <p className="text-xs text-[var(--dim)]">Gate score</p>
          <p className="mt-0.5 text-sm text-[var(--dim)]">not tracked — no source</p>
        </div>
        <div>
          <p className="text-xs text-[var(--dim)]">Token spend</p>
          <p className="mt-0.5 text-sm text-[var(--dim)]">not tracked — no source</p>
        </div>
      </div>
    </div>
  );
}

function FleetTelemetryView({ onOpen }: { onOpen: (id: number) => void }) {
  const fleetQuery = useQuery({
    queryKey: ["telemetry-fleet"],
    queryFn: () => api.getTelemetry({}),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const fleet: FleetData | null = fleetQuery.data?.fleet ?? null;

  if (fleetQuery.isPending) {
    return <FleetSkeleton />;
  }
  if (fleetQuery.error || !fleet) {
    return (
      <SceneState
        glyph="alert"
        danger
        title="Couldn't load fleet telemetry"
        line="The telemetry rollup didn't come back. Nothing was changed — retry the load."
        actionLabel="Retry"
        onAction={() => fleetQuery.refetch()}
      />
    );
  }

  const totals = fleet.totals;
  return (
    <div>
      <div
        className="rounded-[var(--radius)] border px-3.5 py-3"
        style={{ background: "var(--surface)", borderColor: "var(--border)" }}
        role="region"
        aria-label="Fleet telemetry summary"
      >
        <p className="text-sm font-bold">Fleet totals</p>
        <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">
          Figures are computed from the logged entry record (live-as-reported data) — counts and
          durations reflect what sessions have logged, not a separate metering system. Token spend
          is not tracked — no source.
        </p>
        <div className="mt-3 grid grid-cols-2 gap-3 sm:grid-cols-5">
          <div>
            <p className="text-xs text-[var(--dim)]">Tasks</p>
            <p className="mt-0.5 text-base font-semibold tabular-nums">{totals.taskCount}</p>
          </div>
          <div>
            <p className="text-xs text-[var(--dim)]">Tool calls</p>
            <p className="mt-0.5 text-base font-semibold tabular-nums">{totals.toolCalls.total}</p>
            <p className="text-xs text-[var(--dim)]">
              {totals.toolCalls.ok} ok · {totals.toolCalls.error} error · {totals.toolCalls.running} running
            </p>
          </div>
          <div>
            <p className="text-xs text-[var(--dim)]">Error rate</p>
            <p className="mt-0.5 text-base font-semibold tabular-nums">{formatErrorRate(totals.errorRate)}</p>
          </div>
          <div>
            <p className="text-xs text-[var(--dim)]">Total duration</p>
            <p className="mt-0.5 text-base font-semibold tabular-nums">
              {totals.toolCalls.totalDurationMs > 0 ? formatDuration(totals.toolCalls.totalDurationMs) : "—"}
            </p>
            <p className="text-xs text-[var(--dim)]">
              avg {totals.toolCalls.avgDurationMs !== null ? formatDuration(totals.toolCalls.avgDurationMs) : "—"}
            </p>
          </div>
          <div>
            <p className="text-xs text-[var(--dim)]">Entries · Waves</p>
            <p className="mt-0.5 text-base font-semibold tabular-nums">
              {totals.entriesTotal} · {totals.waves.done}/{totals.waves.total}
            </p>
            <p className="text-xs text-[var(--dim)]">
              {totals.updatesCount} updates · {totals.repliesCount} replies · {totals.statusChangesCount} status
            </p>
          </div>
        </div>
        <p className="mt-3 border-t pt-2 text-xs text-[var(--dim)]" style={{ borderColor: "var(--border)" }}>
          Gate score: not tracked — no source · Token spend: not tracked — no source
        </p>
      </div>

      <div className="mt-4 overflow-x-auto rounded-[var(--radius)] border" style={{ borderColor: "var(--border)", background: "var(--surface)" }}>
        <table className="w-full min-w-[720px] border-collapse text-left text-sm" aria-label="Fleet telemetry by task">
          <thead>
            <tr style={{ borderBottom: "1px solid var(--border)" }}>
              <th scope="col" className="px-3 py-2.5 text-xs font-semibold text-[var(--dim)]">Task</th>
              <th scope="col" className="px-3 py-2.5 text-right text-xs font-semibold text-[var(--dim)]">Calls</th>
              <th scope="col" className="px-3 py-2.5 text-right text-xs font-semibold text-[var(--dim)]">OK</th>
              <th scope="col" className="px-3 py-2.5 text-right text-xs font-semibold text-[var(--dim)]">Error</th>
              <th scope="col" className="px-3 py-2.5 text-right text-xs font-semibold text-[var(--dim)]">Error rate</th>
              <th scope="col" className="px-3 py-2.5 text-right text-xs font-semibold text-[var(--dim)]">Total duration</th>
              <th scope="col" className="px-3 py-2.5 text-right text-xs font-semibold text-[var(--dim)]">Entries</th>
              <th scope="col" className="px-3 py-2.5 text-right text-xs font-semibold text-[var(--dim)]">Waves</th>
              <th scope="col" className="px-3 py-2.5 text-xs font-semibold text-[var(--dim)]">Last activity</th>
            </tr>
          </thead>
          <tbody>
            {fleet.tasks.map((t) => (
              <tr key={t.taskId} style={{ borderBottom: "1px solid var(--border)" }}>
                <td className="max-w-[220px] px-3 py-2.5">
                  <button
                    type="button"
                    onClick={() => onOpen(t.taskId)}
                    className="text-left font-medium underline-offset-2 hover:underline"
                    style={{ minHeight: "2rem" }}
                    aria-label={`Open task: ${t.title}`}
                  >
                    <span className="line-clamp-2">{t.title}</span>
                  </button>
                </td>
                <td className="px-3 py-2.5 text-right tabular-nums">{t.toolCalls.total}</td>
                <td className="px-3 py-2.5 text-right tabular-nums" style={{ color: "var(--accent)" }}>{t.toolCalls.ok}</td>
                <td className="px-3 py-2.5 text-right tabular-nums" style={{ color: t.toolCalls.error > 0 ? "var(--danger)" : "var(--dim)" }}>{t.toolCalls.error}</td>
                <td className="px-3 py-2.5 text-right tabular-nums">{formatErrorRate(t.errorRate)}</td>
                <td className="px-3 py-2.5 text-right tabular-nums">{t.toolCalls.totalDurationMs > 0 ? formatDuration(t.toolCalls.totalDurationMs) : "—"}</td>
                <td className="px-3 py-2.5 text-right tabular-nums">{t.entriesTotal}</td>
                <td className="px-3 py-2.5 text-right tabular-nums">{t.waves.done}/{t.waves.total}</td>
                <td className="whitespace-nowrap px-3 py-2.5 text-[13px] text-[var(--dim)]">{t.lastActivityAt ? formatTime(t.lastActivityAt) : "—"}</td>
              </tr>
            ))}
            {fleet.tasks.length === 0 && (
              <tr>
                <td colSpan={9} className="px-3 py-6 text-center text-sm text-[var(--dim)]">
                  No tasks yet — telemetry appears once programmes are tracked.
                </td>
              </tr>
            )}
          </tbody>
          <tfoot>
            <tr style={{ background: "var(--surface-2)" }}>
              <td className="px-3 py-2.5 font-semibold">Fleet total ({totals.taskCount} tasks)</td>
              <td className="px-3 py-2.5 text-right font-semibold tabular-nums">{totals.toolCalls.total}</td>
              <td className="px-3 py-2.5 text-right font-semibold tabular-nums">{totals.toolCalls.ok}</td>
              <td className="px-3 py-2.5 text-right font-semibold tabular-nums">{totals.toolCalls.error}</td>
              <td className="px-3 py-2.5 text-right font-semibold tabular-nums">{formatErrorRate(totals.errorRate)}</td>
              <td className="px-3 py-2.5 text-right font-semibold tabular-nums">{totals.toolCalls.totalDurationMs > 0 ? formatDuration(totals.toolCalls.totalDurationMs) : "—"}</td>
              <td className="px-3 py-2.5 text-right font-semibold tabular-nums">{totals.entriesTotal}</td>
              <td className="px-3 py-2.5 text-right font-semibold tabular-nums">{totals.waves.done}/{totals.waves.total}</td>
              <td className="px-3 py-2.5 text-[13px] text-[var(--dim)]">—</td>
            </tr>
          </tfoot>
        </table>
      </div>
      <p className="mt-2 text-xs text-[var(--dim)]">
        Computed from the logged entry record (live-as-reported data). Token spend is not tracked.
      </p>
    </div>
  );
}

type FleetHealthResponse = ApiResponse<typeof api, "getFleetHealth">;
type FleetHealthRow = FleetHealthResponse["rows"][number];
type SearchResponse = ApiResponse<typeof api, "searchEntries">;
type SearchResultRow = SearchResponse["results"][number];
type SavedFilter = ApiResponse<typeof api, "listSearchFilters">["filters"][number];

function healthColor(score: number): string {
  if (score >= 80) return "var(--accent)";
  if (score >= 50) return "var(--warn)";
  return "var(--danger)";
}
function healthBandLabel(score: number): string {
  if (score >= 80) return "Healthy";
  if (score >= 50) return "At risk";
  return "Critical";
}
function formatBlockAge(minutes: number): string {
  if (minutes < 60) return `${minutes}m blocked`;
  const d = Math.floor(minutes / 1440);
  const h = Math.floor((minutes % 1440) / 60);
  const m = minutes % 60;
  if (d > 0) return `${d}d ${h}h blocked`;
  return `${h}h ${m}m blocked`;
}

type FleetSort = "health-asc" | "health-desc" | "velocity-desc" | "title";

function FleetCommandView({ onOpen }: { onOpen: (id: number) => void }) {
  const [sort, setSort] = useState<FleetSort>("health-asc");
  const [expandedId, setExpandedId] = useState<number | null>(null);
  const fleetQuery = useQuery({
    queryKey: ["fleet-health"],
    queryFn: () => api.getFleetHealth({}),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const rows: FleetHealthRow[] = fleetQuery.data?.rows ?? [];

  const sorted = [...rows].sort((a, b) => {
    if (sort === "health-asc") return a.healthScore - b.healthScore || a.title.localeCompare(b.title);
    if (sort === "health-desc") return b.healthScore - a.healthScore || a.title.localeCompare(b.title);
    if (sort === "velocity-desc") return b.waveVelocityPerDay - a.waveVelocityPerDay;
    return a.title.localeCompare(b.title);
  });

  if (fleetQuery.isPending) {
    return <FleetSkeleton />;
  }
  if (fleetQuery.error) {
    return (
      <SceneState
        glyph="alert"
        danger
        title="Couldn't load fleet health"
        line="The fleet health rows didn't come back. Nothing was changed — retry the load."
        actionLabel="Retry"
        onAction={() => fleetQuery.refetch()}
      />
    );
  }
  if (rows.length === 0) {
    return (
      <SceneState
        glyph="radar"
        title="No programmes yet"
        line="Fleet health appears once programmes are tracked — each one gets a score from its waves, liveness and error record."
      />
    );
  }

  return (
    <div>
      <div className="mb-3 flex flex-wrap items-center justify-between gap-2">
        <p className="text-sm text-[var(--dim)]">
          Health = 100 minus penalties for blocked, stalled / feed-dark, tool-call errors and tracker conflicts. Done = 100. ETA is an estimate.
        </p>
        <label className="flex items-center gap-2 text-[13px] text-[var(--dim)]">
          Sort
          <select
            aria-label="Sort fleet by"
            value={sort}
            onChange={(e) => setSort(e.target.value as FleetSort)}
            className="rounded-lg border px-2 py-1 text-[13px]"
            style={{ background: "var(--surface)", borderColor: "var(--border)", color: "var(--text)", minHeight: "2.25rem" }}
          >
            <option value="health-asc">Health — worst first</option>
            <option value="health-desc">Health — best first</option>
            <option value="velocity-desc">Velocity — fastest first</option>
            <option value="title">Title A–Z</option>
          </select>
        </label>
      </div>
      <ul className="flex flex-col gap-3">
        {sorted.map((row) => {
          const color = healthColor(row.healthScore);
          const expanded = expandedId === row.taskId;
          const pct = row.wavesTotal > 0 ? Math.round((row.wavesDone / row.wavesTotal) * 100) : 0;
          const b = row.healthBreakdown;
          return (
            <li
              key={row.taskId}
              className="rounded-[var(--radius)] border p-4"
              style={{ background: "var(--surface)", borderColor: "var(--border)" }}
            >
              <div className="flex items-start gap-3">
                <div
                  className="flex h-14 w-14 shrink-0 flex-col items-center justify-center rounded-xl border"
                  style={{ borderColor: color, color }}
                  role="img"
                  aria-label={`Health score ${row.healthScore} out of 100 — ${healthBandLabel(row.healthScore)}`}
                >
                  <span className="text-xl font-bold leading-none tabular-nums">{row.healthScore}</span>
                  <span className="mt-0.5 text-[10px] font-semibold uppercase tracking-wide">{healthBandLabel(row.healthScore)}</span>
                </div>
                <div className="min-w-0 flex-1">
                  <button
                    type="button"
                    onClick={() => onOpen(row.taskId)}
                    className="text-left text-base font-semibold leading-snug underline-offset-2 hover:underline"
                    style={{ minHeight: "2rem" }}
                    aria-label={`Open task: ${row.title}`}
                  >
                    <span className="line-clamp-2">{row.title}</span>
                  </button>
                  <div className="mt-1">
                    <StatusLine status={row.status} line={`${row.status.toUpperCase()} — ${row.wavesDone} of ${row.wavesTotal} waves ticked`} />
                  </div>
                  {row.status === "blocked" && row.blockAgeMinutes !== null && (
                    <p className="mt-1.5 text-[13px] font-medium" style={{ color: "var(--danger)" }}>
                      {formatBlockAge(row.blockAgeMinutes)}
                      <span className="ml-1.5 font-normal text-[var(--dim)]">
                        ({row.blockAgeBasis === "status-entry" ? "since blocked status was set" : "since last activity"})
                      </span>
                    </p>
                  )}
                  <div className="mt-2.5">
                    <div className="h-1.5 w-full overflow-hidden rounded-full" style={{ background: "var(--border)" }} role="img" aria-label={`${row.wavesDone} of ${row.wavesTotal} waves done`}>
                      <div className="h-full rounded-full" style={{ width: `${pct}%`, background: color }} />
                    </div>
                    <p className="mt-1.5 flex flex-wrap gap-x-3 gap-y-0.5 text-[13px] text-[var(--dim)]">
                      <span>{row.wavesDone}/{row.wavesTotal} waves</span>
                      <span>Velocity {row.waveVelocityPerDay.toFixed(3)}/day</span>
                      <span>
                        ETA{" "}
                        {row.etaDays !== null ? (
                          <span className="font-medium text-[var(--text)]">{row.etaDays.toFixed(1)}d est.</span>
                        ) : (
                          <span>—</span>
                        )}
                      </span>
                      <span>Last activity {formatTime(row.lastActivityAt)}</span>
                    </p>
                  </div>
                  <button
                    type="button"
                    onClick={() => setExpandedId(expanded ? null : row.taskId)}
                    aria-expanded={expanded}
                    aria-label={`${expanded ? "Hide" : "Show"} health breakdown for ${row.title}`}
                    className="mt-2 rounded-full border px-3 py-1 text-[13px] font-medium"
                    style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
                  >
                    {expanded ? "Hide breakdown" : "Health breakdown"}
                  </button>
                  {expanded && (
                    <div className="mt-2.5 rounded-xl border px-3 py-2.5 text-[13px]" style={{ borderColor: "var(--border)", background: "var(--surface-2)" }} role="region" aria-label={`Health breakdown for ${row.title}`}>
                      <p className="font-medium">How {row.healthScore} was derived — start at {b.base}</p>
                      <ul className="mt-1.5 flex flex-col gap-1 text-[var(--dim)]">
                        <li>Blocked penalty: <span className="tabular-nums text-[var(--text)]">−{b.blockedPenalty}</span>{row.status === "blocked" ? " (task is blocked)" : " (not blocked)"}</li>
                        <li>Liveness penalty: <span className="tabular-nums text-[var(--text)]">−{b.livenessPenalty}</span> (state: {b.livenessState})</li>
                        <li>Error-rate penalty: <span className="tabular-nums text-[var(--text)]">−{b.errorRatePenalty}</span> (error rate {b.errorRate === null ? "— no completed calls" : `${(b.errorRate * 100).toFixed(1)}%`} × 20)</li>
                        <li>Tracker penalty: <span className="tabular-nums text-[var(--text)]">−{b.trackerPenalty}</span> (verdict: {b.trackerVerdict ?? "not recorded"})</li>
                        <li className="border-t pt-1" style={{ borderColor: "var(--border)" }}>Total penalty <span className="tabular-nums text-[var(--text)]">−{b.totalPenalty}</span> → <span className="font-semibold text-[var(--text)]">{row.healthScore}/100</span>. ETA, where shown, is an estimate from current velocity.</li>
                      </ul>
                    </div>
                  )}
                </div>
              </div>
            </li>
          );
        })}
      </ul>
    </div>
  );
}

type RoutingData = ApiResponse<typeof api, "getAlertRouting">["routing"];
type BackupRow = ApiResponse<typeof api, "listBackups">["backups"][number];
type RestoreReportData = ApiResponse<typeof api, "restoreBackup">["report"];
type SeatStatsData = ApiResponse<typeof api, "getSeatStats">;
type SloStatusData = ApiResponse<typeof api, "getSloStatus">;
type ConditionalAlertsData = ApiResponse<typeof api, "getConditionalAlerts">;

function severityColor(severity: RoutingData["rules"][number]["severity"]): string {
  if (severity === "high") return "var(--danger)";
  if (severity === "medium") return "var(--warn)";
  return "var(--accent)";
}

function EnterpriseView({
  viewPrefs,
  onViewPrefsChange,
  prefsPersisted,
}: {
  viewPrefs: ViewPrefs;
  onViewPrefsChange: (next: ViewPrefs) => void;
  prefsPersisted: boolean;
}) {
  const queryClient = useQueryClient();
  const [exportJson, setExportJson] = useState("");
  const [exportError, setExportError] = useState("");
  const [copied, setCopied] = useState(false);
  const [backupName, setBackupName] = useState("");
  const [recordTaskId, setRecordTaskId] = useState("");
  const [backupError, setBackupError] = useState("");
  const [backupNotice, setBackupNotice] = useState("");
  const [restoreReport, setRestoreReport] = useState<RestoreReportData | null>(null);
  const [restoreError, setRestoreError] = useState("");
  const [thresholdInput, setThresholdInput] = useState("60");
  const [appliedThreshold, setAppliedThreshold] = useState(60);
  const [thresholdError, setThresholdError] = useState("");

  const routingQuery = useQuery({
    queryKey: ["alert-routing"],
    queryFn: () => api.getAlertRouting({}),
  });
  const seatStatsQuery = useQuery({
    queryKey: ["seat-stats"],
    queryFn: () => api.getSeatStats({}),
  });
  const sloQuery = useQuery({
    queryKey: ["slo-status"],
    queryFn: () => api.getSloStatus({}),
  });
  const conditionalQuery = useQuery({
    queryKey: ["conditional-alerts", appliedThreshold],
    queryFn: () => api.getConditionalAlerts({ thresholdMinutes: appliedThreshold }),
  });
  const seatStats: SeatStatsData | null = seatStatsQuery.data ?? null;
  const sloStatus: SloStatusData | null = sloQuery.data ?? null;
  const conditional: ConditionalAlertsData | null = conditionalQuery.data ?? null;
  const backupsQuery = useQuery({
    queryKey: ["backups"],
    queryFn: () => api.listBackups({}),
  });
  const tasksQuery = useQuery({ queryKey: ["tasks"], queryFn: () => api.listTasks({}) });
  const routing: RoutingData | null = routingQuery.data?.routing ?? null;
  const backups: BackupRow[] = backupsQuery.data?.backups ?? [];

  const doExport = useMutation({
    mutationFn: async () => await api.exportSpaceData({}),
    onSuccess: (r) => {
      setExportJson(JSON.stringify(r.export, null, 2));
      setExportError("");
      setCopied(false);
    },
    onError: (e) => setExportError(e instanceof Error ? e.message : "Couldn't generate the export."),
  });

  const doBackup = useMutation({
    mutationFn: async () =>
      await api.backupSpaceData({
        name: backupName.trim(),
        ...(recordTaskId ? { taskId: Number(recordTaskId) } : {}),
      }),
    onSuccess: (r) => {
      setBackupName("");
      setBackupError("");
      setBackupNotice(
        `Backup “${r.backup.name}” saved — ${r.backup.taskCount} tasks, ${r.backup.waveCount} waves, ${r.backup.entryCount} entries, ${r.backup.filterCount} saved filters.`,
      );
      queryClient.invalidateQueries({ queryKey: ["backups"] });
      queryClient.invalidateQueries({ queryKey: ["tasks"] });
    },
    onError: (e) => setBackupError(e instanceof Error ? e.message : "Couldn't save the backup."),
  });

  const doRestore = useMutation({
    mutationFn: async (backupId: number) =>
      await api.restoreBackup({
        backupId,
        ...(recordTaskId ? { taskId: Number(recordTaskId) } : {}),
      }),
    onSuccess: (r) => {
      setRestoreReport(r.report);
      setRestoreError("");
      queryClient.invalidateQueries({ queryKey: ["tasks"] });
      queryClient.invalidateQueries({ queryKey: ["search-filters"] });
    },
    onError: (e) => setRestoreError(e instanceof Error ? e.message : "Couldn't restore that backup."),
  });

  const copyExport = async () => {
    try {
      await navigator.clipboard.writeText(exportJson);
      setCopied(true);
    } catch {
      setCopied(false);
    }
  };
  const downloadExport = () => {
    const blob = new Blob([exportJson], { type: "application/json" });
    const url = URL.createObjectURL(blob);
    const a = document.createElement("a");
    a.href = url;
    a.download = "agent-tasks-export.json";
    a.click();
    URL.revokeObjectURL(url);
  };

  return (
    <div className="flex flex-col gap-4">
      <section aria-label="Display settings">
        <p className="mb-2 text-sm font-bold">Display</p>
        <DisplaySettings
          prefs={viewPrefs}
          onChange={onViewPrefsChange}
          persisted={prefsPersisted}
        />
      </section>
      <section
        className="rounded-[var(--radius)] border p-4"
        style={{ background: "var(--surface)", borderColor: "var(--border)" }}
        aria-label="Export Space data"
      >
        <p className="text-sm font-bold">Export</p>
        <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">
          One structured JSON payload with every task, wave, thread entry, saved search filter and
          tracker-sync record in this Space.
        </p>
        <div className="mt-3 flex flex-wrap gap-2">
          <button
            type="button"
            disabled={doExport.isPending}
            onClick={() => doExport.mutate()}
            className="rounded-full px-4 py-2 text-sm font-semibold disabled:opacity-50"
            style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.5rem" }}
          >
            {doExport.isPending ? "Generating…" : "Generate export"}
          </button>
          {exportJson && (
            <>
              <button
                type="button"
                onClick={copyExport}
                className="rounded-full border px-4 py-2 text-sm font-medium"
                style={{ borderColor: "var(--border)", minHeight: "2.5rem" }}
              >
                {copied ? "Copied ✓" : "Copy JSON"}
              </button>
              <button
                type="button"
                onClick={downloadExport}
                className="rounded-full border px-4 py-2 text-sm font-medium"
                style={{ borderColor: "var(--border)", minHeight: "2.5rem" }}
              >
                Download JSON
              </button>
            </>
          )}
        </div>
        {exportError && (
          <p role="alert" className="mt-2 text-sm" style={{ color: "var(--danger)" }}>
            {exportError}
          </p>
        )}
        {exportJson && (
          <pre
            className="mt-3 max-h-96 overflow-auto whitespace-pre-wrap break-all rounded-xl border p-3 font-mono text-[11px] leading-relaxed"
            style={{ background: "var(--surface-2)", borderColor: "var(--border)" }}
            aria-label="Space export JSON"
          >
            {exportJson}
          </pre>
        )}
      </section>

      <section
        className="rounded-[var(--radius)] border p-4"
        style={{ background: "var(--surface)", borderColor: "var(--border)" }}
        aria-label="Backups"
      >
        <p className="text-sm font-bold">Backup &amp; restore</p>
        <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">
          A backup stores a named snapshot of the full Space data inside this Space&apos;s own
          storage. Restore is additive-safe: it never deletes anything, and a task whose id already
          exists is skipped and reported, not overwritten.
        </p>
        <form
          className="mt-3 flex flex-wrap items-end gap-2"
          onSubmit={(e) => {
            e.preventDefault();
            if (!backupName.trim()) {
              setBackupError("Give the backup a name.");
              return;
            }
            setBackupError("");
            setBackupNotice("");
            doBackup.mutate();
          }}
        >
          <div className="min-w-0 flex-1">
            <label htmlFor="backup-name" className="mb-1 block text-[13px] text-[var(--dim)]">
              Backup name
            </label>
            <input
              id="backup-name"
              {...FIELDS.backupSpaceData.name}
              className="w-full rounded-xl border px-3 py-2 text-sm outline-none placeholder:text-[var(--dim)]"
              style={{ background: "var(--surface-2)", borderColor: "var(--border)", minHeight: "2.5rem" }}
              placeholder="e.g. Before the harness upgrade"
              value={backupName}
              onChange={(e) => setBackupName(e.target.value)}
            />
          </div>
          <div>
            <label htmlFor="backup-record-task" className="mb-1 block text-[13px] text-[var(--dim)]">
              Record on task (optional)
            </label>
            <select
              id="backup-record-task"
              aria-label="Record backup and restore events on this task"
              value={recordTaskId}
              onChange={(e) => setRecordTaskId(e.target.value)}
              className="rounded-xl border px-2 py-2 text-sm"
              style={{ background: "var(--surface-2)", borderColor: "var(--border)", color: "var(--text)", minHeight: "2.5rem" }}
            >
              <option value="">Don&apos;t record</option>
              {(tasksQuery.data?.tasks ?? []).map((t) => (
                <option key={t.id} value={t.id}>
                  {t.title}
                </option>
              ))}
            </select>
          </div>
          <button
            type="submit"
            disabled={doBackup.isPending}
            className="rounded-full px-4 py-2 text-sm font-semibold disabled:opacity-50"
            style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.5rem" }}
          >
            {doBackup.isPending ? "Saving…" : "Create backup"}
          </button>
        </form>
        {backupError && (
          <p role="alert" className="mt-2 text-sm" style={{ color: "var(--danger)" }}>
            {backupError}
          </p>
        )}
        {backupNotice && (
          <p role="status" className="mt-2 text-sm" style={{ color: "var(--accent)" }}>
            {backupNotice}
          </p>
        )}

        <div className="mt-4 border-t pt-3" style={{ borderColor: "var(--border)" }}>
          {backupsQuery.isPending && <p className="text-sm text-[var(--dim)]">Loading backups…</p>}
          {backupsQuery.error && (
            <p className="text-sm" style={{ color: "var(--danger)" }}>
              Couldn&apos;t load backups. Reopen the Space to try again.
            </p>
          )}
          {backupsQuery.data && backups.length === 0 && (
            <p className="text-sm text-[var(--dim)]">No backups yet — create the first one above.</p>
          )}
          <ul className="flex flex-col gap-2">
            {backups.map((b) => (
              <li
                key={b.id}
                className="flex flex-wrap items-center gap-x-3 gap-y-2 rounded-xl border px-3 py-2.5"
                style={{ borderColor: "var(--border)", background: "var(--surface-2)" }}
              >
                <div className="min-w-0 flex-1">
                  <p className="text-sm font-medium">{b.name}</p>
                  <p className="text-xs text-[var(--dim)]">
                    {formatTime(b.createdAt)} · {b.taskCount} tasks · {b.waveCount} waves ·{" "}
                    {b.entryCount} entries · {b.filterCount} saved filters
                  </p>
                </div>
                <button
                  type="button"
                  disabled={doRestore.isPending}
                  onClick={() => {
                    setRestoreError("");
                    setRestoreReport(null);
                    doRestore.mutate(b.id);
                  }}
                  className="shrink-0 rounded-full border px-3.5 py-1.5 text-[13px] font-medium disabled:opacity-50"
                  style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
                  aria-label={`Restore backup: ${b.name}`}
                >
                  Restore
                </button>
              </li>
            ))}
          </ul>
          {restoreError && (
            <p role="alert" className="mt-2 text-sm" style={{ color: "var(--danger)" }}>
              {restoreError}
            </p>
          )}
          {restoreReport && (
            <div
              className="mt-3 rounded-xl border px-3 py-2.5 text-sm"
              style={{ borderColor: "var(--border)", background: "var(--surface-2)" }}
              role="status"
              aria-label="Restore report"
            >
              <p className="font-medium">Restored from “{restoreReport.backupName}”</p>
              <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">
                {restoreReport.restoredTaskIds.length} task
                {restoreReport.restoredTaskIds.length === 1 ? "" : "s"} restored
                {restoreReport.restoredTaskIds.length > 0
                  ? ` (${restoreReport.restoredTaskIds.join(", ")})`
                  : ""}
                {" · "}
                {restoreReport.skippedTaskIds.length} skipped — ids already exist
                {restoreReport.skippedTaskIds.length > 0
                  ? ` (${restoreReport.skippedTaskIds.join(", ")})`
                  : ""}
                {" · "}
                {restoreReport.restoredWaves} waves · {restoreReport.restoredEntries} entries
                {restoreReport.skippedEntries > 0
                  ? ` (${restoreReport.skippedEntries} entries skipped on id collision)`
                  : ""}
                {" · "}
                {restoreReport.restoredFilters} saved filters restored
                {restoreReport.skippedFilters > 0
                  ? `, ${restoreReport.skippedFilters} skipped`
                  : ""}
                . Nothing was deleted.
              </p>
            </div>
          )}
        </div>
      </section>

      <section
        className="rounded-[var(--radius)] border p-4"
        style={{ background: "var(--surface)", borderColor: "var(--border)" }}
        aria-label="Alert routing and sharing"
      >
        <p className="text-sm font-bold">Alert routing</p>
        {routingQuery.isPending && <p className="mt-2 text-sm text-[var(--dim)]">Loading routing rules…</p>}
        {routingQuery.error && (
          <p className="mt-2 text-sm" style={{ color: "var(--danger)" }}>
            Couldn&apos;t load the alert routing rules.
          </p>
        )}
        {routing && (
          <>
            <p className="mt-1 text-[13px] text-[var(--dim)]">
              {routing.quietHours.label} ({routing.quietHours.timezone}) — medium and low severity
              alerts are held until quiet hours end; high severity is never held.
            </p>
            <ul className="mt-3 flex flex-col gap-2">
              {routing.rules.map((rule) => (
                <li
                  key={rule.severity}
                  className="rounded-xl border px-3 py-2.5"
                  style={{ borderColor: "var(--border)", background: "var(--surface-2)" }}
                >
                  <p className="flex flex-wrap items-center gap-x-2.5 gap-y-1 text-sm">
                    <span
                      className="inline-flex items-center rounded-full px-2.5 py-0.5 text-xs font-bold uppercase"
                      style={{ color: severityColor(rule.severity), border: `1px solid ${severityColor(rule.severity)}` }}
                    >
                      {rule.severity}
                    </span>
                    <span className="font-medium">{rule.destinations.join(" + ")}</span>
                    <span className="text-xs text-[var(--dim)]">
                      {rule.deferredDuringQuietHours
                        ? "Deferred during quiet hours"
                        : "Never deferred by quiet hours"}
                    </span>
                  </p>
                  <p className="mt-1.5 text-[13px] text-[var(--dim)]">{rule.events.join(" · ")}</p>
                </li>
              ))}
            </ul>
            <div
              className="mt-4 border-t pt-3"
              style={{ borderColor: "var(--border)" }}
              aria-label="Conditional alerts"
            >
              <p className="text-sm font-bold">Conditional alerts — persistence-gated</p>
              <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">
                Rule: notify only if a block persists beyond N minutes. Blocks younger than the
                threshold stay pending and do not notify; once a block&apos;s age reaches the
                threshold it moves to alerting. Evaluated live from the record — nothing here sends
                a notification by itself; the reconcile path reads these lists.
              </p>
              <form
                className="mt-2 flex flex-wrap items-end gap-2"
                onSubmit={(e) => {
                  e.preventDefault();
                  const n = Number(thresholdInput);
                  if (!Number.isInteger(n) || n < 1 || n > 10080) {
                    setThresholdError("Enter a whole number of minutes between 1 and 10080.");
                    return;
                  }
                  setThresholdError("");
                  setAppliedThreshold(n);
                }}
              >
                <div>
                  <label htmlFor="alert-threshold" className="mb-1 block text-[13px] text-[var(--dim)]">
                    Threshold N (minutes)
                  </label>
                  <input
                    id="alert-threshold"
                    {...FIELDS.getConditionalAlerts.thresholdMinutes}
                    value={thresholdInput}
                    onChange={(e) => setThresholdInput(e.target.value)}
                    className="w-32 rounded-xl border px-3 py-2 text-sm outline-none"
                    style={{ background: "var(--surface-2)", borderColor: "var(--border)", minHeight: "2.5rem" }}
                  />
                </div>
                <button
                  type="submit"
                  className="rounded-full border px-4 py-2 text-sm font-medium"
                  style={{ borderColor: "var(--border)", minHeight: "2.5rem" }}
                >
                  Apply threshold
                </button>
              </form>
              {thresholdError && (
                <p role="alert" className="mt-2 text-sm" style={{ color: "var(--danger)" }}>
                  {thresholdError}
                </p>
              )}
              {conditionalQuery.isPending && (
                <p className="mt-2 text-sm text-[var(--dim)]">Evaluating blocked tasks…</p>
              )}
              {conditionalQuery.error && (
                <p className="mt-2 text-sm" style={{ color: "var(--danger)" }}>
                  Couldn&apos;t evaluate the conditional alert rule.
                </p>
              )}
              {conditional && (
                <div className="mt-3 flex flex-col gap-3">
                  <p className="text-[13px] text-[var(--dim)]">
                    {conditional.rule} · {conditional.blockedCount} task
                    {conditional.blockedCount === 1 ? "" : "s"} currently blocked.
                  </p>
                  <div>
                    <p className="text-[13px] font-semibold" style={{ color: "var(--danger)" }}>
                      Alerting — block age ≥ {conditional.thresholdMinutes} min ({conditional.alerting.length})
                    </p>
                    {conditional.alerting.length === 0 ? (
                      <p className="mt-1 text-[13px] text-[var(--dim)]">
                        No block has persisted past the threshold.
                      </p>
                    ) : (
                      <ul className="mt-1.5 flex flex-col gap-1.5">
                        {conditional.alerting.map((item) => (
                          <li
                            key={item.taskId}
                            className="rounded-xl border px-3 py-2 text-sm"
                            style={{ borderColor: "var(--border)", background: "var(--surface-2)" }}
                          >
                            <span className="font-medium">{item.title}</span>{" "}
                            <span className="text-[var(--dim)]">
                              · blocked for {item.blockAgeMinutes} min · since {formatTime(item.blockedSince)} ·{" "}
                              {item.statusLine}
                            </span>
                          </li>
                        ))}
                      </ul>
                    )}
                  </div>
                  <div>
                    <p className="text-[13px] font-semibold" style={{ color: "var(--warn)" }}>
                      Pending — still inside the grace period ({conditional.pending.length})
                    </p>
                    {conditional.pending.length === 0 ? (
                      <p className="mt-1 text-[13px] text-[var(--dim)]">No blocks are inside the grace period.</p>
                    ) : (
                      <ul className="mt-1.5 flex flex-col gap-1.5">
                        {conditional.pending.map((item) => (
                          <li
                            key={item.taskId}
                            className="rounded-xl border px-3 py-2 text-sm"
                            style={{ borderColor: "var(--border)", background: "var(--surface-2)" }}
                          >
                            <span className="font-medium">{item.title}</span>{" "}
                            <span className="text-[var(--dim)]">
                              · blocked for {item.blockAgeMinutes} min · alerts in {item.minutesRemaining} min if
                              still blocked · {item.statusLine}
                            </span>
                          </li>
                        ))}
                      </ul>
                    )}
                  </div>
                </div>
              )}
            </div>
            <div
              className="mt-3 rounded-xl border px-3 py-2.5"
              style={{ borderColor: "var(--warn)", background: "var(--surface-2)" }}
              role="note"
              aria-label="Share links not available"
            >
              <p className="text-sm font-semibold" style={{ color: "var(--warn)" }}>
                Share links: not available
              </p>
              <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">
                {routing.shareLinks.note}
              </p>
            </div>
          </>
        )}
      </section>

      <section
        className="rounded-[var(--radius)] border p-4"
        style={{ background: "var(--surface)", borderColor: "var(--border)" }}
        aria-label="Attribution — seats and models"
      >
        <p className="text-sm font-bold">Attribution — seats &amp; models</p>
        <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">
          Per-seat and per-model tool-call stats, computed live from the thread record. Calls logged
          without a seat, session or model are counted as unattributed — attribution is recorded only
          when the caller supplies it, never guessed or backfilled.
        </p>
        {seatStatsQuery.isPending && <p className="mt-2 text-sm text-[var(--dim)]">Loading attribution…</p>}
        {seatStatsQuery.error && (
          <p className="mt-2 text-sm" style={{ color: "var(--danger)" }}>
            Couldn&apos;t load attribution stats.
          </p>
        )}
        {seatStats && (
          <>
            <p className="mt-2 text-sm">
              {seatStats.totalCalls === 0 ? (
                <span className="text-[var(--dim)]">No tool calls recorded yet.</span>
              ) : (
                <>
                  <span className="font-semibold tabular-nums">
                    {seatStats.coverage !== null ? `${(seatStats.coverage * 100).toFixed(1)}%` : "—"}
                  </span>{" "}
                  of calls carry attribution — {seatStats.attributedCalls} of {seatStats.totalCalls} calls;{" "}
                  {seatStats.unattributedCalls} unattributed.
                </>
              )}
            </p>
            {seatStats.seats.length > 0 && (
              <ul className="mt-3 flex flex-col gap-2">
                {seatStats.seats.map((s) => (
                  <li
                    key={s.seat}
                    className="rounded-xl border px-3 py-2.5"
                    style={{ borderColor: "var(--border)", background: "var(--surface-2)" }}
                  >
                    <p className="text-sm">
                      <span className="font-semibold">{s.seat}</span>
                      <span className="text-[var(--dim)]">
                        {" "}
                        · {s.calls} call{s.calls === 1 ? "" : "s"} · {s.ok} ok · {s.error} error
                        {s.running > 0 ? ` · ${s.running} running` : ""} · error rate {formatErrorRate(s.errorRate)} ·{" "}
                        {s.tasksTouched} task{s.tasksTouched === 1 ? "" : "s"} touched
                      </span>
                    </p>
                    <p className="mt-0.5 text-[13px] text-[var(--dim)]">
                      Total duration {formatDuration(s.totalDurationMs)} · average{" "}
                      {s.avgDurationMs !== null ? formatDuration(s.avgDurationMs) : "—"}
                    </p>
                  </li>
                ))}
              </ul>
            )}
            <p className="mt-3 text-[13px] font-semibold">By model</p>
            {seatStats.models.length === 0 ? (
              <p className="mt-1 text-[13px] text-[var(--dim)]">
                No model attribution recorded yet — models appear here once a call is logged with one.
              </p>
            ) : (
              <ul className="mt-1.5 flex flex-col gap-2">
                {seatStats.models.map((m) => (
                  <li
                    key={m.model}
                    className="rounded-xl border px-3 py-2.5"
                    style={{ borderColor: "var(--border)", background: "var(--surface-2)" }}
                  >
                    <p className="text-sm">
                      <span className="font-semibold">{m.model}</span>
                      <span className="text-[var(--dim)]">
                        {" "}
                        · {m.calls} call{m.calls === 1 ? "" : "s"} · {m.ok} ok · {m.error} error
                        {m.running > 0 ? ` · ${m.running} running` : ""} · error rate {formatErrorRate(m.errorRate)} ·{" "}
                        {m.tasksTouched} task{m.tasksTouched === 1 ? "" : "s"} touched
                      </span>
                    </p>
                    <p className="mt-0.5 text-[13px] text-[var(--dim)]">
                      Total duration {formatDuration(m.totalDurationMs)} · average{" "}
                      {m.avgDurationMs !== null ? formatDuration(m.avgDurationMs) : "—"}
                    </p>
                  </li>
                ))}
              </ul>
            )}
          </>
        )}
      </section>

      <section
        className="rounded-[var(--radius)] border p-4"
        style={{ background: "var(--surface)", borderColor: "var(--border)" }}
        aria-label="SLOs — programme classes"
      >
        <p className="text-sm font-bold">SLOs — programme classes</p>
        <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">
          Classes are derived from wave count. Two SLOs per class: the completion-without-block rate
          and the median block duration, both computed live from the record — blocked periods come
          from status entries, and only completed programmes count toward the completion rate.
        </p>
        {sloQuery.isPending && <p className="mt-2 text-sm text-[var(--dim)]">Loading SLO status…</p>}
        {sloQuery.error && (
          <p className="mt-2 text-sm" style={{ color: "var(--danger)" }}>
            Couldn&apos;t load SLO status.
          </p>
        )}
        {sloStatus && (
          <>
            <p className="mt-2 text-[13px]" style={{ color: "var(--warn)" }}>
              {sloStatus.targetNote}
            </p>
            <ul className="mt-3 flex flex-col gap-2">
              {sloStatus.classes.map((c) => (
                <li
                  key={c.class}
                  className="rounded-xl border px-3 py-2.5"
                  style={{ borderColor: "var(--border)", background: "var(--surface-2)" }}
                >
                  <p className="flex flex-wrap items-center gap-x-2.5 gap-y-1 text-sm">
                    <span className="font-semibold capitalize">{c.class}</span>
                    <span className="text-xs text-[var(--dim)]">{c.waveRange}</span>
                    <span
                      className="rounded-full px-2 py-0.5 text-xs font-semibold"
                      style={{
                        color: c.budgetStatus === "within budget" ? "var(--accent)" : "var(--danger)",
                        border: `1px solid ${c.budgetStatus === "within budget" ? "var(--accent)" : "var(--danger)"}`,
                      }}
                    >
                      {c.budgetStatus}
                    </span>
                  </p>
                  <p className="mt-1.5 text-[13px] leading-relaxed text-[var(--dim)]">
                    {c.taskCount} programme{c.taskCount === 1 ? "" : "s"} · {c.completedCount} completed ·{" "}
                    {c.everBlockedCount} ever blocked · {c.completedWithoutBlockCount} completed without a block.
                  </p>
                  <p className="mt-1 text-[13px] leading-relaxed">
                    Completion without block:{" "}
                    <span className="font-medium tabular-nums">
                      {c.noBlockCompletionRate !== null
                        ? `${(c.noBlockCompletionRate * 100).toFixed(1)}%`
                        : "— no completed programmes yet"}
                    </span>{" "}
                    <span className="text-[var(--dim)]">
                      vs target {(c.noBlockTarget * 100).toFixed(0)}%
                      {c.rateBudgetRemaining !== null
                        ? ` · budget remaining ${(c.rateBudgetRemaining * 100).toFixed(1)} points`
                        : ""}
                    </span>
                  </p>
                  <p className="mt-0.5 text-[13px] leading-relaxed">
                    Median block:{" "}
                    <span className="font-medium tabular-nums">
                      {c.medianBlockMinutes !== null ? `${c.medianBlockMinutes} min` : "— no blocked periods"}
                    </span>{" "}
                    <span className="text-[var(--dim)]">
                      vs target max {c.medianBlockTargetMinutes} min
                      {c.medianBudgetRemainingMinutes !== null
                        ? ` · budget remaining ${c.medianBudgetRemainingMinutes} min`
                        : ""}
                    </span>
                  </p>
                  <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">Error budget: {c.budgetNote}</p>
                </li>
              ))}
            </ul>
          </>
        )}
      </section>
    </div>
  );
}

const SEARCH_KINDS = ["prompt", "uplift", "tool_call", "update", "reply", "note", "status", "chain_genesis", "lane_action", "edit"] as const;

function SearchView({
  onOpen,
  initialQuery,
}: {
  onOpen: (id: number) => void;
  initialQuery: string;
}) {
  const queryClient = useQueryClient();
  const [queryInput, setQueryInput] = useState(initialQuery);
  const [kindFilter, setKindFilter] = useState<string>("");
  const [toolStatusFilter, setToolStatusFilter] = useState<string>("");
  const [taskFilter, setTaskFilter] = useState<string>("");
  const [submitted, setSubmitted] = useState<{ query: string; kind?: string; toolStatus?: string; taskId?: number } | null>(
    initialQuery.trim() ? { query: initialQuery.trim() } : null,
  );
  const [saveName, setSaveName] = useState("");
  const [saveError, setSaveError] = useState("");
  const [saveNotice, setSaveNotice] = useState("");

  useEffect(() => {
    if (initialQuery.trim()) {
      setQueryInput(initialQuery);
      setSubmitted({ query: initialQuery.trim() });
    }
  }, [initialQuery]);

  const tasksQuery = useQuery({ queryKey: ["tasks"], queryFn: () => api.listTasks({}) });
  const filtersQuery = useQuery({
    queryKey: ["search-filters"],
    queryFn: () => api.listSearchFilters({}),
  });

  const searchQuery = useQuery({
    queryKey: ["search", submitted],
    queryFn: () =>
      api.searchEntries({
        query: submitted!.query,
        ...(submitted!.taskId !== undefined ? { taskId: submitted!.taskId } : {}),
        ...(submitted!.kind ? { kind: submitted!.kind as (typeof SEARCH_KINDS)[number] } : {}),
        ...(submitted!.toolStatus ? { toolStatus: submitted!.toolStatus as "ok" | "error" | "running" } : {}),
        limit: 100,
      }),
    enabled: submitted !== null,
  });

  const saveFilter = useMutation({
    mutationFn: async () =>
      await api.saveSearchFilter({
        name: saveName.trim(),
        query: submitted!.query,
        taskId: submitted!.taskId ?? null,
        kind: (submitted!.kind as (typeof SEARCH_KINDS)[number] | undefined) ?? null,
        toolStatus: (submitted!.toolStatus as "ok" | "error" | "running" | undefined) ?? null,
      }),
    onSuccess: () => {
      setSaveName("");
      setSaveError("");
      setSaveNotice("Filter saved.");
      queryClient.invalidateQueries({ queryKey: ["search-filters"] });
    },
    onError: (e) => setSaveError(e instanceof Error ? e.message : "Couldn't save the filter."),
  });

  const deleteFilter = useMutation({
    mutationFn: async (filterId: number) => await api.deleteSearchFilter({ filterId }),
    onError: () => {},
    onSettled: () => queryClient.invalidateQueries({ queryKey: ["search-filters"] }),
  });

  const runSearch = (q: string, kind: string, toolStatus: string, taskIdStr: string) => {
    const trimmed = q.trim();
    if (!trimmed) return;
    setSubmitted({
      query: trimmed,
      ...(kind ? { kind } : {}),
      ...(toolStatus ? { toolStatus } : {}),
      ...(taskIdStr ? { taskId: Number(taskIdStr) } : {}),
    });
    setSaveNotice("");
  };

  const applyFilter = (f: SavedFilter) => {
    setQueryInput(f.query);
    setKindFilter(f.kind ?? "");
    setToolStatusFilter(f.toolStatus ?? "");
    setTaskFilter(f.taskId !== null ? String(f.taskId) : "");
    setSubmitted({
      query: f.query,
      ...(f.kind ? { kind: f.kind } : {}),
      ...(f.toolStatus ? { toolStatus: f.toolStatus } : {}),
      ...(f.taskId !== null ? { taskId: f.taskId } : {}),
    });
    setSaveNotice("");
  };

  const results: SearchResultRow[] = searchQuery.data?.results ?? [];

  return (
    <div>
      <form
        onSubmit={(e) => {
          e.preventDefault();
          runSearch(queryInput, kindFilter, toolStatusFilter, taskFilter);
        }}
        className="rounded-[var(--radius)] border p-3.5"
        style={{ background: "var(--surface)", borderColor: "var(--border)" }}
        aria-label="Global search"
      >
        <label htmlFor="global-search-input" className="mb-1 block text-sm font-medium">
          Search every entry
        </label>
        <div className="flex gap-2">
          <input
            id="global-search-input"
            {...FIELDS.searchEntries.query}
            className="min-w-0 flex-1 rounded-xl border px-3 py-2 text-base outline-none placeholder:text-[var(--dim)]"
            style={{ background: "var(--surface-2)", borderColor: "var(--border)" }}
            placeholder="Search bodies, call summaries and tool names…"
            value={queryInput}
            onChange={(e) => setQueryInput(e.target.value)}
          />
          <button
            type="submit"
            className="shrink-0 rounded-full px-4 py-2 text-sm font-semibold"
            style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.5rem" }}
          >
            Search
          </button>
        </div>
        <div className="mt-2.5 flex flex-wrap gap-2">
          <label className="flex items-center gap-1.5 text-[13px] text-[var(--dim)]">
            Task
            <select
              aria-label="Filter search by task"
              value={taskFilter}
              onChange={(e) => setTaskFilter(e.target.value)}
              className="rounded-lg border px-2 py-1 text-[13px]"
              style={{ background: "var(--surface-2)", borderColor: "var(--border)", color: "var(--text)", minHeight: "2.25rem" }}
            >
              <option value="">All tasks</option>
              {(tasksQuery.data?.tasks ?? []).map((t) => (
                <option key={t.id} value={t.id}>
                  {t.title}
                </option>
              ))}
            </select>
          </label>
          <label className="flex items-center gap-1.5 text-[13px] text-[var(--dim)]">
            Kind
            <select
              aria-label="Filter search by entry kind"
              value={kindFilter}
              onChange={(e) => setKindFilter(e.target.value)}
              className="rounded-lg border px-2 py-1 text-[13px]"
              style={{ background: "var(--surface-2)", borderColor: "var(--border)", color: "var(--text)", minHeight: "2.25rem" }}
            >
              <option value="">Any kind</option>
              {SEARCH_KINDS.map((k) => (
                <option key={k} value={k}>
                  {k}
                </option>
              ))}
            </select>
          </label>
          <label className="flex items-center gap-1.5 text-[13px] text-[var(--dim)]">
            Tool status
            <select
              aria-label="Filter search by tool status"
              value={toolStatusFilter}
              onChange={(e) => setToolStatusFilter(e.target.value)}
              className="rounded-lg border px-2 py-1 text-[13px]"
              style={{ background: "var(--surface-2)", borderColor: "var(--border)", color: "var(--text)", minHeight: "2.25rem" }}
            >
              <option value="">Any status</option>
              <option value="ok">ok</option>
              <option value="error">error</option>
              <option value="running">running</option>
            </select>
          </label>
        </div>
      </form>

      <div className="mt-3 rounded-[var(--radius)] border p-3.5" style={{ background: "var(--surface)", borderColor: "var(--border)" }} aria-label="Saved search filters">
        <p className="text-sm font-bold">Saved filters</p>
        {filtersQuery.isPending && <p className="mt-1 text-sm text-[var(--dim)]">Loading saved filters…</p>}
        {filtersQuery.data && filtersQuery.data.filters.length === 0 && (
          <p className="mt-1 text-sm text-[var(--dim)]">No saved filters yet — run a search, then save it below.</p>
        )}
        <ul className="mt-2 flex flex-col gap-1.5">
          {(filtersQuery.data?.filters ?? []).map((f) => (
            <li key={f.id} className="flex items-center gap-2">
              <button
                type="button"
                onClick={() => applyFilter(f)}
                className="min-w-0 flex-1 rounded-lg border px-3 py-1.5 text-left text-sm"
                style={{ borderColor: "var(--border)", background: "var(--surface-2)", minHeight: "2.25rem" }}
                aria-label={`Run saved filter: ${f.name}`}
              >
                <span className="font-medium">{f.name}</span>
                <span className="ml-2 text-[var(--dim)]">
                  “{f.query}”
                  {f.kind ? ` · ${f.kind}` : ""}
                  {f.toolStatus ? ` · ${f.toolStatus}` : ""}
                </span>
              </button>
              <button
                type="button"
                onClick={() => deleteFilter.mutate(f.id)}
                aria-label={`Delete saved filter: ${f.name}`}
                className="shrink-0 rounded-lg border px-2.5 text-sm text-[var(--dim)]"
                style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
              >
                Delete
              </button>
            </li>
          ))}
        </ul>
        {submitted && (
          <form
            className="mt-3 flex flex-wrap items-center gap-2 border-t pt-3"
            style={{ borderColor: "var(--border)" }}
            onSubmit={(e) => {
              e.preventDefault();
              if (!saveName.trim()) {
                setSaveError("Give the filter a name.");
                return;
              }
              setSaveError("");
              saveFilter.mutate();
            }}
          >
            <label htmlFor="save-filter-name" className="text-[13px] text-[var(--dim)]">
              Save “{submitted.query}” as
            </label>
            <input
              id="save-filter-name"
              {...FIELDS.saveSearchFilter.name}
              className="min-w-0 flex-1 rounded-lg border px-2.5 py-1.5 text-sm outline-none placeholder:text-[var(--dim)]"
              style={{ background: "var(--surface-2)", borderColor: "var(--border)", minHeight: "2.25rem" }}
              placeholder="Filter name"
              value={saveName}
              onChange={(e) => setSaveName(e.target.value)}
            />
            <button
              type="submit"
              disabled={saveFilter.isPending}
              className="rounded-full border px-3 py-1.5 text-[13px] font-medium disabled:opacity-50"
              style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
            >
              {saveFilter.isPending ? "Saving…" : "Save filter"}
            </button>
            {saveError && (
              <span role="alert" className="text-[13px]" style={{ color: "var(--danger)" }}>
                {saveError}
              </span>
            )}
            {saveNotice && (
              <span role="status" className="text-[13px]" style={{ color: "var(--accent)" }}>
                {saveNotice}
              </span>
            )}
          </form>
        )}
      </div>

      <div className="mt-4" aria-live="polite">
        {submitted === null && (
          <p className="py-4 text-sm text-[var(--dim)]">Type a query above to search across every task&apos;s thread — bodies, call summaries and tool names.</p>
        )}
        {submitted !== null && searchQuery.isPending && <TaskListSkeleton />}
        {submitted !== null && searchQuery.error && (
          <SceneState
            glyph="alert"
            danger
            title="Search failed"
            line="The entry search didn't answer. Your query is untouched — retry it, or narrow it with the filters above."
            actionLabel="Retry search"
            onAction={() => searchQuery.refetch()}
          />
        )}
        {submitted !== null && searchQuery.data && (
          <>
            <p className="mb-2 text-sm text-[var(--dim)]">
              {searchQuery.data.total} {searchQuery.data.total === 1 ? "match" : "matches"} for “{searchQuery.data.query}”
              {searchQuery.data.total > results.length ? ` — showing newest ${results.length}` : ""}, newest first
            </p>
            {results.length === 0 ? (
              <SceneState
                glyph="search"
                title="No entries match that search"
                line="Nothing in any thread — bodies, call summaries or tool names — matches with these filters. Loosen a filter, or clear the search and start again."
                actionLabel="Clear search"
                onAction={() => {
                  setSubmitted(null);
                  setQueryInput("");
                }}
              />
            ) : (
              <ul className="flex flex-col gap-2">
                {results.map((r) => (
                  <li key={r.entryId}>
                    <button
                      type="button"
                      onClick={() => onOpen(r.taskId)}
                      className="block w-full rounded-[var(--radius)] border p-3.5 text-left"
                      style={{ background: "var(--surface)", borderColor: "var(--border)" }}
                      aria-label={`Open task ${r.taskTitle} at matching entry`}
                    >
                      <p className="flex flex-wrap items-center gap-x-2 gap-y-0.5 text-xs text-[var(--dim)]">
                        <span className="font-semibold text-[var(--text)]">{r.taskTitle}</span>
                        <span>· {r.kind}</span>
                        {r.toolName && <span>· {r.toolName}</span>}
                        {r.toolStatus && <span>· {r.toolStatus}</span>}
                        <span>· {formatTime(r.createdAt)}</span>
                        <span>· matched in {r.matchedField}</span>
                      </p>
                      <p className="mt-1.5 text-sm leading-relaxed">{r.excerpt}</p>
                    </button>
                  </li>
                ))}
              </ul>
            )}
          </>
        )}
      </div>
    </div>
  );
}

// — Timeline replay, fleet diff, natural-language query (Wave 9) ————————
type TaskAtTimeData = ApiResponse<typeof api, "getTaskAtTime">;
type FleetDiffData = ApiResponse<typeof api, "diffFleet">["diff"];
type QueryData = ApiResponse<typeof api, "queryEntries">;

function toLocalInputValue(d: Date): string {
  const pad = (n: number) => String(n).padStart(2, "0");
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}T${pad(d.getHours())}:${pad(d.getMinutes())}`;
}

function waveAtTimeColor(status: string): string {
  if (status === "done") return "var(--accent)";
  if (status === "running") return "var(--warn)";
  if (status === "blocked") return "var(--danger)";
  return "var(--dim)";
}

function ReplayPanel({ taskId, entries }: { taskId: number; entries: Entry[] }) {
  const sorted = [...entries].sort((a, b) => a.createdAt.localeCompare(b.createdAt) || a.id - b.id);
  const [index, setIndex] = useState<number>(() => Math.max(0, sorted.length - 1));
  const [following, setFollowing] = useState(true);
  const [customAt, setCustomAt] = useState("");
  // Keep the scrubber at the latest entry until the user moves it
  // (PR #135 review F-8): while following, the position tracks the newest
  // entry as polling appends; scrubbing away pins the position, and
  // scrubbing back to the end resumes following.
  const clampedIndex =
    sorted.length === 0
      ? 0
      : following
        ? sorted.length - 1
        : Math.min(index, sorted.length - 1);
  const scrubAt = sorted[clampedIndex]?.createdAt ?? null;
  const effectiveAt = customAt ? new Date(customAt).toISOString() : scrubAt;

  const replayQuery = useQuery({
    queryKey: ["task-at-time", taskId, effectiveAt],
    queryFn: () => api.getTaskAtTime({ taskId, at: effectiveAt! }),
    enabled: effectiveAt !== null,
  });
  const replay: TaskAtTimeData | null = replayQuery.data ?? null;

  if (sorted.length === 0) {
    return (
      <section aria-label="Timeline replay" className="mb-6 rounded-[var(--radius)] border p-4" style={{ background: "var(--surface)", borderColor: "var(--border)" }}>
        <h2 className="text-sm font-semibold">Replay</h2>
        <p className="mt-1 text-sm text-[var(--dim)]">No entries yet — replay appears once the thread has history.</p>
      </section>
    );
  }

  return (
    <section aria-label="Timeline replay" className="mb-6 rounded-[var(--radius)] border p-4" style={{ background: "var(--surface)", borderColor: "var(--border)" }}>
      <div className="flex flex-wrap items-center justify-between gap-2">
        <h2 className="text-sm font-semibold">Replay <span className="font-normal text-[var(--dim)]">— state at a past moment</span></h2>
        {replay && <span className="text-xs text-[var(--dim)]">{formatTime(replay.at)}</span>}
      </div>
      <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">
        Scrub through this task&apos;s entry timeline. Wave states are derived from status entries and wave records; a wave whose earlier state cannot be derived is shown as unknown, not guessed.
      </p>
      <div className="mt-3">
        <label htmlFor={`replay-scrub-${taskId}`} className="mb-1 block text-[13px] text-[var(--dim)]">
          Time scrubber — entry {clampedIndex + 1} of {sorted.length}
          {sorted[clampedIndex] ? ` · #${sorted[clampedIndex].id} · ${formatTime(sorted[clampedIndex].createdAt)}` : ""}
        </label>
        <input
          id={`replay-scrub-${taskId}`}
          type="range"
          aria-label="Scrub through the task timeline"
          min={0}
          max={Math.max(0, sorted.length - 1)}
          step={1}
          value={clampedIndex}
          onChange={(e) => {
            const next = Number(e.target.value);
            setCustomAt("");
            setIndex(next);
            setFollowing(next >= sorted.length - 1);
          }}
          className="w-full"
          style={{ minHeight: "2rem" }}
        />
        <div className="flex justify-between text-xs text-[var(--dim)]">
          <span>{sorted[0] ? formatTime(sorted[0].createdAt) : ""}</span>
          <span>{(() => { const last = sorted[sorted.length - 1]; return last ? formatTime(last.createdAt) : ""; })()}</span>
        </div>
      </div>
      <div className="mt-2 flex flex-wrap items-end gap-2">
        <div>
          <label htmlFor={`replay-custom-${taskId}`} className="mb-1 block text-[13px] text-[var(--dim)]">Or pick an exact time</label>
          <input
            id={`replay-custom-${taskId}`}
            type="datetime-local"
            aria-label="Pick an exact replay time"
            value={customAt}
            onChange={(e) => setCustomAt(e.target.value)}
            className="rounded-lg border px-2 py-1.5 text-sm"
            style={{ background: "var(--surface-2)", borderColor: "var(--border)", color: "var(--text)", minHeight: "2.25rem" }}
          />
        </div>
        {customAt && (
          <button type="button" onClick={() => setCustomAt("")} className="rounded-full border px-3 py-1.5 text-[13px]" style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}>
            Back to scrubber
          </button>
        )}
        <button
          type="button"
          onClick={() => { setCustomAt(""); setIndex(sorted.length - 1); setFollowing(true); }}
          className="rounded-full border px-3 py-1.5 text-[13px]"
          style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
          aria-label="Jump replay to the latest entry"
        >
          Jump to latest
        </button>
      </div>

      {replayQuery.isPending && <p className="mt-3 text-sm text-[var(--dim)]">Reconstructing state…</p>}
      {replayQuery.error && (
        <p className="mt-3 text-sm" style={{ color: "var(--danger)" }} role="alert">
          Couldn&apos;t reconstruct the state at that time. Try another moment.
        </p>
      )}
      {replay && (
        <div className="mt-3 border-t pt-3" style={{ borderColor: "var(--border)" }}>
          <StatusLine status={replay.taskStatus} line={replay.taskStatusLine} manual={replay.statusManual} />
          {!replay.statusCertain && (
            <p className="mt-1 text-[13px]" style={{ color: "var(--warn)" }}>
              Some wave states are unknown at that time — their change times cannot be derived from the record.
            </p>
          )}
          <p className="mt-1.5 text-[13px] text-[var(--dim)]">
            {replay.entryCount} {replay.entryCount === 1 ? "entry" : "entries"} existed by then
            {replay.lastEntry ? (
              <> · last entry <span className="font-medium text-[var(--text)]">#{replay.lastEntry.id}</span> ({replay.lastEntry.kind}) at {formatTime(replay.lastEntry.createdAt)}: <span className="text-[var(--text)]">{replay.lastEntry.body.slice(0, 160)}{replay.lastEntry.body.length > 160 ? "…" : ""}</span></>
            ) : " · no entries yet at that time"}
          </p>
          <ul className="mt-3 flex flex-col gap-1.5" aria-label="Waves at the selected time">
            {replay.waves.map((w) => (
              <li key={w.waveId} className="flex flex-wrap items-baseline gap-x-2.5 gap-y-0.5 rounded-xl border px-3 py-2 text-sm" style={{ borderColor: "var(--border)", background: "var(--surface-2)" }}>
                <span className="font-medium">Wave {w.position} — {w.title}</span>
                <span className="rounded-full px-2 py-0.5 text-xs font-semibold capitalize" style={{ color: waveAtTimeColor(w.statusAtTime), border: `1px solid ${waveAtTimeColor(w.statusAtTime)}` }}>
                  {w.statusAtTime === "unknown" ? "unknown at that time" : w.statusAtTime}
                </span>
                {!w.existed && <span className="text-xs text-[var(--dim)]">not yet created</span>}
                <span className="w-full text-xs text-[var(--dim)]">{w.basis}{w.sourceEntryId ? ` · entry #${w.sourceEntryId}` : ""}</span>
              </li>
            ))}
            {replay.waves.length === 0 && <li className="text-sm text-[var(--dim)]">No waves on this task.</li>}
          </ul>
        </div>
      )}
    </section>
  );
}

function DiffSummary({ diff, onOpen }: { diff: FleetDiffData; onOpen: (id: number) => void }) {
  return (
    <div className="flex flex-col gap-4">
      <div className="grid grid-cols-2 gap-3 sm:grid-cols-4">
        <div><p className="text-xs text-[var(--dim)]">Waves ticked</p><p className="mt-0.5 text-base font-semibold tabular-nums">{diff.wavesTicked.length}</p></div>
        <div><p className="text-xs text-[var(--dim)]">Status changes</p><p className="mt-0.5 text-base font-semibold tabular-nums">{diff.statusChanges.length}</p></div>
        <div><p className="text-xs text-[var(--dim)]">Entries added</p><p className="mt-0.5 text-base font-semibold tabular-nums">{diff.totalEntriesAdded}</p></div>
        <div><p className="text-xs text-[var(--dim)]">Tool calls</p><p className="mt-0.5 text-base font-semibold tabular-nums">{diff.toolCallsCompleted} ok · {diff.toolCallsFailed} failed</p></div>
      </div>

      <div>
        <p className="text-sm font-semibold">Waves ticked</p>
        {diff.wavesTicked.length === 0 ? (
          <p className="mt-1 text-sm text-[var(--dim)]">No waves ticked in this window.</p>
        ) : (
          <ul className="mt-1.5 flex flex-col gap-1.5">
            {diff.wavesTicked.map((w) => (
              <li key={w.entryId}>
                <button type="button" onClick={() => onOpen(w.taskId)} className="block w-full rounded-xl border px-3 py-2 text-left text-sm" style={{ borderColor: "var(--border)", background: "var(--surface-2)", minHeight: "2.25rem" }} aria-label={`Open task ${w.taskTitle} — wave ticked evidence entry ${w.entryId}`}>
                  <span className="font-medium">{w.taskTitle}</span> — Wave {w.position}: {w.waveTitle} <span className="text-[var(--dim)]">· {formatTime(w.at)} · entry #{w.entryId}</span>
                </button>
              </li>
            ))}
          </ul>
        )}
      </div>

      <div>
        <p className="text-sm font-semibold">Tasks whose status changed</p>
        {diff.statusChanges.length === 0 ? (
          <p className="mt-1 text-sm text-[var(--dim)]">No task changed status in this window.</p>
        ) : (
          <ul className="mt-1.5 flex flex-col gap-1.5">
            {diff.statusChanges.map((s) => (
              <li key={s.taskId}>
                <button type="button" onClick={() => onOpen(s.taskId)} className="block w-full rounded-xl border px-3 py-2 text-left text-sm" style={{ borderColor: "var(--border)", background: "var(--surface-2)", minHeight: "2.25rem" }} aria-label={`Open task ${s.taskTitle} — status changed from ${s.fromStatus} to ${s.toStatus}`}>
                  <span className="font-medium">{s.taskTitle}</span>: <span style={{ color: statusColor(s.fromStatus) }}>{s.fromStatus}</span> → <span style={{ color: statusColor(s.toStatus) }}>{s.toStatus}</span>
                  {s.evidenceEntryIds.length > 0 && <span className="text-[var(--dim)]"> · evidence {s.evidenceEntryIds.map((id) => `#${id}`).join(", ")}</span>}
                </button>
              </li>
            ))}
          </ul>
        )}
      </div>

      <div>
        <p className="text-sm font-semibold">Entries added per task</p>
        {diff.entriesAddedPerTask.length === 0 ? (
          <p className="mt-1 text-sm text-[var(--dim)]">No entries were added in this window.</p>
        ) : (
          <ul className="mt-1.5 flex flex-col gap-1.5">
            {diff.entriesAddedPerTask.map((r) => (
              <li key={r.taskId} className="flex flex-wrap items-baseline gap-x-2 rounded-xl border px-3 py-2 text-sm" style={{ borderColor: "var(--border)", background: "var(--surface-2)" }}>
                <button type="button" onClick={() => onOpen(r.taskId)} className="font-medium underline-offset-2 hover:underline" style={{ minHeight: "2rem" }} aria-label={`Open task ${r.taskTitle}`}>{r.taskTitle}</button>
                <span className="tabular-nums">{r.count} added</span>
                <span className="text-xs text-[var(--dim)]">entries {r.entryIds.map((id) => `#${id}`).join(", ")}{r.count > r.entryIds.length ? "…" : ""}</span>
              </li>
            ))}
          </ul>
        )}
      </div>

      <div>
        <p className="text-sm font-semibold">Tool calls in the window</p>
        {diff.toolCallItems.length === 0 ? (
          <p className="mt-1 text-sm text-[var(--dim)]">No tool calls completed or failed in this window.</p>
        ) : (
          <ul className="mt-1.5 flex flex-col gap-1.5">
            {diff.toolCallItems.map((t) => (
              <li key={t.entryId}>
                <button type="button" onClick={() => onOpen(t.taskId)} className="block w-full rounded-xl border px-3 py-2 text-left text-sm" style={{ borderColor: "var(--border)", background: "var(--surface-2)", minHeight: "2.25rem" }} aria-label={`Open task ${t.taskTitle} — tool call entry ${t.entryId}, ${t.toolStatus}`}>
                  <span className="font-medium">{t.taskTitle}</span> · {t.toolName ?? "tool"} — <span style={{ color: t.toolStatus === "error" ? "var(--danger)" : "var(--accent)" }}>{t.toolStatus === "error" ? "failed" : "completed"}</span>
                  <span className="text-[var(--dim)]"> · {formatTime(t.at)} · entry #{t.entryId}</span>
                  <span className="mt-0.5 block text-[13px] text-[var(--dim)]">{t.summary}</span>
                </button>
              </li>
            ))}
          </ul>
        )}
      </div>
    </div>
  );
}

function DiffPanel({ onOpen }: { onOpen: (id: number) => void }) {
  const now = new Date();
  const yesterday = new Date(now.getTime() - 86400000);
  const [fromInput, setFromInput] = useState(() => toLocalInputValue(yesterday));
  const [toInput, setToInput] = useState(() => toLocalInputValue(now));
  const [range, setRange] = useState<{ from: string; to: string } | null>(null);
  const [formError, setFormError] = useState("");

  const diffQuery = useQuery({
    queryKey: ["fleet-diff", range],
    queryFn: () => api.diffFleet({ from: range!.from, to: range!.to }),
    enabled: range !== null,
  });

  return (
    <section aria-label="Fleet diff" className="rounded-[var(--radius)] border p-4" style={{ background: "var(--surface)", borderColor: "var(--border)" }}>
      <p className="text-sm font-bold">Diff — what changed between two moments</p>
      <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">Computed from entry timestamps across every task. Nothing is stored.</p>
      <form
        className="mt-3 flex flex-wrap items-end gap-2"
        onSubmit={(e) => {
          e.preventDefault();
          const from = new Date(fromInput);
          const to = new Date(toInput);
          if (Number.isNaN(from.getTime()) || Number.isNaN(to.getTime())) { setFormError("Pick both times."); return; }
          if (to.getTime() <= from.getTime()) { setFormError("The end time must be after the start time."); return; }
          setFormError("");
          setRange({ from: from.toISOString(), to: to.toISOString() });
        }}
      >
        <div>
          <label htmlFor="diff-from" className="mb-1 block text-[13px] text-[var(--dim)]">From</label>
          <input id="diff-from" type="datetime-local" aria-label="Diff start time" value={fromInput} onChange={(e) => setFromInput(e.target.value)} className="rounded-lg border px-2 py-1.5 text-sm" style={{ background: "var(--surface-2)", borderColor: "var(--border)", color: "var(--text)", minHeight: "2.25rem" }} />
        </div>
        <div>
          <label htmlFor="diff-to" className="mb-1 block text-[13px] text-[var(--dim)]">To</label>
          <input id="diff-to" type="datetime-local" aria-label="Diff end time" value={toInput} onChange={(e) => setToInput(e.target.value)} className="rounded-lg border px-2 py-1.5 text-sm" style={{ background: "var(--surface-2)", borderColor: "var(--border)", color: "var(--text)", minHeight: "2.25rem" }} />
        </div>
        <button type="submit" className="rounded-full px-4 py-2 text-sm font-semibold" style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.5rem" }}>
          Compare
        </button>
        {formError && <span role="alert" className="text-[13px]" style={{ color: "var(--danger)" }}>{formError}</span>}
      </form>
      <div className="mt-3" aria-live="polite">
        {range === null && <p className="text-sm text-[var(--dim)]">Pick a window and compare — try the last 24 hours to see everything that moved.</p>}
        {range !== null && diffQuery.isPending && <p className="text-sm text-[var(--dim)]">Computing the diff…</p>}
        {range !== null && diffQuery.error && <p className="text-sm" style={{ color: "var(--danger)" }} role="alert">{diffQuery.error instanceof Error ? diffQuery.error.message : "Couldn't compute that diff."}</p>}
        {range !== null && diffQuery.data && (
          <>
            <p className="mb-3 text-[13px] text-[var(--dim)]">{formatTime(diffQuery.data.diff.from)} → {formatTime(diffQuery.data.diff.to)}</p>
            <DiffSummary diff={diffQuery.data.diff} onOpen={onOpen} />
          </>
        )}
      </div>
    </section>
  );
}

function QueryPanel({ onOpen }: { onOpen: (id: number) => void }) {
  const [question, setQuestion] = useState("");
  const [submitted, setSubmitted] = useState("");
  const [formError, setFormError] = useState("");
  const query = useQuery({
    queryKey: ["query-entries", submitted],
    queryFn: () => api.queryEntries({ question: submitted }),
    enabled: submitted !== "",
  });
  const data: QueryData | null = query.data ?? null;
  const examples = ["Which tasks are blocked and why?", "What landed today?", "Which calls failed?", "What changed since yesterday?"];

  return (
    <section aria-label="Ask the fleet" className="rounded-[var(--radius)] border p-4" style={{ background: "var(--surface)", borderColor: "var(--border)" }}>
      <p className="text-sm font-bold">Ask — questions answered from the entry record</p>
      <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">
        Understood questions: blocked tasks and why, what landed today, which calls failed, and what changed since yesterday / last week / today. Anything else is answered by keyword evidence and labelled as such. Every answer cites entry ids.
      </p>
      <form
        className="mt-3 flex gap-2"
        onSubmit={(e) => {
          e.preventDefault();
          if (!question.trim()) { setFormError("Ask a question first."); return; }
          setFormError("");
          setSubmitted(question.trim());
        }}
      >
        <label htmlFor="fleet-question" className="sr-only">Ask a question about the fleet</label>
        <input
          id="fleet-question"
          {...FIELDS.queryEntries.question}
          className="min-w-0 flex-1 rounded-xl border px-3 py-2 text-base outline-none placeholder:text-[var(--dim)]"
          style={{ background: "var(--surface-2)", borderColor: "var(--border)", minHeight: "2.5rem" }}
          placeholder="e.g. Which tasks are blocked and why?"
          value={question}
          onChange={(e) => setQuestion(e.target.value)}
        />
        <button type="submit" className="shrink-0 rounded-full px-4 py-2 text-sm font-semibold" style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.5rem" }}>
          Ask
        </button>
      </form>
      {formError && <p role="alert" className="mt-1.5 text-[13px]" style={{ color: "var(--danger)" }}>{formError}</p>}
      <div className="mt-2 flex flex-wrap gap-1.5">
        {examples.map((ex) => (
          <button key={ex} type="button" onClick={() => { setQuestion(ex); setFormError(""); setSubmitted(ex); }} className="rounded-full border px-3 py-1 text-[13px]" style={{ borderColor: "var(--border)", minHeight: "2.25rem" }} aria-label={`Ask: ${ex}`}>
            {ex}
          </button>
        ))}
      </div>
      <div className="mt-3" aria-live="polite">
        {submitted && query.isPending && <p className="text-sm text-[var(--dim)]">Answering from the entry record…</p>}
        {submitted && query.error && <p className="text-sm" style={{ color: "var(--danger)" }} role="alert">Couldn&apos;t answer that question. Try again.</p>}
        {data && (
          <div className="rounded-xl border px-3.5 py-3" style={{ borderColor: "var(--border)", background: "var(--surface-2)" }} role="region" aria-label="Answer">
            <p className="flex flex-wrap items-center gap-2 text-xs">
              <span className="rounded-full px-2 py-0.5 font-semibold" style={{ color: data.understood ? "var(--accent)" : "var(--warn)", border: `1px solid ${data.understood ? "var(--accent)" : "var(--warn)"}` }}>
                {data.understood ? `Understood · ${data.intent.replace(/_/g, " ")}` : "Keyword evidence — not understood as a query"}
              </span>
              {data.range && <span className="text-[var(--dim)]">{formatTime(data.range.from)} → {formatTime(data.range.to)}</span>}
            </p>
            <p className="mt-2 text-sm leading-relaxed">{data.answer}</p>
            {data.diff && (
              <p className="mt-1.5 text-[13px] text-[var(--dim)]">
                In that window: {data.diff.wavesTicked.length} waves ticked · {data.diff.statusChanges.length} status changes · {data.diff.totalEntriesAdded} entries added · {data.diff.toolCallsCompleted} calls completed · {data.diff.toolCallsFailed} failed.
              </p>
            )}
            <p className="mt-3 text-[13px] font-semibold">Evidence</p>
            {data.evidence.length === 0 ? (
              <p className="mt-1 text-[13px] text-[var(--dim)]">No entries support this answer — it is a statement that nothing matching was found.</p>
            ) : (
              <ul className="mt-1.5 flex flex-col gap-1.5">
                {data.evidence.map((ev) => (
                  <li key={ev.entryId}>
                    <button type="button" onClick={() => onOpen(ev.taskId)} className="block w-full rounded-lg border px-3 py-2 text-left text-[13px]" style={{ borderColor: "var(--border)", background: "var(--surface)", minHeight: "2.25rem" }} aria-label={`Open task ${ev.taskTitle} — evidence entry ${ev.entryId}`}>
                      <span className="font-medium">#{ev.entryId}</span> · {ev.taskTitle} · {ev.kind} · {formatTime(ev.createdAt)}
                      <span className="mt-0.5 block text-[var(--dim)]">{ev.excerpt}</span>
                    </button>
                  </li>
                ))}
              </ul>
            )}
          </div>
        )}
      </div>
    </section>
  );
}

function FleetTimelineView({ onOpen }: { onOpen: (id: number) => void }) {
  return (
    <div className="flex flex-col gap-4">
      <QueryPanel onOpen={onOpen} />
      <DiffPanel onOpen={onOpen} />
      <p className="text-[13px] leading-relaxed text-[var(--dim)]">
        Per-task replay lives inside each task: open a programme and use its Replay panel to scrub that task&apos;s own timeline.
      </p>
    </div>
  );
}

// — Anomalies + dependency graph (Wave 10) ————————————————————————————————
type AnomaliesData = ApiResponse<typeof api, "getAnomalies">;
type AnomalyRow = AnomaliesData["anomalies"][number];
type DepGraphData = ApiResponse<typeof api, "getDependencyGraph">;

const ANOMALY_LABELS: Record<AnomalyRow["type"], string> = {
  failing_call_type: "Failing call type",
  velocity_halving: "Velocity halving",
  error_rate_spike: "Error-rate spike",
  long_running_call: "Long-running call",
};

function anomalyMetricsLine(a: AnomalyRow): string {
  const m = a.metrics;
  const parts: string[] = [];
  if (m.totalCalls !== null && a.type === "failing_call_type") parts.push(`${m.errorCalls ?? 0} errors / ${m.totalCalls} calls · ${(m.errorRate !== null ? (m.errorRate * 100).toFixed(1) : "—")}% error rate (last 20, threshold 25%, min 4 calls)`);
  if (m.recentRatePerDay !== null && m.priorRatePerDay !== null) parts.push(`Last 24h: ${m.recentRatePerDay} entries/day · Prior 24h: ${m.priorRatePerDay} entries/day`);
  if (m.windowErrorRate !== null && m.allTimeErrorRate !== null) parts.push(`Last 24h: ${(m.windowErrorRate * 100).toFixed(1)}% · All-time: ${(m.allTimeErrorRate * 100).toFixed(1)}% · Spike: ${m.spikePoints !== null ? m.spikePoints.toFixed(1) : "—"} points (threshold 15, min 5 window calls)`);
  if (m.ageMinutes !== null) parts.push(`Running for ${m.ageMinutes}m · Threshold ${m.thresholdMinutes ?? "—"}m${m.medianDurationMs !== null ? ` · Median completed call ${formatDuration(m.medianDurationMs)}` : " · No median — 1h threshold"}`);
  return parts.join(" · ");
}

function AnomaliesView({ onOpen }: { onOpen: (id: number) => void }) {
  const q = useQuery({ queryKey: ["anomalies"], queryFn: () => api.getAnomalies({}), refetchInterval: POLL_INTERVAL_MS });
  const data: AnomaliesData | null = q.data ?? null;
  if (q.isPending) return <TaskListSkeleton />;
  if (q.error || !data)
    return (
      <SceneState
        glyph="alert"
        danger
        title="Couldn't compute anomalies"
        line="The anomaly pass over the entry log didn't answer. Nothing was changed — run it again."
        actionLabel="Retry"
        onAction={() => q.refetch()}
      />
    );
  return (
    <div>
      <p className="mb-3 text-sm leading-relaxed text-[var(--dim)]">
        Computed at read time from the entry log — nothing is stored. Thresholds: failing call type ≥25% errors over its last 20 calls (min 4); velocity halving = last-24h entries under half the prior 24h (running tasks, both windows must have data); error-rate spike ≥15 points over all-time (min 5 calls in window); long-running = still running past 2× the task&apos;s median call duration, or 1h with no median. Generated {formatTime(data.generatedAt)}.
      </p>
      <div className="mb-4 grid grid-cols-2 gap-3 sm:grid-cols-5">
        <div><p className="text-xs text-[var(--dim)]">Total flags</p><p className="mt-0.5 text-base font-semibold tabular-nums">{data.counts.total}</p></div>
        <div><p className="text-xs text-[var(--dim)]">Failing call types</p><p className="mt-0.5 text-base font-semibold tabular-nums">{data.counts.failing_call_type}</p></div>
        <div><p className="text-xs text-[var(--dim)]">Velocity halving</p><p className="mt-0.5 text-base font-semibold tabular-nums">{data.counts.velocity_halving}</p></div>
        <div><p className="text-xs text-[var(--dim)]">Error-rate spikes</p><p className="mt-0.5 text-base font-semibold tabular-nums">{data.counts.error_rate_spike}</p></div>
        <div><p className="text-xs text-[var(--dim)]">Long-running calls</p><p className="mt-0.5 text-base font-semibold tabular-nums">{data.counts.long_running_call}</p></div>
      </div>
      {data.anomalies.length === 0 ? (
        <SceneState
          glyph="radar"
          title="No anomalies detected"
          line="No call type, velocity, error-rate or long-running pattern in the current entry log crosses its threshold. That is a statement about the logged record, not a guarantee — flags appear here the moment the evidence does."
        />
      ) : (
        <ul className="flex flex-col gap-3">
          {data.anomalies.map((a) => (
            <li key={a.id} className="rounded-[var(--radius)] border p-4" style={{ background: "var(--surface)", borderColor: "var(--border)" }}>
              <p className="flex flex-wrap items-center gap-2 text-sm">
                <span className="rounded-full px-2.5 py-0.5 text-xs font-bold" style={{ color: "var(--danger)", border: "1px solid var(--danger)" }}>{ANOMALY_LABELS[a.type]}</span>
                <span className="rounded-full px-2.5 py-0.5 text-xs font-semibold text-[var(--dim)]" style={{ border: "1px solid var(--border)" }}>{a.scope === "fleet" ? "Fleet-wide" : "Per task"}</span>
                {a.taskTitle && (
                  <button type="button" onClick={() => a.taskId !== null && onOpen(a.taskId)} className="font-semibold underline-offset-2 hover:underline" style={{ minHeight: "2rem" }} aria-label={`Open task: ${a.taskTitle}`}>{a.taskTitle}</button>
                )}
                {a.toolName && <span className="text-[var(--dim)]">· {a.toolName}</span>}
              </p>
              <p className="mt-1.5 text-sm leading-relaxed">{a.summary}</p>
              {anomalyMetricsLine(a) && <p className="mt-1 text-[13px] tabular-nums text-[var(--dim)]">{anomalyMetricsLine(a)}</p>}
              <p className="mt-2 text-[13px] font-semibold">Evidence</p>
              <div className="mt-1 flex flex-wrap gap-1.5">
                {a.evidence.slice(0, 20).map((ev) => (
                  <button key={`${a.id}-${ev.entryId}`} type="button" onClick={() => onOpen(ev.taskId)} className="rounded-full border px-2.5 py-0.5 text-xs" style={{ borderColor: "var(--border)", minHeight: "2rem" }} aria-label={`Open task ${ev.taskTitle} — anomaly evidence entry ${ev.entryId}`}>
                    #{ev.entryId} · {ev.taskTitle}
                  </button>
                ))}
                {a.evidence.length > 20 && <span className="self-center text-xs text-[var(--dim)]">+{a.evidence.length - 20} more entries ({a.evidenceEntryIds.join(", ")})</span>}
                {a.evidence.length === 0 && <span className="text-xs text-[var(--dim)]">No evidence entries.</span>}
              </div>
            </li>
          ))}
        </ul>
      )}
    </div>
  );
}

function DependenciesView({ onOpen }: { onOpen: (id: number) => void }) {
  const q = useQuery({ queryKey: ["dependency-graph"], queryFn: () => api.getDependencyGraph({}), refetchInterval: POLL_INTERVAL_MS });
  const data: DepGraphData | null = q.data ?? null;
  if (q.isPending) return <p className="py-8 text-sm text-[var(--dim)]">Building the dependency graph from evidenced references…</p>;
  if (q.error || !data) return <p className="py-8 text-sm" style={{ color: "var(--danger)" }} role="alert">Couldn&apos;t build the dependency graph. Reopen the Space to try again.</p>;

  // Simple circular layout — positions are presentation only; the edges
  // below carry the actual evidence.
  const W = 720;
  const H = 420;
  const cx = W / 2;
  const cy = H / 2;
  const rx = Math.max(120, W / 2 - 110);
  const ry = Math.max(90, H / 2 - 70);
  const pos = new Map<number, { x: number; y: number }>();
  data.nodes.forEach((n, i) => {
    if (data.nodes.length === 1) { pos.set(n.taskId, { x: cx, y: cy }); return; }
    const angle = (i / data.nodes.length) * Math.PI * 2 - Math.PI / 2;
    pos.set(n.taskId, { x: cx + rx * Math.cos(angle), y: cy + ry * Math.sin(angle) });
  });

  return (
    <div className="flex flex-col gap-4">
      <p className="text-sm leading-relaxed text-[var(--dim)]">
        Edges exist only where the record evidences them: a dependency statement (“waits on”, “blocked on”, “depends on”, “blocked by”, “waiting for”) naming another programme in a status/blocked entry or a task prompt, a tracker-sync record, or an entry referencing another task&apos;s known Linear issue in a dependency or blocked context. A bare mention is not a dependency. No evidenced relationship, no edge. An arrow A → B reads “A depends on B”. Generated {formatTime(data.generatedAt)}.
      </p>

      <section className="rounded-[var(--radius)] border p-3" style={{ background: "var(--surface)", borderColor: "var(--border)" }} aria-label="Dependency graph diagram">
        {data.nodes.length === 0 ? (
          <p className="py-6 text-center text-sm text-[var(--dim)]">No programmes yet — the graph appears once tasks are tracked.</p>
        ) : (
          <svg viewBox={`0 0 ${W} ${H}`} className="w-full" role="img" aria-label={`Dependency graph: ${data.nodes.length} programmes, ${data.edges.length} evidenced dependencies`}>
            <defs>
              <marker id="dep-arrow" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">
                <path d="M 0 0 L 10 5 L 0 10 z" fill="var(--dim)" />
              </marker>
            </defs>
            {data.edges.map((e, i) => {
              const from = pos.get(e.fromTaskId);
              const to = pos.get(e.toTaskId);
              if (!from || !to) return null;
              const dx = to.x - from.x;
              const dy = to.y - from.y;
              const len = Math.hypot(dx, dy) || 1;
              const ux = dx / len;
              const uy = dy / len;
              return <line key={i} x1={from.x + ux * 30} y1={from.y + uy * 30} x2={to.x - ux * 34} y2={to.y - uy * 34} stroke="var(--dim)" strokeWidth="1.5" markerEnd="url(#dep-arrow)" opacity="0.8" />;
            })}
            {data.nodes.map((n) => {
              const p = pos.get(n.taskId);
              if (!p) return null;
              const color = statusColor(n.status);
              const label = n.title.length > 20 ? `${n.title.slice(0, 20)}…` : n.title;
              return (
                <g key={n.taskId}>
                  <circle cx={p.x} cy={p.y} r="26" fill="var(--surface-2)" stroke={color} strokeWidth="2" />
                  <text x={p.x} y={p.y + 4} textAnchor="middle" fontSize="12" fontWeight="700" fill={color}>#{n.taskId}</text>
                  <text x={p.x} y={p.y + 42} textAnchor="middle" fontSize="11" fill="var(--text)">{label}</text>
                  <text x={p.x} y={p.y + 56} textAnchor="middle" fontSize="10" fill="var(--dim)">{n.status}</text>
                </g>
              );
            })}
          </svg>
        )}
        <div className="flex flex-wrap gap-1.5 border-t pt-2.5" style={{ borderColor: "var(--border)" }}>
          {data.nodes.map((n) => (
            <button key={n.taskId} type="button" onClick={() => onOpen(n.taskId)} className="rounded-full border px-2.5 py-1 text-xs" style={{ borderColor: "var(--border)", minHeight: "2rem" }} aria-label={`Open task: ${n.title} (${n.status})`}>
              <span className="mr-1.5 inline-block h-2 w-2 rounded-full" style={{ background: statusColor(n.status) }} aria-hidden />#{n.taskId} {n.title} · {n.status}
            </button>
          ))}
        </div>
      </section>

      <section aria-label="Evidenced dependencies">
        <p className="text-sm font-bold">Dependencies ({data.edges.length})</p>
        {data.edges.length === 0 ? (
          <p className="mt-1 text-sm text-[var(--dim)]">No evidenced dependencies in the record — no entry, prompt or tracker record names another programme in a dependency statement, so the graph honestly has no edges.</p>
        ) : (
          <ul className="mt-2 flex flex-col gap-2">
            {data.edges.map((e, i) => (
              <li key={i} className="rounded-[var(--radius)] border px-3.5 py-3" style={{ background: "var(--surface)", borderColor: "var(--border)" }}>
                <p className="flex flex-wrap items-baseline gap-x-2 text-sm">
                  <button type="button" onClick={() => onOpen(e.fromTaskId)} className="font-semibold underline-offset-2 hover:underline" style={{ minHeight: "2rem" }} aria-label={`Open dependent task: ${e.fromTitle}`}>{e.fromTitle}</button>
                  <span className="text-[var(--dim)]">depends on</span>
                  <button type="button" onClick={() => onOpen(e.toTaskId)} className="font-semibold underline-offset-2 hover:underline" style={{ minHeight: "2rem" }} aria-label={`Open dependency task: ${e.toTitle}`}>{e.toTitle}</button>
                  <span className="text-xs text-[var(--dim)]">· source: {e.source}</span>
                </p>
                <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">“{e.excerpt}”</p>
                <p className="mt-1.5">
                  {e.evidenceEntryId !== null ? (
                    <button type="button" onClick={() => onOpen(e.evidenceTaskId)} className="rounded-full border px-2.5 py-0.5 text-xs" style={{ borderColor: "var(--border)", minHeight: "2rem" }} aria-label={`Open evidence entry ${e.evidenceEntryId} in task ${e.fromTitle}`}>
                      Evidence · entry #{e.evidenceEntryId}
                    </button>
                  ) : (
                    <span className="text-xs text-[var(--dim)]">Evidence · tracker-sync record on “{e.fromTitle}” (no thread entry)</span>
                  )}
                </p>
              </li>
            ))}
          </ul>
        )}
      </section>

      <section aria-label="Downstream impact of blocked tasks">
        <p className="text-sm font-bold">Downstream impact — what each block holds up</p>
        {data.impacts.length === 0 ? (
          <p className="mt-1 text-sm text-[var(--dim)]">No tasks are currently blocked, so there is no downstream impact to compute.</p>
        ) : (
          <ul className="mt-2 flex flex-col gap-2">
            {data.impacts.map((imp) => (
              <li key={imp.blockedTaskId} className="rounded-[var(--radius)] border px-3.5 py-3" style={{ background: "var(--surface)", borderColor: "var(--danger)" }}>
                <p className="text-sm">
                  <button type="button" onClick={() => onOpen(imp.blockedTaskId)} className="font-semibold underline-offset-2 hover:underline" style={{ color: "var(--danger)", minHeight: "2rem" }} aria-label={`Open blocked task: ${imp.blockedTaskTitle}`}>{imp.blockedTaskTitle}</button>
                  <span className="text-[var(--dim)]"> is blocked — </span>
                  {imp.impacted.length === 0 ? <span className="text-[var(--dim)]">no other programme depends on it in the evidenced graph.</span> : <span>{imp.impacted.length} programme{imp.impacted.length === 1 ? "" : "s"} depend{imp.impacted.length === 1 ? "s" : ""} on it (transitively):</span>}
                </p>
                {imp.impacted.length > 0 && (
                  <div className="mt-1.5 flex flex-wrap gap-1.5">
                    {imp.impacted.map((t) => (
                      <button key={t.taskId} type="button" onClick={() => onOpen(t.taskId)} className="rounded-full border px-2.5 py-0.5 text-xs" style={{ borderColor: "var(--border)", minHeight: "2rem" }} aria-label={`Open impacted task: ${t.title}`}>{t.title}</button>
                    ))}
                  </div>
                )}
              </li>
            ))}
          </ul>
        )}
      </section>
    </div>
  );
}

// Ticks once a second while mounted — drives live elapsed timers and the
// "last updated" freshness clock.
function useNow(active = true): number {
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => {
    if (!active) return;
    const t = setInterval(() => setNow(Date.now()), 1000);
    return () => clearInterval(t);
  }, [active]);
  return now;
}

function LiveElapsed({ startedAt }: { startedAt: string }) {
  const now = useNow();
  const elapsed = Math.max(0, now - new Date(startedAt).getTime());
  return <span className="tabular-nums">{formatDuration(elapsed)} elapsed</span>;
}

function PulsingDot({ color = "var(--warn)" }: { color?: string }) {
  return (
    <span className="relative inline-flex h-2.5 w-2.5 shrink-0" aria-hidden>
      <span
        className="absolute inline-flex h-full w-full animate-ping rounded-full opacity-60"
        style={{ background: color }}
      />
      <span className="relative inline-flex h-2.5 w-2.5 rounded-full" style={{ background: color }} />
    </span>
  );
}

// — Presence (Wave 21) ———————————————————————————————————————————————————————
// One dot per task, synced to the liveness engine plus the derived status:
// live pulses gently, quiet sits steady, feed-dark breathes amber slowly,
// stalled pulses amber-red, blocked is solid red, done is a steady
// green-grey. Motion is transform/opacity only and stops entirely under
// prefers-reduced-motion (theme.css).
type PresenceState = "live" | "quiet" | "feed-dark" | "stalled" | "blocked" | "done" | "waiting";

function presenceStateFor(status: TaskStatus, liveness: Liveness): PresenceState {
  if (status === "done") return "done";
  if (status === "blocked") return "blocked";
  if (liveness.state !== "n/a") return liveness.state;
  return "waiting";
}

const PRESENCE_STYLE: Record<
  PresenceState,
  { background: string; opacity?: number; className?: string; label: string }
> = {
  live: { background: "var(--accent)", className: "ath-presence-live", label: "Live" },
  quiet: { background: "var(--accent)", opacity: 0.55, label: "Quiet" },
  "feed-dark": { background: "var(--warn)", className: "ath-presence-feed-dark", label: "Feed dark" },
  stalled: { background: "var(--danger)", className: "ath-presence-stalled", label: "Stalled" },
  blocked: { background: "var(--danger)", label: "Blocked" },
  done: { background: "var(--accent)", opacity: 0.4, label: "Done" },
  waiting: { background: "var(--dim)", opacity: 0.7, label: "Waiting" },
};

function PresenceDot({
  status,
  liveness,
  className = "",
}: {
  status: TaskStatus;
  liveness: Liveness;
  className?: string;
}) {
  const state = presenceStateFor(status, liveness);
  const s = PRESENCE_STYLE[state];
  return (
    <span
      role="img"
      aria-label={`Presence: ${s.label}`}
      title={`Presence: ${s.label}`}
      className={`inline-block h-2.5 w-2.5 shrink-0 rounded-full ${s.className ?? ""} ${className}`}
      style={{ background: s.background, opacity: s.opacity }}
    />
  );
}

// — Live updates ————————————————————————————————————————————————————————————
// This runtime has no raw WebSocket/SSE endpoint a Space can open; its push
// channel is the host bridge. When any action changes the data, the server
// calls ctx.invalidateQueries() and the daemon pushes a
// "hatch:space:query-invalidated" message to every open client, which the
// SDK turns into an immediate refetch of the named queries. This hook
// subscribes ONE view to that channel: the list view listens fleet-wide
// (["tasks"]), a detail view for its own task (["task", id] plus the fleet
// key). On a push the view re-reads only its own queries — same queries,
// same components, so scroll position and in-progress UI state survive
// exactly as they did under polling.
//
// Transport honesty: "live" is earned, never asserted. The view starts on
// polling and is promoted only when a push for its keys is actually
// received; while live, a slow 30-second watchdog refetch runs as a
// backstop, and if the watchdog repeatedly finds changed data that no push
// announced, the channel is treated as failed — the view demotes itself
// back to polling and the original 3-second refetch. A quiet board never
// demotes: the watchdog only counts a miss when the data really changed.
type Transport = "live" | "polling";

const PUSH_MESSAGE_TYPE = "hatch:space:query-invalidated";
const POLL_INTERVAL_MS = 3000;
const WATCHDOG_INTERVAL_MS = 30_000;
const MISSES_BEFORE_DEMOTE = 2;

function useLiveUpdates(scope: { taskId?: number }): {
  transport: Transport;
  lastPushAt: number | null;
  noteDataStamp: (stamp: string) => void;
} {
  const queryClient = useQueryClient();
  const taskId = scope.taskId;
  const [transport, setTransport] = useState<Transport>("polling");
  const [lastPushAt, setLastPushAt] = useState<number | null>(null);
  const transportRef = useRef<Transport>("polling");
  const lastPushAtRef = useRef(0);
  const stampRef = useRef<{ stamp: string; at: number } | null>(null);
  const missesRef = useRef(0);

  const applyTransport = (next: Transport) => {
    transportRef.current = next;
    setTransport(next);
  };

  // Called by the view whenever its rendered data actually changes. While
  // live, a change no push announced counts as a missed push; enough
  // consecutive misses demote the view back to polling. The callback is
  // stable (PR #135 review F-43): callers depend on it in effects, and
  // only the FIRST sighting of each stamp is recorded — re-recording the
  // same stamp on every render (the views rerender every second) moved
  // its timestamp past lastPushAt and manufactured missed pushes.
  const noteDataStamp = useCallback((stamp: string) => {
    const prev = stampRef.current;
    if (prev && prev.stamp === stamp) return;
    stampRef.current = { stamp, at: Date.now() };
    if (!prev) return;
    if (transportRef.current !== "live") return;
    if (lastPushAtRef.current >= prev.at) {
      missesRef.current = 0;
      return;
    }
    missesRef.current += 1;
    if (missesRef.current >= MISSES_BEFORE_DEMOTE) {
      missesRef.current = 0;
      transportRef.current = "polling";
      setTransport("polling");
    }
  }, []);

  useEffect(() => {
    const viewKeys: unknown[][] =
      taskId === undefined ? [["tasks"]] : [["tasks"], ["task", taskId]];
    const invalidateView = () => {
      for (const queryKey of viewKeys) {
        void queryClient.invalidateQueries({ queryKey });
      }
    };
    const notePush = () => {
      lastPushAtRef.current = Date.now();
      missesRef.current = 0;
      setLastPushAt(lastPushAtRef.current);
      applyTransport("live");
    };

    // The host bridge's query-invalidated push. The SDK's own listener
    // performs the invalidation; this listener adds the per-view targeting
    // and drives the transport indicator.
    const onMessage = (event: MessageEvent) => {
      // Whether this push may promote the view to "live". Framed
      // pushes must come from the framing page's origin (PR #135
      // review F-52/F-70): being window.parent is not an identity —
      // any embedding site is its child's parent. When the referrer
      // is stripped there is no origin to verify, so the push may
      // still invalidate (the SDK refetches its own queries anyway)
      // but must NOT promote the transport or reset miss accounting:
      // unverifiable pushes never make the view claim "Live".
      let mayPromote = true;
      if (window.parent !== window) {
        if (event.source !== window.parent) return;
        if (document.referrer) {
          try {
            if (event.origin !== new URL(document.referrer).origin) return;
          } catch {
            return;
          }
        } else {
          // Unverifiable origin: this listener does nothing at all
          // with the push (PR #135 review F-100) — no promotion and
          // no invalidation; the SDK's own listener handles its own
          // queries under its own checks.
          return;
        }
      } else if (event.origin !== window.location.origin) {
        return;
      }
      const data = event.data as {
        type?: unknown;
        payload?: { queryKeys?: unknown };
      } | null;
      if (!data || data.type !== PUSH_MESSAGE_TYPE) return;
      const keys = data.payload?.queryKeys;
      if (Array.isArray(keys) && keys.length > 0) {
        // Targeted push: refetch only if it names one of this view's keys.
        const overlaps = keys.some(
          (k) =>
            Array.isArray(k) &&
            viewKeys.some(
              (vk) => vk[0] === k[0] && (vk.length < 2 || k.length < 2 || vk[1] === k[1]),
            ),
        );
        if (!overlaps) {
          // A push targeted only at other views says nothing about this
          // view's freshness (PR #135 review F-7): it must not promote
          // this view to "live" or touch its miss accounting.
          return;
        }
      }
      if (mayPromote) notePush();
      invalidateView();
    };
    window.addEventListener("message", onMessage);

    return () => {
      window.removeEventListener("message", onMessage);
    };
  }, [queryClient, taskId]);

  return { transport, lastPushAt, noteDataStamp };
}

// Small honest transport indicator: "Live" while updates arrive over the
// push channels, "Polling" while the view is on its fallback refetch.
function TransportBadge({ transport }: { transport: Transport }) {
  const live = transport === "live";
  return (
    <span
      className="inline-flex items-center gap-1.5 rounded-full px-2 py-0.5 text-xs font-semibold"
      style={{
        color: live ? "var(--accent)" : "var(--warn)",
        border: `1px solid ${live ? "var(--accent)" : "var(--warn)"}`,
      }}
      role="status"
      aria-label={live ? "Live updates connected" : "Live updates unavailable — polling for changes"}
    >
      {live ? (
        <PulsingDot color="var(--accent)" />
      ) : (
        <span className="inline-block h-2 w-2 shrink-0 rounded-full" style={{ background: "var(--warn)" }} aria-hidden />
      )}
      {live ? "Live" : "Polling"}
    </span>
  );
}

function StatusLine({ status, line, manual }: { status: TaskStatus; line: string; manual?: boolean }) {
  return (
    <p className="flex items-center gap-2 text-[13px] font-medium">
      <span
        aria-hidden
        className="inline-block h-2 w-2 shrink-0 rounded-full"
        style={{ background: statusColor(status) }}
      />
      <span className="ath-data" style={{ color: statusColor(status) }}>{line}</span>
      {manual && <span className="text-xs font-normal text-[var(--dim)]">(set manually)</span>}
    </p>
  );
}

function WaveProgress({ task }: { task: TaskSummary }) {
  if (task.waveTotal === 0) return null;
  const pct = Math.round((task.wavesDone / task.waveTotal) * 100);
  return (
    <div className="mt-3">
      <div
        className="h-1.5 w-full overflow-hidden rounded-full"
        style={{ background: "var(--border)" }}
        role="img"
        aria-label={`${task.wavesDone} of ${task.waveTotal} waves ticked`}
      >
        <div
          className="ath-wave-bar h-full w-full origin-left rounded-full"
          style={{ transform: `scaleX(${pct / 100})`, background: "var(--accent)" }}
        />
      </div>
      <p className="mt-1.5 text-[13px] text-[var(--dim)]">
        {task.wavesDone}/{task.waveTotal} waves ticked
        {task.wavesRunning > 0 && ` · ${task.wavesRunning} running`}
        {task.wavesBlocked > 0 && (
          <span style={{ color: "var(--danger)" }}> · {task.wavesBlocked} blocked</span>
        )}
        {task.replyCount > 0 && ` · ${task.replyCount} ${task.replyCount === 1 ? "reply" : "replies"}`}
      </p>
    </div>
  );
}

// Long bodies (uplift specs, tool results) start folded; one tap opens them.
function Expandable({
  children,
  text,
  previewChars = 420,
}: {
  children: ReactNode;
  text: string;
  previewChars?: number;
}) {
  const [open, setOpen] = useState(false);
  if (text.length <= previewChars || open) {
    return (
      <>
        {children}
        {text.length > previewChars && (
          <button
            type="button"
            onClick={() => setOpen(false)}
            className="mt-1 text-[13px] font-medium text-[var(--dim)] underline"
            style={{ minHeight: "2rem" }}
          >
            Show less
          </button>
        )}
      </>
    );
  }
  return (
    <>
      <p className="whitespace-pre-wrap break-words">{text.slice(0, previewChars)}…</p>
      <button
        type="button"
        onClick={() => setOpen(true)}
        className="mt-1 text-[13px] font-medium underline"
        style={{ color: "var(--accent)", minHeight: "2rem" }}
      >
        Show in full
      </button>
    </>
  );
}

// — Wave 24: designed empty / error scenes ————————————————————————————————
// One mission-control scene for every major view's empty and error state:
// a glyph in a ring, one line of what happened, and the next action. Error
// scenes carry a Retry button that re-runs the failed load; nothing renders
// a raw error dump or a bare "couldn't load" line any more.
type SceneGlyphKind = "inbox" | "search" | "check" | "alert" | "scale" | "clip" | "radar";

function SceneGlyph({ kind, danger }: { kind: SceneGlyphKind; danger?: boolean }) {
  const stroke = danger ? "var(--danger)" : "var(--dim)";
  const common = {
    fill: "none",
    stroke,
    strokeWidth: 1.7,
    strokeLinecap: "round" as const,
    strokeLinejoin: "round" as const,
  };
  return (
    <span
      aria-hidden
      className="flex h-12 w-12 items-center justify-center rounded-full border"
      style={{ borderColor: danger ? "var(--danger)" : "var(--border)", background: "var(--surface)" }}
    >
      <svg width="22" height="22" viewBox="0 0 24 24" role="presentation">
        {kind === "inbox" && (
          <>
            <path {...common} d="M3 13.5 5.6 5h12.8L21 13.5V18a1.5 1.5 0 0 1-1.5 1.5h-15A1.5 1.5 0 0 1 3 18z" />
            <path {...common} d="M3 13.5h5l1.2 2h5.6l1.2-2H21" />
          </>
        )}
        {kind === "search" && (
          <>
            <circle {...common} cx="10.5" cy="10.5" r="6" />
            <path {...common} d="m15 15 4.5 4.5" />
            <path {...common} d="m8.2 8.2 4.6 4.6M12.8 8.2l-4.6 4.6" />
          </>
        )}
        {kind === "check" && (
          <>
            <circle {...common} cx="12" cy="12" r="8.5" />
            <path {...common} d="m8.2 12.4 2.6 2.6 5-5.4" />
          </>
        )}
        {kind === "alert" && (
          <>
            <path {...common} d="M12 4 2.8 19.5h18.4z" />
            <path {...common} d="M12 10v4.2" />
            <circle cx="12" cy="16.9" r="0.4" fill={stroke} stroke={stroke} />
          </>
        )}
        {kind === "scale" && (
          <>
            <path {...common} d="M12 4v13M8 20.5h8M12 4 6 6.5M12 4l6 2.5" />
            <path {...common} d="M3.2 13.5 6 6.5l2.8 7a3.4 3.4 0 0 1-5.6 0zM15.2 13.5 18 6.5l2.8 7a3.4 3.4 0 0 1-5.6 0z" />
          </>
        )}
        {kind === "clip" && (
          <path
            {...common}
            d="m20 11.2-8.6 8.6a5.3 5.3 0 0 1-7.5-7.5l9-9a3.55 3.55 0 0 1 5 5l-8.8 8.9a1.8 1.8 0 0 1-2.5-2.5l7.9-8"
          />
        )}
        {kind === "radar" && (
          <>
            <circle {...common} cx="12" cy="12" r="8.5" />
            <circle {...common} cx="12" cy="12" r="4.5" />
            <path {...common} d="M12 12 18.5 5.5" />
            <circle cx="15.4" cy="14.8" r="1" fill={stroke} stroke="none" />
          </>
        )}
      </svg>
    </span>
  );
}

function SceneState({
  glyph,
  title,
  line,
  actionLabel,
  onAction,
  danger,
}: {
  glyph: SceneGlyphKind;
  title: string;
  line: string;
  actionLabel?: string;
  onAction?: () => void;
  danger?: boolean;
}) {
  return (
    <div
      className="flex flex-col items-center rounded-[var(--radius)] border border-dashed px-6 py-8 text-center"
      style={{ borderColor: danger ? "var(--danger)" : "var(--border)" }}
      role={danger ? "alert" : "status"}
    >
      <SceneGlyph kind={glyph} danger={danger} />
      <p className="mt-3 text-base font-medium">{title}</p>
      <p className="mx-auto mt-1 max-w-md text-sm leading-relaxed text-[var(--dim)]">{line}</p>
      {actionLabel && onAction && (
        <button
          type="button"
          onClick={onAction}
          className="mt-4 rounded-full px-4 py-2 text-sm font-semibold"
          style={
            danger
              ? { border: "1px solid var(--danger)", color: "var(--danger)", minHeight: "2.5rem" }
              : { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.5rem" }
          }
        >
          {actionLabel}
        </button>
      )}
    </div>
  );
}

// — Wave 24: skeleton placeholders ——————————————————————————————————————————
// Blocks shaped like the rows they stand in for, shown only while a view's
// FIRST load is in flight. The shimmer lives in theme.css (.ath-skeleton)
// and freezes static under prefers-reduced-motion.
function SkeletonBlock({ className, style }: { className?: string; style?: CSSProperties }) {
  return <div aria-hidden className={`ath-skeleton rounded-lg ${className ?? ""}`} style={style} />;
}

function TaskListSkeleton() {
  return (
    <div role="status" aria-label="Loading tasks" className="flex flex-col gap-3">
      {[0, 1, 2].map((i) => (
        <div
          key={i}
          className="rounded-[var(--radius)] border p-4"
          style={{ background: "var(--surface)", borderColor: "var(--border)" }}
        >
          <div className="flex items-center gap-2.5">
            <SkeletonBlock className="h-2.5 w-2.5 shrink-0 rounded-full" />
            <SkeletonBlock className="h-4" style={{ width: `${58 - i * 9}%` }} />
            <SkeletonBlock className="ml-auto h-3 w-16 shrink-0" />
          </div>
          <SkeletonBlock className="mt-3 h-3" style={{ width: `${82 - i * 11}%` }} />
          <SkeletonBlock className="mt-2 h-3" style={{ width: `${46 + i * 8}%` }} />
          <SkeletonBlock className="mt-3.5 h-1.5 w-full rounded-full" />
        </div>
      ))}
    </div>
  );
}

function FleetSkeleton() {
  return (
    <div role="status" aria-label="Loading fleet" className="flex flex-col gap-3">
      {[0, 1, 2].map((i) => (
        <div
          key={i}
          className="flex gap-3 rounded-[var(--radius)] border p-4"
          style={{ background: "var(--surface)", borderColor: "var(--border)" }}
        >
          <SkeletonBlock className="h-14 w-14 shrink-0 rounded-xl" />
          <div className="min-w-0 flex-1">
            <SkeletonBlock className="h-4" style={{ width: `${52 - i * 7}%` }} />
            <SkeletonBlock className="mt-2.5 h-3" style={{ width: `${76 - i * 9}%` }} />
            <SkeletonBlock className="mt-2.5 h-1.5 w-full rounded-full" />
          </div>
        </div>
      ))}
    </div>
  );
}

function TaskDetailSkeleton() {
  return (
    <div role="status" aria-label="Loading thread" className="flex flex-col gap-4 pb-4">
      <div>
        <SkeletonBlock className="h-7" style={{ width: "62%" }} />
        <SkeletonBlock className="mt-2.5 h-3" style={{ width: "38%" }} />
        <SkeletonBlock className="mt-2 h-3" style={{ width: "47%" }} />
      </div>
      <div
        className="rounded-[var(--radius)] border p-4"
        style={{ background: "var(--surface)", borderColor: "var(--border)" }}
      >
        <SkeletonBlock className="h-4 w-32" />
        <SkeletonBlock className="mt-3 h-3" style={{ width: "71%" }} />
        <SkeletonBlock className="mt-2 h-3" style={{ width: "58%" }} />
        <SkeletonBlock className="mt-2 h-3" style={{ width: "66%" }} />
      </div>
      {[0, 1, 2].map((i) => (
        <div key={i} className={i === 1 ? "flex flex-col items-end" : "flex flex-col items-start"}>
          <SkeletonBlock className="h-3 w-28" />
          <SkeletonBlock
            className="mt-1.5 rounded-2xl"
            style={{ width: `${78 - i * 9}%`, height: i === 1 ? "3.2rem" : "4.4rem" }}
          />
        </div>
      ))}
    </div>
  );
}

function BoardSkeleton() {
  return (
    <div role="status" aria-label="Loading board" className="grid grid-cols-1 gap-3 sm:grid-cols-2 xl:grid-cols-4">
      {[0, 1, 2, 3].map((col) => (
        <div
          key={col}
          className="rounded-[var(--radius)] border p-3"
          style={{ background: "var(--surface)", borderColor: "var(--border)" }}
        >
          <SkeletonBlock className="h-3.5 w-20" />
          <SkeletonBlock className="mt-3 h-16 w-full rounded-xl" />
          <SkeletonBlock className="mt-2 h-16 w-full rounded-xl" />
        </div>
      ))}
    </div>
  );
}

// — Wave 24: copy receipt ———————————————————————————————————————————————————
// One tap copies an entry's receipt: its id, a one-line summary of the
// body, and its audit-chain hash where the entry is chained. The button
// confirms in place ("Copied") for a beat, like the other copy controls.
function entryKindLabel(entry: Entry): string {
  switch (entry.kind) {
    case "tool_call":
      return `Tool call · ${entry.toolName ?? "tool"}`;
    case "chain_genesis":
      return "Audit chain start";
    case "lane_action":
      return "Lane action";
    case "edit":
      return `Code edit · ${entry.callSummary ?? "file"}`;
    case "prompt":
      return "Prompt";
    case "uplift":
      return "Uplifted prompt";
    case "reply":
      return "Reply";
    case "status":
      return "Status change";
    case "note":
      return "Note";
    default:
      return "Update";
  }
}

function entryReceiptText(entry: Entry, timeLabel: string): string {
  const summary =
    entry.body
      .split("\n")
      .map((l) => l.trim())
      .find((l) => l.length > 0) ?? "";
  const lines = [
    `Entry #${entry.id} — ${entryKindLabel(entry)}`,
    timeLabel,
    summary.length > 160 ? `${summary.slice(0, 160)}…` : summary,
  ];
  if (entry.entryHash) lines.push(`hash ${entry.entryHash}`);
  return lines.join("\n");
}

function CopyReceiptButton({ entry, timeLabel }: { entry: Entry; timeLabel: string }) {
  const [copied, setCopied] = useState(false);
  return (
    <button
      type="button"
      aria-label={`Copy receipt for entry ${entry.id}: id, summary${entry.entryHash ? " and chain hash" : ""}`}
      onClick={async () => {
        try {
          await navigator.clipboard.writeText(entryReceiptText(entry, timeLabel));
          setCopied(true);
          setTimeout(() => setCopied(false), 1600);
        } catch {
          setCopied(false);
        }
      }}
      className="rounded-full border px-2 py-0.5 text-[11px] font-medium"
      style={{
        borderColor: "var(--border)",
        color: copied ? "var(--accent)" : "var(--dim)",
        minHeight: "1.75rem",
      }}
    >
      {copied ? "Copied ✓" : "Copy receipt"}
    </button>
  );
}

// — Toast stack (Wave 21) ————————————————————————————————————————————————————
// One shared toast system: the command palette's action results and the
// change detectors (a wave newly done, a task newly blocked or completed
// since the last render) all land here. Toasts auto-dismiss after 8s,
// pause while hovered or focused, and are dismissible by hand.
// — Wave 22 data display ——————————————————————————————————————————————————
// (1) Call tree: tool calls grouped by wave status boundaries, then by
// session. (2) RichBody: conservative diff + fenced-code rendering for
// entry bodies. (3) HoverCard: hover/focus cards for task, wave and entry
// references. (4) Sparklines: per-task call/error rates from getSparklines
// (12 buckets over each task's active span — first to last tool call).

function CopyButton({ text, label }: { text: string; label: string }) {
  const [copied, setCopied] = useState(false);
  return (
    <button
      type="button"
      aria-label={`Copy ${label}`}
      onClick={async () => {
        try {
          await navigator.clipboard.writeText(text);
          setCopied(true);
          setTimeout(() => setCopied(false), 1600);
        } catch {
          setCopied(false);
        }
      }}
      className="rounded-full border px-2.5 py-0.5 text-[11px] font-medium"
      style={{
        borderColor: "var(--border)",
        color: copied ? "var(--accent)" : "var(--dim)",
        minHeight: "2rem",
      }}
    >
      {copied ? "Copied ✓" : "Copy"}
    </button>
  );
}

// — Lightweight code highlighting ———————————————————————————————————————————
// A small per-line tokenizer: comments, strings, numbers and a shared
// keyword set for common languages. No external highlighter; output is
// React spans only, never injected HTML.
const CODE_KEYWORDS = new Set([
  "const", "let", "var", "function", "return", "if", "else", "for", "while",
  "do", "switch", "case", "break", "continue", "class", "extends", "new",
  "import", "from", "export", "default", "async", "await", "try", "catch",
  "finally", "throw", "typeof", "instanceof", "in", "of", "void", "delete",
  "yield", "static", "get", "set", "public", "private", "protected",
  "readonly", "interface", "type", "enum", "namespace", "package", "func",
  "go", "defer", "chan", "map", "struct", "impl", "fn", "mut", "pub", "use",
  "mod", "match", "loop", "trait", "where", "nil", "null", "true", "false",
  "None", "True", "False", "def", "lambda", "with", "as", "pass", "raise",
  "global", "nonlocal", "print", "self", "this", "super", "int", "float",
  "double", "string", "bool", "char", "long", "short", "unsigned", "signed",
  "SELECT", "FROM", "WHERE", "INSERT", "INTO", "VALUES", "UPDATE", "DELETE",
  "CREATE", "TABLE", "JOIN", "LEFT", "RIGHT", "INNER", "ON", "GROUP", "BY",
  "ORDER", "LIMIT", "echo", "then", "fi", "done", "esac",
]);
const HASH_COMMENT_LANGS = new Set([
  "", "python", "py", "bash", "sh", "shell", "zsh", "yaml", "yml", "toml",
  "ruby", "rb", "perl", "r", "makefile", "dockerfile",
]);

function tokenizeCodeLine(line: string, lang: string, lineKey: number): ReactNode[] {
  const nodes: ReactNode[] = [];
  let k = 0;
  const push = (text: string, color?: string, italic?: boolean) => {
    if (!text) return;
    nodes.push(
      <span
        key={`${lineKey}-${k++}`}
        style={color ? { color, ...(italic ? { fontStyle: "italic" as const } : {}) } : undefined}
      >
        {text}
      </span>,
    );
  };
  const hashComment = HASH_COMMENT_LANGS.has(lang);
  let i = 0;
  while (i < line.length) {
    const rest = line.slice(i);
    if (rest.startsWith("//")) {
      push(rest, "var(--dim)", true);
      break;
    }
    if (rest.startsWith("/*")) {
      const end = rest.indexOf("*/", 2);
      const seg = end === -1 ? rest : rest.slice(0, end + 2);
      push(seg, "var(--dim)", true);
      i += seg.length;
      continue;
    }
    if (hashComment && rest.startsWith("#")) {
      push(rest, "var(--dim)", true);
      break;
    }
    const ch = rest[0] ?? "";
    if (ch === '"' || ch === "'" || ch === "`") {
      let j = 1;
      while (j < rest.length) {
        if (rest[j] === "\\") {
          j += 2;
          continue;
        }
        if (rest[j] === ch) {
          j += 1;
          break;
        }
        j += 1;
      }
      push(rest.slice(0, j), "#fcd34d");
      i += j;
      continue;
    }
    if (/\d/.test(ch)) {
      const m = rest.match(/^\d[\d_]*(\.\d+)?([eE][+-]?\d+)?/);
      const seg = m ? m[0] : ch;
      push(seg, "#f9a8d4");
      i += seg.length;
      continue;
    }
    const word = rest.match(/^[A-Za-z_$][A-Za-z0-9_$]*/);
    if (word) {
      push(word[0], CODE_KEYWORDS.has(word[0]) ? "#93c5fd" : undefined);
      i += word[0].length;
      continue;
    }
    push(ch);
    i += 1;
  }
  return nodes;
}

function CodeBlock({ lang, code }: { lang: string; code: string }) {
  const lines = code.replace(/\n$/, "").split("\n");
  const normLang = lang.toLowerCase();
  return (
    <div
      className="overflow-hidden rounded-xl border"
      style={{ background: "#0d0f13", borderColor: "var(--border)" }}
    >
      <div
        className="flex items-center gap-2 border-b px-3 py-1"
        style={{ borderColor: "var(--border)", background: "var(--surface-2)" }}
      >
        <span className="font-mono text-[11px] font-semibold uppercase tracking-wide text-[var(--dim)]">
          {lang || "code"}
        </span>
        <span className="text-[11px] text-[var(--dim)]">
          {lines.length} {lines.length === 1 ? "line" : "lines"}
        </span>
        <span className="ml-auto">
          <CopyButton text={code} label="code block" />
        </span>
      </div>
      <div className="overflow-x-auto py-2">
        <div className="min-w-max">
          {lines.map((line, idx) => (
            <div key={idx} className="flex font-mono text-xs leading-relaxed">
              <span
                aria-hidden
                className="w-10 shrink-0 select-none pr-3 text-right text-[var(--dim)]"
                style={{ opacity: 0.55 }}
              >
                {idx + 1}
              </span>
              <code className="whitespace-pre pr-4">
                {line.length ? tokenizeCodeLine(line, normLang, idx) : " "}
              </code>
            </div>
          ))}
        </div>
      </div>
    </div>
  );
}

// — Conservative diff detection —————————————————————————————————————————————
// A diff region needs a real header (an @@ hunk header, a "diff --git"
// line, or a --- / +++ pair) plus at least one add and one remove line —
// or a standalone run of at least 4 tight +/- lines (sign immediately
// followed by a non-space, so Markdown "- " bullets never qualify) with
// at least 2 of each sign. Everything else stays prose, untouched.
type BodySegment =
  | { type: "prose"; text: string }
  | { type: "code"; lang: string; code: string }
  | { type: "diff"; lines: string[] };

function isHunkHeader(line: string): boolean {
  return /^@@ -\d+(,\d+)? \+\d+(,\d+)? @@/.test(line);
}
function isDiffMeta(line: string): boolean {
  return line.startsWith("diff --git ") || line.startsWith("Index: ") || line.startsWith("=== ");
}
function diffLineKind(line: string): "add" | "del" | "meta" | "context" {
  if (isHunkHeader(line) || isDiffMeta(line) || line.startsWith("--- ") || line.startsWith("+++ "))
    return "meta";
  if (line.startsWith("+")) return "add";
  if (line.startsWith("-")) return "del";
  return "context";
}

function tryDiffRegion(lines: string[], start: number): { region: string[]; next: number } | null {
  const first = lines[start] ?? "";
  const second = lines[start + 1] ?? "";
  const headerStart =
    isHunkHeader(first) || isDiffMeta(first) || (first.startsWith("--- ") && second.startsWith("+++ "));
  if (headerStart) {
    const region: string[] = [];
    let j = start;
    while (j < lines.length) {
      const l = lines[j] ?? "";
      if (
        l.startsWith("+") || l.startsWith("-") || l.startsWith(" ") || l.startsWith("@@") ||
        l.startsWith("\\") || isDiffMeta(l) || l === ""
      ) {
        region.push(l);
        j += 1;
      } else break;
    }
    while (region.length > 0 && region[region.length - 1] === "") region.pop();
    const adds = region.filter((l) => l.startsWith("+") && !l.startsWith("+++ ")).length;
    const dels = region.filter((l) => l.startsWith("-") && !l.startsWith("--- ")).length;
    if (region.length >= 3 && adds >= 1 && dels >= 1)
      return { region, next: start + region.length };
    return null;
  }
  if (/^[+-][^\s]/.test(first)) {
    const region: string[] = [];
    let j = start;
    while (j < lines.length && /^[+-][^\s]/.test(lines[j] ?? "")) {
      region.push(lines[j] ?? "");
      j += 1;
    }
    const adds = region.filter((l) => l.startsWith("+")).length;
    const dels = region.filter((l) => l.startsWith("-")).length;
    if (region.length >= 4 && adds >= 2 && dels >= 2) return { region, next: j };
  }
  return null;
}

function splitProseAndDiffs(lines: string[], out: BodySegment[]) {
  let plain: string[] = [];
  const flush = () => {
    if (plain.length > 0) {
      out.push({ type: "prose", text: plain.join("\n") });
      plain = [];
    }
  };
  let i = 0;
  while (i < lines.length) {
    const found = tryDiffRegion(lines, i);
    if (found) {
      flush();
      out.push({ type: "diff", lines: found.region });
      i = found.next;
    } else {
      plain.push(lines[i] ?? "");
      i += 1;
    }
  }
  flush();
}

function parseBodySegments(body: string): BodySegment[] {
  const lines = body.split("\n");
  const segments: BodySegment[] = [];
  let prose: string[] = [];
  const flushProse = () => {
    if (prose.length > 0) {
      splitProseAndDiffs(prose, segments);
      prose = [];
    }
  };
  let i = 0;
  while (i < lines.length) {
    const line = lines[i] ?? "";
    if (line.startsWith("```")) {
      let close = -1;
      for (let k = i + 1; k < lines.length; k += 1) {
        if ((lines[k] ?? "").startsWith("```")) {
          close = k;
          break;
        }
      }
      if (close !== -1) {
        flushProse();
        const lang = line.slice(3).trim().split(/\s+/)[0] ?? "";
        segments.push({ type: "code", lang, code: lines.slice(i + 1, close).join("\n") });
        i = close + 1;
        continue;
      }
    }
    prose.push(line);
    i += 1;
  }
  flushProse();
  return segments;
}

function DiffBlock({ lines }: { lines: string[] }) {
  return (
    <div
      className="overflow-hidden rounded-xl border"
      style={{ background: "#0d0f13", borderColor: "var(--border)" }}
      aria-label="Diff"
    >
      <div
        className="flex items-center gap-2 border-b px-3 py-1"
        style={{ borderColor: "var(--border)", background: "var(--surface-2)" }}
      >
        <span className="font-mono text-[11px] font-semibold uppercase tracking-wide text-[var(--dim)]">
          Diff
        </span>
        <span className="text-[11px] text-[var(--dim)]">
          {lines.filter((l) => diffLineKind(l) === "add").length} added ·{" "}
          {lines.filter((l) => diffLineKind(l) === "del").length} removed
        </span>
        <span className="ml-auto">
          <CopyButton text={lines.join("\n")} label="diff" />
        </span>
      </div>
      <div className="overflow-x-auto py-1.5">
        <div className="min-w-max">
          {lines.map((line, idx) => {
            const kind = diffLineKind(line);
            const color =
              kind === "add"
                ? "var(--accent)"
                : kind === "del"
                  ? "var(--danger)"
                  : kind === "meta"
                    ? "var(--dim)"
                    : "var(--text)";
            const bg =
              kind === "add"
                ? "rgba(74, 222, 128, 0.07)"
                : kind === "del"
                  ? "rgba(248, 113, 113, 0.07)"
                  : kind === "meta"
                    ? "var(--surface-2)"
                    : "transparent";
            const sign = kind === "add" ? "+" : kind === "del" ? "−" : " ";
            return (
              <div
                key={idx}
                className="flex font-mono text-xs leading-relaxed"
                style={{ background: bg, color }}
              >
                <span aria-hidden className="w-6 shrink-0 select-none text-center font-bold">
                  {sign}
                </span>
                <span className="whitespace-pre pr-3">{line || " "}</span>
              </div>
            );
          })}
        </div>
      </div>
    </div>
  );
}

// Entry body renderer: prose stays prose; only fenced code blocks and
// conservatively detected diff regions get special rendering.
function RichBody({ body }: { body: string }) {
  const segments = useMemo(() => parseBodySegments(body), [body]);
  if (segments.length === 1 && segments[0]?.type === "prose") {
    return <p className="whitespace-pre-wrap break-words">{body}</p>;
  }
  return (
    <div className="flex flex-col gap-2">
      {segments.map((seg, i) =>
        seg.type === "code" ? (
          <CodeBlock key={i} lang={seg.lang} code={seg.code} />
        ) : seg.type === "diff" ? (
          <DiffBlock key={i} lines={seg.lines} />
        ) : (
          <p key={i} className="whitespace-pre-wrap break-words">
            {seg.text}
          </p>
        ),
      )}
    </div>
  );
}

// — Hover cards —————————————————————————————————————————————————————————————
// Hovering or focusing the wrapped reference shows the card; it dismisses
// on mouse-leave, blur-away, or Esc (the Esc listener is live while the
// card is open, so it works for hover-only opens too).
function HoverCard({
  children,
  card,
  cardLabel,
}: {
  children: ReactNode;
  card: ReactNode;
  cardLabel: string;
}) {
  const [open, setOpen] = useState(false);
  const [dismissed, setDismissed] = useState(false);
  const [hovering, setHovering] = useState(false);
  const show = open && !dismissed;
  useEffect(() => {
    // While the pointer hovers the card's layer (shown or just
    // dismissed), Escape belongs to the card (PR #135 review F-44 +
    // F-71): it is captured ahead of the App-level handler and kept,
    // so a second Esc right after dismissing still does not unwind
    // the view underneath.
    if (!show && !hovering) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") {
        e.stopPropagation();
        if (show) {
          setDismissed(true);
          setOpen(false);
        }
      }
    };
    window.addEventListener("keydown", onKey, true);
    return () => window.removeEventListener("keydown", onKey, true);
  }, [show, hovering]);
  return (
    <span
      className="relative inline-block max-w-full"
      onMouseEnter={() => {
        setDismissed(false);
        setHovering(true);
        setOpen(true);
      }}
      onMouseLeave={() => {
        setHovering(false);
        setOpen(false);
      }}
      onFocus={() => {
        setDismissed(false);
        setOpen(true);
      }}
      onBlur={(e) => {
        if (!e.currentTarget.contains(e.relatedTarget as Node | null)) setOpen(false);
      }}
    >
      {children}
      {show && (
        <span
          role="tooltip"
          aria-label={cardLabel}
          className="ath-hover-card absolute left-0 top-full z-40 mt-1.5 block w-[264px] max-w-[82vw] rounded-xl border p-3 text-left shadow-2xl"
          style={{ background: "var(--surface-2)", borderColor: "var(--border)", color: "var(--text)" }}
        >
          {card}
        </span>
      )}
    </span>
  );
}

function TaskHoverContent({ task, healthScore }: { task: TaskSummary; healthScore: number | null }) {
  return (
    <span className="block">
      <span className="block text-sm font-semibold leading-snug">{task.title}</span>
      <span className="mt-1.5 block">
        <StatusLine status={task.status} line={task.statusLine} manual={task.statusManual} />
      </span>
      <span className="mt-1.5 block text-[13px] text-[var(--dim)]">
        Waves {task.wavesDone}/{task.waveTotal} ticked
        {task.waveTotal > 0 ? ` · ${Math.round((task.wavesDone / task.waveTotal) * 100)}%` : ""}
        {task.wavesBlocked > 0 ? ` · ${task.wavesBlocked} blocked` : ""}
      </span>
      {healthScore !== null && (
        <span className="mt-0.5 block text-[13px] text-[var(--dim)]">
          Health {healthScore}/100 · {healthBandLabel(healthScore)}
        </span>
      )}
      <span className="mt-0.5 block text-[13px] text-[var(--dim)]">
        Last activity {formatTime(task.lastActivityAt)} · {livenessLabel(task.liveness.state)}
      </span>
    </span>
  );
}

function EntryHoverContent({ entry }: { entry: Entry }) {
  const timeMode = useContext(TimeModeContext);
  const kindLabel =
    entry.kind === "tool_call"
      ? "Tool call"
      : entry.kind === "chain_genesis"
        ? "Audit chain start"
        : entry.kind === "lane_action"
          ? "Lane action"
          : entry.kind.charAt(0).toUpperCase() + entry.kind.slice(1);
  return (
    <span className="block">
      <span className="block text-sm font-semibold leading-snug">
        Entry #{entry.id} · {kindLabel}
      </span>
      <span className="mt-1 block text-[13px] text-[var(--dim)]">
        {formatEntryTime(entry.createdAt, timeMode)} · by {entry.author}
      </span>
      {entry.kind === "tool_call" && (
        <span className="mt-0.5 block text-[13px] text-[var(--dim)]">
          {entry.toolName ?? "tool"} ·{" "}
          {entry.toolStatus === "error"
            ? "error"
            : entry.toolStatus === "running"
              ? "running"
              : "ok"}
          {entry.durationMs !== null && entry.durationMs > 0
            ? ` · took ${formatDuration(entry.durationMs)}`
            : ""}
        </span>
      )}
      {entry.sessionId && (
        <span className="mt-0.5 block text-[13px] text-[var(--dim)]">
          Session {entry.sessionId}
          {entry.seat ? ` · seat ${entry.seat}` : ""}
          {entry.model ? ` · ${entry.model}` : ""}
        </span>
      )}
    </span>
  );
}

// — Sparklines ——————————————————————————————————————————————————————————————
type SparklineRow = ApiResponse<typeof api, "getSparklines">["tasks"][number];

function Sparkline({ values, color, label }: { values: number[]; color: string; label: string }) {
  const width = 76;
  const height = 22;
  const max = values.length > 0 ? Math.max(...values) : 0;
  const flat = max === 0;
  const points = values
    .map((v, i) => {
      const x = values.length <= 1 ? width / 2 : (i / (values.length - 1)) * width;
      const y = flat ? height / 2 : height - 2 - (v / max) * (height - 5);
      return `${x.toFixed(1)},${y.toFixed(1)}`;
    })
    .join(" ");
  return (
    <svg
      width={width}
      height={height}
      viewBox={`0 0 ${width} ${height}`}
      role="img"
      aria-label={label}
      className="shrink-0"
    >
      <polyline
        points={points}
        fill="none"
        stroke={color}
        strokeWidth={1.5}
        strokeLinejoin="round"
        strokeLinecap="round"
        strokeDasharray={flat ? "3 3" : undefined}
        opacity={flat ? 0.6 : 1}
      />
    </svg>
  );
}

function SparklinePair({ spark }: { spark: SparklineRow | undefined }) {
  if (!spark) return null;
  const totalCalls = spark.callCounts.reduce((s, n) => s + n, 0);
  const totalErrors = spark.errorCounts.reduce((s, n) => s + n, 0);
  return (
    <p className="mt-2 flex flex-wrap items-center gap-x-4 gap-y-1" aria-label="Call and error rate sparklines">
      <span className="flex items-center gap-1.5">
        <span className="text-[11px] font-medium text-[var(--dim)]">
          Calls{spark.hasData ? ` ${totalCalls}` : ""}
        </span>
        <Sparkline
          values={spark.callCounts}
          color="var(--accent)"
          label={
            spark.hasData
              ? `Call rate over the task's active span: ${spark.callCounts.join(", ")} per bucket`
              : "Call rate: no data"
          }
        />
      </span>
      <span className="flex items-center gap-1.5">
        <span className="text-[11px] font-medium text-[var(--dim)]">
          Errors{spark.hasData ? ` ${totalErrors}` : ""}
        </span>
        <Sparkline
          values={spark.errorCounts}
          color="var(--danger)"
          label={
            spark.hasData
              ? `Error rate over the task's active span: ${spark.errorCounts.join(", ")} per bucket`
              : "Error rate: no data"
          }
        />
      </span>
      {!spark.hasData && <span className="text-[11px] text-[var(--dim)]">no data</span>}
    </p>
  );
}

// — Call tree ———————————————————————————————————————————————————————————————
// Grouping is computed from the entries getTask already returns: walking
// the thread in order, a wave status entry ("Wave N — …: from → to") is a
// boundary — calls before the first boundary sit under Pre-wave, and each
// later call sits under the wave named by the most recent boundary. Within
// a wave, calls group by their W19 sessionId (or "unattributed session").
function parseWaveBoundary(body: string): { position: number; waveId: number | null } | null {
  const m = body.match(/Wave\s+(\d+)\s+—/);
  if (!m) return null;
  // Group by the stable wave id when the entry records one (PR #135
  // review F-45), exactly as the server replay does; position is the
  // fallback for entries written before ids were recorded.
  const idm = body.match(/\[#(\d+)\]/);
  return { position: Number(m[1]), waveId: idm ? Number(idm[1]) : null };
}

type SessionGroup = { key: string; label: string; calls: Entry[]; errors: number };
type CallGroup = {
  key: string;
  label: string;
  sub: string;
  sessions: SessionGroup[];
  total: number;
  errors: number;
};

function buildCallGroups(entries: Entry[], waves: Wave[]): CallGroup[] {
  const byKey = new Map<string, Entry[]>();
  const seenOrder: string[] = [];
  const assign = (key: string, e: Entry) => {
    const existing = byKey.get(key);
    if (existing) existing.push(e);
    else {
      byKey.set(key, [e]);
      seenOrder.push(key);
    }
  };
  let currentKey: string | null = null;
  for (const e of entries) {
    if (e.kind === "status") {
      const b = parseWaveBoundary(e.body);
      if (b) currentKey = b.waveId !== null ? `wave-id-${b.waveId}` : `wave-${b.position}`;
      continue;
    }
    if (e.kind !== "tool_call") continue;
    assign(currentKey === null ? "pre" : currentKey, e);
  }
  const makeGroup = (key: string, label: string, sub: string): CallGroup => {
    const calls = byKey.get(key) ?? [];
    const bySession = new Map<string, Entry[]>();
    for (const c of calls) {
      const sk = c.sessionId ?? "__unattributed";
      const existing = bySession.get(sk);
      if (existing) existing.push(c);
      else bySession.set(sk, [c]);
    }
    const sessions: SessionGroup[] = [...bySession.entries()].map(([sk, cs]) => ({
      key: sk,
      label: sk === "__unattributed" ? "Unattributed session" : `Session ${sk}`,
      calls: cs,
      errors: cs.filter((c) => c.toolStatus === "error").length,
    }));
    return {
      key,
      label,
      sub,
      sessions,
      total: calls.length,
      errors: calls.filter((c) => c.toolStatus === "error").length,
    };
  };
  const groups: CallGroup[] = [];
  if (byKey.has("pre"))
    groups.push(makeGroup("pre", "Pre-wave", "Calls before the first wave status change"));
  for (const w of waves) {
    const idKey = `wave-id-${w.id}`;
    const key = byKey.has(idKey) ? idKey : `wave-${w.position}`;
    groups.push(makeGroup(key, `Wave ${w.position} — ${w.title}`, `Wave status: ${w.status}`));
  }
  for (const key of seenOrder) {
    if (key !== "pre" && !groups.some((g) => g.key === key)) {
      const label = key.startsWith("wave-id-")
        ? `Wave #${key.slice("wave-id-".length)}`
        : `Wave ${key.replace("wave-", "")}`;
      groups.push(makeGroup(key, label, "Named by a status entry; no longer on the wave TODO"));
    }
  }
  return groups;
}

function CollapsibleGroup({
  title,
  meta,
  defaultOpen,
  nested,
  children,
}: {
  title: string;
  meta: string;
  defaultOpen: boolean;
  nested?: boolean;
  children: ReactNode;
}) {
  const [open, setOpen] = useState(defaultOpen);
  return (
    <div
      className="rounded-xl border"
      style={{
        borderColor: "var(--border)",
        background: nested ? "transparent" : "var(--surface-2)",
      }}
    >
      <button
        type="button"
        aria-expanded={open}
        onClick={() => setOpen((o) => !o)}
        className="flex w-full items-center gap-2 px-3 py-2 text-left"
        style={{ minHeight: "2.5rem" }}
        aria-label={`${open ? "Collapse" : "Expand"} ${title} (${meta})`}
      >
        <span
          aria-hidden
          className="inline-block text-xs text-[var(--dim)]"
          style={{
            transform: open ? "rotate(90deg)" : "rotate(0deg)",
            transition: "transform 0.25s ease",
          }}
        >
          ▸
        </span>
        <span className="min-w-0 flex-1 truncate text-sm font-semibold">{title}</span>
        <span className="shrink-0 text-xs text-[var(--dim)]">{meta}</span>
      </button>
      <div className={`ath-collapse ${open ? "ath-collapse-open" : ""}`} aria-hidden={!open}>
        <div className="ath-collapse-inner">
          <div className="px-3 pb-2.5">{children}</div>
        </div>
      </div>
    </div>
  );
}

function CallTreeRow({ entry }: { entry: Entry }) {
  const timeMode = useContext(TimeModeContext);
  const status = entry.toolStatus ?? "ok";
  const color =
    status === "ok" ? "var(--accent)" : status === "error" ? "var(--danger)" : "var(--warn)";
  const preview = entry.callSummary ?? entry.body;
  return (
    <li
      className="border-t py-1.5 first:border-t-0"
      style={{ borderColor: "var(--border)" }}
    >
      <p className="flex flex-wrap items-baseline gap-x-2 gap-y-0.5 text-[13px]">
        <span
          aria-hidden
          className="inline-block h-1.5 w-1.5 shrink-0 translate-y-[-1px] rounded-full"
          style={{ background: color }}
        />
        <span className="ath-data font-medium">{entry.toolName ?? "tool"}</span>
        <span style={{ color }}>
          {status === "ok" ? "ok" : status === "error" ? "error" : "running"}
        </span>
        <span className="text-xs text-[var(--dim)]">{formatEntryTime(entry.createdAt, timeMode)}</span>
        {entry.durationMs !== null && entry.durationMs > 0 && (
          <span className="text-xs text-[var(--dim)]">· {formatDuration(entry.durationMs)}</span>
        )}
        {entry.seat && <span className="text-xs text-[var(--dim)]">· seat {entry.seat}</span>}
        {entry.model && <span className="text-xs text-[var(--dim)]">· {entry.model}</span>}
      </p>
      <p className="mt-0.5 line-clamp-2 break-words text-[13px] text-[var(--dim)]">{preview}</p>
    </li>
  );
}

function CallTreeView({ entries, waves }: { entries: Entry[]; waves: Wave[] }) {
  const groups = useMemo(() => buildCallGroups(entries, waves), [entries, waves]);
  const totalCalls = groups.reduce((s, g) => s + g.total, 0);
  const totalErrors = groups.reduce((s, g) => s + g.errors, 0);
  if (totalCalls === 0) {
    return (
      <p className="rounded-[var(--radius)] border border-dashed p-5 text-center text-sm text-[var(--dim)]" style={{ borderColor: "var(--border)" }}>
        No tool calls recorded on this task yet — the call tree appears once sessions report
        calls.
      </p>
    );
  }
  return (
    <div className="flex flex-col gap-2.5">
      <p className="text-[13px] leading-relaxed text-[var(--dim)]">
        {totalCalls} tool {totalCalls === 1 ? "call" : "calls"} · {totalErrors}{" "}
        {totalErrors === 1 ? "error" : "errors"} — grouped by wave status boundaries in the
        thread (calls before the first wave status change sit under Pre-wave; each later call
        sits under the wave named by the most recent wave status change), then by session.
      </p>
      {groups.map((g) => (
        <CollapsibleGroup
          key={g.key}
          title={g.label}
          meta={`${g.total} ${g.total === 1 ? "call" : "calls"}${g.errors ? ` · ${g.errors} ${g.errors === 1 ? "error" : "errors"}` : ""}`}
          defaultOpen={g.total > 0}
        >
          <p className="pb-1.5 text-xs text-[var(--dim)]">{g.sub}</p>
          {g.total === 0 ? (
            <p className="py-0.5 text-[13px] text-[var(--dim)]">No calls fell under this wave.</p>
          ) : (
            <div className="flex flex-col gap-2">
              {g.sessions.map((s) => (
                <CollapsibleGroup
                  key={s.key}
                  title={s.label}
                  meta={`${s.calls.length} ${s.calls.length === 1 ? "call" : "calls"}${s.errors ? ` · ${s.errors} ${s.errors === 1 ? "error" : "errors"}` : ""}`}
                  defaultOpen
                  nested
                >
                  <ul className="flex flex-col">
                    {s.calls.map((c) => (
                      <CallTreeRow key={c.id} entry={c} />
                    ))}
                  </ul>
                </CollapsibleGroup>
              ))}
            </div>
          )}
        </CollapsibleGroup>
      ))}
    </div>
  );
}

type ToastKind = "info" | "success" | "block";
type ToastItem = { id: number; message: string; kind: ToastKind };

const TOAST_BORDER: Record<ToastKind, string> = {
  info: "var(--border)",
  success: "var(--accent)",
  block: "var(--danger)",
};
const TOAST_DOT: Record<ToastKind, string> = {
  info: "var(--dim)",
  success: "var(--accent)",
  block: "var(--danger)",
};

function ToastCard({ toast, onDismiss }: { toast: ToastItem; onDismiss: (id: number) => void }) {
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const disarm = () => {
    if (timer.current) clearTimeout(timer.current);
    timer.current = null;
  };
  const arm = () => {
    disarm();
    timer.current = setTimeout(() => onDismiss(toast.id), 8000);
  };
  useEffect(() => {
    arm();
    return disarm;
    // Arm once on mount; hover/focus re-arms from the handlers below.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);
  return (
    <div
      role="status"
      className="ath-toast pointer-events-auto flex w-full max-w-xl items-start gap-3 rounded-[var(--radius)] border px-4 py-3 shadow-2xl"
      style={{ background: "var(--surface-2)", borderColor: TOAST_BORDER[toast.kind], color: "var(--text)" }}
      onMouseEnter={disarm}
      onMouseLeave={arm}
      onFocus={disarm}
      onBlur={arm}
    >
      <span
        aria-hidden
        className="mt-1.5 inline-block h-2 w-2 shrink-0 rounded-full"
        style={{ background: TOAST_DOT[toast.kind] }}
      />
      <p className="min-w-0 flex-1 text-sm leading-relaxed">{toast.message}</p>
      <button
        type="button"
        onClick={() => onDismiss(toast.id)}
        aria-label="Dismiss notification"
        className="shrink-0 rounded-full px-2 text-base leading-none text-[var(--dim)]"
        style={{ minHeight: "2rem", minWidth: "2rem" }}
      >
        ×
      </button>
    </div>
  );
}

function ToastStack({ toasts, onDismiss }: { toasts: ToastItem[]; onDismiss: (id: number) => void }) {
  if (toasts.length === 0) return null;
  return (
    <div
      className="pointer-events-none fixed inset-x-0 bottom-0 z-50 flex flex-col items-center gap-2 px-4 pb-safe"
      style={{ marginBottom: "1rem" }}
      aria-live="polite"
    >
      {toasts.map((t) => (
        <ToastCard key={t.id} toast={t} onDismiss={onDismiss} />
      ))}
    </div>
  );
}

// Display settings (Wave 23): density + text size. The choices land on the
// App root as data attributes; theme.css turns them into the --spacing and
// --text-* scales, so every row and label in the app responds at once.
function DisplaySettings({
  prefs,
  onChange,
  persisted,
}: {
  prefs: ViewPrefs;
  onChange: (next: ViewPrefs) => void;
  persisted: boolean;
}) {
  const seg = (active: boolean) => ({
    background: active ? "var(--accent)" : "transparent",
    color: active ? "var(--on-accent)" : "var(--dim)",
    border: "1px solid var(--border)",
    minHeight: "2.25rem",
  });
  return (
    <div
      className="rounded-[var(--radius)] border p-3"
      style={{ background: "var(--surface)", borderColor: "var(--border)" }}
      aria-label="Display settings"
    >
      <div className="flex flex-wrap items-center gap-x-5 gap-y-2">
        <span className="flex items-center gap-2">
          <span className="text-[13px] font-medium" id="ath-density-label">
            Density
          </span>
          <span role="group" aria-labelledby="ath-density-label" className="flex gap-1">
            <button
              type="button"
              aria-pressed={prefs.density === "comfortable"}
              onClick={() => onChange({ ...prefs, density: "comfortable" })}
              className="rounded-full px-3 py-1 text-[13px] font-medium"
              style={seg(prefs.density === "comfortable")}
            >
              Comfortable
            </button>
            <button
              type="button"
              aria-pressed={prefs.density === "dense"}
              onClick={() => onChange({ ...prefs, density: "dense" })}
              className="rounded-full px-3 py-1 text-[13px] font-medium"
              style={seg(prefs.density === "dense")}
            >
              Dense
            </button>
          </span>
        </span>
        <span className="flex items-center gap-2">
          <span className="text-[13px] font-medium" id="ath-time-label">
            Entry times
          </span>
          <span role="group" aria-labelledby="ath-time-label" className="flex gap-1">
            <button
              type="button"
              aria-pressed={prefs.timeMode === "absolute"}
              onClick={() => onChange({ ...prefs, timeMode: "absolute" })}
              className="rounded-full px-3 py-1 text-[13px] font-medium"
              style={seg(prefs.timeMode === "absolute")}
            >
              Absolute
            </button>
            <button
              type="button"
              aria-pressed={prefs.timeMode === "relative"}
              onClick={() => onChange({ ...prefs, timeMode: "relative" })}
              className="rounded-full px-3 py-1 text-[13px] font-medium"
              style={seg(prefs.timeMode === "relative")}
            >
              Relative
            </button>
          </span>
        </span>
        <span className="flex items-center gap-2">
          <span className="text-[13px] font-medium" id="ath-font-label">
            Text size
          </span>
          <span role="group" aria-labelledby="ath-font-label" className="flex gap-1">
            {(
              [
                ["s", "S"],
                ["m", "M"],
                ["l", "L"],
              ] as [FontSize, string][]
            ).map(([value, label]) => (
              <button
                key={value}
                type="button"
                aria-pressed={prefs.fontSize === value}
                aria-label={`Text size ${label}`}
                onClick={() => onChange({ ...prefs, fontSize: value })}
                className="rounded-full px-3 py-1 text-[13px] font-medium"
                style={seg(prefs.fontSize === value)}
              >
                {label}
              </button>
            ))}
          </span>
        </span>
      </div>
      <p className="mt-2 text-xs text-[var(--dim)]">
        {persisted
          ? "Kept in this browser on this device — they apply on your next visit too."
          : "This browser is not keeping settings between visits, so these apply for this session only."}
      </p>
    </div>
  );
}

// Shortcuts overlay (Wave 23): opened with "?" and closed with Esc or the
// button. The g-jump rows render from G_JUMPS, the same map the key
// handler uses.
function ShortcutsOverlay({ onClose }: { onClose: () => void }) {
  const row = (keys: string, what: string) => (
    <div className="flex items-baseline justify-between gap-4 py-1.5">
      <span className="text-sm">{what}</span>
      <kbd className="ath-data shrink-0 rounded-md border px-2 py-0.5 text-xs" style={{ borderColor: "var(--border)", background: "var(--surface-2)" }}>
        {keys}
      </kbd>
    </div>
  );
  return (
    <div
      className="fixed inset-0 z-50 flex items-end justify-center p-4 sm:items-center"
      style={{ background: "rgba(0,0,0,0.55)" }}
      role="dialog"
      aria-modal="true"
      aria-label="Keyboard shortcuts"
      onClick={onClose}
    >
      <div
        className="ath-view-enter w-full max-w-md rounded-[var(--radius)] border p-5"
        style={{ background: "var(--surface)", borderColor: "var(--border)" }}
        onClick={(e) => e.stopPropagation()}
      >
        <div className="mb-2 flex items-center justify-between gap-3">
          <h2 className="text-lg font-semibold">Keyboard shortcuts</h2>
          <button
            type="button"
            onClick={onClose}
            aria-label="Close shortcuts"
            className="rounded-full border px-3 py-1.5 text-sm"
            style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
          >
            Close
          </button>
        </div>
        <div className="divide-y" style={{ borderColor: "var(--border)" }}>
          {row("j / k", "Move down / up in the programme list")}
          {row("Enter", "Open the highlighted programme")}
          {row("Esc", "Close a dialog, exit focus mode, or go back")}
          {row("?", "Open this shortcuts list")}
          {row("Ctrl/⌘ K", "Open the command palette")}
          {G_JUMPS.map((j) => (
            <div key={j.key}>{row(`g then ${j.key}`, `Go to ${j.label}`)}</div>
          ))}
        </div>
        <p className="mt-3 text-xs text-[var(--dim)]">
          Shortcuts stay silent while you are typing in a field — Escape and Ctrl/⌘ K still work.
          In a task, the Focus button (top right) hides the fleet chrome; Esc leaves focus mode.
        </p>
      </div>
    </div>
  );
}

export function App() {
  const [selectedId, setSelectedId] = useState<number | null>(null);
  const [focusEntryId, setFocusEntryId] = useState<number | null>(null);
  const [focusPanel, setFocusPanel] = useState<string | null>(null);
  const [showNew, setShowNew] = useState(false);
  const [showCommission, setShowCommission] = useState(false);
  const [paletteOpen, setPaletteOpen] = useState(false);
  const [shortcutsOpen, setShortcutsOpen] = useState(false);
  const [focusMode, setFocusMode] = useState(false);
  const [viewPrefs, setViewPrefs] = useState<ViewPrefs>(loadViewPrefs);
  const [prefsPersisted] = useState<boolean>(viewPrefsPersist);
  const [viewRequest, setViewRequest] = useState<{ view: ListView; nonce: number } | null>(null);
  const [upliftRequest, setUpliftRequest] = useState<{ sessionId: string; nonce: number } | null>(null);
  const [toasts, setToasts] = useState<ToastItem[]>([]);
  const toastIdRef = useRef(0);

  const changeViewPrefs = (next: ViewPrefs) => {
    setViewPrefs(next);
    try {
      window.localStorage.setItem(VIEW_PREFS_KEY, JSON.stringify(next));
    } catch {
      // Storage unavailable: the in-memory state still applies for the
      // session, and the Display control says so.
    }
  };

  // Stable across renders (PR #135 follow-up F-102): pushToast is the
  // onNotify prop for TaskDetail/TaskList, whose notify effects list it
  // as a dependency — recreating it every render re-ran those effects
  // and cleared the completion banner's dismiss timer before it fired.
  const pushToast = useCallback((message: string, kind: ToastKind = "info") => {
    toastIdRef.current += 1;
    const id = toastIdRef.current;
    setToasts((prev) => [...prev.slice(-3), { id, message, kind }]);
  }, []);
  const dismissToast = (id: number) => setToasts((prev) => prev.filter((t) => t.id !== id));
  const showToast = (message: string) => pushToast(message, "info");

  // Stable consume callbacks for TaskDetail's focus effects (Wave 74.1
  // round 2, F-1): inline arrows here recreated the callbacks on every
  // App render, so TaskDetail could not key its focus effects on them —
  // the effects depended on the data/fetch cycle instead, and the panel
  // effect's cleanup could cancel its 80ms scroll before it fired while
  // the entry effect could refire on later polls. useCallback-stable
  // identities let TaskDetail fire each focus request exactly once.
  const handleFocusEntryConsumed = useCallback(() => setFocusEntryId(null), []);
  const handleFocusPanelConsumed = useCallback(() => setFocusPanel(null), []);

  const openTask = (id: number, entryId?: number) => {
    setFocusEntryId(entryId ?? null);
    setFocusPanel(null);
    setSelectedId(id);
  };

  const openTaskPanel = (id: number, panel: string) => {
    setFocusEntryId(null);
    setFocusPanel(panel);
    setShowNew(false);
    setSelectedId(id);
  };

  const navigateView = (view: ListView) => {
    setSelectedId(null);
    setShowNew(false);
    setShowCommission(false);
    setFocusEntryId(null);
    setFocusPanel(null);
    setFocusMode(false);
    setViewRequest({ view, nonce: Date.now() });
  };

  // Jump from a task's Uplift panel to the Uplift view for that session
  // (Wave 32): view-switching inside the Space, not navigation away.
  const openUpliftSession = (sessionId: string) => {
    setUpliftRequest({ sessionId, nonce: Date.now() });
    navigateView("uplift");
  };

  const goBack = () => {
    setSelectedId(null);
    setFocusEntryId(null);
    setFocusPanel(null);
    setFocusMode(false);
  };

  // Global keyboard layer (Wave 23). Cmd/Ctrl+K toggles the palette from
  // anywhere, including from inside a text field. Escape unwinds one
  // layer at a time: shortcuts overlay, palette, focus mode, then back
  // out of a task or the new-prompt form. Everything else stays silent
  // while typing, while a dialog is up, or with a modifier held. "g" arms
  // a chord: the next key jumps views per G_JUMPS. "?" opens the
  // shortcuts overlay. j/k + Enter in the programme list are handled by
  // TaskList itself, which owns the list data.
  const gArmedRef = useRef(false);
  const gTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  useEffect(() => {
    const disarmG = () => {
      gArmedRef.current = false;
      if (gTimerRef.current) clearTimeout(gTimerRef.current);
      gTimerRef.current = null;
    };
    const onKey = (e: KeyboardEvent) => {
      if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "k") {
        e.preventDefault();
        setPaletteOpen((open) => !open);
        return;
      }
      if (e.key === "Escape") {
        if (shortcutsOpen) setShortcutsOpen(false);
        else if (paletteOpen) setPaletteOpen(false);
        else if (focusMode) setFocusMode(false);
        else if (selectedId !== null) goBack();
        else if (showNew) setShowNew(false);
        else if (showCommission) setShowCommission(false);
        disarmG();
        return;
      }
      if (e.metaKey || e.ctrlKey || e.altKey) return;
      if (isTypingTarget(e.target)) {
        disarmG();
        return;
      }
      if (paletteOpen || shortcutsOpen) return;
      if (gArmedRef.current) {
        disarmG();
        const jump = G_JUMPS.find((j) => j.key === e.key.toLowerCase());
        if (jump) {
          e.preventDefault();
          navigateView(jump.view);
        }
        return;
      }
      if (e.key === "g") {
        gArmedRef.current = true;
        gTimerRef.current = setTimeout(disarmG, 900);
        return;
      }
      if (e.key === "?") {
        e.preventDefault();
        setShortcutsOpen(true);
      }
    };
    window.addEventListener("keydown", onKey);
    return () => {
      window.removeEventListener("keydown", onKey);
      disarmG();
    };
    // navigateView / goBack are stable setState wrappers defined above.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [paletteOpen, shortcutsOpen, focusMode, selectedId, showNew, showCommission]);

  return (
    <TimeModeContext.Provider value={viewPrefs.timeMode}>
    <div
      className="min-h-screen bg-[var(--bg)] text-[var(--text)]"
      data-density={viewPrefs.density}
      data-font={viewPrefs.fontSize}
    >
      <SafeAreaTopScrim backgroundColor="var(--bg)" />
      {selectedId !== null ? (
        <div key={`detail-${selectedId}`} className="ath-view-enter">
          <TaskDetail
            taskId={selectedId}
            focusEntryId={focusEntryId}
            focusPanel={focusPanel}
            onFocusEntryConsumed={handleFocusEntryConsumed}
            onFocusPanelConsumed={handleFocusPanelConsumed}
            onOpenPalette={() => setPaletteOpen(true)}
            onNotify={pushToast}
            focusMode={focusMode}
            onToggleFocus={() => setFocusMode((on) => !on)}
            viewPrefs={viewPrefs}
            onViewPrefsChange={changeViewPrefs}
            prefsPersisted={prefsPersisted}
            onBack={goBack}
            onOpenUplift={openUpliftSession}
          />
        </div>
      ) : showNew ? (
        <div key="new" className="ath-view-enter">
          <NewTaskForm
            onCancel={() => setShowNew(false)}
            onCreated={(id) => {
              setShowNew(false);
              setSelectedId(id);
            }}
          />
        </div>
      ) : showCommission ? (
        <div key="commission" className="ath-view-enter">
          <CommissionForm
            onCancel={() => setShowCommission(false)}
            onCreated={(id) => {
              setShowCommission(false);
              pushToast(
                "Commissioned — queued for main-seat pickup. Nothing starts until the main seat picks it up.",
                "info",
              );
              setSelectedId(id);
            }}
          />
        </div>
      ) : (
        <div key="list" className="ath-view-enter">
          <TaskList
            onOpen={openTask}
            onNew={() => setShowNew(true)}
            onCommission={() => setShowCommission(true)}
            onOpenPalette={() => setPaletteOpen(true)}
            onNotify={pushToast}
            viewRequest={viewRequest}
            upliftRequest={upliftRequest}
            shortcutsSuspended={paletteOpen || shortcutsOpen}
            viewPrefs={viewPrefs}
            onViewPrefsChange={changeViewPrefs}
            prefsPersisted={prefsPersisted}
          />
        </div>
      )}
      {paletteOpen && (
        <CommandPalette
          onClose={() => setPaletteOpen(false)}
          onOpenTask={openTask}
          onOpenTaskPanel={openTaskPanel}
          onNavigate={navigateView}
          onToast={showToast}
        />
      )}
      {shortcutsOpen && <ShortcutsOverlay onClose={() => setShortcutsOpen(false)} />}
      <ToastStack toasts={toasts} onDismiss={dismissToast} />
    </div>
    </TimeModeContext.Provider>
  );
}

type ApprovalItem = ApiResponse<typeof api, "listApprovals">["approvals"][number];

function ApprovalsView({ onOpen }: { onOpen: (id: number) => void }) {
  const queryClient = useQueryClient();
  const q = useQuery({
    queryKey: ["approvals"],
    queryFn: () => api.listApprovals({}),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const [notes, setNotes] = useState<Record<number, string>>({});
  const [lastRuling, setLastRuling] = useState("");
  const [resolveError, setResolveError] = useState("");
  const resolve = useMutation({
    mutationFn: async (args: { approvalId: number; chosenOptionIndex: number; note?: string }) =>
      await api.resolveApproval(args),
    onSuccess: (r) => {
      setLastRuling(
        `Ruling recorded on "${r.question}": ${r.chosenOption} — written to the task thread as entry #${r.entryId}.`,
      );
      setResolveError("");
    },
    onError: (e) =>
      setResolveError(e instanceof Error ? e.message : "Couldn't record that ruling."),
    onSettled: () => {
      queryClient.invalidateQueries({ queryKey: ["approvals"] });
      queryClient.invalidateQueries({ queryKey: ["tasks"] });
    },
  });

  if (q.isPending) {
    return <TaskListSkeleton />;
  }
  if (q.error || !q.data) {
    return (
      <SceneState
        glyph="alert"
        danger
        title="Couldn't load the approval inbox"
        line="The decisions waiting on you didn't come back. Nothing was ruled on — retry the load."
        actionLabel="Retry"
        onAction={() => q.refetch()}
      />
    );
  }
  const pending = q.data.approvals.filter((a) => a.status === "pending");
  const resolved = q.data.approvals.filter((a) => a.status === "resolved");

  const card = (a: ApprovalItem) => (
    <li
      key={a.source === "stored" ? `stored-${a.id}` : `derived-${a.taskId}`}
      className="rounded-[var(--radius)] border p-4"
      style={{
        background: "var(--surface)",
        borderColor: a.source === "derived" ? "var(--warn)" : "var(--border)",
      }}
    >
      <div className="flex flex-wrap items-center gap-2">
        <button
          type="button"
          onClick={() => onOpen(a.taskId)}
          className="text-left text-sm font-semibold underline decoration-dotted underline-offset-4"
          aria-label={`Open task: ${a.taskTitle}`}
        >
          {a.taskTitle}
        </button>
        {a.source === "derived" ? (
          <span
            className="rounded-full px-2 py-0.5 text-xs font-bold"
            style={{ color: "var(--warn)", border: "1px solid var(--warn)" }}
          >
            DERIVED · READ-ONLY
          </span>
        ) : (
          <span
            className="rounded-full px-2 py-0.5 text-xs font-semibold text-[var(--dim)]"
            style={{ border: "1px solid var(--border)" }}
          >
            Approval #{a.id}
          </span>
        )}
        <span className="text-xs text-[var(--dim)]">{formatTime(a.createdAt)}</span>
      </div>
      <p className="mt-2 whitespace-pre-wrap break-words text-[15px] font-medium leading-relaxed">
        {a.question}
      </p>
      {a.context && (
        <p className="mt-1.5 whitespace-pre-wrap break-words text-sm text-[var(--dim)]">
          {a.context}
        </p>
      )}
      {a.status === "resolved" ? (
        <div className="mt-3 rounded-xl border px-3 py-2.5 text-sm" style={{ borderColor: "var(--border)", background: "var(--surface-2)" }} role="status">
          <p>
            <span className="font-semibold" style={{ color: "var(--accent)" }}>
              Ruled: {a.chosenOption}
            </span>
            {a.resolvedAt ? <span className="text-[var(--dim)]"> · {formatTime(a.resolvedAt)}</span> : null}
          </p>
          {a.resolutionNote && (
            <p className="mt-1 whitespace-pre-wrap break-words text-[var(--dim)]">
              Note: {a.resolutionNote}
            </p>
          )}
          {a.resolutionEntryId !== null && (
            <p className="mt-1 text-xs text-[var(--dim)]">
              Recorded on the task thread as entry #{a.resolutionEntryId}.
            </p>
          )}
        </div>
      ) : a.source === "derived" ? (
        <p className="mt-3 text-[13px] text-[var(--dim)]">
          This one isn&apos;t a stored approval, so it can&apos;t be resolved here. It clears by
          raising a stored approval for the task, or through the owning lane&apos;s normal path
          when the block is resolved.
        </p>
      ) : (
        <div className="mt-3">
          <div className="flex flex-col gap-2">
            {a.options.map((opt, idx) => (
              <button
                key={idx}
                type="button"
                disabled={resolve.isPending || a.id === null}
                onClick={() =>
                  a.id !== null &&
                  resolve.mutate({
                    approvalId: a.id,
                    chosenOptionIndex: idx,
                    ...(notes[a.id]?.trim() ? { note: notes[a.id]!.trim() } : {}),
                  })
                }
                aria-label={`Rule "${opt.label}" on approval ${a.id ?? ""} for ${a.taskTitle}`}
                className="rounded-xl border px-3.5 py-2.5 text-left disabled:opacity-50"
                style={{
                  borderColor:
                    a.recommendedOption === idx ? "var(--accent)" : "var(--border)",
                  background: "var(--surface-2)",
                  minHeight: "2.75rem",
                }}
              >
                <span className="flex flex-wrap items-center gap-2 text-sm font-semibold">
                  {opt.label}
                  {a.recommendedOption === idx && (
                    <span
                      className="rounded-full px-2 py-0.5 text-xs font-bold"
                      style={{ background: "var(--accent)", color: "var(--on-accent)" }}
                    >
                      RECOMMENDED
                    </span>
                  )}
                </span>
                {opt.consequence && (
                  <span className="mt-0.5 block text-[13px] font-normal text-[var(--dim)]">
                    {opt.consequence}
                  </span>
                )}
              </button>
            ))}
          </div>
          <label htmlFor={`approval-note-${a.id}`} className="sr-only">
            Note to record with the ruling (optional)
          </label>
          <input
            id={`approval-note-${a.id}`}
            type="text"
            maxLength={1000}
            className="mt-2 w-full rounded-lg border px-2.5 py-1.5 text-[13px] outline-none placeholder:text-[var(--dim)]"
            style={{ background: "var(--surface-2)", borderColor: "var(--border)", color: "var(--text)", minHeight: "2.25rem" }}
            placeholder="Note to record with the ruling (optional)"
            value={a.id !== null ? (notes[a.id] ?? "") : ""}
            onChange={(e) =>
              a.id !== null && setNotes((prev) => ({ ...prev, [a.id as number]: e.target.value }))
            }
          />
        </div>
      )}
    </li>
  );

  return (
    <section aria-label="Approval inbox">
      <p className="mb-3 text-sm text-[var(--dim)]">
        Owner decisions waiting on you, across every programme. Stored approvals resolve with one
        tap and the ruling is written onto the task&apos;s thread. Derived items are read-only:
        they surface blocked tasks whose latest status entry reads as awaiting your decision.
      </p>
      {lastRuling && (
        <p role="status" className="mb-3 rounded-xl border px-3.5 py-2.5 text-sm" style={{ borderColor: "var(--accent)", color: "var(--accent)" }}>
          {lastRuling}
        </p>
      )}
      {resolveError && (
        <p role="alert" className="mb-3 text-sm" style={{ color: "var(--danger)" }}>
          {resolveError}
        </p>
      )}
      <h2 className="mb-2 text-base font-semibold">
        Pending ({pending.length})
      </h2>
      {pending.length === 0 ? (
        <div className="mb-5">
          <SceneState
            glyph="check"
            title="Inbox clear"
            line="Nothing is waiting on a decision right now. When a programme blocks on your call — or an agent raises an approval — it lands here."
          />
        </div>
      ) : (
        <ul className="mb-5 flex flex-col gap-3">{pending.map(card)}</ul>
      )}
      {resolved.length > 0 && (
        <>
          <h2 className="mb-2 text-base font-semibold">Resolved ({resolved.length})</h2>
          <ul className="flex flex-col gap-3">{resolved.map(card)}</ul>
        </>
      )}
    </section>
  );
}

function DigestView({ onOpen }: { onOpen: (id: number) => void }) {
  const [period, setPeriod] = useState<DigestPeriod>("today");
  const queryClient = useQueryClient();
  const digestQuery = useQuery({
    queryKey: ["fleet-digest", period],
    queryFn: () => api.getFleetDigest({ period }),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const tasksQuery = useQuery({ queryKey: ["tasks"], queryFn: () => api.listTasks({}) });
  const [recordTaskId, setRecordTaskId] = useState("");
  const [recordedNote, setRecordedNote] = useState("");
  const [recordError, setRecordError] = useState("");
  const record = useMutation({
    mutationFn: async (taskId: number) => await api.recordDigest({ taskId, period }),
    onSuccess: (r) => {
      setRecordError("");
      setRecordedNote(`Digest recorded on the task's thread as entry #${r.entryId}.`);
      void queryClient.invalidateQueries({ queryKey: ["tasks"] });
    },
    onError: (e) => {
      setRecordedNote("");
      setRecordError(e instanceof Error ? e.message : "Couldn't record the digest.");
    },
  });
  const digest: FleetDigestData | undefined = digestQuery.data?.digest;

  const evidenceChips = (ids: number[]) =>
    ids.length > 0 ? (
      <span className="text-xs text-[var(--dim)]">evidence {ids.map((id) => `#${id}`).join(", ")}</span>
    ) : null;

  return (
    <section aria-label="Fleet digest">
      <div className="mb-4 flex flex-wrap items-center gap-2" role="group" aria-label="Digest period">
        <button
          type="button"
          aria-pressed={period === "today"}
          onClick={() => setPeriod("today")}
          className="rounded-full px-3.5 py-1.5 text-sm font-medium"
          style={
            period === "today"
              ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
              : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
          }
        >
          Today (Sydney)
        </button>
        <button
          type="button"
          aria-pressed={period === "last24h"}
          onClick={() => setPeriod("last24h")}
          className="rounded-full px-3.5 py-1.5 text-sm font-medium"
          style={
            period === "last24h"
              ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
              : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
          }
        >
          Last 24 hours
        </button>
        {digest && (
          <span className="text-xs text-[var(--dim)]">
            {formatTime(digest.from)} → {formatTime(digest.to)}
          </span>
        )}
      </div>

      {digestQuery.isPending && <p className="py-8 text-sm text-[var(--dim)]">Loading digest…</p>}
      {digestQuery.error && (
        <p className="py-8 text-sm" style={{ color: "var(--danger)" }}>
          Couldn't load the digest. Reopen the Space to try again.
        </p>
      )}

      {digest && (
        <div className="flex flex-col gap-6">
          <div>
            <h2 className="mb-2 text-base font-semibold">Fleet state</h2>
            <p className="text-sm">{digest.summaryLine}</p>
            <p className="mt-1 text-[13px] text-[var(--dim)]">
              {digest.counts.running} running · {digest.counts.blocked} blocked ·{" "}
              {digest.counts.waiting} waiting · {digest.counts.done} done · {digest.counts.total} total
            </p>
          </div>

          <div>
            <h2 className="mb-2 text-base font-semibold">Landed ({digest.landed.length})</h2>
            {digest.landed.length === 0 ? (
              <p className="text-sm text-[var(--dim)]">No waves landed in this period.</p>
            ) : (
              <ul className="flex flex-col gap-2">
                {digest.landed.map((w) => (
                  <li key={w.entryId}>
                    <button
                      type="button"
                      onClick={() => onOpen(w.taskId)}
                      className="block w-full rounded-xl border px-3 py-2 text-left text-sm"
                      style={{ borderColor: "var(--border)", background: "var(--surface-2)", minHeight: "2.25rem" }}
                      aria-label={`Open task ${w.taskTitle} — wave ${w.position} landed, evidence entry ${w.entryId}`}
                    >
                      <span className="font-medium">{w.taskTitle}</span>
                      <span className="text-[var(--dim)]">
                        {" "}— Wave {w.position} “{w.waveTitle}” · {formatTime(w.at)} ·{" "}
                      </span>
                      {evidenceChips([w.entryId])}
                    </button>
                  </li>
                ))}
              </ul>
            )}
          </div>

          <div>
            <h2 className="mb-2 text-base font-semibold">Blocked ({digest.blocked.length})</h2>
            {digest.blocked.length === 0 ? (
              <p className="text-sm text-[var(--dim)]">No task entered blocked in this period.</p>
            ) : (
              <ul className="flex flex-col gap-2">
                {digest.blocked.map((b) => (
                  <li key={b.taskId}>
                    <button
                      type="button"
                      onClick={() => onOpen(b.taskId)}
                      className="block w-full rounded-xl border px-3 py-2 text-left text-sm"
                      style={{ borderColor: "var(--border)", background: "var(--surface-2)", minHeight: "2.25rem" }}
                      aria-label={`Open task ${b.taskTitle} — entered blocked in this period`}
                    >
                      <span className="font-medium" style={{ color: "var(--danger)" }}>
                        {b.taskTitle}
                      </span>
                      <span className="mt-0.5 block text-[13px] text-[var(--dim)]">{b.excerpt}</span>
                      <span className="mt-0.5 block">
                        {b.enteredAt && (
                          <span className="text-xs text-[var(--dim)]">entered blocked {formatTime(b.enteredAt)} · </span>
                        )}
                        {evidenceChips(b.evidenceEntryIds)}
                      </span>
                    </button>
                  </li>
                ))}
              </ul>
            )}
          </div>

          <div>
            <h2 className="mb-2 text-base font-semibold">
              Needs you ({digest.needsYou.total} — {digest.needsYou.storedCount} stored,{" "}
              {digest.needsYou.derivedCount} derived)
            </h2>
            {digest.needsYou.items.length === 0 ? (
              <p className="text-sm text-[var(--dim)]">Nothing is waiting on a decision right now.</p>
            ) : (
              <ul className="flex flex-col gap-2">
                {digest.needsYou.items.map((item, i) => (
                  <li key={`${item.source}-${item.approvalId ?? item.taskId}-${i}`}>
                    <button
                      type="button"
                      onClick={() => onOpen(item.taskId)}
                      className="block w-full rounded-xl border px-3 py-2 text-left text-sm"
                      style={{ borderColor: "var(--border)", background: "var(--surface-2)", minHeight: "2.25rem" }}
                      aria-label={`Open task ${item.taskTitle} — ${item.source === "stored" ? `stored approval ${item.approvalId}` : "derived owner-decision item"}`}
                    >
                      <span
                        className="mr-2 inline-flex items-center rounded-full px-2 py-0.5 text-xs font-bold"
                        style={
                          item.source === "stored"
                            ? { background: "var(--warn)", color: "#2b1d02" }
                            : { border: "1px solid var(--warn)", color: "var(--warn)" }
                        }
                      >
                        {item.source === "stored" ? `APPROVAL #${item.approvalId}` : "DERIVED"}
                      </span>
                      <span className="font-medium">{item.taskTitle}</span>
                      <span className="mt-0.5 block text-[13px] text-[var(--dim)]">{item.question}</span>
                      {item.evidenceEntryIds.length > 0 && (
                        <span className="mt-0.5 block">{evidenceChips(item.evidenceEntryIds)}</span>
                      )}
                    </button>
                  </li>
                ))}
              </ul>
            )}
          </div>

          <div>
            <h2 className="mb-2 text-base font-semibold">Completed ({digest.completed.length})</h2>
            {digest.completed.length === 0 ? (
              <p className="text-sm text-[var(--dim)]">No task completed in this period.</p>
            ) : (
              <ul className="flex flex-col gap-2">
                {digest.completed.map((c) => (
                  <li key={c.taskId}>
                    <button
                      type="button"
                      onClick={() => onOpen(c.taskId)}
                      className="block w-full rounded-xl border px-3 py-2 text-left text-sm"
                      style={{ borderColor: "var(--border)", background: "var(--surface-2)", minHeight: "2.25rem" }}
                      aria-label={`Open task ${c.taskTitle} — completed in this period`}
                    >
                      <span className="font-medium" style={{ color: "var(--accent)" }}>
                        {c.taskTitle}
                      </span>{" "}
                      {evidenceChips(c.evidenceEntryIds)}
                    </button>
                  </li>
                ))}
              </ul>
            )}
          </div>

          <form
            className="border-t pt-4"
            style={{ borderColor: "var(--border)" }}
            aria-label="Record this digest on a task thread"
            onSubmit={(e) => {
              e.preventDefault();
              const id = Number(recordTaskId);
              if (!Number.isFinite(id) || id <= 0) {
                setRecordError("Pick a task to record the digest on.");
                return;
              }
              record.mutate(id);
            }}
          >
            <p className="text-sm text-[var(--dim)]">
              Record this briefing on a programme thread — the way a scheduled morning digest lands
              here. Scheduling itself runs on the coordinator&apos;s cron outside this Space;
              recording appends the digest as a thread entry via recordDigest.
            </p>
            <div className="mt-2 flex flex-wrap gap-2">
              <label htmlFor="digest-record-task" className="sr-only">
                Task to record the digest on
              </label>
              <select
                id="digest-record-task"
                className="min-w-0 flex-1 rounded-lg border px-2 py-1.5 text-sm"
                style={{ background: "var(--surface-2)", borderColor: "var(--border)", color: "var(--text)", minHeight: "2.25rem" }}
                value={recordTaskId}
                onChange={(e) => setRecordTaskId(e.target.value)}
              >
                <option value="">Choose a task…</option>
                {(tasksQuery.data?.tasks ?? []).map((t) => (
                  <option key={t.id} value={t.id}>
                    {t.title}
                  </option>
                ))}
              </select>
              <button
                type="submit"
                disabled={record.isPending}
                className="shrink-0 rounded-full px-4 py-2 text-sm font-semibold disabled:opacity-60"
                style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }}
              >
                {record.isPending ? "Recording…" : "Record digest"}
              </button>
            </div>
            {recordedNote && (
              <p role="status" className="mt-2 text-sm" style={{ color: "var(--accent)" }}>
                {recordedNote}
              </p>
            )}
            {recordError && (
              <p role="alert" className="mt-2 text-sm" style={{ color: "var(--danger)" }}>
                {recordError}
              </p>
            )}
          </form>
        </div>
      )}
      <VoiceBriefingPanel period={period} />
    </section>
  );
}

function VoiceBriefingPanel({ period }: { period: DigestPeriod }) {
  const [briefing, setBriefing] = useState<VoiceBriefingData | null>(null);
  const [error, setError] = useState("");
  const [copied, setCopied] = useState(false);

  const generate = useMutation({
    mutationFn: async () => await api.getVoiceBriefingScript({ period }),
    onSuccess: (r) => {
      setBriefing(r);
      setError("");
      setCopied(false);
    },
    onError: (e) =>
      setError(e instanceof Error ? e.message : "Couldn't generate the voice briefing script."),
  });

  const copyScript = async () => {
    if (!briefing) return;
    try {
      await navigator.clipboard.writeText(briefing.script);
      setCopied(true);
    } catch {
      setCopied(false);
    }
  };

  return (
    <section
      aria-label="Voice briefing"
      className="mt-6 rounded-[var(--radius)] border p-4"
      style={{ background: "var(--surface)", borderColor: "var(--border)" }}
    >
      <div className="flex flex-wrap items-center justify-between gap-2">
        <h2 className="text-sm font-semibold">
          Voice briefing{" "}
          <span className="font-normal text-[var(--dim)]">— the digest as a spoken script</span>
        </h2>
        <button
          type="button"
          disabled={generate.isPending}
          onClick={() => generate.mutate()}
          className="rounded-full px-3.5 py-1.5 text-[13px] font-semibold disabled:opacity-50"
          style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }}
        >
          {generate.isPending ? "Writing script…" : "Generate voice briefing script"}
        </button>
      </div>
      <p className="mt-2 text-[13px] leading-relaxed text-[var(--dim)]">
        This Space cannot synthesise audio, so there is no play button here. Audio rendering is
        performed by the coordinator via the spoken-audio path and attached to the programme
        thread. What this panel gives you is the script itself — written to be read aloud, and
        copyable.
      </p>
      {error && (
        <p className="mt-2 text-sm" style={{ color: "var(--danger)" }} role="alert">
          {error}
        </p>
      )}
      {briefing && (
        <div className="mt-3">
          <div className="mb-1.5 flex flex-wrap items-center gap-2">
            <span className="text-[13px] text-[var(--dim)]">
              Script for {briefing.period === "today" ? "today (Australia/Sydney day)" : "the last 24 hours"} · generated {formatTime(briefing.generatedAt)}
            </span>
            <button
              type="button"
              onClick={copyScript}
              className="rounded-full border px-3 py-1 text-[13px]"
              style={{ borderColor: "var(--border)", minHeight: "2rem" }}
            >
              {copied ? "Copied ✓" : "Copy script"}
            </button>
          </div>
          <pre
            className="max-h-96 overflow-auto whitespace-pre-wrap rounded-xl border p-3 text-sm leading-relaxed"
            style={{ background: "var(--surface-2)", borderColor: "var(--border)" }}
            aria-label="Voice briefing script"
          >
            {briefing.script}
          </pre>
          <p className="mt-2 text-[13px] text-[var(--dim)]">{briefing.audioNote}</p>
        </div>
      )}
    </section>
  );
}

// — Transport status (Wave 27) ————————————————————————————————————————————
// The recorded, measured status of the external NATS JetStream transport
// on the host VM. Display only: the Space never publishes to JetStream —
// its own bus writes stay on the local append-only log, for the platform
// boundary reason stated on the record itself. With no record stored,
// an honest empty state; a status is never fabricated here.
function TransportStatusBlock() {
  const query = useQuery({
    queryKey: ["transport-status"],
    queryFn: () => api.getTransportStatus({}),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const data: TransportStatusData | undefined = query.data;
  return (
    <div>
      <h3 className="text-[13px] font-semibold">Transport</h3>
      {query.isPending && (
        <p className="mt-1.5 text-[13px] text-[var(--dim)]">Loading transport status…</p>
      )}
      {query.error && (
        <p className="mt-1.5 text-[13px]" style={{ color: "var(--danger)" }} role="alert">
          Couldn&apos;t load the transport status.
        </p>
      )}
      {data && !data.recorded && (
        <p className="mt-1.5 text-[13px] text-[var(--dim)]">
          No transport status recorded yet.
        </p>
      )}
      {data && data.recorded && <TransportStatusDetails status={data.status} />}
    </div>
  );
}

function TransportStatusDetails({ status }: { status: TransportStatusRecordItem }) {
  const v = status.verification;
  const tick = (ok: boolean, label: string) => (
    <li key={label} className="text-[13px] leading-relaxed">
      <span
        style={{ color: ok ? "var(--accent)" : "var(--danger)" }}
        aria-hidden="true"
      >
        {ok ? "✓" : "✗"}
      </span>{" "}
      {label}
    </li>
  );
  return (
    <div className="mt-1.5">
      <p className="text-[13px] leading-relaxed">
        NATS JetStream{" "}
        <span className="ath-data font-semibold">{status.serverVersion}</span>{" "}
        <span className="text-[var(--dim)]">
          — live on the host VM; this Space records its measured status, it
          does not publish to it.
        </span>
      </p>
      <ul className="mt-2 flex flex-col gap-1">
        <li className="text-[13px] leading-relaxed">
          Stream <span className="ath-data font-semibold">{status.streamName}</span>{" "}
          <span className="text-[var(--dim)]">
            · {status.subjects.length} subject{status.subjects.length === 1 ? "" : "s"}
            {status.subjects.length > 0 ? `: ${status.subjects.join(", ")}` : ""}
          </span>
        </li>
        <li className="text-[13px] leading-relaxed">
          Durable consumers{" "}
          <span className="ath-data font-semibold">
            {status.consumers.length > 0 ? status.consumers.join(", ") : "none recorded"}
          </span>
        </li>
        <li className="text-[13px] leading-relaxed">
          Bind <span className="ath-data font-semibold">{status.bindAddress}</span>
          {" · "}Supervision{" "}
          <span className="ath-data font-semibold">{status.supervisedBy}</span>
        </li>
      </ul>
      <h4 className="mt-3 text-[13px] font-semibold">
        Verification{" "}
        <span className="font-normal text-[var(--dim)]">
          — verified at {formatTime(v.verifiedAt)}
        </span>
      </h4>
      <ul className="mt-1.5 flex flex-col gap-1">
        {tick(v.orderedDelivery, "Ordered delivery")}
        {tick(v.restartReplay, "Restart replay")}
        {tick(v.postRestartDelivery, "Post-restart delivery")}
        <li className="text-[13px] leading-relaxed">
          <span className="ath-data font-semibold">{v.streamMessages}</span> stream
          messages at verification
        </li>
      </ul>
      <h4 className="mt-3 text-[13px] font-semibold">Platform boundary</h4>
      <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">
        {status.platformBoundary}
      </p>
      <p className="mt-2 text-xs text-[var(--dim)]">
        Recorded by <span className="ath-data">{status.recordedBy}</span> ·{" "}
        {formatTime(status.recordedAt)}
      </p>
    </div>
  );
}

// — IDE shell (Wave 34) ———————————————————————————————————————————————————
// PART A — File Explorer (recorded, read-only): the coordinator browses
// the VPS repo tree over the existing SSH channel and records tree
// snapshots + file contents here; this view renders exactly what was
// recorded, never a live filesystem. PART B — Terminal (request surface,
// NO in-Space execution): the command box queues a request that a Muse
// session executes over the SSH channel under the normal approval gates;
// completed requests show their recorded output.

type IdeTreeNode = {
  name: string;
  path: string;
  kind: "dir" | "file";
  sizeBytes?: number;
  children: IdeTreeNode[];
};

function buildIdeTree(entries: RepoTreeEntryItem[]): IdeTreeNode[] {
  const roots: IdeTreeNode[] = [];
  const byPath = new Map<string, IdeTreeNode>();
  const sorted = [...entries].sort((a, b) => a.path.localeCompare(b.path));
  const ensureDir = (path: string): IdeTreeNode => {
    const existing = byPath.get(path);
    if (existing) return existing;
    const parts = path.split("/");
    const node: IdeTreeNode = {
      name: parts[parts.length - 1] ?? path,
      path,
      kind: "dir",
      children: [],
    };
    byPath.set(path, node);
    if (parts.length > 1) {
      ensureDir(parts.slice(0, -1).join("/")).children.push(node);
    } else {
      roots.push(node);
    }
    return node;
  };
  for (const entry of sorted) {
    if (entry.kind === "dir") {
      const node = ensureDir(entry.path);
      if (entry.sizeBytes !== undefined) node.sizeBytes = entry.sizeBytes;
    } else {
      const parts = entry.path.split("/");
      const node: IdeTreeNode = {
        name: parts[parts.length - 1] ?? entry.path,
        path: entry.path,
        kind: "file",
        sizeBytes: entry.sizeBytes,
        children: [],
      };
      byPath.set(entry.path, node);
      if (parts.length > 1) {
        ensureDir(parts.slice(0, -1).join("/")).children.push(node);
      } else {
        roots.push(node);
      }
    }
  }
  const sortNodes = (nodes: IdeTreeNode[]) => {
    nodes.sort((a, b) =>
      a.kind !== b.kind
        ? a.kind === "dir"
          ? -1
          : 1
        : a.name.localeCompare(b.name),
    );
    for (const n of nodes) sortNodes(n.children);
  };
  sortNodes(roots);
  return roots;
}

function fileLang(path: string): string {
  const name = path.split("/").pop() ?? "";
  const dot = name.lastIndexOf(".");
  if (dot <= 0) return name.toLowerCase() === "dockerfile" ? "dockerfile" : "text";
  return name.slice(dot + 1).toLowerCase();
}

function formatBytes(bytes: number): string {
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

function IdeTreeNodes({
  nodes,
  depth,
  collapsed,
  onToggle,
  selectedPath,
  onSelect,
}: {
  nodes: IdeTreeNode[];
  depth: number;
  collapsed: Set<string>;
  onToggle: (path: string) => void;
  selectedPath: string | null;
  onSelect: (path: string) => void;
}) {
  return (
    <ul className={depth === 0 ? "" : "ml-3 border-l pl-2"} style={depth > 0 ? { borderColor: "var(--border)" } : undefined}>
      {nodes.map((node) =>
        node.kind === "dir" ? (
          <li key={node.path}>
            <button
              type="button"
              aria-expanded={!collapsed.has(node.path)}
              aria-label={`${collapsed.has(node.path) ? "Expand" : "Collapse"} folder ${node.path}`}
              onClick={() => onToggle(node.path)}
              className="ath-data flex w-full items-center gap-1.5 rounded px-1.5 py-1 text-left text-[13px] font-medium"
              style={{ minHeight: "2rem" }}
            >
              <span aria-hidden className="text-[var(--dim)]">{collapsed.has(node.path) ? "▸" : "▾"}</span>
              <span aria-hidden>📁</span>
              <span className="break-all">{node.name}</span>
            </button>
            {!collapsed.has(node.path) && (
              <IdeTreeNodes
                nodes={node.children}
                depth={depth + 1}
                collapsed={collapsed}
                onToggle={onToggle}
                selectedPath={selectedPath}
                onSelect={onSelect}
              />
            )}
          </li>
        ) : (
          <li key={node.path}>
            <button
              type="button"
              aria-pressed={selectedPath === node.path}
              aria-label={`Open file ${node.path}`}
              onClick={() => onSelect(node.path)}
              className="ath-data flex w-full items-center gap-1.5 rounded px-1.5 py-1 text-left text-[13px]"
              style={
                selectedPath === node.path
                  ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2rem" }
                  : { color: "var(--text)", minHeight: "2rem" }
              }
            >
              <span aria-hidden>📄</span>
              <span className="break-all">{node.name}</span>
              {node.sizeBytes !== undefined && (
                <span className="ml-auto shrink-0 text-[11px] text-[var(--dim)]">{formatBytes(node.sizeBytes)}</span>
              )}
            </button>
          </li>
        ),
      )}
    </ul>
  );
}

const TERMINAL_HONESTY_LINE =
  "Commands are NOT executed by this Space. A request is queued here and executed by a Muse session over the existing SSH channel, under the normal approval gates — destructive commands keep their gates. There is no interactive PTY in this runtime; this command box + recorded output is the closest real equivalent, and that limitation is recorded for this wave.";

function terminalStatusStyle(status: TerminalStatusKind): CSSProperties {
  switch (status) {
    case "done":
      return { background: "var(--accent)", color: "var(--on-accent)" };
    case "error":
      return { background: "var(--danger)", color: "#2b0606" };
    case "refused":
      return { background: "var(--warn)", color: "#241a02" };
    default:
      return { border: "1px solid var(--border)", color: "var(--dim)" };
  }
}

function TerminalPanel() {
  const queryClient = useQueryClient();
  const [statusFilter, setStatusFilter] = useState<TerminalStatusKind | "all">("all");
  const [command, setCommand] = useState("");
  const [cwd, setCwd] = useState("");
  const [commandError, setCommandError] = useState("");
  const [formError, setFormError] = useState("");
  const requestsQuery = useQuery({
    queryKey: ["terminal-requests", statusFilter],
    queryFn: () =>
      api.listTerminalRequests(
        statusFilter === "all" ? {} : { status: statusFilter },
      ),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const requestMutation = useMutation({
    mutationFn: async () =>
      await api.requestTerminalCommand({
        command: command.trim(),
        cwd: cwd.trim() ? cwd.trim() : null,
        requestedBy: "owner (Space UI)",
      }),
    onSuccess: () => {
      setCommand("");
      setFormError("");
      queryClient.invalidateQueries({ queryKey: ["terminal-requests"] });
    },
    onError: (error) => {
      setFormError(error instanceof Error ? error.message : "The request could not be queued.");
    },
  });
  const requests = requestsQuery.data?.requests ?? [];
  const filters: { key: TerminalStatusKind | "all"; label: string }[] = [
    { key: "all", label: "All" },
    { key: "queued", label: "Queued" },
    { key: "done", label: "Done" },
    { key: "error", label: "Error" },
    { key: "refused", label: "Refused" },
  ];
  return (
    <div className="mt-5 rounded-[var(--radius)] border" style={{ background: "var(--surface)", borderColor: "var(--border)" }}>
      <div className="border-b px-4 py-3" style={{ borderColor: "var(--border)" }}>
        <h3 className="text-base font-semibold">Terminal — request queue</h3>
        <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">{TERMINAL_HONESTY_LINE}</p>
      </div>
      <form
        className="flex flex-col gap-2 px-4 py-3"
        aria-label="Queue a terminal command"
        onSubmit={(e) => {
          e.preventDefault();
          if (!command.trim()) {
            setCommandError("Enter a command to queue — an empty request is not stored.");
            return;
          }
          setCommandError("");
          requestMutation.mutate();
        }}
      >
        <label htmlFor="terminal-command" className="text-sm font-medium">
          Command
        </label>
        <input
          id="terminal-command"
          {...FIELDS.requestTerminalCommand.command}
          className="ath-data w-full rounded-xl border px-3 py-2 text-sm outline-none placeholder:text-[var(--dim)]"
          style={{ background: "var(--surface-2)", borderColor: "var(--border)", minHeight: "2.5rem" }}
          placeholder="e.g. git -C ~/src/repos/agent-realm status --short"
          value={command}
          onChange={(e) => setCommand(e.target.value)}
        />
        {commandError && (
          <p className="text-[13px]" style={{ color: "var(--danger)" }} role="alert">
            {commandError}
          </p>
        )}
        <label htmlFor="terminal-cwd" className="text-sm font-medium">
          Working directory (optional)
        </label>
        <input
          id="terminal-cwd"
          {...FIELDS.requestTerminalCommand.cwd}
          className="ath-data w-full rounded-xl border px-3 py-2 text-sm outline-none placeholder:text-[var(--dim)]"
          style={{ background: "var(--surface-2)", borderColor: "var(--border)", minHeight: "2.5rem" }}
          placeholder="e.g. ~/src/repos/agent-realm"
          value={cwd}
          onChange={(e) => setCwd(e.target.value)}
        />
        <div>
          <button
            type="submit"
            disabled={requestMutation.isPending}
            className="rounded-full px-4 py-2 text-sm font-semibold"
            style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.5rem" }}
          >
            {requestMutation.isPending ? "Queueing…" : "Queue command"}
          </button>
        </div>
        {formError && (
          <p className="text-[13px]" style={{ color: "var(--danger)" }} role="alert">
            {formError}
          </p>
        )}
      </form>
      <div className="flex flex-wrap gap-1.5 px-4 pb-2" role="tablist" aria-label="Terminal request status filter">
        {filters.map((f) => (
          <button
            key={f.key}
            type="button"
            role="tab"
            aria-selected={statusFilter === f.key}
            onClick={() => setStatusFilter(f.key)}
            className="rounded-full px-3 py-1 text-[13px] font-medium"
            style={
              statusFilter === f.key
                ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2rem" }
                : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2rem" }
            }
          >
            {f.label}
          </button>
        ))}
      </div>
      <div className="px-4 pb-4">
        {requestsQuery.isPending && <p className="text-sm text-[var(--dim)]">Loading requests…</p>}
        {requestsQuery.error && (
          <p className="text-sm" style={{ color: "var(--danger)" }} role="alert">
            Couldn&apos;t load terminal requests.
          </p>
        )}
        {requestsQuery.data && requests.length === 0 && (
          <p className="text-sm text-[var(--dim)]">
            {statusFilter === "all"
              ? "No terminal requests yet — queue one above and it waits here for a Muse session to pick it up."
              : `No requests with status “${statusFilter}”.`}
          </p>
        )}
        <ul className="flex flex-col gap-2">
          {requests.map((req) => (
            <li
              key={req.id}
              className="rounded-xl border px-3.5 py-2.5"
              style={{ background: "var(--surface-2)", borderColor: "var(--border)" }}
            >
              <div className="flex flex-wrap items-center gap-2">
                <span className="ath-data text-sm font-semibold">#{req.id}</span>
                <span
                  className="inline-flex items-center rounded-full px-2.5 py-0.5 text-xs font-semibold"
                  style={terminalStatusStyle(req.status)}
                  role="status"
                  aria-label={`Status: ${req.status}`}
                >
                  {req.status}
                </span>
                <span className="text-xs text-[var(--dim)]">
                  queued {formatTime(req.createdAt)}
                  {req.requestedBy ? <> by <span className="ath-data">{req.requestedBy}</span></> : null}
                  {req.completedAt ? <> · completed {formatTime(req.completedAt)}</> : null}
                  {req.recordedBy ? <> by <span className="ath-data">{req.recordedBy}</span></> : null}
                </span>
              </div>
              <p className="ath-data mt-1 break-all text-sm">{req.command}</p>
              {req.cwd && <p className="ath-data mt-0.5 text-xs text-[var(--dim)]">cwd: {req.cwd}</p>}
              {req.status !== "queued" && (
                req.output ? (
                  <pre className="ath-data mt-2 overflow-x-auto whitespace-pre-wrap break-words rounded-lg px-3 py-2 text-xs leading-relaxed" style={{ background: "#0d0f13", color: "#eceef1" }}>
                    {req.output}
                  </pre>
                ) : (
                  <p className="mt-1 text-[13px] text-[var(--dim)]">No output was recorded for this request.</p>
                )
              )}
            </li>
          ))}
        </ul>
      </div>
    </div>
  );
}

function IdeView() {
  const [rootInput, setRootInput] = useState("vps:~/src/repos");
  const [rootLabel, setRootLabel] = useState("vps:~/src/repos");
  const [selectedPath, setSelectedPath] = useState<string | null>(null);
  const [collapsed, setCollapsed] = useState<Set<string>>(new Set());
  const treeQuery = useQuery({
    queryKey: ["repo-tree", rootLabel],
    queryFn: () => api.getRepoTree({ rootLabel }),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const fileQuery = useQuery({
    queryKey: ["repo-file", rootLabel, selectedPath],
    queryFn: () =>
      selectedPath
        ? api.getRepoFile({ rootLabel, path: selectedPath })
        : Promise.resolve({ recorded: false } as RepoFileData),
    enabled: selectedPath !== null,
  });
  const tree: RepoTreeItem | null =
    treeQuery.data && treeQuery.data.recorded ? treeQuery.data.tree : null;
  const treeNodes = useMemo(() => (tree ? buildIdeTree(tree.entries) : []), [tree]);
  const file: RepoFileItem | null =
    fileQuery.data && fileQuery.data.recorded ? fileQuery.data.file : null;
  const toggleDir = (path: string) =>
    setCollapsed((prev) => {
      const next = new Set(prev);
      if (next.has(path)) next.delete(path);
      else next.add(path);
      return next;
    });
  return (
    <section aria-label="IDE — recorded repo explorer and terminal">
      <p className="text-sm leading-relaxed text-[var(--dim)]">
        Recorded read-only snapshot of the VPS repo tree, taken over the SSH channel by the
        coordinator — not a live filesystem. Refresh = a new record.
      </p>
      <form
        className="mt-3 flex gap-2"
        aria-label="Repo root"
        onSubmit={(e) => {
          e.preventDefault();
          if (!rootInput.trim()) return;
          setRootLabel(rootInput.trim());
          setSelectedPath(null);
          setCollapsed(new Set());
        }}
      >
        <label htmlFor="ide-root" className="sr-only">
          Repo root label
        </label>
        <input
          id="ide-root"
          {...FIELDS.getRepoTree.rootLabel}
          className="ath-data min-w-0 flex-1 rounded-full border px-4 py-2 text-sm outline-none placeholder:text-[var(--dim)]"
          style={{ background: "var(--surface)", borderColor: "var(--border)", minHeight: "2.5rem" }}
          value={rootInput}
          onChange={(e) => setRootInput(e.target.value)}
        />
        <button
          type="submit"
          className="shrink-0 rounded-full border px-4 py-2 text-sm font-medium"
          style={{ borderColor: "var(--border)", minHeight: "2.5rem" }}
        >
          Load root
        </button>
      </form>
      {tree && (
        <p className="mt-2 text-xs text-[var(--dim)]">
          Recorded by <span className="ath-data">{tree.recordedBy}</span> · {formatTime(tree.recordedAt)}
          {treeQuery.data?.ageSeconds != null ? <> · {formatAgeSeconds(treeQuery.data.ageSeconds)} old</> : null}
          {" · "}
          {tree.entries.length} entr{tree.entries.length === 1 ? "y" : "ies"}
          {tree.sourceNote ? <> · {tree.sourceNote}</> : null}
        </p>
      )}
      {treeQuery.isPending && <p className="mt-4 text-sm text-[var(--dim)]">Loading the recorded tree…</p>}
      {treeQuery.error && (
        <p className="mt-4 text-sm" style={{ color: "var(--danger)" }} role="alert">
          Couldn&apos;t load the recorded repo tree.
        </p>
      )}
      {treeQuery.data && !treeQuery.data.recorded && (
        <p className="mt-4 text-sm text-[var(--dim)]">
          No tree snapshot recorded for <span className="ath-data">{rootLabel}</span> yet — the
          coordinator records one after browsing the tree over the SSH channel.
        </p>
      )}
      {tree && (
        <div className="mt-4 flex flex-col gap-3 md:flex-row md:items-start">
          <div
            className="w-full shrink-0 rounded-[var(--radius)] border p-2 md:w-64"
            style={{ background: "var(--surface)", borderColor: "var(--border)" }}
          >
            <h3 className="ath-data px-1.5 pb-1 pt-1 text-xs font-semibold uppercase tracking-wide text-[var(--dim)]">
              {tree.rootLabel}
            </h3>
            {treeNodes.length === 0 ? (
              <p className="px-1.5 py-1 text-sm text-[var(--dim)]">This snapshot recorded no entries.</p>
            ) : (
              <IdeTreeNodes
                nodes={treeNodes}
                depth={0}
                collapsed={collapsed}
                onToggle={toggleDir}
                selectedPath={selectedPath}
                onSelect={setSelectedPath}
              />
            )}
          </div>
          <div className="min-w-0 flex-1">
            {selectedPath === null ? (
              <p className="text-sm text-[var(--dim)]">Select a file in the tree to view its recorded content.</p>
            ) : fileQuery.isPending ? (
              <p className="text-sm text-[var(--dim)]">Loading the recorded file…</p>
            ) : fileQuery.error ? (
              <p className="text-sm" style={{ color: "var(--danger)" }} role="alert">
                Couldn&apos;t load the recorded file.
              </p>
            ) : file ? (
              <div>
                <p className="ath-data break-all text-sm font-semibold">{file.path}</p>
                <p className="mt-0.5 text-xs text-[var(--dim)]">
                  Recorded by <span className="ath-data">{file.recordedBy}</span> · {formatTime(file.recordedAt)} ·{" "}
                  {formatAgeSeconds(file.ageSeconds)} old · read-only
                  {file.truncated ? " · recorded truncated at 100 KB" : ""}
                </p>
                <div className="mt-2">
                  <CodeBlock lang={fileLang(file.path)} code={file.content} />
                </div>
              </div>
            ) : (
              <p className="text-sm text-[var(--dim)]">
                No content recorded for <span className="ath-data">{selectedPath}</span> yet — the
                file is in the tree, but the coordinator has not recorded its contents.
              </p>
            )}
          </div>
        </div>
      )}
      <TerminalPanel />
    </section>
  );
}

// — Vendored registry pins (Wave 75) ————————————————————————————————————————
// The pinned-version display for the command library: every project whose
// registry the palette draws on is vendored into the console repo as a
// commands.manifest.json extracted from its registry of record at a pinned
// commit (console/registries/, mechanism console/scripts/vendor-registries
// .mjs). This panel renders the bundled index served by
// getVendoredRegistries — repo, pin, entry count, extraction time — and
// labels it for what it is: the vendored copy this console build ships
// with, never the live deployed version of any project's registry.
function VendoredPinsPanel({
  data,
  isPending,
  isError,
}: {
  data: VendoredRegistriesData | undefined;
  isPending: boolean;
  isError: boolean;
}) {
  const registries: VendoredRegistryItem[] = data?.registries ?? [];
  return (
    <div
      className="mt-4 rounded-[var(--radius)] border px-3.5 py-3"
      style={{ background: "var(--surface)", borderColor: "var(--border)" }}
      aria-label="Vendored registry pins"
    >
      <h2 className="text-sm font-semibold">
        Vendored registry pins{" "}
        <span className="font-normal text-[var(--dim)]">
          — the pinned copies this console build ships with. A pin is not the
          live deployed version of a registry.
        </span>
      </h2>
      {isPending && (
        <p className="mt-2 text-sm text-[var(--dim)]">Loading the vendored pins…</p>
      )}
      {isError && (
        <p className="mt-2 text-sm" style={{ color: "var(--danger)" }} role="alert">
          Couldn&apos;t load the vendored registry pins.
        </p>
      )}
      {data && (
        <>
          <ul className="mt-2 flex flex-col gap-1.5">
            {registries.map((r) => (
              <li key={r.project} className="text-[13px] leading-relaxed">
                <span className="font-medium">{r.title}</span>{" "}
                <span className="ath-data text-[var(--dim)]">
                  {r.sourceRepo}@{r.pinnedCommit.slice(0, 12)}
                </span>{" "}
                ·{" "}
                {r.status === "gap" ? (
                  <span style={{ color: "var(--danger)" }}>
                    no vendored manifest — extraction gap recorded
                  </span>
                ) : (
                  <>{r.entryCount} entries</>
                )}{" "}
                · vendored {formatTime(r.extractedAt)}
                {r.note ? (
                  <span className="text-[var(--dim)]"> · {r.note}</span>
                ) : null}
              </li>
            ))}
          </ul>
          <p className="mt-2 text-xs text-[var(--dim)]">
            Index generated {formatTime(data.generatedAt)} by the vendoring
            script from the pins of record (console/registries/pins.json). A
            refresh is a pin bump plus a re-run of the script — the entries
            shown elsewhere in this library are a separately recorded
            snapshot and may be newer or older than these pins.
          </p>
        </>
      )}
    </div>
  );
}

function vendoredPinFor(
  registries: VendoredRegistryItem[],
  project: string,
): VendoredRegistryItem | null {
  return registries.find((r) => r.project === project) ?? null;
}

// — Slash command library (Wave 29) ————————————————————————————————————————
// The browsable library of slash commands / tools from the four real
// registries. The registries live host-side, so this view renders the
// coordinator-recorded snapshot exactly as stored — with its provenance
// (sourceDetail per source, recordedBy / recordedAt on the snapshot) —
// and never invents entries. With no snapshot recorded, an honest empty
// state. Search filters client-side across ALL sources by name /
// description substring.
function CommandsView() {
  const query = useQuery({
    queryKey: ["slash-library"],
    queryFn: () => api.getSlashLibrary({}),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const pinsQuery = useQuery({
    queryKey: ["vendored-registries"],
    queryFn: () => api.getVendoredRegistries({}),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const vendoredRegistries: VendoredRegistryItem[] =
    pinsQuery.data?.registries ?? [];
  const [search, setSearch] = useState("");
  const [activeKey, setActiveKey] = useState<string>("all");
  const data: SlashLibraryData | undefined = query.data;
  const library: SlashLibraryRecordItem | null =
    data && data.recorded ? data.library : null;

  const needle = search.trim().toLowerCase();
  const matches = (e: SlashLibrarySourceItem["entries"][number]) =>
    needle === "" ||
    e.name.toLowerCase().includes(needle) ||
    (e.description ?? "").toLowerCase().includes(needle) ||
    (e.meta ?? "").toLowerCase().includes(needle);

  const visibleSources: { source: SlashLibrarySourceItem; shown: number }[] =
    library
      ? library.sources
          .filter((s) => activeKey === "all" || s.key === activeKey)
          .map((s) => ({ source: s, shown: s.entries.filter(matches).length }))
          .filter((v) => needle === "" || v.shown > 0)
      : [];
  const totalEntries = library
    ? library.sources.reduce((n, s) => n + s.entries.length, 0)
    : 0;
  const shownEntries = visibleSources.reduce((n, v) => n + v.shown, 0);

  return (
    <section aria-label="Slash command library">
      <p className="text-sm leading-relaxed text-[var(--dim)]">
        Generated from the real registries — Omega Prime, Agent Realm, Core and
        Ultrathink — and recorded here by the coordinator. A refresh is a
        re-record after a fresh registry read; entries are never hand-edited.
      </p>
      {library && (
        <p className="mt-1 text-xs text-[var(--dim)]">
          Recorded by <span className="ath-data">{library.recordedBy}</span> ·{" "}
          {formatTime(library.recordedAt)} · {totalEntries} entries across{" "}
          {library.sources.length} source{library.sources.length === 1 ? "" : "s"}
          {library.sourceNote ? <> · {library.sourceNote}</> : null}
        </p>
      )}

      <VendoredPinsPanel
        data={pinsQuery.data}
        isPending={pinsQuery.isPending}
        isError={!!pinsQuery.error}
      />

      {query.isPending && (
        <p className="mt-4 text-sm text-[var(--dim)]">Loading the library…</p>
      )}
      {query.error && (
        <p className="mt-4 text-sm" style={{ color: "var(--danger)" }} role="alert">
          Couldn&apos;t load the slash command library.
        </p>
      )}
      {data && !data.recorded && (
        <p className="mt-4 text-sm text-[var(--dim)]">No library recorded yet.</p>
      )}

      {library && (
        <>
          <form
            className="mt-4 flex gap-2"
            aria-label="Search the library"
            onSubmit={(e) => e.preventDefault()}
          >
            <label htmlFor="commands-search" className="sr-only">
              Search commands and tools across all sources
            </label>
            <input
              id="commands-search"
              className="min-w-0 flex-1 rounded-full border px-4 py-2 text-sm outline-none placeholder:text-[var(--dim)]"
              style={{
                background: "var(--surface)",
                borderColor: "var(--border)",
                minHeight: "2.5rem",
              }}
              placeholder="Search names and descriptions across all sources…"
              value={search}
              onChange={(e) => setSearch(e.target.value)}
            />
          </form>

          <div
            className="mt-3 flex flex-wrap gap-1.5"
            role="tablist"
            aria-label="Library sources"
          >
            <button
              type="button"
              role="tab"
              aria-selected={activeKey === "all"}
              onClick={() => setActiveKey("all")}
              className="rounded-full px-3.5 py-1.5 text-sm font-medium"
              style={
                activeKey === "all"
                  ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
                  : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
              }
            >
              All sources ({totalEntries})
            </button>
            {library.sources.map((s) => (
              <button
                key={s.key}
                type="button"
                role="tab"
                aria-selected={activeKey === s.key}
                onClick={() => setActiveKey(s.key)}
                className="rounded-full px-3.5 py-1.5 text-sm font-medium"
                style={
                  activeKey === s.key
                    ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
                    : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
                }
              >
                {s.title} ({s.entries.length})
              </button>
            ))}
          </div>

          {needle !== "" && (
            <p className="mt-3 text-[13px] text-[var(--dim)]" aria-live="polite">
              {shownEntries} match{shownEntries === 1 ? "" : "es"} for “{search.trim()}”
              across all sources.
            </p>
          )}

          {visibleSources.length === 0 && needle !== "" && (
            <p className="mt-4 text-sm text-[var(--dim)]">
              No entries match “{search.trim()}”.
            </p>
          )}

          {visibleSources.map(({ source, shown }) => (
            <div key={source.key} className="mt-5">
              <h2 className="text-base font-semibold">
                {source.title}{" "}
                <span className="text-sm font-normal text-[var(--dim)]">
                  — {source.kindNote} · {shown}
                  {needle !== "" ? ` of ${source.entries.length}` : ""} entr
                  {source.entries.length === 1 ? "y" : "ies"}
                </span>
              </h2>
              <p className="mt-0.5 text-[13px] text-[var(--dim)]">
                Source: {source.sourceDetail}
              </p>
              {(() => {
                // While the pins query is pending — or has errored before
                // its first success — there is no data to miss against:
                // say loading/unavailable (as VendoredPinsPanel does)
                // instead of falsely reporting no vendored pin.
                if (pinsQuery.isPending)
                  return (
                    <p className="mt-0.5 text-[13px] text-[var(--dim)]" role="note">
                      Loading the vendored pin for source “{source.key}”…
                    </p>
                  );
                if (!pinsQuery.data)
                  return (
                    <p
                      className="mt-0.5 text-[13px]"
                      style={{ color: "var(--danger)" }}
                      role="alert"
                    >
                      Couldn&apos;t load the vendored pin for source “{source.key}”.
                    </p>
                  );
                const pin = vendoredPinFor(vendoredRegistries, source.key);
                // Recorded source keys are enum-constrained server-side to
                // pin keys (omega-prime/realm/core/ultrathink), so a miss
                // means a future/legacy key — say so instead of rendering
                // nothing.
                if (!pin)
                  return (
                    <p className="mt-0.5 text-[13px] text-[var(--dim)]" role="note">
                      No vendored pin for source “{source.key}” in this build.
                    </p>
                  );
                return (
                  <p className="mt-0.5 text-[13px] text-[var(--dim)]">
                    Vendored pin (Wave 75):{" "}
                    <span className="ath-data">
                      {pin.sourceRepo}@{pin.pinnedCommit.slice(0, 12)}
                    </span>{" "}
                    ·{" "}
                    {pin.status === "gap" ? (
                      <span style={{ color: "var(--danger)" }}>
                        no vendored manifest — extraction gap recorded
                      </span>
                    ) : (
                      <>{pin.entryCount} entries vendored</>
                    )}{" "}
                    {formatTime(pin.extractedAt)} — a pinned copy, not the
                    live deployed version.
                    {pin.note ? (
                      <span className="text-[var(--dim)]"> · {pin.note}</span>
                    ) : null}
                  </p>
                );
              })()}
              {source.generatedNote && (
                <p className="mt-0.5 text-[13px] text-[var(--dim)]">
                  {source.generatedNote}
                </p>
              )}
              <ul className="mt-2 flex flex-col gap-1.5">
                {source.entries.filter(matches).map((entry, i) => (
                  <li
                    key={`${source.key}-${entry.name}-${i}`}
                    className="rounded-[var(--radius)] border px-3.5 py-2"
                    style={{ background: "var(--surface)", borderColor: "var(--border)" }}
                  >
                    <span className="ath-data text-sm font-semibold">{entry.name}</span>
                    {entry.description && (
                      <span className="text-sm text-[var(--dim)]"> — {entry.description}</span>
                    )}
                    {entry.meta && (
                      <span className="ath-data block text-xs text-[var(--dim)]">{entry.meta}</span>
                    )}
                  </li>
                ))}
              </ul>
            </div>
          ))}
        </>
      )}
    </section>
  );
}

// — Uplift visualiser (Wave 32) ———————————————————————————————————————————
// Coordinator-recorded snapshots of an Ultrathink uplift loop's Graph of
// Thought and wave tree. The loop runs host-side and this Space cannot
// poll it, so snapshots are recorded as the loop reports them and the
// latest is rendered exactly as recorded — live-as-reported, not a direct
// feed. Node colours come only from recorded status fields; a node with
// no recorded status renders neutral. No polling is added for this view:
// it reads on open and on session/step changes only.

function upliftStatusColor(status: string | undefined): string {
  if (!status) return "var(--dim)";
  const s = status.toLowerCase();
  if (s === "done" || s === "complete" || s === "completed" || s === "pass" || s === "passed" || s === "ok")
    return "var(--accent)";
  if (s === "running" || s === "active" || s === "in-progress" || s === "in progress")
    return "var(--warn)";
  if (s === "blocked" || s === "failed" || s === "error" || s === "fail") return "var(--danger)";
  return "var(--dim)";
}

function UpliftStatusChip({ status }: { status: string | undefined }) {
  if (!status) return null;
  const color = upliftStatusColor(status);
  const filled = color !== "var(--dim)";
  return (
    <span
      className="inline-flex items-center rounded-full px-2.5 py-0.5 text-xs font-semibold"
      style={
        filled
          ? { background: color, color: color === "var(--warn)" ? "#241a02" : color === "var(--danger)" ? "#2b0606" : "var(--on-accent)" }
          : { border: "1px solid var(--border)", color: "var(--dim)" }
      }
      role="status"
      aria-label={`Status: ${status}`}
    >
      {status}
    </span>
  );
}

type UpliftLayoutNode = {
  node: UpliftNodeItem;
  x: number;
  y: number;
  w: number;
  h: number;
  layer: number;
};

// A simple layered layout computed client-side from nodes/edges: each
// node's layer is the longest path from a root (a node with no incoming
// edges); nodes keep their recorded order within a layer. Cycles (which
// a thought graph can contain) fall back to recorded order so every node
// is always placed exactly once.
function layoutUpliftGraph(snapshot: UpliftSnapshotItem): {
  placed: UpliftLayoutNode[];
  width: number;
  height: number;
} {
  const BOX_W = 148;
  const BOX_H = 46;
  const GAP_X = 18;
  const GAP_Y = 34;
  const PAD = 10;
  const nodes = snapshot.nodes;
  const ids = new Set(nodes.map((n) => n.id));
  const edges = snapshot.edges.filter((e) => ids.has(e.from) && ids.has(e.to) && e.from !== e.to);
  const layerOf = new Map<string, number>();
  // Longest-path layering via repeated relaxation (bounded by node count).
  for (const n of nodes) layerOf.set(n.id, 0);
  for (let pass = 0; pass < nodes.length; pass++) {
    let changed = false;
    for (const e of edges) {
      const fromLayer = layerOf.get(e.from) ?? 0;
      if ((layerOf.get(e.to) ?? 0) < fromLayer + 1) {
        layerOf.set(e.to, fromLayer + 1);
        changed = true;
      }
    }
    if (!changed) break;
  }
  const byLayer = new Map<number, UpliftNodeItem[]>();
  for (const n of nodes) {
    const layer = layerOf.get(n.id) ?? 0;
    const list = byLayer.get(layer);
    if (list) list.push(n);
    else byLayer.set(layer, [n]);
  }
  const layers = [...byLayer.entries()].sort((a, b) => a[0] - b[0]);
  const maxInLayer = layers.reduce((m, [, list]) => Math.max(m, list.length), 0);
  const width = PAD * 2 + maxInLayer * BOX_W + Math.max(0, maxInLayer - 1) * GAP_X;
  const height = PAD * 2 + layers.length * BOX_H + Math.max(0, layers.length - 1) * GAP_Y;
  const placed: UpliftLayoutNode[] = [];
  for (const [layer, list] of layers) {
    const rowWidth = list.length * BOX_W + (list.length - 1) * GAP_X;
    const startX = PAD + (width - PAD * 2 - rowWidth) / 2;
    list.forEach((node, i) => {
      placed.push({
        node,
        x: startX + i * (BOX_W + GAP_X),
        y: PAD + layer * (BOX_H + GAP_Y),
        w: BOX_W,
        h: BOX_H,
        layer,
      });
    });
  }
  return { placed, width: Math.max(width, 1), height: Math.max(height, 1) };
}

function truncateLabel(label: string, max: number): string {
  return label.length > max ? `${label.slice(0, max - 1)}…` : label;
}

function UpliftGraphSvg({ snapshot }: { snapshot: UpliftSnapshotItem }) {
  const { placed, width, height } = layoutUpliftGraph(snapshot);
  const byId = new Map(placed.map((p) => [p.node.id, p]));
  const ids = new Set(snapshot.nodes.map((n) => n.id));
  const edges = snapshot.edges.filter((e) => ids.has(e.from) && ids.has(e.to) && e.from !== e.to);
  if (snapshot.nodes.length === 0) {
    return (
      <p className="mt-2 text-sm text-[var(--dim)]">
        No graph nodes in this snapshot — it recorded a wave tree only.
      </p>
    );
  }
  return (
    <div className="mt-2 overflow-hidden rounded-[var(--radius)] border" style={{ background: "var(--surface-2)", borderColor: "var(--border)" }}>
      <svg
        viewBox={`0 0 ${width} ${height}`}
        className="block h-auto w-full"
        role="img"
        aria-label={`Graph of Thought: ${snapshot.nodes.length} nodes, ${edges.length} edges`}
      >
        <defs>
          <marker
            id="ath-uplift-arrow"
            viewBox="0 0 10 10"
            refX="9"
            refY="5"
            markerWidth="7"
            markerHeight="7"
            orient="auto-start-reverse"
          >
            <path d="M 0 0 L 10 5 L 0 10 z" fill="var(--dim)" />
          </marker>
        </defs>
        {edges.map((e, i) => {
          const a = byId.get(e.from);
          const b = byId.get(e.to);
          if (!a || !b) return null;
          const x1 = a.x + a.w / 2;
          const y1 = a.y + a.h;
          const x2 = b.x + b.w / 2;
          const y2 = b.y;
          if (b.layer > a.layer) {
            const midY = (y1 + y2) / 2;
            return (
              <path
                key={`${e.from}-${e.to}-${i}`}
                d={`M ${x1} ${y1} C ${x1} ${midY}, ${x2} ${midY}, ${x2} ${y2 - 2}`}
                fill="none"
                stroke="var(--dim)"
                strokeWidth="1.5"
                markerEnd="url(#ath-uplift-arrow)"
              />
            );
          }
          // Same-layer or back edge: route around the right side.
          const rx = Math.max(a.x + a.w, b.x + b.w) + 14;
          return (
            <path
              key={`${e.from}-${e.to}-${i}`}
              d={`M ${a.x + a.w} ${a.y + a.h / 2} L ${rx} ${a.y + a.h / 2} L ${rx} ${b.y + b.h / 2} L ${b.x + b.w + 2} ${b.y + b.h / 2}`}
              fill="none"
              stroke="var(--dim)"
              strokeWidth="1.5"
              markerEnd="url(#ath-uplift-arrow)"
            />
          );
        })}
        {placed.map((p, i) => {
          const color = upliftStatusColor(p.node.status);
          return (
            <g
              key={p.node.id}
              className="ath-node-in"
              style={{ animationDelay: `${i * 70}ms` }}
            >
              <title>
                {p.node.label}
                {p.node.kind ? ` · ${p.node.kind}` : ""}
                {p.node.status ? ` · ${p.node.status}` : ""}
              </title>
              <rect
                x={p.x}
                y={p.y}
                width={p.w}
                height={p.h}
                rx="9"
                fill={color}
                fillOpacity={p.node.status ? 0.14 : 0.05}
                stroke={color}
                strokeWidth={p.node.status ? 1.6 : 1.1}
              />
              <text
                x={p.x + p.w / 2}
                y={p.node.kind ? p.y + 20 : p.y + 27}
                textAnchor="middle"
                fontSize="12"
                fontWeight="600"
                fill="var(--text)"
              >
                {truncateLabel(p.node.label, 20)}
              </text>
              {p.node.kind && (
                <text
                  x={p.x + p.w / 2}
                  y={p.y + 36}
                  textAnchor="middle"
                  fontSize="10"
                  fill="var(--dim)"
                >
                  {truncateLabel(p.node.kind, 24)}
                </text>
              )}
            </g>
          );
        })}
      </svg>
    </div>
  );
}

function UpliftView({
  requestedSessionId,
  requestNonce,
}: {
  requestedSessionId?: string | null;
  requestNonce?: number;
}) {
  const sessionsQuery = useQuery({
    queryKey: ["uplift-sessions"],
    queryFn: () => api.listUpliftSessions({}),
  });
  const sessions: UpliftSessionItem[] = sessionsQuery.data?.sessions ?? [];
  const [selectedSession, setSelectedSession] = useState<string>("");
  const [stepIndex, setStepIndex] = useState<number | null>(null);

  // A jump from a task's Uplift panel lands on that session.
  useEffect(() => {
    if (requestedSessionId) {
      setSelectedSession(requestedSessionId);
      setStepIndex(null);
    }
  }, [requestedSessionId, requestNonce]);

  // Default to the most recently recorded session once the list lands.
  useEffect(() => {
    if (!selectedSession && sessions.length > 0) {
      const first = sessions[0];
      if (first) setSelectedSession(first.sessionId);
    }
  }, [sessions, selectedSession]);

  const graphQuery = useQuery({
    queryKey: ["uplift-graph", selectedSession],
    queryFn: () => api.getUpliftGraph({ sessionId: selectedSession }),
    enabled: selectedSession !== "",
  });
  const graph: UpliftGraphData | undefined = graphQuery.data;
  const snapshots: UpliftSnapshotItem[] = graph?.snapshots ?? [];
  const currentIndex =
    snapshots.length === 0
      ? -1
      : stepIndex === null
        ? snapshots.length - 1
        : Math.min(stepIndex, snapshots.length - 1);
  const snapshot: UpliftSnapshotItem | null =
    currentIndex >= 0 ? (snapshots[currentIndex] ?? null) : null;
  const sessionSummary = sessions.find((s) => s.sessionId === selectedSession);

  return (
    <section aria-label="Uplift visualiser">
      <p className="text-sm leading-relaxed text-[var(--dim)]">
        Live-as-reported — snapshots are recorded by the coordinator as the loop reports them;
        this is not a direct feed.
      </p>
      <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">
        During an Ultrathink uplift the loop produces a Graph of Thought and a wave tree
        host-side. The coordinator records graph snapshots as they are reported; the sequence
        of snapshots shows the graph growing.
      </p>

      {sessionsQuery.isPending && (
        <p className="mt-4 text-sm text-[var(--dim)]">Loading uplift sessions…</p>
      )}
      {sessionsQuery.error && (
        <p className="mt-4 text-sm" style={{ color: "var(--danger)" }} role="alert">
          Couldn&apos;t load the uplift sessions.
        </p>
      )}
      {sessionsQuery.data && sessions.length === 0 && (
        <p className="mt-4 text-sm text-[var(--dim)]">
          No uplift graph snapshots recorded yet — the first coordinator record will appear here.
        </p>
      )}

      {sessions.length > 0 && (
        <>
          <div className="mt-4 flex flex-wrap items-end gap-2">
            <label className="flex min-w-[220px] flex-1 flex-col gap-1 text-xs text-[var(--dim)]">
              Uplift session
              <select
                aria-label="Uplift session"
                value={selectedSession}
                onChange={(e) => {
                  setSelectedSession(e.target.value);
                  setStepIndex(null);
                }}
                className="rounded-lg border px-2 py-1.5 text-sm"
                style={{
                  background: "var(--surface)",
                  borderColor: "var(--border)",
                  color: "var(--text)",
                  minHeight: "2.5rem",
                }}
              >
                {sessions.map((s) => (
                  <option key={s.sessionId} value={s.sessionId}>
                    {s.sessionId} — {s.phase} · {s.nodeCount} nodes · {s.waveCount} waves ·{" "}
                    {s.snapshotCount} snapshot{s.snapshotCount === 1 ? "" : "s"}
                  </option>
                ))}
              </select>
            </label>
          </div>

          {graphQuery.isPending && selectedSession !== "" && (
            <p className="mt-4 text-sm text-[var(--dim)]">Loading the recorded graph…</p>
          )}
          {graphQuery.error && (
            <p className="mt-4 text-sm" style={{ color: "var(--danger)" }} role="alert">
              Couldn&apos;t load that session&apos;s graph snapshots.
            </p>
          )}
          {graph && !graph.recorded && (
            <p className="mt-4 text-sm text-[var(--dim)]">
              No snapshots recorded for this session yet.
            </p>
          )}

          {snapshot && (
            <div className="mt-4">
              <div
                className="rounded-[var(--radius)] border px-3.5 py-2.5"
                style={{ background: "var(--surface)", borderColor: "var(--border)" }}
              >
                <p className="flex flex-wrap items-center gap-x-2.5 gap-y-1 text-sm">
                  <span className="ath-data font-bold">{snapshot.sessionId}</span>
                  <span
                    className="inline-flex items-center rounded-full px-2.5 py-0.5 text-xs font-semibold"
                    style={{ border: "1px solid var(--border)", color: "var(--dim)" }}
                  >
                    {snapshot.phase}
                  </span>
                  {snapshot.taskId !== null && (
                    <span className="ath-data text-xs text-[var(--dim)]">
                      task #{snapshot.taskId}
                    </span>
                  )}
                </p>
                <p className="mt-1 text-xs text-[var(--dim)]">
                  Recorded{" "}
                  {graph?.ageSeconds != null && currentIndex === snapshots.length - 1
                    ? `${formatAgeSeconds(graph.ageSeconds)} ago · `
                    : ""}
                  {formatTime(snapshot.recordedAt)} · by{" "}
                  <span className="ath-data">{snapshot.recordedBy}</span> ·{" "}
                  {snapshot.nodes.length} node{snapshot.nodes.length === 1 ? "" : "s"},{" "}
                  {snapshot.edges.length} edge{snapshot.edges.length === 1 ? "" : "s"},{" "}
                  {snapshot.waves.length} wave{snapshot.waves.length === 1 ? "" : "s"}
                  {sessionSummary && currentIndex === snapshots.length - 1
                    ? ` · latest of ${sessionSummary.snapshotCount} snapshot${sessionSummary.snapshotCount === 1 ? "" : "s"} for this session`
                    : ""}
                </p>
                {snapshot.sourceNote && (
                  <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">
                    {snapshot.sourceNote}
                  </p>
                )}
                {snapshots.length > 1 && (
                  <div className="mt-2.5 flex flex-wrap items-center gap-2">
                    <button
                      type="button"
                      disabled={currentIndex <= 0}
                      onClick={() => setStepIndex(currentIndex - 1)}
                      className="rounded-full border px-3.5 py-1.5 text-[13px] font-medium disabled:opacity-40"
                      style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
                      aria-label="Previous snapshot"
                    >
                      ← Prev
                    </button>
                    <span className="ath-data text-xs text-[var(--dim)]" aria-live="polite">
                      Snapshot {currentIndex + 1} of {snapshots.length} · recorded{" "}
                      {formatTime(snapshot.recordedAt)}
                    </span>
                    <button
                      type="button"
                      disabled={currentIndex >= snapshots.length - 1}
                      onClick={() => setStepIndex(currentIndex + 1)}
                      className="rounded-full border px-3.5 py-1.5 text-[13px] font-medium disabled:opacity-40"
                      style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
                      aria-label="Next snapshot"
                    >
                      Next →
                    </button>
                    {stepIndex !== null && currentIndex < snapshots.length - 1 && (
                      <button
                        type="button"
                        onClick={() => setStepIndex(null)}
                        className="rounded-full border px-3.5 py-1.5 text-[13px] font-medium"
                        style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
                        aria-label="Jump to latest snapshot"
                      >
                        Latest
                      </button>
                    )}
                  </div>
                )}
              </div>

              <h2 className="mt-5 text-base font-semibold">Graph of Thought</h2>
              <UpliftGraphSvg key={snapshot.id} snapshot={snapshot} />
              {snapshot.nodes.length > 0 && (
                <ul className="mt-2 flex flex-col gap-1" aria-label="Graph nodes">
                  {snapshot.nodes.map((n) => (
                    <li key={n.id} className="flex flex-wrap items-center gap-x-2 gap-y-0.5 text-[13px]">
                      <span
                        className="inline-block h-2.5 w-2.5 shrink-0 rounded-full"
                        style={{ background: upliftStatusColor(n.status) }}
                        aria-hidden="true"
                      />
                      <span className="font-medium">{n.label}</span>
                      <span className="ath-data text-xs text-[var(--dim)]">{n.id}</span>
                      {n.kind && <span className="text-xs text-[var(--dim)]">{n.kind}</span>}
                      <UpliftStatusChip status={n.status} />
                      {!n.status && (
                        <span className="text-xs text-[var(--dim)]">no status recorded</span>
                      )}
                    </li>
                  ))}
                </ul>
              )}

              <h2 className="mt-5 text-base font-semibold">Wave tree</h2>
              {snapshot.waves.length === 0 ? (
                <p className="mt-2 text-sm text-[var(--dim)]">
                  No wave tree in this snapshot.
                </p>
              ) : (
                <ul
                  className="mt-2 flex flex-col gap-1.5 border-l pl-4"
                  style={{ borderColor: "var(--border)" }}
                  aria-label="Wave tree as recorded"
                >
                  {snapshot.waves.map((w, i) => (
                    <li
                      key={`${w.title}-${i}`}
                      className="relative flex flex-wrap items-center gap-x-2 gap-y-0.5 text-sm"
                      style={{ marginLeft: `${Math.min(i, 3) * 10}px` }}
                    >
                      <span
                        className="absolute top-1/2 h-px w-3"
                        style={{ background: "var(--border)", left: "-1rem" }}
                        aria-hidden="true"
                      />
                      <span className="ath-data text-xs text-[var(--dim)]">{i + 1}.</span>
                      <span>{w.title}</span>
                      <UpliftStatusChip status={w.status} />
                    </li>
                  ))}
                </ul>
              )}
            </div>
          )}
        </>
      )}
    </section>
  );
}

// The compact Uplift panel on a task detail: renders only when a snapshot
// was recorded for this task (getUpliftGraph by taskId). The button jumps
// to the Uplift view for that session — view-switching, not navigation.
function UpliftTaskPanel({
  taskId,
  onOpenUplift,
}: {
  taskId: number;
  onOpenUplift?: (sessionId: string) => void;
}) {
  const query = useQuery({
    queryKey: ["uplift-graph-task", taskId],
    queryFn: () => api.getUpliftGraph({ taskId }),
  });
  const data: UpliftGraphData | undefined = query.data;
  if (!data || !data.recorded || !data.snapshot) return null;
  const snap = data.snapshot;
  return (
    <div
      className="mt-3 rounded-[var(--radius)] border px-3.5 py-2.5"
      style={{ background: "var(--surface)", borderColor: "var(--border)" }}
      role="status"
      aria-label="Uplift — recorded graph snapshot for this task"
    >
      <p className="flex flex-wrap items-center gap-x-2.5 gap-y-1 text-sm">
        <span className="font-bold">Uplift</span>
        <span
          className="inline-flex items-center rounded-full px-2.5 py-0.5 text-xs font-semibold"
          style={{ border: "1px solid var(--border)", color: "var(--dim)" }}
        >
          {snap.phase}
        </span>
        <span className="ath-data text-xs text-[var(--dim)]">{snap.sessionId}</span>
      </p>
      <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">
        {snap.nodes.length} node{snap.nodes.length === 1 ? "" : "s"} · {snap.waves.length} wave
        {snap.waves.length === 1 ? "" : "s"} · {data.snapshotCount} snapshot
        {data.snapshotCount === 1 ? "" : "s"} recorded
        {data.ageSeconds !== null ? ` · latest ${formatAgeSeconds(data.ageSeconds)} ago` : ""} ·{" "}
        {formatTime(snap.recordedAt)} · by <span className="ath-data">{snap.recordedBy}</span>
      </p>
      <p className="mt-0.5 text-xs text-[var(--dim)]">
        Live-as-reported — recorded by the coordinator as the loop reports; not a direct feed.
      </p>
      {onOpenUplift && (
        <button
          type="button"
          onClick={() => onOpenUplift(snap.sessionId)}
          className="mt-1.5 text-[13px] font-semibold underline underline-offset-2"
          style={{ color: "var(--accent)", minHeight: "2rem" }}
          aria-label={`Open the Uplift view for session ${snap.sessionId}`}
        >
          View this session&apos;s graph →
        </button>
      )}
    </div>
  );
}

// — Tool connectivity (Wave 28) ————————————————————————————————————————————
// The recorded connectivity of the stack tools. The checks run host-side
// via the connectors and are recorded by the coordinator/bridges; this
// Space only stores and renders them, with their age. effectiveStatus is
// what renders: a check past its TTL reads unknown/stale, never a live
// green. The panel is fleet state shown per task — labelled exactly that.
function ToolStatusChip({ status }: { status: ToolStatusKind }) {
  const style: CSSProperties =
    status === "connected"
      ? { background: "var(--accent)", color: "var(--on-accent)" }
      : status === "degraded"
        ? { background: "var(--warn)", color: "#241a02" }
        : status === "down"
          ? { background: "var(--danger)", color: "#2b0606" }
          : { border: "1px solid var(--border)", color: "var(--dim)" };
  return (
    <span
      className="inline-flex items-center rounded-full px-2.5 py-0.5 text-xs font-semibold"
      style={style}
      role="status"
      aria-label={`Tool status: ${status}`}
    >
      {status}
    </span>
  );
}

function useToolStatus() {
  return useQuery({
    queryKey: ["tool-status"],
    queryFn: () => api.getToolStatus({}),
    refetchInterval: POLL_INTERVAL_MS,
  });
}

function ToolsPanel({
  onNotify,
}: {
  onNotify?: (message: string, kind: ToastKind) => void;
}) {
  const queryClient = useQueryClient();
  const query = useToolStatus();
  const [requestNote, setRequestNote] = useState("");
  const requestRefresh = useMutation({
    mutationFn: async () => await api.requestToolRefresh({}),
    onSuccess: (r) => {
      setRequestNote(
        `Refresh requested at ${formatTime(r.requestedAt)} — a bridge will re-check shortly. The flag is a request, not a result: statuses change only when a bridge records a fresh check.`,
      );
      onNotify?.("Tool check refresh requested — a bridge will re-check shortly.", "info");
    },
    onError: (e) =>
      setRequestNote(e instanceof Error ? e.message : "The refresh request failed."),
    onSettled: () => {
      void queryClient.invalidateQueries({ queryKey: ["tool-status"] });
    },
  });
  const data: ToolStatusData | undefined = query.data;
  const pending = data?.pendingRefresh.requested ?? false;
  return (
    <div
      className="mt-3 rounded-[var(--radius)] border px-3.5 py-2.5"
      style={{ background: "var(--surface)", borderColor: "var(--border)" }}
      role="status"
      aria-label="Stack tools — fleet state, shown per task"
    >
      <p className="text-sm font-bold">Stack tools — fleet state, shown per task</p>
      <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">
        Connectivity checks run host-side via the connectors and are recorded here by the
        coordinator/bridges — this Space cannot run them itself. A check older than{" "}
        {data ? `${Math.round(data.ttlSeconds / 60)} minutes` : "15 minutes"} reads as
        unknown (stale), never as a live green.
      </p>
      {query.isPending && (
        <p className="mt-2 text-[13px] text-[var(--dim)]">Loading tool status…</p>
      )}
      {query.error && (
        <p className="mt-2 text-[13px]" style={{ color: "var(--danger)" }} role="alert">
          Couldn&apos;t load the tool status.
        </p>
      )}
      {data && (
        <ul className="mt-2 flex flex-col gap-1.5">
          {data.tools.map((tool) => (
            <li key={tool.toolKey} className="flex flex-wrap items-baseline gap-x-2.5 gap-y-0.5 text-[13px]">
              <span className="font-semibold">{tool.displayName}</span>
              <ToolStatusChip status={tool.effectiveStatus} />
              {tool.effectiveStatus !== tool.status && (
                <span className="text-xs text-[var(--dim)]">(recorded: {tool.status})</span>
              )}
              <span className="text-[var(--dim)]">{tool.detail}</span>
              <span className="ath-data text-xs text-[var(--dim)]">
                {tool.checkedAt
                  ? `checked ${tool.ageSeconds !== null ? `${formatAgeSeconds(tool.ageSeconds)} ago` : ""} · ${formatTime(tool.checkedAt)}`
                  : "never checked"}
                {tool.sourceCheck ? ` · check: ${tool.sourceCheck}` : ""}
                {tool.checkedBy ? ` · by ${tool.checkedBy}` : ""}
              </span>
            </li>
          ))}
        </ul>
      )}
      <div className="mt-3">
        <h3 className="text-[13px] font-semibold">Refresh checks</h3>
        {pending && data?.pendingRefresh.requestedAt && (
          <p className="mt-1 text-[13px] leading-relaxed" role="status">
            Refresh requested {formatTime(data.pendingRefresh.requestedAt)}
            {data.pendingRefresh.requestedBy ? ` by ${data.pendingRefresh.requestedBy}` : ""} — a
            bridge will re-check shortly.
          </p>
        )}
        <button
          type="button"
          disabled={requestRefresh.isPending || pending}
          onClick={() => requestRefresh.mutate()}
          className="mt-1.5 rounded-full border px-3 py-1 text-[13px] font-medium disabled:opacity-50"
          style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
          aria-label="Request a refresh of the stack tool connectivity checks"
        >
          {requestRefresh.isPending
            ? "Requesting…"
            : pending
              ? "Refresh already requested"
              : "Request refresh checks"}
        </button>
        {requestNote && (
          <p className="mt-1.5 text-[13px] text-[var(--dim)]" role="status">
            {requestNote}
          </p>
        )}
      </div>
    </div>
  );
}

// Compact fleet-level strip of the same tool state, for Bus & Health.
function ToolStatusStrip() {
  const query = useToolStatus();
  const data: ToolStatusData | undefined = query.data;
  return (
    <div>
      <h3 className="text-[13px] font-semibold">
        Stack tools{" "}
        <span className="font-normal text-[var(--dim)]">
          — fleet connectivity, recorded host-side via the connectors
        </span>
      </h3>
      {query.isPending && (
        <p className="mt-1.5 text-[13px] text-[var(--dim)]">Loading tool status…</p>
      )}
      {query.error && (
        <p className="mt-1.5 text-[13px]" style={{ color: "var(--danger)" }} role="alert">
          Couldn&apos;t load the tool status.
        </p>
      )}
      {data && (
        <>
          <ul className="mt-2 flex flex-wrap gap-1.5">
            {data.tools.map((tool) => (
              <li
                key={tool.toolKey}
                className="flex items-center gap-1.5 rounded-full px-2.5 py-1 text-xs"
                style={{ border: "1px solid var(--border)" }}
                title={`${tool.displayName}: ${tool.detail}${tool.checkedAt ? ` — checked ${formatTime(tool.checkedAt)}` : ""}`}
              >
                <span className="font-medium">{tool.displayName}</span>
                <ToolStatusChip status={tool.effectiveStatus} />
                <span className="ath-data text-[var(--dim)]">
                  {tool.checkedAt && tool.ageSeconds !== null
                    ? `${formatAgeSeconds(tool.ageSeconds)} ago`
                    : "never checked"}
                </span>
              </li>
            ))}
          </ul>
          {data.pendingRefresh.requested && (
            <p className="mt-2 text-xs text-[var(--dim)]" role="status">
              Refresh requested
              {data.pendingRefresh.requestedAt
                ? ` ${formatTime(data.pendingRefresh.requestedAt)}`
                : ""}{" "}
              — a bridge will re-check shortly.
            </p>
          )}
        </>
      )}
    </div>
  );
}

// — Swarm connection (Wave 30) ————————————————————————————————————————————
// Coordinator-recorded snapshots of the live swarm state, read host-side
// via the custom.swarm connector and stored by recordSwarmSnapshot. The
// Space renders the latest snapshot per correlation exactly as recorded
// — verdicts included — and never fabricates one: no snapshots means an
// honest empty state. A snapshot older than 30 minutes reads as stale.
const SWARM_STALE_SECONDS = 1800;

function useSwarmStatus() {
  return useQuery({
    queryKey: ["swarm-status"],
    queryFn: () => api.getSwarmStatus({}),
    refetchInterval: POLL_INTERVAL_MS,
  });
}

function SwarmStateChip({ state }: { state: string }) {
  const s = state.toLowerCase();
  const style: CSSProperties =
    s === "running" || s === "active"
      ? { background: "var(--accent)", color: "var(--on-accent)" }
      : s.includes("stall") || s.includes("fail")
        ? { background: "var(--danger)", color: "#2b0606" }
        : { border: "1px solid var(--border)", color: "var(--dim)" };
  return (
    <span
      className="inline-flex items-center rounded-full px-2.5 py-0.5 text-xs font-semibold"
      style={style}
      role="status"
      aria-label={`Swarm state: ${state}`}
    >
      {state}
    </span>
  );
}

function SwarmSnapshotDetails({ item }: { item: SwarmCorrelationItem }) {
  const snap: SwarmSnapshotItem = item.latest;
  const stale = item.ageSeconds > SWARM_STALE_SECONDS;
  const counts: [string, number][] = [
    ["running", snap.counts.running],
    ["queued", snap.counts.queued],
    ["waiting", snap.counts.waiting],
    ["completed", snap.counts.completed],
    ["failed", snap.counts.failed],
    ["cancelled", snap.counts.cancelled],
    ["timed out", snap.counts.timedOut],
    ["stalled", snap.counts.stalled],
  ];
  return (
    <div>
      <p className="flex flex-wrap items-center gap-2 text-[13px]">
        <span className="ath-data font-semibold">{snap.correlationId}</span>
        <SwarmStateChip state={snap.swarmState} />
        <span className="ath-data text-xs text-[var(--dim)]">seq {snap.seq}</span>
        <span className="ath-data text-xs text-[var(--dim)]">
          {item.snapshotCount} snapshot{item.snapshotCount === 1 ? "" : "s"} recorded
        </span>
      </p>
      <p className="mt-1 text-xs text-[var(--dim)]">
        Recorded {formatAgeSeconds(item.ageSeconds)} ago · {formatTime(snap.recordedAt)} · by{" "}
        <span className="ath-data">{snap.recordedBy}</span>
        {stale && (
          <span className="ml-2 font-semibold" style={{ color: "var(--warn)" }} role="status">
            Stale — this snapshot is over 30 minutes old; the live swarm may have moved on.
          </span>
        )}
      </p>
      {snap.sourceNote && (
        <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">{snap.sourceNote}</p>
      )}
      <ul className="mt-2 flex flex-wrap gap-1.5" aria-label="Swarm pool counts">
        {counts.map(([label, value]) => (
          <li
            key={label}
            className="rounded-full px-2.5 py-0.5 text-xs"
            style={{
              border: "1px solid var(--border)",
              color:
                label === "stalled" && value > 0
                  ? "var(--danger)"
                  : label === "failed" && value > 0
                    ? "var(--danger)"
                    : undefined,
            }}
          >
            {label} <span className="ath-data font-semibold">{value}</span>
          </li>
        ))}
      </ul>
      <h4 className="mt-3 text-[13px] font-semibold">Lanes</h4>
      {snap.lanes.length === 0 ? (
        <p className="mt-1 text-[13px] text-[var(--dim)]">No lanes in this snapshot.</p>
      ) : (
        <ul className="mt-1.5 flex flex-col gap-1">
          {snap.lanes.map((lane) => (
            <li
              key={`${lane.runId}-${lane.taskId}`}
              className="ath-data text-xs leading-relaxed"
              style={lane.stalled ? { color: "var(--danger)" } : undefined}
            >
              <span className="font-semibold">{lane.runId}</span>{" "}
              <span className="text-[var(--dim)]">
                task {lane.taskId} · agent {lane.agent} · {lane.state}
              </span>
              {lane.stalled && <span className="font-semibold"> · stalled</span>}
            </li>
          ))}
        </ul>
      )}
      <h4 className="mt-3 text-[13px] font-semibold">Tasks &amp; proof verdicts</h4>
      {snap.tasks.length === 0 ? (
        <p className="mt-1 text-[13px] text-[var(--dim)]">No tasks in this snapshot.</p>
      ) : (
        <ul className="mt-1.5 flex flex-col gap-2">
          {snap.tasks.map((t) => {
            const verdictEntries = Object.entries(t.verdicts);
            return (
              <li key={t.taskId} className="text-[13px] leading-relaxed">
                <span className="ath-data font-semibold">{t.taskId}</span>{" "}
                <span className="text-[var(--dim)]">
                  agent {t.agent} · {t.state}
                </span>
                {verdictEntries.length === 0 ? (
                  <span className="block text-xs text-[var(--dim)]">
                    no verdicts recorded in this snapshot
                  </span>
                ) : (
                  <span className="ath-data block text-xs">
                    {verdictEntries.map(([gate, verdict]) => `${gate}: ${verdict}`).join(" · ")}
                  </span>
                )}
                {t.missingGates.length > 0 && (
                  <span className="block text-xs" style={{ color: "var(--warn)" }}>
                    missing gates: {t.missingGates.join(", ")}
                  </span>
                )}
              </li>
            );
          })}
        </ul>
      )}
    </div>
  );
}

// The Swarm section on Bus & Health: every correlation's latest snapshot.
function SwarmSection() {
  const query = useSwarmStatus();
  const data: SwarmStatusData | undefined = query.data;
  return (
    <div>
      <h3 className="text-[13px] font-semibold">
        Swarm{" "}
        <span className="font-normal text-[var(--dim)]">
          — live state read host-side via the swarm connector, recorded here as snapshots
        </span>
      </h3>
      <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">
        The connector exposes reads only and this Space cannot call it, so a coordinator records
        snapshots and the latest per correlation is shown exactly as recorded. A snapshot older
        than 30 minutes is flagged stale.
      </p>
      {query.isPending && (
        <p className="mt-2 text-[13px] text-[var(--dim)]">Loading swarm status…</p>
      )}
      {query.error && (
        <p className="mt-2 text-[13px]" style={{ color: "var(--danger)" }} role="alert">
          Couldn&apos;t load the swarm status.
        </p>
      )}
      {data && data.correlations.length === 0 && (
        <p className="mt-2 text-[13px] text-[var(--dim)]">
          No swarm snapshots recorded yet — the first coordinator record will appear here.
        </p>
      )}
      {data && data.correlations.length > 0 && (
        <ul className="mt-3 flex flex-col gap-3">
          {data.correlations.map((item) => (
            <li
              key={item.correlationId}
              className="rounded-[var(--radius)] border p-3"
              style={{ background: "var(--surface-2)", borderColor: "var(--border)" }}
            >
              <SwarmSnapshotDetails item={item} />
            </li>
          ))}
        </ul>
      )}
    </div>
  );
}

// The Swarm panel in a task's detail: renders for tasks with a stored
// swarm link (swarm_links), showing each linked correlation's latest
// snapshot, plus the link/unlink controls that manage those links.
function SwarmTaskPanel({
  taskId,
  onNotify,
}: {
  taskId: number;
  onNotify?: (message: string, kind: ToastKind) => void;
}) {
  const queryClient = useQueryClient();
  const linksQuery = useQuery({
    queryKey: ["swarm-links", taskId],
    queryFn: () => api.listSwarmLinks({ taskId }),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const statusQuery = useSwarmStatus();
  const [correlationInput, setCorrelationInput] = useState("");
  const [formError, setFormError] = useState("");

  const invalidateSwarm = () => {
    void queryClient.invalidateQueries({ queryKey: ["swarm-links"] });
    void queryClient.invalidateQueries({ queryKey: ["swarm-status"] });
  };

  const link = useMutation({
    mutationFn: async () =>
      await api.linkTaskSwarm({ taskId, correlationId: correlationInput.trim() }),
    onSuccess: (r) => {
      setCorrelationInput("");
      setFormError("");
      onNotify?.(`Task linked to swarm correlation ${r.link.correlationId}.`, "success");
    },
    onError: (e) =>
      setFormError(e instanceof Error ? e.message : "Couldn't store that link."),
    onSettled: invalidateSwarm,
  });

  const unlink = useMutation({
    mutationFn: async (correlationId: string) =>
      await api.unlinkTaskSwarm({ taskId, correlationId }),
    onSuccess: (_r, correlationId) =>
      onNotify?.(`Swarm link to ${correlationId} removed.`, "info"),
    onError: (e) =>
      setFormError(e instanceof Error ? e.message : "Couldn't remove that link."),
    onSettled: invalidateSwarm,
  });

  const links: SwarmLinkItem[] = linksQuery.data?.links ?? [];
  const byCorrelation = new Map(
    (statusQuery.data?.correlations ?? []).map((c) => [c.correlationId, c]),
  );

  return (
    <div
      className="mt-3 rounded-[var(--radius)] border px-3.5 py-2.5"
      style={{ background: "var(--surface)", borderColor: "var(--border)" }}
      role="status"
      aria-label="Swarm — recorded swarm snapshots linked to this task"
    >
      <p className="text-sm font-bold">Swarm</p>
      {linksQuery.isPending && (
        <p className="mt-1 text-[13px] text-[var(--dim)]">Loading swarm links…</p>
      )}
      {linksQuery.error && (
        <p className="mt-1 text-[13px]" style={{ color: "var(--danger)" }} role="alert">
          Couldn&apos;t load this task&apos;s swarm links.
        </p>
      )}
      {linksQuery.data && links.length === 0 && (
        <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">
          This task isn&apos;t linked to a swarm correlation yet. Link one below and its latest
          recorded snapshot will show here.
        </p>
      )}
      {links.length > 0 && (
        <ul className="mt-2 flex flex-col gap-3">
          {links.map((l) => {
            const item = byCorrelation.get(l.correlationId);
            return (
              <li key={l.id}>
                {item ? (
                  <SwarmSnapshotDetails item={item} />
                ) : (
                  <p className="text-[13px] leading-relaxed">
                    <span className="ath-data font-semibold">{l.correlationId}</span>{" "}
                    <span className="text-[var(--dim)]">
                      — linked, but no snapshot has been recorded for this correlation yet.
                    </span>
                  </p>
                )}
                <button
                  type="button"
                  disabled={unlink.isPending}
                  onClick={() => unlink.mutate(l.correlationId)}
                  className="mt-1.5 rounded-full border px-3 py-1 text-[13px] font-medium text-[var(--dim)] disabled:opacity-50"
                  style={{ borderColor: "var(--border)", minHeight: "2rem" }}
                  aria-label={`Unlink swarm correlation ${l.correlationId} from this task`}
                >
                  Unlink {l.correlationId}
                </button>
              </li>
            );
          })}
        </ul>
      )}
      <form
        className="mt-3 flex flex-wrap items-end gap-2"
        aria-label="Link this task to a swarm correlation"
        onSubmit={(e) => {
          e.preventDefault();
          if (!correlationInput.trim()) {
            setFormError("Enter the swarm correlation id first.");
            return;
          }
          link.mutate();
        }}
      >
        <label className="flex min-w-[220px] flex-1 flex-col gap-1 text-xs text-[var(--dim)]">
          Swarm correlation id
          <input
            {...FIELDS.linkTaskSwarm.correlationId}
            value={correlationInput}
            onChange={(e) => setCorrelationInput(e.target.value)}
            className="rounded-lg border px-2 py-1.5 text-sm"
            style={{
              background: "var(--surface-2)",
              borderColor: "var(--border)",
              color: "var(--text)",
            }}
            placeholder="e.g. muse-swarm-utility-20261216"
          />
        </label>
        <button
          type="submit"
          disabled={link.isPending}
          className="rounded-full px-3.5 py-1.5 text-[13px] font-semibold disabled:opacity-50"
          style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }}
        >
          {link.isPending ? "Linking…" : "Link correlation"}
        </button>
      </form>
      {formError && (
        <p className="mt-1.5 text-[13px]" style={{ color: "var(--danger)" }} role="alert">
          {formError}
        </p>
      )}
    </div>
  );
}

// — CI/CD snapshots (Wave 33) ————————————————————————————————————————————
// GitHub Actions state for a programme's PRs, read host-side by the
// coordinator via the gh API (bounded reads at record time) and stored by
// recordCiSnapshot. The Space renders the latest recorded snapshot per
// repo+PR exactly as recorded — driver verdict included only where one
// was recorded — and never fabricates one: no snapshots means no task
// panel and an honest empty state on Bus & Health. A snapshot older than
// 60 minutes reads as stale.
const CI_STALE_SECONDS = 3600;
const CI_SOURCE_LINE =
  "Recorded from bounded gh API reads by the coordinator — not a live feed.";

function CiRunChip({ snapshot }: { snapshot: CiSnapshotItem }) {
  const label = snapshot.conclusion ?? snapshot.status;
  const style: CSSProperties =
    snapshot.status === "completed" && snapshot.conclusion === "success"
      ? { background: "var(--accent)", color: "var(--on-accent)" }
      : snapshot.status === "completed" && snapshot.conclusion === "failure"
        ? { background: "var(--danger)", color: "#2b0606" }
        : snapshot.status === "in_progress"
          ? { background: "var(--warn)", color: "#241a02" }
          : { border: "1px solid var(--border)", color: "var(--dim)" };
  return (
    <span
      className="inline-flex items-center rounded-full px-2.5 py-0.5 text-xs font-semibold"
      style={style}
      role="status"
      aria-label={`CI run status: ${snapshot.status}${snapshot.conclusion ? `, conclusion ${snapshot.conclusion}` : ""}`}
    >
      {label}
    </span>
  );
}

function CiSnapshotDetails({ group }: { group: CiGroupItem }) {
  const snap: CiSnapshotItem = group.latest;
  const stale = group.ageSeconds > CI_STALE_SECONDS;
  const cs = snap.checksSummary;
  return (
    <div>
      <p className="flex flex-wrap items-center gap-2 text-[13px]">
        <span className="ath-data font-semibold">
          {snap.repo}
          {snap.prNumber !== null ? ` #${snap.prNumber}` : " · branch run"}
        </span>
        <CiRunChip snapshot={snap} />
        <span className="ath-data text-xs text-[var(--dim)]">
          {group.snapshotCount} snapshot{group.snapshotCount === 1 ? "" : "s"} recorded
        </span>
      </p>
      <p className="mt-1 text-[13px] leading-relaxed">
        Workflow <span className="font-semibold">{snap.workflowName}</span>{" "}
        <span className="ath-data text-xs text-[var(--dim)]">run {snap.runId}</span>
        {snap.headSha && (
          <>
            {" "}· head <span className="ath-data text-xs">{snap.headSha.slice(0, 12)}</span>
          </>
        )}
      </p>
      <p className="mt-1 text-[13px] leading-relaxed">
        Checks: <span className="ath-data font-semibold">{cs.passed} passed</span>
        {" · "}
        <span
          className="ath-data font-semibold"
          style={cs.failed > 0 ? { color: "var(--danger)" } : undefined}
        >
          {cs.failed} failed
        </span>
        {" · "}
        <span className="ath-data">{cs.pending} pending</span>
        <span className="text-[var(--dim)]"> of {cs.total} total</span>
      </p>
      {snap.jobs.length > 0 && (
        <ul className="mt-1.5 flex flex-col gap-0.5" aria-label="CI jobs in the latest snapshot">
          {snap.jobs.map((job) => (
            <li key={job.name} className="ath-data text-xs leading-relaxed">
              <span className="font-semibold">{job.name}</span>{" "}
              <span className="text-[var(--dim)]">
                {job.status}
                {job.conclusion ? ` · ${job.conclusion}` : ""}
              </span>
            </li>
          ))}
        </ul>
      )}
      {snap.driverVerdict !== null && (
        <p className="mt-2 flex flex-wrap items-center gap-2 text-[13px]">
          <span
            className="inline-flex items-center rounded-full px-2.5 py-0.5 text-xs font-semibold"
            style={{ border: "1px solid var(--border)" }}
            role="status"
            aria-label={`Review driver verdict: ${snap.driverVerdict}`}
          >
            Driver {snap.driverVerdict}
          </span>
          {snap.driverNote && <span className="text-[var(--dim)]">{snap.driverNote}</span>}
        </p>
      )}
      <p className="mt-1 text-xs text-[var(--dim)]">
        Recorded {formatAgeSeconds(group.ageSeconds)} ago · {formatTime(snap.recordedAt)} · by{" "}
        <span className="ath-data">{snap.recordedBy}</span>
        {stale && (
          <span className="ml-2 font-semibold" style={{ color: "var(--warn)" }} role="status">
            Stale — this snapshot is over 60 minutes old; CI may have moved on.
          </span>
        )}
      </p>
      {snap.sourceNote && (
        <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">{snap.sourceNote}</p>
      )}
    </div>
  );
}

// The CI section on Bus & Health: every repo+PR's latest recorded state,
// failures first (the server orders them that way).
function CiSection() {
  const query = useQuery({
    queryKey: ["ci-status"],
    queryFn: () => api.getCiStatus({}),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const data: CiStatusData | undefined = query.data;
  return (
    <div>
      <h3 className="text-[13px] font-semibold">
        CI / CD{" "}
        <span className="font-normal text-[var(--dim)]">
          — GitHub Actions state per repo and PR, latest recorded snapshot, failures first
        </span>
      </h3>
      <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">{CI_SOURCE_LINE}</p>
      {query.isPending && <p className="mt-2 text-[13px] text-[var(--dim)]">Loading CI status…</p>}
      {query.error && (
        <p className="mt-2 text-[13px]" style={{ color: "var(--danger)" }} role="alert">
          Couldn&apos;t load the CI status.
        </p>
      )}
      {data && data.groups.length === 0 && (
        <p className="mt-2 text-[13px] text-[var(--dim)]">
          No CI snapshots recorded yet — the first coordinator record will appear here.
        </p>
      )}
      {data && data.groups.length > 0 && (
        <ul className="mt-3 flex flex-col gap-3">
          {data.groups.map((group) => (
            <li
              key={`${group.repo}-${group.prNumber ?? "branch"}`}
              className="rounded-[var(--radius)] border p-3"
              style={{ background: "var(--surface-2)", borderColor: "var(--border)" }}
            >
              <CiSnapshotDetails group={group} />
            </li>
          ))}
        </ul>
      )}
    </div>
  );
}

// The CI panel in a task's detail: renders only for tasks that have CI
// snapshots recorded against them (getCiStatus filtered by taskId).
function CiTaskPanel({ taskId }: { taskId: number }) {
  const query = useQuery({
    queryKey: ["ci-status-task", taskId],
    queryFn: () => api.getCiStatus({ taskId }),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const data: CiStatusData | undefined = query.data;
  if (!data || data.groups.length === 0) return null;
  return (
    <div
      className="mt-3 rounded-[var(--radius)] border px-3.5 py-2.5"
      style={{ background: "var(--surface)", borderColor: "var(--border)" }}
      role="status"
      aria-label="CI — recorded GitHub Actions snapshots for this task"
    >
      <p className="text-sm font-bold">CI</p>
      <p className="mt-0.5 text-xs text-[var(--dim)]">{CI_SOURCE_LINE}</p>
      <ul className="mt-2 flex flex-col gap-3">
        {data.groups.map((group) => (
          <li key={`${group.repo}-${group.prNumber ?? "branch"}`}>
            <CiSnapshotDetails group={group} />
          </li>
        ))}
      </ul>
    </div>
  );
}

// — Substrate connection (Wave 31) ————————————————————————————————————————
// The coordinator works against Substrate host-side via the custom.substrate
// connector. The connector exposes no steering surface and no event push,
// so the Space stores links + recorded access events + recorded Session
// Lane snapshots, exactly as recorded — nothing is fabricated, and an
// unlinked task shows no panel data.
const LANE_STALE_SECONDS = 1800;

function SubstrateEventKindChip({ kind }: { kind: string }) {
  return (
    <span
      className="inline-flex items-center rounded-full px-2.5 py-0.5 text-xs font-semibold"
      style={{ border: "1px solid var(--border)", color: "var(--dim)" }}
    >
      {kind}
    </span>
  );
}

// The Substrate panel in a task's detail: for a LINKED task it shows the
// link ref and the task's recorded access events; the link/unlink controls
// manage the task's single substrate_links row.
function SubstrateTaskPanel({
  taskId,
  onNotify,
}: {
  taskId: number;
  onNotify?: (message: string, kind: ToastKind) => void;
}) {
  const queryClient = useQueryClient();
  const linksQuery = useQuery({
    queryKey: ["substrate-links", taskId],
    queryFn: () => api.listSubstrateLinks({ taskId }),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const link: SubstrateLinkItem | undefined = linksQuery.data?.links[0];
  const eventsQuery = useQuery({
    queryKey: ["substrate-events", taskId],
    queryFn: () => api.getSubstrateEvents({ taskId }),
    refetchInterval: POLL_INTERVAL_MS,
    enabled: !!link,
  });
  const [refInput, setRefInput] = useState("");
  const [noteInput, setNoteInput] = useState("");
  const [createdByInput, setCreatedByInput] = useState("");
  const [formError, setFormError] = useState("");

  const invalidateSubstrate = () => {
    void queryClient.invalidateQueries({ queryKey: ["substrate-links"] });
    void queryClient.invalidateQueries({ queryKey: ["substrate-events"] });
  };

  const linkMutation = useMutation({
    mutationFn: async () =>
      await api.linkTaskSubstrate({
        taskId,
        substrateRef: refInput.trim(),
        note: noteInput.trim(),
        createdBy: createdByInput.trim(),
      }),
    onSuccess: (r) => {
      setRefInput("");
      setNoteInput("");
      setCreatedByInput("");
      setFormError("");
      onNotify?.(`Task linked to Substrate: ${r.link.substrateRef}.`, "success");
    },
    onError: (e) =>
      setFormError(e instanceof Error ? e.message : "Couldn't store that link."),
    onSettled: invalidateSubstrate,
  });

  const unlinkMutation = useMutation({
    mutationFn: async () => await api.unlinkTaskSubstrate({ taskId }),
    onSuccess: () => onNotify?.("Substrate link removed.", "info"),
    onError: (e) =>
      setFormError(e instanceof Error ? e.message : "Couldn't remove that link."),
    onSettled: invalidateSubstrate,
  });

  const events: SubstrateEventItem[] = eventsQuery.data?.events ?? [];

  return (
    <div
      className="mt-3 rounded-[var(--radius)] border px-3.5 py-2.5"
      style={{ background: "var(--surface)", borderColor: "var(--border)" }}
      role="status"
      aria-label="Substrate — recorded access events linked to this task"
    >
      <p className="text-sm font-bold">Substrate</p>
      {linksQuery.isPending && (
        <p className="mt-1 text-[13px] text-[var(--dim)]">Loading substrate link…</p>
      )}
      {linksQuery.error && (
        <p className="mt-1 text-[13px]" style={{ color: "var(--danger)" }} role="alert">
          Couldn&apos;t load this task&apos;s substrate link.
        </p>
      )}
      {linksQuery.data && !link && (
        <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">
          This task isn&apos;t linked to Substrate yet. Link it below and its recorded access
          events will show here.
        </p>
      )}
      {link && (
        <div className="mt-1.5">
          <p className="text-[13px] leading-relaxed">
            <span className="ath-data font-semibold">{link.substrateRef}</span>
            <span className="text-[var(--dim)]">
              {" "}
              · linked {formatTime(link.createdAt)}
              {link.createdBy && (
                <>
                  {" "}
                  by <span className="ath-data">{link.createdBy}</span>
                </>
              )}
            </span>
          </p>
          {link.note && (
            <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">{link.note}</p>
          )}
          <p className="mt-2 text-[13px] leading-relaxed text-[var(--dim)]">
            Access events are recorded by the coordinator/bridges from real Substrate calls —
            the connector exposes no push feed.
          </p>
          {eventsQuery.isPending && (
            <p className="mt-2 text-[13px] text-[var(--dim)]">Loading access events…</p>
          )}
          {eventsQuery.error && (
            <p className="mt-2 text-[13px]" style={{ color: "var(--danger)" }} role="alert">
              Couldn&apos;t load this task&apos;s substrate events.
            </p>
          )}
          {eventsQuery.data && events.length === 0 && (
            <p className="mt-2 text-[13px] text-[var(--dim)]">
              No access events recorded for this task yet.
            </p>
          )}
          {events.length > 0 && (
            <>
              <p className="ath-data mt-2 text-xs text-[var(--dim)]">
                {eventsQuery.data?.totalForTask} event
                {eventsQuery.data?.totalForTask === 1 ? "" : "s"} recorded for this task ·{" "}
                {eventsQuery.data?.fleetCount} across the fleet
              </p>
              <ul className="mt-2 flex flex-col gap-2.5">
                {events.map((ev) => (
                  <li key={ev.id} className="text-[13px] leading-relaxed">
                    <span className="flex flex-wrap items-center gap-2">
                      <SubstrateEventKindChip kind={ev.kind} />
                      <span className="ath-data font-semibold">{ev.sourceTool}</span>
                      <span className="ath-data text-xs text-[var(--dim)]">
                        {formatAgeSeconds(ev.ageSeconds)} ago · {formatTime(ev.recordedAt)} · by{" "}
                        {ev.recordedBy}
                      </span>
                    </span>
                    <span className="mt-0.5 block">{ev.summary}</span>
                  </li>
                ))}
              </ul>
            </>
          )}
          <button
            type="button"
            disabled={unlinkMutation.isPending}
            onClick={() => unlinkMutation.mutate()}
            className="mt-2.5 rounded-full border px-3 py-1 text-[13px] font-medium text-[var(--dim)] disabled:opacity-50"
            style={{ borderColor: "var(--border)", minHeight: "2rem" }}
            aria-label={`Unlink Substrate ref ${link.substrateRef} from this task`}
          >
            Unlink {link.substrateRef}
          </button>
        </div>
      )}
      <form
        className="mt-3 flex flex-wrap items-end gap-2"
        aria-label="Link this task to Substrate"
        onSubmit={(e) => {
          e.preventDefault();
          if (!refInput.trim()) {
            setFormError("Enter the Substrate ref first.");
            return;
          }
          linkMutation.mutate();
        }}
      >
        <label className="flex min-w-[220px] flex-1 flex-col gap-1 text-xs text-[var(--dim)]">
          Substrate ref (repo key, session lane or bank)
          <input
            {...FIELDS.linkTaskSubstrate.substrateRef}
            value={refInput}
            onChange={(e) => setRefInput(e.target.value)}
            className="rounded-lg border px-2 py-1.5 text-sm"
            style={{
              background: "var(--surface-2)",
              borderColor: "var(--border)",
              color: "var(--text)",
            }}
            placeholder="e.g. agent-substrate / sub-claude-code"
          />
        </label>
        <label className="flex min-w-[160px] flex-1 flex-col gap-1 text-xs text-[var(--dim)]">
          Note (optional)
          <input
            {...FIELDS.linkTaskSubstrate.note}
            value={noteInput}
            onChange={(e) => setNoteInput(e.target.value)}
            className="rounded-lg border px-2 py-1.5 text-sm"
            style={{
              background: "var(--surface-2)",
              borderColor: "var(--border)",
              color: "var(--text)",
            }}
          />
        </label>
        <label className="flex min-w-[140px] flex-col gap-1 text-xs text-[var(--dim)]">
          Linked by (optional)
          <input
            {...FIELDS.linkTaskSubstrate.createdBy}
            value={createdByInput}
            onChange={(e) => setCreatedByInput(e.target.value)}
            className="rounded-lg border px-2 py-1.5 text-sm"
            style={{
              background: "var(--surface-2)",
              borderColor: "var(--border)",
              color: "var(--text)",
            }}
          />
        </label>
        <button
          type="submit"
          disabled={linkMutation.isPending}
          className="rounded-full px-3.5 py-1.5 text-[13px] font-semibold disabled:opacity-50"
          style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }}
        >
          {linkMutation.isPending ? "Linking…" : link ? "Update link" : "Link Substrate"}
        </button>
      </form>
      {formError && (
        <p className="mt-1.5 text-[13px]" style={{ color: "var(--danger)" }} role="alert">
          {formError}
        </p>
      )}
    </div>
  );
}

// The Live Session Steering section on Bus & Health: the latest recorded
// Session Lane snapshot per queue. custom.substrate exposes NO steering
// surface, so this is explicitly the closest evidenced proxy — there are
// deliberately no steering controls here, because none could act.
function LiveSessionSteeringSection() {
  const query = useQuery({
    queryKey: ["lane-status"],
    queryFn: () => api.getLaneStatus({}),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const data: LaneStatusData | undefined = query.data;
  return (
    <div>
      <h3 className="text-[13px] font-semibold">
        Live Session Steering{" "}
        <span className="font-normal text-[var(--dim)]">— closest evidenced proxy</span>
      </h3>
      <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">
        custom.substrate exposes no steering surface; what is shown is the Session Lane queue
        state recorded from the bridge&apos;s own reads. No steering action can be taken from
        here.
      </p>
      {query.isPending && (
        <p className="mt-2 text-[13px] text-[var(--dim)]">Loading lane status…</p>
      )}
      {query.error && (
        <p className="mt-2 text-[13px]" style={{ color: "var(--danger)" }} role="alert">
          Couldn&apos;t load the lane status.
        </p>
      )}
      {data && data.queues.length === 0 && (
        <p className="mt-2 text-[13px] text-[var(--dim)]">
          No lane snapshots recorded yet — the first bridge record will appear here.
        </p>
      )}
      {data && data.queues.length > 0 && (
        <ul className="mt-3 flex flex-col gap-3">
          {data.queues.map((q: LaneQueueItem) => {
            const snap = q.latest;
            const stale = q.ageSeconds > LANE_STALE_SECONDS;
            const counts: [string, number][] = [
              ["open", snap.counts.open],
              ["claimed", snap.counts.claimed],
              ["done", snap.counts.done],
              ["failed", snap.counts.failed],
              ["total", snap.counts.total],
            ];
            return (
              <li
                key={q.queueKey}
                className="rounded-[var(--radius)] border p-3"
                style={{ background: "var(--surface-2)", borderColor: "var(--border)" }}
              >
                <p className="flex flex-wrap items-center gap-2 text-[13px]">
                  <span className="ath-data font-semibold">{q.queueKey}</span>
                  <span className="ath-data text-xs text-[var(--dim)]">
                    {q.snapshotCount} snapshot{q.snapshotCount === 1 ? "" : "s"} recorded
                  </span>
                </p>
                <p className="mt-1 text-xs text-[var(--dim)]">
                  Recorded {formatAgeSeconds(q.ageSeconds)} ago · {formatTime(snap.recordedAt)} ·
                  by <span className="ath-data">{snap.recordedBy}</span>
                  {stale && (
                    <span
                      className="ml-2 font-semibold"
                      style={{ color: "var(--warn)" }}
                      role="status"
                    >
                      Stale — this snapshot is over 30 minutes old; the live lane may have moved
                      on.
                    </span>
                  )}
                </p>
                {snap.sourceNote && (
                  <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">
                    {snap.sourceNote}
                  </p>
                )}
                <ul className="mt-2 flex flex-wrap gap-1.5" aria-label="Session Lane queue counts">
                  {counts.map(([label, value]) => (
                    <li
                      key={label}
                      className="rounded-full px-2.5 py-0.5 text-xs"
                      style={{
                        border: "1px solid var(--border)",
                        color: label === "failed" && value > 0 ? "var(--danger)" : undefined,
                      }}
                    >
                      {label} <span className="ath-data font-semibold">{value}</span>
                    </li>
                  ))}
                </ul>
              </li>
            );
          })}
        </ul>
      )}
    </div>
  );
}

function BusPanel() {
  const queryClient = useQueryClient();
  const statsQuery = useQuery({
    queryKey: ["bus-stats"],
    queryFn: () => api.getBusStats({}),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const schemaQuery = useQuery({
    queryKey: ["bus-schema"],
    queryFn: () => api.getEventSchema({}),
  });
  const eventsQuery = useQuery({
    queryKey: ["bus-events"],
    queryFn: () => api.readEvents({ limit: 25 }),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const dlqQuery = useQuery({
    queryKey: ["bus-dead-letters"],
    queryFn: () => api.getDeadLetters({}),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const [retryNote, setRetryNote] = useState("");

  const retry = useMutation({
    mutationFn: async (deadLetterId: number) => await api.retryDeadLetter({ deadLetterId }),
    onSuccess: (r) => {
      setRetryNote(
        r.ok
          ? `Dead letter re-emitted as global seq ${r.globalSeq} and removed from the queue.`
          : `Retry failed again: ${r.error ?? "unknown error"} — the letter stays in the queue.`,
      );
    },
    onError: (e) =>
      setRetryNote(e instanceof Error ? e.message : "The retry failed."),
    onSettled: () => {
      void queryClient.invalidateQueries({ queryKey: ["bus-stats"] });
      void queryClient.invalidateQueries({ queryKey: ["bus-events"] });
      void queryClient.invalidateQueries({ queryKey: ["bus-dead-letters"] });
    },
  });

  const stats: BusStatsData | undefined = statsQuery.data;
  const registry: BusSchemaData | undefined = schemaQuery.data;
  const events: BusEventItem[] = eventsQuery.data?.events ?? [];
  const deadLetters: DeadLetterItem[] = dlqQuery.data?.deadLetters ?? [];
  const recent = [...events].reverse();

  return (
    <section
      aria-label="Event bus"
      className="mt-6 rounded-[var(--radius)] border p-4"
      style={{ background: "var(--surface)", borderColor: "var(--border)" }}
    >
      <h2 className="text-sm font-semibold">
        Event bus{" "}
        <span className="font-normal text-[var(--dim)]">— harness event bus core</span>
      </h2>
      {statsQuery.isPending && (
        <p className="mt-2 text-sm text-[var(--dim)]">Loading bus state…</p>
      )}
      {statsQuery.error && (
        <p className="mt-2 text-sm" style={{ color: "var(--danger)" }} role="alert">
          Couldn&apos;t load the bus state. Reopen the Space to try again.
        </p>
      )}
      {stats && (
        <>
          <p className="mt-2 text-[13px] leading-relaxed">
            Transport: <span className="ath-data font-semibold">{stats.transport}</span>
          </p>
          <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">
            {stats.transportNote}
          </p>
          <div className="mt-3 flex flex-wrap gap-2">
            <span
              className="rounded-full px-3 py-1 text-[13px]"
              style={{ border: "1px solid var(--border)" }}
            >
              Total events <span className="ath-data font-semibold">{stats.totalEvents}</span>
            </span>
            <span
              className="rounded-full px-3 py-1 text-[13px]"
              style={{ border: "1px solid var(--border)" }}
            >
              Latest global seq{" "}
              <span className="ath-data font-semibold">{stats.latestGlobalSeq}</span>
            </span>
            <span
              className="rounded-full px-3 py-1 text-[13px]"
              style={{
                border: "1px solid var(--border)",
                color: stats.dlqCount > 0 ? "var(--danger)" : undefined,
              }}
            >
              Dead letters <span className="ath-data font-semibold">{stats.dlqCount}</span>
            </span>
          </div>
          <p className="mt-3 text-[13px] leading-relaxed text-[var(--dim)]">
            {stats.busStartedAt && stats.busStartSeq !== null ? (
              <>
                Bus start point: global seq{" "}
                <span className="ath-data">{stats.busStartSeq}</span> at{" "}
                {formatTime(stats.busStartedAt)}. Events exist only from this wave
                forward — no events were backfilled for earlier history.
              </>
            ) : (
              <>
                No events recorded yet — the bus starts with the next tracked change.
                Nothing is backfilled for earlier history.
              </>
            )}
          </p>
          {stats.perType.length > 0 && (
            <div className="mt-3">
              <h3 className="text-[13px] font-semibold">Events by type</h3>
              <ul className="mt-1.5 flex flex-wrap gap-1.5">
                {stats.perType.map((p) => (
                  <li
                    key={p.type}
                    className="ath-data rounded-full px-2.5 py-0.5 text-xs"
                    style={{ border: "1px solid var(--border)" }}
                  >
                    {p.type} · {p.count}
                  </li>
                ))}
              </ul>
            </div>
          )}
        </>
      )}

      <div className="mt-4">
        <TransportStatusBlock />
      </div>

      {recent.length > 0 && (
        <div className="mt-4">
          <h3 className="text-[13px] font-semibold">Latest events</h3>
          <ul className="mt-1.5 flex flex-col gap-1">
            {recent.map((e) => (
              <li key={e.id} className="ath-data break-words text-xs leading-relaxed">
                <span className="text-[var(--dim)]">#{e.globalSeq}</span> {e.type}
                {e.taskId !== null && (
                  <span className="text-[var(--dim)]">
                    {" "}
                    · task #{e.taskId}
                    {e.taskSeq !== null ? ` · task seq ${e.taskSeq}` : ""}
                  </span>
                )}{" "}
                <span className="text-[var(--dim)]">· {formatTime(e.createdAt)}</span>
              </li>
            ))}
          </ul>
        </div>
      )}

      <div className="mt-4">
        <h3 className="text-[13px] font-semibold">Dead-letter queue</h3>
        {dlqQuery.isPending ? (
          <p className="mt-1.5 text-[13px] text-[var(--dim)]">Loading dead letters…</p>
        ) : deadLetters.length === 0 ? (
          <p className="mt-1.5 text-[13px] text-[var(--dim)]">
            Empty — every emission so far has landed on the bus.
          </p>
        ) : (
          <ul className="mt-2 flex flex-col gap-2">
            {deadLetters.map((d) => (
              <li
                key={d.id}
                className="rounded-[var(--radius)] border p-3"
                style={{ background: "var(--surface-2)", borderColor: "var(--border)" }}
              >
                <p className="ath-data flex flex-wrap items-center gap-2 text-xs">
                  <span className="font-semibold">{d.type}</span>
                  <span className="text-[var(--dim)]">
                    {d.taskId !== null ? `task #${d.taskId} · ` : ""}
                    attempts {d.attempts} · {formatTime(d.createdAt)}
                  </span>
                </p>
                <p className="mt-1 text-[13px]" style={{ color: "var(--danger)" }}>
                  {d.error}
                </p>
                <p className="ath-data mt-1 break-words text-xs text-[var(--dim)]">
                  {JSON.stringify(d.payload)}
                </p>
                <button
                  type="button"
                  disabled={retry.isPending}
                  onClick={() => retry.mutate(d.id)}
                  className="mt-2 rounded-full px-3.5 py-1.5 text-[13px] font-semibold disabled:opacity-50"
                  style={{
                    background: "var(--accent)",
                    color: "var(--on-accent)",
                    minHeight: "2.25rem",
                  }}
                >
                  {retry.isPending ? "Retrying…" : "Retry emission"}
                </button>
              </li>
            ))}
          </ul>
        )}
        {retryNote && (
          <p className="mt-2 text-[13px]" role="status">
            {retryNote}
          </p>
        )}
      </div>

      {registry && (
        <div className="mt-4">
          <h3 className="text-[13px] font-semibold">Schema registry</h3>
          <ul className="mt-2 flex flex-col gap-2">
            {registry.types.map((t) => (
              <li
                key={t.type}
                className="rounded-[var(--radius)] border p-3"
                style={{ background: "var(--surface-2)", borderColor: "var(--border)" }}
              >
                <p className="ath-data text-xs">
                  <span className="font-semibold">{t.type}</span>{" "}
                  <span className="text-[var(--dim)]">· schema v{t.version}</span>
                </p>
                <p className="ath-data mt-1 break-words text-xs leading-relaxed text-[var(--dim)]">
                  {t.fields.map((f) => `${f.name}: ${f.type}`).join(", ")}
                </p>
                <p className="mt-1 text-xs text-[var(--dim)]">
                  Produced by {t.producers.join(", ")}
                </p>
              </li>
            ))}
          </ul>
        </div>
      )}
    </section>
  );
}

// — Bus & Health (Wave 26) ————————————————————————————————————————————————
// The consumer registry, the rules engine, and the health numbers the
// harness can actually evidence: bus stats, per-consumer lag, sync lag,
// hook signals labelled "evidenced in-Space", queue depths, error rates,
// the read-time audit-chain linkage and replay readiness. Every number
// comes from getBusHealth / listConsumerRules; nothing is estimated.
function formatAgeSeconds(totalSeconds: number | null): string {
  if (totalSeconds === null) return "not tracked";
  if (totalSeconds < 60) return `${totalSeconds}s`;
  const minutes = Math.floor(totalSeconds / 60);
  if (minutes < 60) return `${minutes}m ${totalSeconds % 60}s`;
  const hours = Math.floor(minutes / 60);
  if (hours < 24) return `${hours}h ${minutes % 60}m`;
  return `${Math.floor(hours / 24)}d ${hours % 24}h`;
}

function formatRate(rate: number | null): string {
  return rate === null ? "no completed calls" : `${(rate * 100).toFixed(1)}%`;
}

function BusHealthView({
  onOpen,
  onToast,
}: {
  onOpen: (id: number) => void;
  onToast: (message: string, kind: ToastKind) => void;
}) {
  const queryClient = useQueryClient();
  const healthQuery = useQuery({
    queryKey: ["bus-health"],
    queryFn: () => api.getBusHealth({}),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const rulesQuery = useQuery({
    queryKey: ["consumer-rules"],
    queryFn: () => api.listConsumerRules({}),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const tasksQuery = useQuery({ queryKey: ["tasks"], queryFn: () => api.listTasks({}) });
  const schemaQuery = useQuery({
    queryKey: ["bus-schema"],
    queryFn: () => api.getEventSchema({}),
  });

  const [lastRun, setLastRun] = useState<RunConsumersData | null>(null);
  const [actionError, setActionError] = useState("");
  const [consumerName, setConsumerName] = useState("");
  const [consumerDescription, setConsumerDescription] = useState("");
  const [consumerTypes, setConsumerTypes] = useState<string[]>([]);
  const [consumerFormError, setConsumerFormError] = useState("");
  const [ruleName, setRuleName] = useState("");
  const [rulePattern, setRulePattern] = useState("*");
  const [ruleTaskFilter, setRuleTaskFilter] = useState("");
  const [ruleDestination, setRuleDestination] = useState("");
  const [ruleFormError, setRuleFormError] = useState("");

  const invalidateHealth = () => {
    void queryClient.invalidateQueries({ queryKey: ["bus-health"] });
    void queryClient.invalidateQueries({ queryKey: ["consumers"] });
    void queryClient.invalidateQueries({ queryKey: ["consumer-rules"] });
    void queryClient.invalidateQueries({ queryKey: ["bus-stats"] });
    void queryClient.invalidateQueries({ queryKey: ["tasks"] });
  };

  const runConsumers = useMutation({
    mutationFn: async (name?: string) =>
      await api.runConsumers(name !== undefined ? { consumerName: name } : {}),
    onSuccess: (r) => {
      setLastRun(r);
      setActionError("");
      const moved = r.results.filter((x) => x.processed > 0);
      onToast(
        r.totalProcessed === 0 && r.rulesFired.length === 0
          ? "Consumers run: nothing new on the bus — 0 events processed."
          : `Consumers run: ${r.totalProcessed} event${r.totalProcessed === 1 ? "" : "s"} processed across ${moved.length} consumer${moved.length === 1 ? "" : "s"}${r.rulesFired.length > 0 ? `, ${r.rulesFired.length} rule note${r.rulesFired.length === 1 ? "" : "s"} fired` : ""}.`,
        "success",
      );
    },
    onError: (e) =>
      setActionError(e instanceof Error ? e.message : "The consumer run failed."),
    onSettled: invalidateHealth,
  });

  const registerConsumer = useMutation({
    mutationFn: async () =>
      await api.registerConsumer({
        name: consumerName.trim(),
        description: consumerDescription.trim(),
        ...(consumerTypes.length > 0 ? { eventTypes: consumerTypes } : {}),
      }),
    onSuccess: (r) => {
      onToast(`Consumer "${r.consumer.name}" registered — it starts at cursor 0.`, "success");
      setConsumerName("");
      setConsumerDescription("");
      setConsumerTypes([]);
      setConsumerFormError("");
    },
    onError: (e) =>
      setConsumerFormError(e instanceof Error ? e.message : "Registration failed."),
    onSettled: invalidateHealth,
  });

  const setConsumerEnabled = useMutation({
    mutationFn: async (input: { name: string; enabled: boolean }) =>
      await api.setConsumerEnabled(input),
    onError: (e) =>
      setActionError(e instanceof Error ? e.message : "Couldn't change that consumer."),
    onSettled: invalidateHealth,
  });

  const createRule = useMutation({
    mutationFn: async () =>
      await api.createConsumerRule({
        name: ruleName.trim(),
        eventTypePattern: rulePattern,
        ...(ruleTaskFilter ? { taskIdFilter: Number(ruleTaskFilter) } : {}),
        ...(ruleDestination ? { destinationTaskId: Number(ruleDestination) } : {}),
      }),
    onSuccess: (r) => {
      onToast(`Rule "${r.rule.name}" created — it fires on the next consumer run.`, "success");
      setRuleName("");
      setRulePattern("*");
      setRuleTaskFilter("");
      setRuleDestination("");
      setRuleFormError("");
    },
    onError: (e) =>
      setRuleFormError(e instanceof Error ? e.message : "Couldn't create that rule."),
    onSettled: invalidateHealth,
  });

  const deleteRule = useMutation({
    mutationFn: async (ruleId: number) => await api.deleteConsumerRule({ ruleId }),
    onSuccess: () => onToast("Rule deleted — notes it already fired stay on their threads.", "info"),
    onError: (e) =>
      setActionError(e instanceof Error ? e.message : "Couldn't delete that rule."),
    onSettled: invalidateHealth,
  });

  const setRuleEnabled = useMutation({
    mutationFn: async (input: { ruleId: number; enabled: boolean }) =>
      await api.setConsumerRuleEnabled(input),
    onError: (e) =>
      setActionError(e instanceof Error ? e.message : "Couldn't change that rule."),
    onSettled: invalidateHealth,
  });

  const health: BusHealthData | undefined = healthQuery.data;
  const rules: ConsumerRuleItem[] = rulesQuery.data?.rules ?? [];
  const eventTypeOptions: string[] = schemaQuery.data?.types.map((t) => t.type) ?? [];
  const taskOptions = tasksQuery.data?.tasks ?? [];
  const linkageShown = (health?.chainLinkage.tasks ?? []).filter(
    (t) => t.chainStarted || t.busEventsTotal > 0,
  );
  const linkageHiddenCount = (health?.chainLinkage.tasks.length ?? 0) - linkageShown.length;

  const chip = (label: string, value: string, danger = false) => (
    <span
      key={label}
      className="rounded-full px-3 py-1 text-[13px]"
      style={{ border: "1px solid var(--border)", color: danger ? "var(--danger)" : undefined }}
    >
      {label} <span className="ath-data font-semibold">{value}</span>
    </span>
  );

  return (
    <section aria-label="Bus and health" className="flex flex-col gap-4">
      <div
        className="rounded-[var(--radius)] border p-4"
        style={{ background: "var(--surface)", borderColor: "var(--border)" }}
      >
        <div className="flex flex-wrap items-center justify-between gap-2">
          <h2 className="text-base font-semibold">
            Event bus health{" "}
            <span className="font-normal text-[var(--dim)]">— computed from real data at read time</span>
          </h2>
          <button
            type="button"
            disabled={runConsumers.isPending}
            onClick={() => runConsumers.mutate(undefined)}
            className="rounded-full px-4 py-2 text-sm font-semibold disabled:opacity-50"
            style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.5rem" }}
          >
            {runConsumers.isPending ? "Running…" : "Run consumers"}
          </button>
        </div>
        {healthQuery.isPending && (
          <p className="mt-2 text-sm text-[var(--dim)]">Loading bus health…</p>
        )}
        {healthQuery.error && (
          <p className="mt-2 text-sm" style={{ color: "var(--danger)" }} role="alert">
            Couldn&apos;t load bus health. Reopen the Space to try again.
          </p>
        )}
        {actionError && (
          <p className="mt-2 text-sm" style={{ color: "var(--danger)" }} role="alert">
            {actionError}
          </p>
        )}
        {health && (
          <>
            <div className="mt-3 flex flex-wrap gap-2">
              {chip("Total events", String(health.bus.totalEvents))}
              {chip("Latest global seq", String(health.bus.latestGlobalSeq))}
              {chip("Dead letters", String(health.bus.dlqCount), health.bus.dlqCount > 0)}
              {chip("Owner replies on the bus", String(health.bus.ownerRepliesCount))}
              {chip(
                "Pending approvals",
                String(health.queues.pendingApprovals),
                health.queues.pendingApprovals > 0,
              )}
            </div>
            <p className="mt-3 text-[13px] leading-relaxed text-[var(--dim)]">
              {health.bus.busStartedAt && health.bus.busStartSeq !== null ? (
                <>
                  Bus start point: global seq <span className="ath-data">{health.bus.busStartSeq}</span>{" "}
                  at {formatTime(health.bus.busStartedAt)}. Events exist only from that point forward —
                  nothing was backfilled.
                </>
              ) : (
                <>No events recorded yet — the bus starts with the next tracked change.</>
              )}
            </p>
            {health.bus.perType.length > 0 && (
              <ul className="mt-2 flex flex-wrap gap-1.5" aria-label="Events by type">
                {health.bus.perType.map((p) => (
                  <li
                    key={p.type}
                    className="ath-data rounded-full px-2.5 py-0.5 text-xs"
                    style={{ border: "1px solid var(--border)" }}
                  >
                    {p.type} · {p.count}
                  </li>
                ))}
              </ul>
            )}
            <div className="mt-4 grid gap-3 sm:grid-cols-2">
              <div>
                <h3 className="text-[13px] font-semibold">Sync lag</h3>
                <p className="mt-1 text-[13px] leading-relaxed">
                  Most recent thread entry:{" "}
                  <span className="ath-data font-semibold">
                    {health.sync.latestEntryAt ? formatAgeSeconds(health.sync.latestEntryAgeSeconds) : "not tracked"}
                  </span>{" "}
                  ago
                  {health.sync.latestEntryAt && (
                    <span className="text-[var(--dim)]"> ({formatTime(health.sync.latestEntryAt)})</span>
                  )}
                </p>
                <p className="mt-0.5 text-[13px] leading-relaxed">
                  Most recent bus event:{" "}
                  <span className="ath-data font-semibold">
                    {health.sync.latestBusEventAt
                      ? formatAgeSeconds(health.sync.latestBusEventAgeSeconds)
                      : "not tracked"}
                  </span>{" "}
                  ago
                  {health.sync.latestBusEventAt && (
                    <span className="text-[var(--dim)]"> ({formatTime(health.sync.latestBusEventAt)})</span>
                  )}
                </p>
              </div>
              <div>
                <h3 className="text-[13px] font-semibold">Tool-call error rates</h3>
                <p className="mt-1 text-[13px] leading-relaxed">
                  Last 24h:{" "}
                  <span className="ath-data font-semibold">{formatRate(health.errorRates.last24h.errorRate)}</span>{" "}
                  <span className="text-[var(--dim)]">
                    ({health.errorRates.last24h.errors} of {health.errorRates.last24h.completed} completed
                    calls)
                  </span>
                </p>
                <p className="mt-0.5 text-[13px] leading-relaxed">
                  Overall:{" "}
                  <span className="ath-data font-semibold">{formatRate(health.errorRates.overall.errorRate)}</span>{" "}
                  <span className="text-[var(--dim)]">
                    ({health.errorRates.overall.errors} of {health.errorRates.overall.completed} completed
                    calls)
                  </span>
                </p>
                <p className="mt-0.5 text-xs text-[var(--dim)]">
                  Same computation as Fleet telemetry — errors over completed calls, from the entry log.
                </p>
              </div>
            </div>
            <div className="mt-4">
              <h3 className="text-[13px] font-semibold">
                Hook status — {health.hooksEvidencedInSpace.label}
              </h3>
              <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">
                {health.hooksEvidencedInSpace.note}
              </p>
              <p className="mt-1 text-[13px] leading-relaxed">
                Latest tracker-sync record:{" "}
                <span className="ath-data font-semibold">
                  {health.hooksEvidencedInSpace.latestTrackerSyncAt
                    ? `${formatAgeSeconds(health.hooksEvidencedInSpace.latestTrackerSyncAgeSeconds)} ago (${formatTime(health.hooksEvidencedInSpace.latestTrackerSyncAt)})`
                    : "none recorded"}
                </span>
              </p>
            </div>
            <div className="mt-4">
              <h3 className="text-[13px] font-semibold">Replay readiness</h3>
              <p className="mt-1 text-[13px] leading-relaxed">
                <span className="ath-data font-semibold">{health.replay.eventsAvailable}</span> events
                available for W9-style reconstruction from the bus start point
                {health.replay.feederCursor !== null && (
                  <>
                    {" "}
                    · replay-feeder cursor{" "}
                    <span className="ath-data font-semibold">{health.replay.feederCursor}</span>, lag{" "}
                    <span className="ath-data font-semibold">{health.replay.feederLag ?? 0}</span>
                  </>
                )}
                .
              </p>
              <p className="mt-0.5 text-xs text-[var(--dim)]">{health.replay.note}</p>
            </div>
          </>
        )}
        {lastRun && (
          <div className="mt-4" role="status">
            <h3 className="text-[13px] font-semibold">Last consumer run</h3>
            <ul className="mt-1.5 flex flex-col gap-1">
              {lastRun.results.map((r) => (
                <li key={r.name} className="ath-data text-xs leading-relaxed">
                  <span className="font-semibold">{r.name}</span>{" "}
                  <span className="text-[var(--dim)]">
                    {r.enabled
                      ? `processed ${r.processed} · cursor ${r.cursorBefore} → ${r.cursorAfter}`
                      : "disabled — skipped, cursor unmoved"}
                  </span>
                </li>
              ))}
            </ul>
            {lastRun.rulesFired.length > 0 && (
              <ul className="mt-1.5 flex flex-col gap-1">
                {lastRun.rulesFired.map((f) => (
                  <li key={`${f.ruleId}-${f.eventGlobalSeq}`} className="text-xs leading-relaxed">
                    Rule <span className="font-semibold">{f.ruleName}</span> fired on {f.eventType} (seq{" "}
                    {f.eventGlobalSeq}) — note #{f.noteEntryId} on{" "}
                    <button
                      type="button"
                      onClick={() => onOpen(f.destinationTaskId)}
                      className="underline"
                      style={{ color: "var(--accent)", minHeight: "1.5rem" }}
                      aria-label={`Open task ${f.destinationTaskId}, where the rule note landed`}
                    >
                      task #{f.destinationTaskId}
                    </button>
                    .
                  </li>
                ))}
              </ul>
            )}
          </div>
        )}
      </div>

      <div
        className="rounded-[var(--radius)] border p-4"
        style={{ background: "var(--surface)", borderColor: "var(--border)" }}
      >
        <TransportStatusBlock />
      </div>

      <div
        className="rounded-[var(--radius)] border p-4"
        style={{ background: "var(--surface)", borderColor: "var(--border)" }}
      >
        <ToolStatusStrip />
      </div>

      <div
        className="rounded-[var(--radius)] border p-4"
        style={{ background: "var(--surface)", borderColor: "var(--border)" }}
      >
        <SwarmSection />
      </div>

      <div
        className="rounded-[var(--radius)] border p-4"
        style={{ background: "var(--surface)", borderColor: "var(--border)" }}
      >
        <CiSection />
      </div>

      <div
        className="rounded-[var(--radius)] border p-4"
        style={{ background: "var(--surface)", borderColor: "var(--border)" }}
      >
        <LiveSessionSteeringSection />
      </div>

      <div
        className="rounded-[var(--radius)] border p-4"
        style={{ background: "var(--surface)", borderColor: "var(--border)" }}
      >
        <h2 className="text-base font-semibold">
          Consumers{" "}
          <span className="font-normal text-[var(--dim)]">
            — registered data plus one generic consume step; cursors move only in a run
          </span>
        </h2>
        {healthQuery.isPending && <p className="mt-2 text-sm text-[var(--dim)]">Loading consumers…</p>}
        {health && (
          <ul className="mt-3 flex flex-col gap-2">
            {health.consumers.map((c: ConsumerItem) => (
              <li
                key={c.id}
                className="rounded-[var(--radius)] border p-3"
                style={{ background: "var(--surface-2)", borderColor: "var(--border)" }}
              >
                <p className="flex flex-wrap items-center gap-2 text-sm">
                  <span className="ath-data font-semibold">{c.name}</span>
                  {c.seeded && (
                    <span
                      className="rounded-full px-2 py-0.5 text-xs text-[var(--dim)]"
                      style={{ border: "1px solid var(--border)" }}
                    >
                      built-in
                    </span>
                  )}
                  <span
                    className="rounded-full px-2 py-0.5 text-xs font-semibold"
                    style={
                      c.enabled
                        ? { background: "var(--accent)", color: "var(--on-accent)" }
                        : { border: "1px solid var(--border)", color: "var(--dim)" }
                    }
                  >
                    {c.enabled ? "enabled" : "disabled"}
                  </span>
                  <span className="ath-data ml-auto text-xs text-[var(--dim)]">
                    cursor {c.cursor} · lag {c.lag} · processed {c.processedTotal}
                  </span>
                </p>
                {c.description && (
                  <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">{c.description}</p>
                )}
                <p className="ath-data mt-1 text-xs text-[var(--dim)]">
                  Subscribes to: {c.eventTypes.length === 0 ? "every event type" : c.eventTypes.join(", ")}
                </p>
                <div className="mt-2 flex flex-wrap gap-2">
                  <button
                    type="button"
                    disabled={runConsumers.isPending || !c.enabled}
                    onClick={() => runConsumers.mutate(c.name)}
                    className="rounded-full px-3.5 py-1.5 text-[13px] font-semibold disabled:opacity-50"
                    style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }}
                  >
                    Run this consumer
                  </button>
                  <button
                    type="button"
                    disabled={setConsumerEnabled.isPending}
                    onClick={() =>
                      setConsumerEnabled.mutate({ name: c.name, enabled: !c.enabled })
                    }
                    className="rounded-full px-3.5 py-1.5 text-[13px] font-medium disabled:opacity-50"
                    style={{ border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }}
                    aria-label={`${c.enabled ? "Disable" : "Enable"} consumer ${c.name}`}
                  >
                    {c.enabled ? "Disable" : "Enable"}
                  </button>
                </div>
              </li>
            ))}
          </ul>
        )}
        <form
          className="mt-4 flex flex-col gap-2"
          aria-label="Register a consumer"
          onSubmit={(e) => {
            e.preventDefault();
            if (!consumerName.trim()) {
              setConsumerFormError("Name the consumer first.");
              return;
            }
            registerConsumer.mutate();
          }}
        >
          <h3 className="text-[13px] font-semibold">Register a consumer</h3>
          <div className="flex flex-wrap gap-2">
            <label className="flex min-w-[180px] flex-1 flex-col gap-1 text-xs text-[var(--dim)]">
              Name
              <input
                {...FIELDS.registerConsumer.name}
                value={consumerName}
                onChange={(e) => setConsumerName(e.target.value)}
                className="rounded-lg border px-2 py-1.5 text-sm"
                style={{ background: "var(--surface-2)", borderColor: "var(--border)", color: "var(--text)" }}
                placeholder="e.g. nightly-digest"
              />
            </label>
            <label className="flex min-w-[220px] flex-[2] flex-col gap-1 text-xs text-[var(--dim)]">
              Description
              <input
                {...FIELDS.registerConsumer.description}
                value={consumerDescription}
                onChange={(e) => setConsumerDescription(e.target.value)}
                className="rounded-lg border px-2 py-1.5 text-sm"
                style={{ background: "var(--surface-2)", borderColor: "var(--border)", color: "var(--text)" }}
                placeholder="What this consumer is for"
              />
            </label>
          </div>
          <fieldset>
            <legend className="text-xs text-[var(--dim)]">
              Event types (none ticked = every type)
            </legend>
            <div className="mt-1.5 flex flex-wrap gap-1.5">
              {eventTypeOptions.map((t) => {
                const on = consumerTypes.includes(t);
                return (
                  <button
                    key={t}
                    type="button"
                    aria-pressed={on}
                    onClick={() =>
                      setConsumerTypes(on ? consumerTypes.filter((x) => x !== t) : [...consumerTypes, t])
                    }
                    className="ath-data rounded-full px-2.5 py-1 text-xs"
                    style={
                      on
                        ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2rem" }
                        : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2rem" }
                    }
                  >
                    {t}
                  </button>
                );
              })}
            </div>
          </fieldset>
          {consumerFormError && (
            <p className="text-sm" style={{ color: "var(--danger)" }} role="alert">
              {consumerFormError}
            </p>
          )}
          <div>
            <button
              type="submit"
              disabled={registerConsumer.isPending}
              className="rounded-full px-4 py-2 text-sm font-semibold disabled:opacity-50"
              style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.5rem" }}
            >
              {registerConsumer.isPending ? "Registering…" : "Register consumer"}
            </button>
          </div>
        </form>
      </div>

      <div
        className="rounded-[var(--radius)] border p-4"
        style={{ background: "var(--surface)", borderColor: "var(--border)" }}
      >
        <h2 className="text-base font-semibold">
          Subscription rules{" "}
          <span className="font-normal text-[var(--dim)]">— thread-note is the only action kind in v1</span>
        </h2>
        {health && <p className="mt-2 text-[13px] leading-relaxed text-[var(--dim)]">{health.rulesNote}</p>}
        {rulesQuery.isPending && <p className="mt-2 text-sm text-[var(--dim)]">Loading rules…</p>}
        {rulesQuery.data && rules.length === 0 && (
          <p className="mt-2 text-[13px] text-[var(--dim)]">
            No rules yet — rules ship empty, so nothing fires on a real thread until one is created here.
          </p>
        )}
        {rules.length > 0 && (
          <ul className="mt-3 flex flex-col gap-2">
            {rules.map((r) => (
              <li
                key={r.id}
                className="rounded-[var(--radius)] border p-3"
                style={{ background: "var(--surface-2)", borderColor: "var(--border)" }}
              >
                <p className="flex flex-wrap items-center gap-2 text-sm">
                  <span className="font-semibold">{r.name}</span>
                  <span
                    className="rounded-full px-2 py-0.5 text-xs font-semibold"
                    style={
                      r.enabled
                        ? { background: "var(--accent)", color: "var(--on-accent)" }
                        : { border: "1px solid var(--border)", color: "var(--dim)" }
                    }
                  >
                    {r.enabled ? "enabled" : "disabled"}
                  </span>
                  <span className="ath-data ml-auto text-xs text-[var(--dim)]">
                    evaluated up to seq {r.cursor}
                  </span>
                </p>
                <p className="ath-data mt-1 text-xs leading-relaxed text-[var(--dim)]">
                  pattern {r.eventTypePattern}
                  {r.taskIdFilter !== null ? ` · only task #${r.taskIdFilter}` : " · any task"} · action{" "}
                  {r.actionKind} → {r.destination}
                </p>
                <div className="mt-2 flex flex-wrap gap-2">
                  <button
                    type="button"
                    disabled={setRuleEnabled.isPending}
                    onClick={() => setRuleEnabled.mutate({ ruleId: r.id, enabled: !r.enabled })}
                    className="rounded-full px-3.5 py-1.5 text-[13px] font-medium disabled:opacity-50"
                    style={{ border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }}
                    aria-label={`${r.enabled ? "Disable" : "Enable"} rule ${r.name}`}
                  >
                    {r.enabled ? "Disable" : "Enable"}
                  </button>
                  <button
                    type="button"
                    disabled={deleteRule.isPending}
                    onClick={() => deleteRule.mutate(r.id)}
                    className="rounded-full px-3.5 py-1.5 text-[13px] font-medium disabled:opacity-50"
                    style={{ border: "1px solid var(--border)", color: "var(--danger)", minHeight: "2.25rem" }}
                    aria-label={`Delete rule ${r.name}`}
                  >
                    Delete
                  </button>
                </div>
              </li>
            ))}
          </ul>
        )}
        <form
          className="mt-4 flex flex-col gap-2"
          aria-label="Create a subscription rule"
          onSubmit={(e) => {
            e.preventDefault();
            if (!ruleName.trim()) {
              setRuleFormError("Name the rule first.");
              return;
            }
            createRule.mutate();
          }}
        >
          <h3 className="text-[13px] font-semibold">Create a rule</h3>
          <div className="flex flex-wrap gap-2">
            <label className="flex min-w-[180px] flex-1 flex-col gap-1 text-xs text-[var(--dim)]">
              Name
              <input
                {...FIELDS.createConsumerRule.name}
                value={ruleName}
                onChange={(e) => setRuleName(e.target.value)}
                className="rounded-lg border px-2 py-1.5 text-sm"
                style={{ background: "var(--surface-2)", borderColor: "var(--border)", color: "var(--text)" }}
                placeholder="e.g. note every block"
              />
            </label>
            <label className="flex min-w-[180px] flex-1 flex-col gap-1 text-xs text-[var(--dim)]">
              Event type pattern
              <select
                value={rulePattern}
                onChange={(e) => setRulePattern(e.target.value)}
                className="rounded-lg border px-2 py-1.5 text-sm"
                style={{ background: "var(--surface-2)", borderColor: "var(--border)", color: "var(--text)", minHeight: "2.25rem" }}
                aria-label="Rule event type pattern"
              >
                <option value="*">* — every event type</option>
                {eventTypeOptions.map((t) => (
                  <option key={t} value={t}>
                    {t}
                  </option>
                ))}
              </select>
            </label>
          </div>
          <div className="flex flex-wrap gap-2">
            <label className="flex min-w-[180px] flex-1 flex-col gap-1 text-xs text-[var(--dim)]">
              Only this task (optional)
              <select
                value={ruleTaskFilter}
                onChange={(e) => setRuleTaskFilter(e.target.value)}
                className="rounded-lg border px-2 py-1.5 text-sm"
                style={{ background: "var(--surface-2)", borderColor: "var(--border)", color: "var(--text)", minHeight: "2.25rem" }}
                aria-label="Rule task filter"
              >
                <option value="">Any task</option>
                {taskOptions.map((t) => (
                  <option key={t.id} value={t.id}>
                    {t.title}
                  </option>
                ))}
              </select>
            </label>
            <label className="flex min-w-[180px] flex-1 flex-col gap-1 text-xs text-[var(--dim)]">
              Note lands on
              <select
                value={ruleDestination}
                onChange={(e) => setRuleDestination(e.target.value)}
                className="rounded-lg border px-2 py-1.5 text-sm"
                style={{ background: "var(--surface-2)", borderColor: "var(--border)", color: "var(--text)", minHeight: "2.25rem" }}
                aria-label="Rule note destination"
              >
                <option value="">Same task as the event</option>
                {taskOptions.map((t) => (
                  <option key={t.id} value={t.id}>
                    {t.title}
                  </option>
                ))}
              </select>
            </label>
          </div>
          {ruleFormError && (
            <p className="text-sm" style={{ color: "var(--danger)" }} role="alert">
              {ruleFormError}
            </p>
          )}
          <div>
            <button
              type="submit"
              disabled={createRule.isPending}
              className="rounded-full px-4 py-2 text-sm font-semibold disabled:opacity-50"
              style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.5rem" }}
            >
              {createRule.isPending ? "Creating…" : "Create rule"}
            </button>
          </div>
        </form>
      </div>

      {health && (
        <div
          className="rounded-[var(--radius)] border p-4"
          style={{ background: "var(--surface)", borderColor: "var(--border)" }}
        >
          <h2 className="text-base font-semibold">
            Audit-chain linkage{" "}
            <span className="font-normal text-[var(--dim)]">— bus events read alongside the Wave 4 chain</span>
          </h2>
          <p className="mt-2 text-[13px] leading-relaxed text-[var(--dim)]">
            {health.chainLinkage.note}
          </p>
          {linkageShown.length === 0 ? (
            <p className="mt-2 text-[13px] text-[var(--dim)]">
              No task has a chain or bus events yet, so there is no linkage to show.
            </p>
          ) : (
            <ul className="mt-3 flex flex-col gap-1.5">
              {linkageShown.map((t) => (
                <li key={t.taskId} className="ath-data text-xs leading-relaxed">
                  <button
                    type="button"
                    onClick={() => onOpen(t.taskId)}
                    className="font-semibold underline"
                    style={{ color: "var(--accent)", minHeight: "1.5rem" }}
                    aria-label={`Open task ${t.taskId}: ${t.title}`}
                  >
                    #{t.taskId} {t.title}
                  </button>{" "}
                  <span className="text-[var(--dim)]">
                    {t.chainStarted
                      ? `bus events ${t.busEventsTotal} total · ${t.busEventsSinceGenesis ?? 0} since chain genesis · ${t.busEventsSinceHead ?? 0} since chain head`
                      : `no chain started · bus events ${t.busEventsTotal} total`}
                  </span>
                </li>
              ))}
            </ul>
          )}
          {linkageHiddenCount > 0 && (
            <p className="mt-2 text-xs text-[var(--dim)]">
              {linkageHiddenCount} other task{linkageHiddenCount === 1 ? " has" : "s have"} no chain and no
              bus events yet.
            </p>
          )}
        </div>
      )}
    </section>
  );
}

function SelfAuditPanel() {
  const queryClient = useQueryClient();
  const tasksQuery = useQuery({ queryKey: ["tasks"], queryFn: () => api.listTasks({}) });
  const [report, setReport] = useState<SelfAuditData | null>(null);
  const [error, setError] = useState("");
  const [recordTaskId, setRecordTaskId] = useState("");

  const run = useMutation({
    mutationFn: async (taskId: number | undefined) =>
      await api.runSelfAudit(taskId !== undefined ? { taskId } : {}),
    onSuccess: (r) => {
      setReport(r.report);
      setError("");
      if (r.report.recordedEntryId !== null) {
        void queryClient.invalidateQueries({ queryKey: ["tasks"] });
      }
    },
    onError: (e) =>
      setError(e instanceof Error ? e.message : "Couldn't run the self-audit."),
  });

  return (
    <section
      aria-label="Self-audit"
      className="mt-6 rounded-[var(--radius)] border p-4"
      style={{ background: "var(--surface)", borderColor: "var(--border)" }}
    >
      <div className="flex flex-wrap items-center justify-between gap-2">
        <h2 className="text-sm font-semibold">
          Self-audit{" "}
          <span className="font-normal text-[var(--dim)]">— Space data quality, scanned at read time</span>
        </h2>
        <button
          type="button"
          disabled={run.isPending}
          onClick={() => {
            const id = Number(recordTaskId);
            run.mutate(Number.isFinite(id) && id > 0 ? id : undefined);
          }}
          className="rounded-full px-3.5 py-1.5 text-[13px] font-semibold disabled:opacity-50"
          style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }}
        >
          {run.isPending ? "Scanning…" : "Run self-audit"}
        </button>
      </div>
      <p className="mt-2 text-[13px] leading-relaxed text-[var(--dim)]">
        Checks for orphaned waves and entries, tasks with nothing beyond the prompt, running
        tasks quiet for over 7 days, waves marked done with no supporting entry (the
        verifier&apos;s support rule), status lines that disagree with their wave counts, and
        duplicate task titles. The audit flags only — it changes nothing. Pick a task to also
        record the summary on its thread.
      </p>
      <div className="mt-2 flex flex-wrap items-center gap-2">
        <label htmlFor="self-audit-record-task" className="text-[13px] text-[var(--dim)]">
          Record summary on
        </label>
        <select
          id="self-audit-record-task"
          className="min-w-0 flex-1 rounded-lg border px-2 py-1.5 text-sm"
          style={{ background: "var(--surface-2)", borderColor: "var(--border)", color: "var(--text)", minHeight: "2.25rem" }}
          value={recordTaskId}
          onChange={(e) => setRecordTaskId(e.target.value)}
        >
          <option value="">No task (don&apos;t record)</option>
          {(tasksQuery.data?.tasks ?? []).map((t) => (
            <option key={t.id} value={t.id}>
              {t.title}
            </option>
          ))}
        </select>
      </div>
      {error && (
        <p className="mt-2 text-sm" style={{ color: "var(--danger)" }} role="alert">
          {error}
        </p>
      )}
      {report && (
        <div className="mt-3">
          <p className="text-sm" role="status">
            Scanned {report.tasksScanned} tasks, {report.wavesScanned} waves,{" "}
            {report.entriesScanned} entries —{" "}
            {report.totalFindings === 0
              ? "no findings: every check passed."
              : `${report.totalFindings} finding${report.totalFindings === 1 ? "" : "s"} across ${report.findings.length} check${report.findings.length === 1 ? "" : "s"}.`}
            {report.recordedEntryId !== null
              ? ` Summary recorded on the chosen task's thread as entry #${report.recordedEntryId}.`
              : ""}
          </p>
          <ul className="mt-2 flex flex-col gap-2">
            {report.findings.map((f) => (
              <li
                key={f.id}
                className="rounded-xl border px-3.5 py-2.5"
                style={{ borderColor: "var(--warn)", background: "var(--surface-2)" }}
              >
                <p className="text-sm font-medium">
                  {f.label} ({f.count})
                </p>
                <p className="mt-0.5 text-[13px] text-[var(--dim)]">{f.detail}</p>
                <p className="mt-0.5 text-xs text-[var(--dim)]">
                  {f.taskIds.length > 0 ? `Tasks: ${f.taskIds.map((id) => `#${id}`).join(", ")} ` : ""}
                  {f.waveIds.length > 0 ? `Waves: ${f.waveIds.map((id) => `#${id}`).join(", ")} ` : ""}
                  {f.entryIds.length > 0 ? `Entries: ${f.entryIds.map((id) => `#${id}`).join(", ")}` : ""}
                </p>
              </li>
            ))}
          </ul>
        </div>
      )}
    </section>
  );
}

const TEMPLATE_SHAPES: { value: TemplateShapeKind; label: string }[] = [
  { value: "takeover", label: "Takeover" },
  { value: "fix-forward", label: "Fix-forward" },
  { value: "migration", label: "Migration" },
  { value: "custom", label: "Custom" },
];

function templateShapeLabel(shape: TemplateShapeKind): string {
  return TEMPLATE_SHAPES.find((s) => s.value === shape)?.label ?? shape;
}

const SCAFFOLD_NOTE =
  "Use with scaffolding: this template's wave list feeds the Wave 2 scaffold-programme.py wave list. The Space cannot run the script itself — the coordinator applies the template when scaffolding a new programme.";

function TemplatesView() {
  const queryClient = useQueryClient();
  const templatesQuery = useQuery({
    queryKey: ["templates"],
    queryFn: () => api.listTemplates({}),
  });
  const [name, setName] = useState("");
  const [shape, setShape] = useState<TemplateShapeKind>("custom");
  const [waveTitlesText, setWaveTitlesText] = useState("");
  const [notes, setNotes] = useState("");
  const [formError, setFormError] = useState("");
  const [saveError, setSaveError] = useState("");
  const [confirmDeleteId, setConfirmDeleteId] = useState<number | null>(null);

  const save = useMutation({
    mutationFn: async (input: {
      name: string;
      shape: TemplateShapeKind;
      waveTitles: string[];
      notes?: string;
    }) => await api.saveTemplate(input),
    onSuccess: () => {
      setName("");
      setWaveTitlesText("");
      setNotes("");
      setFormError("");
      setSaveError("");
      void queryClient.invalidateQueries({ queryKey: ["templates"] });
    },
    onError: (e) =>
      setSaveError(e instanceof Error ? e.message : "Couldn't save the template."),
  });

  const remove = useMutation({
    mutationFn: async (templateId: number) => await api.deleteTemplate({ templateId }),
    onSuccess: () => {
      setConfirmDeleteId(null);
      void queryClient.invalidateQueries({ queryKey: ["templates"] });
    },
    onError: (e) =>
      setSaveError(e instanceof Error ? e.message : "Couldn't delete the template."),
  });

  const templates = templatesQuery.data?.templates ?? [];

  return (
    <section aria-label="Templates library">
      <p className="mb-4 text-sm leading-relaxed text-[var(--dim)]">
        Reusable wave lists for programme shapes. {SCAFFOLD_NOTE}
      </p>
      {templatesQuery.isPending && <p className="py-4 text-sm text-[var(--dim)]">Loading templates…</p>}
      {templatesQuery.error && (
        <p className="py-4 text-sm" style={{ color: "var(--danger)" }} role="alert">
          Couldn&apos;t load the templates. Reopen the Space to try again.
        </p>
      )}
      <ul className="flex flex-col gap-3">
        {templates.map((t) => (
          <li
            key={t.id}
            className="rounded-[var(--radius)] border p-4"
            style={{ background: "var(--surface)", borderColor: "var(--border)" }}
          >
            <div className="flex flex-wrap items-start justify-between gap-2">
              <h2 className="text-base font-semibold leading-snug">
                {t.name}{" "}
                <span className="text-[13px] font-normal text-[var(--dim)]">
                  · {templateShapeLabel(t.shape)}
                  {t.seeded ? " · built-in (seeded)" : " · yours"}
                </span>
              </h2>
              {confirmDeleteId === t.id ? (
                <span className="inline-flex items-center gap-2 text-sm">
                  <span className="text-[var(--dim)]">Delete this template?</span>
                  <button
                    type="button"
                    disabled={remove.isPending}
                    onClick={() => remove.mutate(t.id)}
                    className="rounded-full px-3 py-1 text-[13px] font-semibold disabled:opacity-50"
                    style={{ background: "var(--danger)", color: "#1a0505", minHeight: "2rem" }}
                  >
                    Delete
                  </button>
                  <button
                    type="button"
                    onClick={() => setConfirmDeleteId(null)}
                    className="rounded-full border px-3 py-1 text-[13px]"
                    style={{ borderColor: "var(--border)", minHeight: "2rem" }}
                  >
                    Keep
                  </button>
                </span>
              ) : (
                <button
                  type="button"
                  onClick={() => setConfirmDeleteId(t.id)}
                  className="rounded-full border px-3 py-1 text-[13px] text-[var(--dim)]"
                  style={{ borderColor: "var(--border)", minHeight: "2rem" }}
                  aria-label={`Delete template ${t.name}`}
                >
                  Delete
                </button>
              )}
            </div>
            <ol className="mt-2 list-decimal pl-5 text-sm leading-relaxed">
              {t.waveTitles.map((title, i) => (
                <li key={i}>{title}</li>
              ))}
            </ol>
            {t.notes && <p className="mt-2 text-[13px] leading-relaxed text-[var(--dim)]">{t.notes}</p>}
            <p className="mt-2 text-[13px] leading-relaxed" style={{ color: "var(--warn)" }}>
              {SCAFFOLD_NOTE}
            </p>
          </li>
        ))}
      </ul>

      <form
        className="mt-6 rounded-[var(--radius)] border p-4"
        style={{ background: "var(--surface)", borderColor: "var(--border)" }}
        aria-label="Save a new template"
        onSubmit={(e) => {
          e.preventDefault();
          const waveTitles = waveTitlesText
            .split("\n")
            .map((line) => line.trim())
            .filter((line) => line.length > 0);
          if (!name.trim()) {
            setFormError("Give the template a name.");
            return;
          }
          if (waveTitles.length === 0) {
            setFormError("Add at least one wave title — one per line.");
            return;
          }
          setFormError("");
          save.mutate({
            name: name.trim(),
            shape,
            waveTitles,
            ...(notes.trim() ? { notes: notes.trim() } : {}),
          });
        }}
      >
        <h2 className="text-sm font-semibold">Save a new template</h2>
        <div className="mt-3 flex flex-col gap-3">
          <div>
            <label htmlFor="template-name" className="mb-1 block text-[13px] font-medium">
              Name
            </label>
            <input
              id="template-name"
              {...FIELDS.saveTemplate.name}
              className="w-full rounded-lg border px-3 py-2 text-sm outline-none"
              style={{ background: "var(--surface-2)", borderColor: "var(--border)", minHeight: "2.5rem" }}
              value={name}
              onChange={(e) => setName(e.target.value)}
              placeholder="e.g. Incident response"
            />
          </div>
          <div>
            <label htmlFor="template-shape" className="mb-1 block text-[13px] font-medium">
              Shape
            </label>
            <select
              id="template-shape"
              className="w-full rounded-lg border px-2 py-2 text-sm"
              style={{ background: "var(--surface-2)", borderColor: "var(--border)", color: "var(--text)", minHeight: "2.5rem" }}
              value={shape}
              onChange={(e) => setShape(e.target.value as TemplateShapeKind)}
            >
              {TEMPLATE_SHAPES.map((s) => (
                <option key={s.value} value={s.value}>
                  {s.label}
                </option>
              ))}
            </select>
          </div>
          <div>
            <label htmlFor="template-waves" className="mb-1 block text-[13px] font-medium">
              Wave titles — one per line, in order
            </label>
            <textarea
              id="template-waves"
              className="w-full rounded-lg border px-3 py-2 text-sm outline-none"
              style={{ background: "var(--surface-2)", borderColor: "var(--border)", minHeight: "6rem" }}
              value={waveTitlesText}
              onChange={(e) => setWaveTitlesText(e.target.value)}
              placeholder={"Pre-flight\nFix\nGate"}
              rows={5}
            />
          </div>
          <div>
            <label htmlFor="template-notes" className="mb-1 block text-[13px] font-medium">
              Notes (optional)
            </label>
            <textarea
              id="template-notes"
              {...FIELDS.saveTemplate.notes}
              className="w-full rounded-lg border px-3 py-2 text-sm outline-none"
              style={{ background: "var(--surface-2)", borderColor: "var(--border)", minHeight: "3.5rem" }}
              value={notes}
              onChange={(e) => setNotes(e.target.value)}
              rows={3}
            />
          </div>
          {formError && (
            <p className="text-sm" style={{ color: "var(--danger)" }} role="alert">
              {formError}
            </p>
          )}
          {saveError && (
            <p className="text-sm" style={{ color: "var(--danger)" }} role="alert">
              {saveError}
            </p>
          )}
          <button
            type="submit"
            disabled={save.isPending}
            className="self-start rounded-full px-4 py-2 text-sm font-semibold disabled:opacity-50"
            style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.5rem" }}
          >
            {save.isPending ? "Saving…" : "Save template"}
          </button>
        </div>
      </form>
    </section>
  );
}

// Glance mode: the whole fleet in four blocks and nothing else — needs-you
// count, blocked tasks with block age, waves landed today, and the three
// worst fleet-health scores. Large type, minimal chrome; every row still
// opens its task.
function GlanceView({ onOpen }: { onOpen: (id: number) => void }) {
  const digestQuery = useQuery({
    queryKey: ["fleet-digest", "today"],
    queryFn: () => api.getFleetDigest({ period: "today" }),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const fleetQuery = useQuery({
    queryKey: ["fleet-health"],
    queryFn: () => api.getFleetHealth({}),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const digest = digestQuery.data?.digest;
  const rows: FleetHealthRow[] = fleetQuery.data?.rows ?? [];
  const blockedRows = rows
    .filter((r) => r.status === "blocked")
    .sort((a, b) => (b.blockAgeMinutes ?? 0) - (a.blockAgeMinutes ?? 0));
  const worst = [...rows].sort((a, b) => a.healthScore - b.healthScore || a.title.localeCompare(b.title)).slice(0, 3);
  const loading = digestQuery.isPending || fleetQuery.isPending;

  if (loading) return <p className="py-10 text-lg text-[var(--dim)]">Loading glance…</p>;
  if (digestQuery.error || fleetQuery.error || !digest) {
    return (
      <p className="py-10 text-lg" style={{ color: "var(--danger)" }}>
        Couldn't load the glance data. Reopen the Space to try again.
      </p>
    );
  }

  return (
    <div className="flex flex-col gap-8" aria-label="Glance">
      <section aria-label="Needs you">
        <p className="text-lg font-medium text-[var(--dim)]">Needs you</p>
        <p className="mt-1 text-6xl font-bold leading-none tabular-nums" style={{ color: digest.needsYou.total > 0 ? "var(--warn)" : "var(--accent)" }}>
          {digest.needsYou.total}
        </p>
        <p className="mt-2 text-base text-[var(--dim)]">
          {digest.needsYou.storedCount} stored approval{digest.needsYou.storedCount === 1 ? "" : "s"} ·{" "}
          {digest.needsYou.derivedCount} derived
        </p>
      </section>

      <section aria-label="Blocked tasks">
        <p className="text-lg font-medium text-[var(--dim)]">Blocked</p>
        {blockedRows.length === 0 ? (
          <p className="mt-1 text-2xl font-semibold">Nothing blocked</p>
        ) : (
          <ul className="mt-2 flex flex-col gap-3">
            {blockedRows.map((r) => (
              <li key={r.taskId}>
                <button
                  type="button"
                  onClick={() => onOpen(r.taskId)}
                  className="block w-full text-left"
                  style={{ minHeight: "2.5rem" }}
                  aria-label={`Open blocked task ${r.title}`}
                >
                  <span className="block text-2xl font-semibold leading-snug" style={{ color: "var(--danger)" }}>
                    {r.title}
                  </span>
                  <span className="text-lg text-[var(--dim)]">
                    {r.blockAgeMinutes !== null ? formatBlockAge(r.blockAgeMinutes) : "block age unknown"}
                  </span>
                </button>
              </li>
            ))}
          </ul>
        )}
      </section>

      <section aria-label="Waves landed today">
        <p className="text-lg font-medium text-[var(--dim)]">Landed today</p>
        <p className="mt-1 text-6xl font-bold leading-none tabular-nums" style={{ color: "var(--accent)" }}>
          {digest.landed.length}
        </p>
        {digest.landed.length > 0 && (
          <ul className="mt-3 flex flex-col gap-2">
            {digest.landed.map((w) => (
              <li key={w.entryId}>
                <button
                  type="button"
                  onClick={() => onOpen(w.taskId)}
                  className="block w-full text-left text-xl leading-snug"
                  style={{ minHeight: "2.5rem" }}
                  aria-label={`Open task ${w.taskTitle} — wave ${w.position} landed today`}
                >
                  {w.taskTitle} <span className="text-[var(--dim)]">— Wave {w.position}</span>
                </button>
              </li>
            ))}
          </ul>
        )}
      </section>

      <section aria-label="Fleet health, worst three">
        <p className="text-lg font-medium text-[var(--dim)]">Fleet health — worst 3</p>
        {worst.length === 0 ? (
          <p className="mt-1 text-2xl font-semibold">No tasks yet</p>
        ) : (
          <ul className="mt-2 flex flex-col gap-3">
            {worst.map((r) => (
              <li key={r.taskId}>
                <button
                  type="button"
                  onClick={() => onOpen(r.taskId)}
                  className="flex w-full items-baseline gap-3 text-left"
                  style={{ minHeight: "2.5rem" }}
                  aria-label={`Open task ${r.title} — health ${r.healthScore} of 100, ${healthBandLabel(r.healthScore)}`}
                >
                  <span className="text-4xl font-bold leading-none tabular-nums" style={{ color: healthColor(r.healthScore) }}>
                    {r.healthScore}
                  </span>
                  <span className="min-w-0">
                    <span className="block truncate text-xl font-medium leading-snug">{r.title}</span>
                    <span className="text-base text-[var(--dim)]">
                      {healthBandLabel(r.healthScore)} · {r.wavesDone}/{r.wavesTotal} waves
                    </span>
                  </span>
                </button>
              </li>
            ))}
          </ul>
        )}
      </section>
    </div>
  );
}

function VerifyView({ onOpen }: { onOpen: (id: number, entryId?: number) => void }) {
  const tasksQuery = useQuery({
    queryKey: ["tasks"],
    queryFn: () => api.listTasks({}),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const [sampleDraft, setSampleDraft] = useState("10");
  const [recordTaskId, setRecordTaskId] = useState("");
  const [report, setReport] = useState<VerificationReport | null>(null);
  const [runError, setRunError] = useState("");
  const run = useMutation({
    mutationFn: async (args: { sampleSize: number; taskId?: number }) =>
      await api.runVerification(args),
    onSuccess: (r) => {
      setReport(r.report);
      setRunError("");
    },
    onError: (e) =>
      setRunError(e instanceof Error ? e.message : "The verification run failed."),
  });

  const submit = (event: FormEvent) => {
    event.preventDefault();
    const n = Number(sampleDraft);
    if (!Number.isInteger(n) || n < 1 || n > 50) {
      setRunError("Sample size must be a whole number between 1 and 50.");
      return;
    }
    setRunError("");
    run.mutate({
      sampleSize: n,
      ...(recordTaskId ? { taskId: Number(recordTaskId) } : {}),
    });
  };

  const claimCard = (c: VerificationClaim) => {
    const unsupported = c.verdict === "unsupported";
    return (
      <li
        key={`${c.claimType}-${c.waveId ?? c.taskId}-${c.doneEntryId ?? 0}`}
        className="rounded-[var(--radius)] border p-3.5"
        style={{
          background: "var(--surface)",
          borderColor: unsupported ? "var(--danger)" : "var(--border)",
        }}
      >
        <p className="flex flex-wrap items-center gap-2 text-sm">
          <span
            className="rounded-full px-2 py-0.5 text-xs font-bold"
            style={
              unsupported
                ? { background: "var(--danger)", color: "#2b0606" }
                : { color: "var(--accent)", border: "1px solid var(--accent)" }
            }
          >
            {unsupported ? "UNSUPPORTED" : "Supported"}
          </span>
          <span className="rounded-full border px-2 py-0.5 text-xs text-[var(--dim)]" style={{ borderColor: "var(--border)" }}>
            {c.claimType === "wave" ? "Wave claim" : "Task claim"}
          </span>
          <span className="font-medium">{c.label}</span>
        </p>
        {unsupported ? (
          <p className="mt-1.5 text-[13px] leading-relaxed" style={{ color: "var(--danger)" }}>
            {c.reason}
          </p>
        ) : (
          <p className="mt-1.5 flex flex-wrap items-center gap-1.5 text-xs text-[var(--dim)]">
            {c.supportingEntryIds.length > 0 && (
              <span className="inline-flex flex-wrap items-center gap-1">
                Supporting entries:{" "}
                {c.supportingEntryIds.map((id) => (
                  <button
                    key={id}
                    type="button"
                    onClick={() => onOpen(c.taskId, id)}
                    className="font-mono underline"
                    style={{ color: "var(--accent)", minHeight: "1.5rem" }}
                    aria-label={`Open ${c.taskTitle} at supporting entry ${id}`}
                  >
                    #{id}
                  </button>
                ))}
              </span>
            )}
            {c.supportingEvidence.length > 0 && (
              <span className="inline-flex flex-wrap items-center gap-1">
                · Evidence:{" "}
                {c.supportingEvidence.map((ev) =>
                  safeHttpHref(ev.url) ? (
                    <a
                      key={ev.id}
                      href={safeHttpHref(ev.url)}
                      target="_blank"
                      rel="noreferrer"
                      className="font-mono underline"
                      style={{ color: "var(--accent)" }}
                      aria-label={`Open evidence ${ev.id} — ${ev.label} (recorded URL)`}
                    >
                      ev#{ev.id}
                    </a>
                  ) : (
                    <button
                      key={ev.id}
                      type="button"
                      onClick={() => onOpen(c.taskId, ev.entryId)}
                      className="font-mono underline"
                      style={{ color: "var(--accent)", minHeight: "1.5rem" }}
                      aria-label={`Open ${c.taskTitle} at evidence ${ev.id} — ${ev.label}`}
                    >
                      ev#{ev.id}
                    </button>
                  ),
                )}
              </span>
            )}
            {c.doneEntryId !== null && (
              <span className="inline-flex items-center gap-1">
                · Done recorded at entry{" "}
                <button
                  type="button"
                  onClick={() => onOpen(c.taskId, c.doneEntryId ?? undefined)}
                  className="font-mono underline"
                  style={{ color: "var(--accent)", minHeight: "1.5rem" }}
                  aria-label={`Open ${c.taskTitle} at done entry ${c.doneEntryId}`}
                >
                  #{c.doneEntryId}
                </button>
              </span>
            )}
          </p>
        )}
        <button
          type="button"
          onClick={() => onOpen(c.taskId)}
          className="mt-2 rounded-full border px-3 py-1 text-[13px] font-medium"
          style={{ borderColor: "var(--border)", minHeight: "2rem" }}
          aria-label={`Open task: ${c.taskTitle}`}
        >
          Open task
        </button>
      </li>
    );
  };

  const unsupportedClaims = report?.claims.filter((c) => c.verdict === "unsupported") ?? [];
  const supportedClaims = report?.claims.filter((c) => c.verdict === "supported") ?? [];

  return (
    <section aria-label="Independent verifier" className="flex flex-col gap-4">
      <div
        className="rounded-[var(--radius)] border p-4"
        style={{ background: "var(--surface)", borderColor: "var(--border)" }}
      >
        <h2 className="text-base font-semibold">Independent verifier</h2>
        <p className="mt-1 text-sm leading-relaxed text-[var(--dim)]">
          Samples done claims across the fleet — waves marked done and tasks marked done — and
          checks whether the record supports each one: an ok tool call at or before the done
          entry, an evidence attachment on the done entry or anywhere in its task, or an update
          citing a receipt, merge, or PR reference. It flags only — it never marks anything down
          and never changes a status.
        </p>
        <form className="mt-3 flex flex-wrap items-end gap-2" onSubmit={submit}>
          <label className="flex flex-col gap-1 text-xs text-[var(--dim)]">
            Sample size
            <input
              {...FIELDS.runVerification.sampleSize}
              type="number"
              className="w-24 rounded-lg border px-2.5 py-1.5 text-sm outline-none"
              style={{ background: "var(--surface-2)", borderColor: "var(--border)", minHeight: "2.25rem" }}
              value={sampleDraft}
              onChange={(e) => setSampleDraft(e.target.value)}
              aria-label="Sample size"
            />
          </label>
          <label className="flex min-w-[200px] flex-1 flex-col gap-1 text-xs text-[var(--dim)]">
            Record the summary on a task (optional)
            <select
              value={recordTaskId}
              onChange={(e) => setRecordTaskId(e.target.value)}
              className="rounded-lg border px-2 py-1.5 text-sm"
              style={{ background: "var(--surface-2)", borderColor: "var(--border)", minHeight: "2.25rem" }}
              aria-label="Record summary on task"
            >
              <option value="">Don't record it — just show the report</option>
              {(tasksQuery.data?.tasks ?? []).map((t) => (
                <option key={t.id} value={t.id}>
                  {t.title}
                </option>
              ))}
            </select>
          </label>
          <button
            type="submit"
            className="rounded-full px-4 py-2 text-sm font-semibold"
            style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.5rem" }}
            disabled={run.isPending}
          >
            {run.isPending ? "Verifying…" : "Run verification"}
          </button>
        </form>
        {runError && (
          <p className="mt-2 text-sm" style={{ color: "var(--danger)" }} role="alert">
            {runError}
          </p>
        )}
        {report?.recordedEntryId != null && (
          <p className="mt-2 text-[13px] text-[var(--dim)]">
            Summary recorded on the chosen task's thread as entry #{report.recordedEntryId}.
          </p>
        )}
      </div>

      {report && (
        <>
          <p className="text-sm" aria-live="polite">
            Sampled <strong>{report.sampledClaims}</strong> of{" "}
            <strong>{report.totalClaims}</strong> done claims:{" "}
            <span style={{ color: "var(--accent)" }}>{report.supportedCount} supported</span>
            {" · "}
            <span style={{ color: report.unsupportedCount > 0 ? "var(--danger)" : "var(--dim)" }}>
              {report.unsupportedCount} unsupported
            </span>
          </p>
          {report.sampledClaims === 0 && (
            <p className="text-sm text-[var(--dim)]">
              No done claims in the fleet yet — nothing to verify.
            </p>
          )}
          {unsupportedClaims.length > 0 && (
            <>
              <h3 className="text-sm font-semibold" style={{ color: "var(--danger)" }}>
                Unsupported claims
              </h3>
              <ul className="flex flex-col gap-2.5">{unsupportedClaims.map(claimCard)}</ul>
            </>
          )}
          {supportedClaims.length > 0 && (
            <>
              <h3 className="text-sm font-semibold">Supported claims</h3>
              <ul className="flex flex-col gap-2.5">{supportedClaims.map(claimCard)}</ul>
            </>
          )}
        </>
      )}
    </section>
  );
}

function DecisionsView({ onOpen }: { onOpen: (id: number, entryId?: number) => void }) {
  const queryClient = useQueryClient();
  const [filterTaskId, setFilterTaskId] = useState("");
  const decisionsQuery = useQuery({
    queryKey: ["decisions", filterTaskId],
    queryFn: () =>
      api.listDecisions(filterTaskId ? { taskId: Number(filterTaskId) } : {}),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const tasksQuery = useQuery({ queryKey: ["tasks"], queryFn: () => api.listTasks({}) });

  const [ruling, setRuling] = useState("");
  const [context, setContext] = useState("");
  const [decidedBy, setDecidedBy] = useState("Ove");
  const [formTaskId, setFormTaskId] = useState("");
  const [sourceEntryId, setSourceEntryId] = useState("");
  const [formError, setFormError] = useState("");
  const [formNote, setFormNote] = useState("");

  const record = useMutation({
    mutationFn: async () =>
      await api.recordDecision({
        ruling: ruling.trim(),
        context: context.trim(),
        decidedBy: decidedBy.trim(),
        ...(formTaskId ? { taskId: Number(formTaskId) } : { taskId: null }),
        ...(sourceEntryId.trim()
          ? { sourceEntryId: Number(sourceEntryId.trim()) }
          : {}),
      }),
    onSuccess: (r) => {
      setFormError("");
      setFormNote(
        `Decision #${r.decision.id} recorded — it stands in the log permanently; decisions cannot be edited or deleted.`,
      );
      setRuling("");
      setContext("");
      setSourceEntryId("");
    },
    onError: (e) =>
      setFormError(e instanceof Error ? e.message : "Couldn't record that decision."),
    onSettled: () => {
      queryClient.invalidateQueries({ queryKey: ["decisions"] });
      queryClient.invalidateQueries({ queryKey: ["tasks"] });
    },
  });

  const submit = (event: FormEvent) => {
    event.preventDefault();
    if (!ruling.trim()) return setFormError("Write the ruling — what was decided.");
    if (!decidedBy.trim()) return setFormError("Say who decided it (decidedBy).");
    if (sourceEntryId.trim() && !/^\d+$/.test(sourceEntryId.trim())) {
      return setFormError("Source entry must be a whole entry number, or left blank.");
    }
    setFormError("");
    setFormNote("");
    record.mutate();
  };

  const decisions: DecisionItem[] = decisionsQuery.data?.decisions ?? [];
  const inputClass =
    "w-full rounded-lg border px-2.5 py-1.5 text-sm outline-none placeholder:text-[var(--dim)]";
  const inputStyle = {
    background: "var(--surface-2)",
    borderColor: "var(--border)",
    color: "var(--text)",
    minHeight: "2.25rem",
  } as const;

  return (
    <section aria-label="Decision log" className="flex flex-col gap-4">
      <p className="text-sm text-[var(--dim)]">
        Every ruling, recorded once and kept as written — the log is append-only, so a decision
        can never be edited or deleted after the fact. Resolving an approval also lands here
        automatically, with the chosen option as the ruling and the approval question as its
        context.
      </p>

      <form
        onSubmit={submit}
        className="rounded-[var(--radius)] border p-4"
        style={{ background: "var(--surface)", borderColor: "var(--border)" }}
        aria-label="Record a decision"
      >
        <h2 className="text-base font-semibold">Record a decision</h2>
        <div className="mt-3 flex flex-col gap-3">
          <label className="flex flex-col gap-1 text-xs text-[var(--dim)]">
            Ruling — what was decided
            <input
              {...FIELDS.recordDecision.ruling}
              className={inputClass}
              style={inputStyle}
              placeholder="e.g. Reset all Realms onto the one fixed build once it is proven"
              value={ruling}
              onChange={(e) => setRuling(e.target.value)}
              aria-label="Ruling"
            />
          </label>
          <label className="flex flex-col gap-1 text-xs text-[var(--dim)]">
            Context — what the ruling was about
            <textarea
              {...FIELDS.recordDecision.context}
              className={inputClass}
              style={inputStyle}
              rows={3}
              placeholder="The question or situation the ruling answers"
              value={context}
              onChange={(e) => setContext(e.target.value)}
              aria-label="Decision context"
            />
          </label>
          <div className="flex flex-wrap gap-3">
            <label className="flex min-w-[180px] flex-1 flex-col gap-1 text-xs text-[var(--dim)]">
              Decided by
              <input
                {...FIELDS.recordDecision.decidedBy}
                className={inputClass}
                style={inputStyle}
                placeholder="Ove"
                value={decidedBy}
                onChange={(e) => setDecidedBy(e.target.value)}
                aria-label="Decided by"
              />
            </label>
            <label className="flex min-w-[200px] flex-1 flex-col gap-1 text-xs text-[var(--dim)]">
              Task (optional — blank is fleet-wide)
              <select
                value={formTaskId}
                onChange={(e) => setFormTaskId(e.target.value)}
                className="rounded-lg border px-2 py-1.5 text-sm"
                style={{ background: "var(--surface-2)", borderColor: "var(--border)", minHeight: "2.25rem" }}
                aria-label="Decision task"
              >
                <option value="">Fleet-wide (no task)</option>
                {(tasksQuery.data?.tasks ?? []).map((t) => (
                  <option key={t.id} value={t.id}>
                    {t.title}
                  </option>
                ))}
              </select>
            </label>
            <label className="flex w-40 flex-col gap-1 text-xs text-[var(--dim)]">
              Source entry # (optional)
              <input
                {...FIELDS.recordDecision.sourceEntryId}
                type="number"
                className={inputClass}
                style={inputStyle}
                placeholder="e.g. 1234"
                value={sourceEntryId}
                onChange={(e) => setSourceEntryId(e.target.value)}
                aria-label="Source entry number"
              />
            </label>
          </div>
          <div>
            <button
              type="submit"
              className="rounded-full px-4 py-2 text-sm font-semibold"
              style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.5rem" }}
              disabled={record.isPending}
            >
              {record.isPending ? "Recording…" : "Record decision"}
            </button>
          </div>
          {formError && (
            <p className="text-sm" style={{ color: "var(--danger)" }} role="alert">
              {formError}
            </p>
          )}
          {formNote && (
            <p className="text-sm" style={{ color: "var(--accent)" }} role="status">
              {formNote}
            </p>
          )}
        </div>
      </form>

      <div className="flex flex-wrap items-center gap-2">
        <label htmlFor="decisions-task-filter" className="text-sm text-[var(--dim)]">
          Show decisions for
        </label>
        <select
          id="decisions-task-filter"
          value={filterTaskId}
          onChange={(e) => setFilterTaskId(e.target.value)}
          className="rounded-lg border px-2 py-1.5 text-sm"
          style={{ background: "var(--surface)", borderColor: "var(--border)", minHeight: "2.25rem" }}
          aria-label="Filter decisions by task"
        >
          <option value="">All tasks + fleet-wide</option>
          {(tasksQuery.data?.tasks ?? []).map((t) => (
            <option key={t.id} value={t.id}>
              {t.title}
            </option>
          ))}
        </select>
        {decisionsQuery.data && (
          <span className="text-xs text-[var(--dim)]">
            {decisions.length} decision{decisions.length === 1 ? "" : "s"}
          </span>
        )}
      </div>

      {decisionsQuery.isPending && <TaskListSkeleton />}
      {decisionsQuery.error && (
        <SceneState
          glyph="alert"
          danger
          title="Couldn't load the decision log"
          line="The recorded rulings didn't come back. The log itself is append-only and untouched — retry the load."
          actionLabel="Retry"
          onAction={() => decisionsQuery.refetch()}
        />
      )}
      {decisionsQuery.data && decisions.length === 0 && (
        <SceneState
          glyph="scale"
          title="No decisions recorded yet"
          line={
            filterTaskId
              ? "No ruling has been recorded against this task. Record one above, or resolve one of its approvals and it lands here on its own."
              : "The log is empty. Record the first ruling above — or resolve an approval and it lands here on its own."
          }
        />
      )}
      {decisions.length > 0 && (
        <ul className="flex flex-col gap-3">
          {decisions.map((d) => (
            <li
              key={d.id}
              className="rounded-[var(--radius)] border p-4"
              style={{ background: "var(--surface)", borderColor: "var(--border)" }}
            >
              <div className="flex flex-wrap items-center gap-2">
                <span
                  className="rounded-full px-2 py-0.5 text-xs font-semibold text-[var(--dim)]"
                  style={{ border: "1px solid var(--border)" }}
                >
                  Decision #{d.id}
                </span>
                <span
                  className="rounded-full px-2 py-0.5 text-xs font-bold"
                  style={{ background: "var(--accent)", color: "var(--on-accent)" }}
                >
                  {d.decidedBy}
                </span>
                <span className="text-xs text-[var(--dim)]">{formatTime(d.createdAt)}</span>
                {d.taskId !== null ? (
                  <button
                    type="button"
                    onClick={() => onOpen(d.taskId as number, d.sourceEntryId ?? undefined)}
                    className="text-xs font-medium underline decoration-dotted underline-offset-4"
                    aria-label={`Open task: ${d.taskTitle ?? "Task"}${d.sourceEntryId !== null ? ` at source entry ${d.sourceEntryId}` : ""}`}
                  >
                    {d.taskTitle ?? `Task #${d.taskId}`}
                  </button>
                ) : (
                  <span className="text-xs font-medium text-[var(--dim)]">Fleet-wide</span>
                )}
                {d.sourceEntryId !== null && (
                  <span className="text-xs text-[var(--dim)]">source entry #{d.sourceEntryId}</span>
                )}
              </div>
              <p className="mt-2 whitespace-pre-wrap break-words text-[15px] font-semibold leading-relaxed">
                {d.ruling}
              </p>
              {d.context && (
                <p className="mt-1.5 whitespace-pre-wrap break-words text-sm leading-relaxed text-[var(--dim)]">
                  {d.context}
                </p>
              )}
            </li>
          ))}
        </ul>
      )}
    </section>
  );
}

function ProbeCheckRow({ check }: { check: ProbeCheckItem }) {
  return (
    <li
      className="rounded-[var(--radius)] border p-3.5"
      style={{
        background: "var(--surface)",
        borderColor: check.passed ? "var(--border)" : "var(--danger)",
      }}
    >
      <p className="flex flex-wrap items-center gap-2 text-sm">
        <span
          className="rounded-full px-2 py-0.5 text-xs font-bold"
          style={
            check.passed
              ? { color: "var(--accent)", border: "1px solid var(--accent)" }
              : { background: "var(--danger)", color: "#2b0606" }
          }
        >
          {check.passed ? "PASS" : "FAIL"}
        </span>
        <span className="font-semibold">{check.label}</span>
      </p>
      <p className="mt-1.5 text-[13px] leading-relaxed text-[var(--dim)]">{check.evidence}</p>
    </li>
  );
}

function HealthView({ onOpen }: { onOpen: (id: number) => void }) {
  const queryClient = useQueryClient();
  const statusQuery = useQuery({
    queryKey: ["probe-status"],
    queryFn: () => api.getProbeStatus({}),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const tasksQuery = useQuery({ queryKey: ["tasks"], queryFn: () => api.listTasks({}) });
  const [recordTaskId, setRecordTaskId] = useState("");
  const [runError, setRunError] = useState("");
  const [lastRun, setLastRun] = useState<ProbeData | null>(null);

  const run = useMutation({
    mutationFn: async (taskId?: number) =>
      await api.runProbe(taskId !== undefined ? { taskId } : {}),
    onSuccess: (r) => {
      setLastRun(r.probe);
      setRunError("");
    },
    onError: (e) =>
      setRunError(e instanceof Error ? e.message : "The probe run failed."),
    onSettled: () => {
      queryClient.invalidateQueries({ queryKey: ["probe-status"] });
      queryClient.invalidateQueries({ queryKey: ["tasks"] });
    },
  });

  const status: ProbeStatusData | undefined = statusQuery.data;
  const latest: ProbeData | null = lastRun ?? status?.latest ?? null;
  const health = status?.health ?? (latest ? latest.health : "no-probe");
  const healthColor =
    health === "operational"
      ? "var(--accent)"
      : health === "degraded"
        ? "var(--danger)"
        : "var(--dim)";

  return (
    <section aria-label="Space health and regression probe" className="flex flex-col gap-4">
      <div
        className="rounded-[var(--radius)] border p-4"
        style={{ background: "var(--surface)", borderColor: "var(--border)" }}
      >
        <h2 className="text-base font-semibold">Space health</h2>
        {statusQuery.isPending && (
          <p className="mt-2 text-sm text-[var(--dim)]">Loading probe status…</p>
        )}
        {statusQuery.error && (
          <p className="mt-2 text-sm" style={{ color: "var(--danger)" }}>
            Couldn&apos;t load probe status. Reopen the Space to try again.
          </p>
        )}
        {status && (
          <>
            <p className="mt-2 flex flex-wrap items-center gap-2" role="status">
              <span
                className="rounded-full px-3 py-1 text-sm font-bold"
                style={
                  health === "no-probe"
                    ? { border: "1px solid var(--border)", color: "var(--dim)" }
                    : { background: healthColor, color: health === "operational" ? "var(--on-accent)" : "#2b0606" }
                }
              >
                {health === "no-probe"
                  ? "NO PROBE RUN YET"
                  : health === "operational"
                    ? "OPERATIONAL"
                    : "DEGRADED"}
              </span>
            </p>
            <p className="mt-2 text-sm leading-relaxed">{status.healthLine}</p>
            <p className="mt-1 text-[13px] text-[var(--dim)]">
              The health line is derived from the latest probe only — the Space reports its own
              state from what the probe actually measured, and says so plainly when no probe has
              run.
            </p>
          </>
        )}
        <form
          className="mt-3 flex flex-wrap items-end gap-2"
          aria-label="Run regression probe"
          onSubmit={(e) => {
            e.preventDefault();
            setRunError("");
            run.mutate(recordTaskId ? Number(recordTaskId) : undefined);
          }}
        >
          <label className="flex min-w-[200px] flex-1 flex-col gap-1 text-xs text-[var(--dim)]">
            Record the summary on a task (optional)
            <select
              value={recordTaskId}
              onChange={(e) => setRecordTaskId(e.target.value)}
              className="rounded-lg border px-2 py-1.5 text-sm"
              style={{ background: "var(--surface-2)", borderColor: "var(--border)", minHeight: "2.25rem" }}
              aria-label="Record probe summary on task"
            >
              <option value="">Don&apos;t record it — just run the probe</option>
              {(tasksQuery.data?.tasks ?? []).map((t) => (
                <option key={t.id} value={t.id}>
                  {t.title}
                </option>
              ))}
            </select>
          </label>
          <button
            type="submit"
            className="rounded-full px-4 py-2 text-sm font-semibold"
            style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.5rem" }}
            disabled={run.isPending}
          >
            {run.isPending ? "Probing…" : "Run probe"}
          </button>
        </form>
        {runError && (
          <p className="mt-2 text-sm" style={{ color: "var(--danger)" }} role="alert">
            {runError}
          </p>
        )}
        {recordTaskId && lastRun && (
          <p className="mt-2 text-[13px] text-[var(--dim)]">
            Summary recorded on the chosen task&apos;s thread.{" "}
            <button
              type="button"
              onClick={() => onOpen(Number(recordTaskId))}
              className="underline"
              style={{ color: "var(--accent)", minHeight: "1.5rem" }}
              aria-label="Open the task the probe summary was recorded on"
            >
              Open it
            </button>
          </p>
        )}
      </div>

      {latest ? (
        <div className="flex flex-col gap-3">
          <p className="text-sm" aria-live="polite">
            Probe #{latest.id} · ran {formatTime(latest.createdAt)} ·{" "}
            <strong>{latest.summary}</strong>
          </p>
          <ul className="flex flex-col gap-2.5">
            {latest.checks.map((c) => (
              <ProbeCheckRow key={c.id} check={c} />
            ))}
          </ul>
          <p className="text-[13px] text-[var(--dim)]">
            The probe checks the Space&apos;s own machinery: the audit chain of one chained task,
            agreement between the task list, fleet telemetry and fleet health counts, the
            scaffolding contract (a task carrying waves and a prompt), and referential integrity
            across tasks, waves and entries. It creates nothing but its own stored result — and
            the summary entry above, when you ask for one.
          </p>
        </div>
      ) : (
        status && (
          <p
            className="rounded-[var(--radius)] border border-dashed p-5 text-center text-sm text-[var(--dim)]"
            style={{ borderColor: "var(--border)" }}
          >
            No probe has run yet, so there is nothing to show per check. Run the first probe
            above.
          </p>
        )
      )}
    </section>
  );
}

// — Command palette (Wave 18) ————————————————————————————————————————————
// A keyboard-first palette over the Space's real capabilities: open any
// task by title, jump to a task's panels, switch to any fleet view, and
// run the read actions that are safe from the UI (probe, today's digest,
// a verification sample, pattern mining) with the result surfaced as a
// toast. It deliberately contains NO destructive or status-changing
// command, so nothing in it needs a confirmation it doesn't have.

function fuzzyScore(query: string, text: string): number | null {
  const q = query.toLowerCase();
  const t = text.toLowerCase();
  if (!q) return 0;
  let qi = 0;
  let score = 0;
  let lastMatch = -2;
  for (let ti = 0; ti < t.length && qi < q.length; ti++) {
    if (t[ti] === q[qi]) {
      score += 1;
      if (ti === lastMatch + 1) score += 2;
      if (ti === 0 || t[ti - 1] === " " || t[ti - 1] === ":" || t[ti - 1] === "—") score += 2;
      lastMatch = ti;
      qi++;
    }
  }
  if (qi < q.length) return null;
  return score - t.length * 0.01;
}

type PaletteCommand = {
  id: string;
  group: string;
  label: string;
  hint: string;
  run: () => void;
};

const PALETTE_VIEWS: { view: ListView; label: string }[] = [
  { view: "programmes", label: "Programmes" },
  { view: "board", label: "Board" },
  { view: "fleet", label: "Fleet" },
  { view: "telemetry", label: "Fleet telemetry" },
  { view: "search", label: "Search" },
  { view: "enterprise", label: "Enterprise" },
  { view: "timeline", label: "Timeline" },
  { view: "anomalies", label: "Anomalies" },
  { view: "dependencies", label: "Dependencies" },
  { view: "approvals", label: "Approvals" },
  { view: "budgets", label: "Budgets" },
  { view: "digest", label: "Digest" },
  { view: "verify", label: "Verify" },
  { view: "decisions", label: "Decisions" },
  { view: "health", label: "Health" },
  { view: "bushealth", label: "Bus & Health" },
  { view: "bridges", label: "Bridges" },
  { view: "subscriptions", label: "Subscriptions" },
  { view: "patterns", label: "Patterns" },
  { view: "dashboards", label: "Dashboards" },
  { view: "templates", label: "Templates" },
  { view: "commands", label: "Commands" },
  { view: "uplift", label: "Uplift" },
  { view: "ide", label: "IDE" },
  { view: "api", label: "API surface" },
];

const PALETTE_PANELS: { panel: string; label: string; hint: string }[] = [
  { panel: "waves", label: "Waves", hint: "The wave TODO" },
  { panel: "panels", label: "Panels", hint: "Simulation, budget, status page, post-mortem" },
  { panel: "telemetry", label: "Telemetry", hint: "This task's telemetry" },
  { panel: "thread", label: "Thread", hint: "The conversation thread" },
];

function CommandPalette({
  onClose,
  onOpenTask,
  onOpenTaskPanel,
  onNavigate,
  onToast,
}: {
  onClose: () => void;
  onOpenTask: (id: number) => void;
  onOpenTaskPanel: (id: number, panel: string) => void;
  onNavigate: (view: ListView) => void;
  onToast: (message: string) => void;
}) {
  const queryClient = useQueryClient();
  const [query, setQuery] = useState("");
  const [active, setActive] = useState(0);
  const [runningLabel, setRunningLabel] = useState<string | null>(null);
  const inputRef = useRef<HTMLInputElement>(null);

  useEffect(() => {
    inputRef.current?.focus();
  }, []);
  useEffect(() => {
    setActive(0);
  }, [query]);

  const tasksQuery = useQuery({ queryKey: ["tasks"], queryFn: () => api.listTasks({}) });
  const taskList = tasksQuery.data?.tasks ?? [];

  const fail = (e: unknown) => {
    setRunningLabel(null);
    onToast(e instanceof Error ? e.message : "That command failed.");
  };
  const probe = useMutation({
    mutationFn: async () => await api.runProbe({}),
    onSuccess: (r) => {
      setRunningLabel(null);
      onClose();
      onNavigate("health");
      onToast(`Probe run: ${r.probe.summary}`);
    },
    onError: fail,
    onSettled: () => queryClient.invalidateQueries({ queryKey: ["probe-status"] }),
  });
  const digestCmd = useMutation({
    mutationFn: async () => await api.getFleetDigest({ period: "today" }),
    onSuccess: (r) => {
      setRunningLabel(null);
      onClose();
      onNavigate("digest");
      onToast(`Digest for today: ${r.digest.summaryLine}`);
    },
    onError: fail,
  });
  const verifyCmd = useMutation({
    mutationFn: async () => await api.runVerification({ sampleSize: 10 }),
    onSuccess: (r) => {
      setRunningLabel(null);
      onClose();
      onNavigate("verify");
      onToast(
        `Verification sample: ${r.report.supportedCount} of ${r.report.sampledClaims} claims supported` +
          (r.report.unsupportedCount > 0 ? `, ${r.report.unsupportedCount} unsupported.` : "."),
      );
    },
    onError: fail,
  });
  const patternsCmd = useMutation({
    mutationFn: async () => await api.minePatterns({}),
    onSuccess: (r) => {
      setRunningLabel(null);
      onClose();
      onNavigate("patterns");
      onToast(
        `Pattern mining: ${r.clusters.length} candidate cluster${r.clusters.length === 1 ? "" : "s"} across ${r.totalTasksScanned} programmes.`,
      );
    },
    onError: fail,
  });

  const commands: PaletteCommand[] = [
    {
      id: "run-probe",
      group: "Run",
      label: "Run probe",
      hint: "Regression checks on the Space itself",
      run: () => {
        setRunningLabel("Run probe");
        probe.mutate();
      },
    },
    {
      id: "run-digest",
      group: "Run",
      label: "Generate digest for today",
      hint: "Today's fleet digest (Sydney day)",
      run: () => {
        setRunningLabel("Generate digest for today");
        digestCmd.mutate();
      },
    },
    {
      id: "run-verification",
      group: "Run",
      label: "Run verification sample",
      hint: "Check a sample of 10 done claims against the record",
      run: () => {
        setRunningLabel("Run verification sample");
        verifyCmd.mutate();
      },
    },
    {
      id: "run-patterns",
      group: "Run",
      label: "Mine patterns",
      hint: "Candidate systemic fixes across programmes",
      run: () => {
        setRunningLabel("Mine patterns");
        patternsCmd.mutate();
      },
    },
    ...PALETTE_VIEWS.map(
      (v): PaletteCommand => ({
        id: `view-${v.view}`,
        group: "Go to view",
        label: `Go to ${v.label}`,
        hint: "Switch the fleet view",
        run: () => {
          onClose();
          onNavigate(v.view);
        },
      }),
    ),
    ...taskList.flatMap((t): PaletteCommand[] => [
      {
        id: `task-${t.id}`,
        group: "Open task",
        label: t.title,
        hint: t.statusLine,
        run: () => {
          onClose();
          onOpenTask(t.id);
        },
      },
      ...PALETTE_PANELS.map(
        (p): PaletteCommand => ({
          id: `task-${t.id}-${p.panel}`,
          group: "Task panel",
          label: `${t.title} — ${p.label}`,
          hint: p.hint,
          run: () => {
            onClose();
            onOpenTaskPanel(t.id, p.panel);
          },
        }),
      ),
    ]),
  ];

  const filtered = useMemo(() => {
    const q = query.trim();
    if (!q) return commands.slice(0, 50);
    return commands
      .map((c) => ({ c, s: fuzzyScore(q, `${c.label} ${c.group} ${c.hint}`) }))
      .filter((x): x is { c: PaletteCommand; s: number } => x.s !== null)
      .sort((a, b) => b.s - a.s)
      .slice(0, 40)
      .map((x) => x.c);
    // commands is rebuilt per render from live task data; recomputing the
    // filter per render is intentional and cheap at this scale.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [query, taskList]);
  const activeIndex = Math.min(active, Math.max(0, filtered.length - 1));

  useEffect(() => {
    document
      .getElementById(`palette-item-${activeIndex}`)
      ?.scrollIntoView({ block: "nearest" });
  }, [activeIndex]);

  return (
    <div
      className="fixed inset-0 z-50 flex items-start justify-center px-4"
      role="dialog"
      aria-modal="true"
      aria-label="Command palette"
    >
      <button
        type="button"
        aria-label="Close command palette"
        onClick={onClose}
        className="absolute inset-0 h-full w-full cursor-default"
        style={{ background: "rgba(0,0,0,0.62)" }}
      />
      <div
        className="relative mt-[9vh] w-full max-w-xl overflow-hidden rounded-[var(--radius)] border shadow-2xl"
        style={{ background: "var(--surface)", borderColor: "var(--border)" }}
      >
        <div
          className="flex items-center gap-2.5 border-b px-4"
          style={{ borderColor: "var(--border)" }}
        >
          <span aria-hidden="true" className="shrink-0 text-sm font-semibold text-[var(--dim)]">
            ⌘K
          </span>
          <label htmlFor="command-palette-input" className="sr-only">
            Search commands, views and tasks
          </label>
          <input
            id="command-palette-input"
            ref={inputRef}
            className="min-w-0 flex-1 bg-transparent py-3 text-base outline-none placeholder:text-[var(--dim)]"
            style={{ minHeight: "3rem" }}
            placeholder="Type a command, a view, or a task title…"
            value={query}
            onChange={(e) => setQuery(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === "ArrowDown") {
                e.preventDefault();
                setActive((i) => Math.min(i + 1, filtered.length - 1));
              } else if (e.key === "ArrowUp") {
                e.preventDefault();
                setActive((i) => Math.max(i - 1, 0));
              } else if (e.key === "Enter") {
                e.preventDefault();
                const cmd = filtered[activeIndex];
                if (cmd) cmd.run();
              } else if (e.key === "Escape") {
                e.preventDefault();
                onClose();
              }
            }}
          />
          {runningLabel && (
            <span className="shrink-0 text-xs font-medium" style={{ color: "var(--warn)" }} role="status">
              Running…
            </span>
          )}
        </div>
        <ul role="listbox" aria-label="Commands" className="max-h-[55vh] overflow-y-auto py-2">
          {filtered.map((cmd, i) => (
            <li key={cmd.id} role="presentation">
              <button
                type="button"
                id={`palette-item-${i}`}
                role="option"
                aria-selected={i === activeIndex}
                aria-label={`${cmd.label} — ${cmd.group}`}
                onClick={cmd.run}
                onMouseEnter={() => setActive(i)}
                className="flex w-full items-center justify-between gap-3 px-4 py-2.5 text-left"
                style={
                  i === activeIndex
                    ? { background: "var(--surface-2)", minHeight: "2.75rem" }
                    : { minHeight: "2.75rem" }
                }
              >
                <span className="min-w-0">
                  <span className="block truncate text-sm font-medium">{cmd.label}</span>
                  <span className="block truncate text-xs text-[var(--dim)]">{cmd.hint}</span>
                </span>
                <span className="shrink-0 text-[11px] font-semibold uppercase tracking-wide text-[var(--dim)]">
                  {cmd.group}
                </span>
              </button>
            </li>
          ))}
          {filtered.length === 0 && (
            <li className="px-4 py-6 text-center text-sm text-[var(--dim)]">
              {tasksQuery.isPending
                ? "Loading commands…"
                : `No command matches “${query}”.`}
            </li>
          )}
        </ul>
        <p
          className="border-t px-4 py-2 text-xs leading-relaxed text-[var(--dim)]"
          style={{ borderColor: "var(--border)" }}
        >
          ↑↓ to move · Enter to run · Esc to close. Navigation and read-only checks only —
          nothing here changes a status or deletes anything, so nothing here needs a
          confirmation.
        </p>
      </div>
    </div>
  );
}

// — Custom dashboards (Wave 18) ——————————————————————————————————————————
// A dashboard is saved config (name, pinned tasks, widget selection). The
// pinned cards and every widget below read live data through the same
// actions the fleet views use — nothing is snapshotted.

const DASHBOARD_WIDGET_DEFS: { key: DashboardWidgetKind; label: string; blurb: string }[] = [
  { key: "fleetHealth", label: "Fleet health", blurb: "Health scores, worst first" },
  { key: "telemetry", label: "Telemetry", blurb: "Fleet tool-call totals and error rate" },
  { key: "anomalies", label: "Anomalies", blurb: "Flagged failure and velocity anomalies" },
  { key: "digestSummary", label: "Digest summary", blurb: "Today's fleet digest at a glance" },
  { key: "patterns", label: "Patterns", blurb: "Candidate systemic-fix clusters" },
];

function DashboardWidgetShell({
  title,
  children,
}: {
  title: string;
  children: ReactNode;
}) {
  return (
    <section
      aria-label={`Dashboard widget: ${title}`}
      className="rounded-[var(--radius)] border p-4"
      style={{ background: "var(--surface)", borderColor: "var(--border)" }}
    >
      <h3 className="text-sm font-bold">{title}</h3>
      <div className="mt-2">{children}</div>
    </section>
  );
}

function DashboardFleetHealthWidget({ onOpen }: { onOpen: (id: number) => void }) {
  const q = useQuery({
    queryKey: ["fleet-health"],
    queryFn: () => api.getFleetHealth({}),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const rows = [...(q.data?.rows ?? [])].sort((a, b) => a.healthScore - b.healthScore);
  return (
    <DashboardWidgetShell title="Fleet health">
      {q.isPending && <p className="text-sm text-[var(--dim)]">Loading fleet health…</p>}
      {q.error && (
        <p className="text-sm" style={{ color: "var(--danger)" }}>
          Couldn&apos;t load fleet health.
        </p>
      )}
      {q.data && rows.length === 0 && (
        <p className="text-sm text-[var(--dim)]">No programmes tracked yet.</p>
      )}
      {rows.length > 0 && (
        <ul className="flex flex-col gap-1.5">
          {rows.slice(0, 6).map((r) => (
            <li key={r.taskId}>
              <button
                type="button"
                onClick={() => onOpen(r.taskId)}
                className="flex w-full items-center justify-between gap-3 rounded-lg px-2 py-1.5 text-left text-sm"
                style={{ minHeight: "2.25rem" }}
                aria-label={`Open task: ${r.title} (health ${r.healthScore})`}
              >
                <span className="min-w-0">
                  <span className="block truncate font-medium">{r.title}</span>
                  <span className="block text-xs capitalize text-[var(--dim)]">
                    {r.status} · {r.wavesDone}/{r.wavesTotal} waves
                  </span>
                </span>
                <span
                  className="shrink-0 rounded-full px-2.5 py-0.5 text-xs font-bold tabular-nums"
                  style={{ border: `1px solid ${healthColor(r.healthScore)}`, color: healthColor(r.healthScore) }}
                >
                  {r.healthScore} · {healthBandLabel(r.healthScore)}
                </span>
              </button>
            </li>
          ))}
        </ul>
      )}
      {rows.length > 6 && (
        <p className="mt-1.5 text-xs text-[var(--dim)]">
          Showing the 6 lowest scores of {rows.length} programmes — the Fleet view shows all.
        </p>
      )}
    </DashboardWidgetShell>
  );
}

function DashboardTelemetryWidget() {
  const q = useQuery({
    queryKey: ["telemetry-fleet"],
    queryFn: () => api.getTelemetry({}),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const totals = q.data?.fleet?.totals ?? null;
  return (
    <DashboardWidgetShell title="Telemetry">
      {q.isPending && <p className="text-sm text-[var(--dim)]">Loading telemetry…</p>}
      {q.error && (
        <p className="text-sm" style={{ color: "var(--danger)" }}>
          Couldn&apos;t load telemetry.
        </p>
      )}
      {totals && (
        <div className="grid grid-cols-2 gap-3 sm:grid-cols-4">
          <div>
            <p className="text-xs text-[var(--dim)]">Tasks</p>
            <p className="mt-0.5 text-base font-semibold tabular-nums">{totals.taskCount}</p>
          </div>
          <div>
            <p className="text-xs text-[var(--dim)]">Tool calls</p>
            <p className="mt-0.5 text-base font-semibold tabular-nums">{totals.toolCalls.total}</p>
            <p className="text-xs text-[var(--dim)]">
              {totals.toolCalls.ok} ok · {totals.toolCalls.error} error · {totals.toolCalls.running}{" "}
              running
            </p>
          </div>
          <div>
            <p className="text-xs text-[var(--dim)]">Error rate</p>
            <p className="mt-0.5 text-base font-semibold tabular-nums">
              {formatErrorRate(totals.errorRate)}
            </p>
          </div>
          <div>
            <p className="text-xs text-[var(--dim)]">Entries · Waves</p>
            <p className="mt-0.5 text-base font-semibold tabular-nums">
              {totals.entriesTotal} · {totals.waves.done}/{totals.waves.total}
            </p>
          </div>
        </div>
      )}
    </DashboardWidgetShell>
  );
}

function DashboardAnomaliesWidget({ onOpen }: { onOpen: (id: number) => void }) {
  const q = useQuery({
    queryKey: ["anomalies"],
    queryFn: () => api.getAnomalies({}),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const data = q.data;
  return (
    <DashboardWidgetShell title="Anomalies">
      {q.isPending && <p className="text-sm text-[var(--dim)]">Loading anomalies…</p>}
      {q.error && (
        <p className="text-sm" style={{ color: "var(--danger)" }}>
          Couldn&apos;t load anomalies.
        </p>
      )}
      {data && data.counts.total === 0 && (
        <p className="text-sm text-[var(--dim)]">No anomalies flagged right now.</p>
      )}
      {data && data.counts.total > 0 && (
        <>
          <p className="text-sm">
            <strong>{data.counts.total}</strong> flagged · {data.counts.failing_call_type} failing
            call types · {data.counts.error_rate_spike} error-rate spikes ·{" "}
            {data.counts.velocity_halving} velocity halvings · {data.counts.long_running_call}{" "}
            long-running calls
          </p>
          <ul className="mt-2 flex flex-col gap-1.5">
            {data.anomalies.slice(0, 5).map((a) => (
              <li key={a.id} className="text-sm leading-relaxed">
                {a.taskId !== null ? (
                  <button
                    type="button"
                    onClick={() => onOpen(a.taskId as number)}
                    className="font-medium underline decoration-dotted underline-offset-4"
                    style={{ minHeight: "1.75rem" }}
                    aria-label={`Open task: ${a.taskTitle ?? a.taskId}`}
                  >
                    {a.taskTitle ?? `Task #${a.taskId}`}
                  </button>
                ) : (
                  <span className="font-medium">Fleet</span>
                )}{" "}
                <span className="text-[var(--dim)]">— {a.summary}</span>
              </li>
            ))}
          </ul>
        </>
      )}
    </DashboardWidgetShell>
  );
}

function DashboardDigestWidget() {
  const q = useQuery({
    queryKey: ["fleet-digest", "today"],
    queryFn: () => api.getFleetDigest({ period: "today" }),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const digest = q.data?.digest;
  return (
    <DashboardWidgetShell title="Digest summary — today">
      {q.isPending && <p className="text-sm text-[var(--dim)]">Loading today&apos;s digest…</p>}
      {q.error && (
        <p className="text-sm" style={{ color: "var(--danger)" }}>
          Couldn&apos;t load the digest.
        </p>
      )}
      {digest && (
        <>
          <p className="text-sm leading-relaxed">{digest.summaryLine}</p>
          <p className="mt-1.5 text-[13px] text-[var(--dim)]">
            {digest.landed.length} landed · {digest.blocked.length} entered blocked ·{" "}
            {digest.needsYou.total} need you · {digest.completed.length} completed today
          </p>
        </>
      )}
    </DashboardWidgetShell>
  );
}

function DashboardPatternsWidget() {
  const q = useQuery({ queryKey: ["patterns"], queryFn: () => api.minePatterns({}) });
  const clusters = q.data?.clusters ?? [];
  return (
    <DashboardWidgetShell title="Patterns">
      {q.isPending && <p className="text-sm text-[var(--dim)]">Mining patterns…</p>}
      {q.error && (
        <p className="text-sm" style={{ color: "var(--danger)" }}>
          Couldn&apos;t mine patterns.
        </p>
      )}
      {q.data && clusters.length === 0 && (
        <p className="text-sm text-[var(--dim)]">
          No shared cause is recorded in two or more programmes.
        </p>
      )}
      {clusters.length > 0 && (
        <>
          <div className="flex flex-wrap gap-1.5">
            {clusters.slice(0, 6).map((c) => (
              <span
                key={c.term}
                className="rounded-full px-2.5 py-1 text-xs font-medium"
                style={{ border: "1px solid var(--warn)", color: "var(--warn)" }}
              >
                {c.term} · {c.affectedCount} programmes · {c.occurrenceCount}×
              </span>
            ))}
          </div>
          <p className="mt-2 text-xs text-[var(--dim)]">
            Candidate systemic fixes — surfaced for the owner, NOT commissioned. The Patterns
            view carries the evidence.
          </p>
        </>
      )}
    </DashboardWidgetShell>
  );
}

function DashboardRender({
  dashboard,
  onOpen,
}: {
  dashboard: DashboardItem;
  onOpen: (id: number) => void;
}) {
  const tasksQuery = useQuery({ queryKey: ["tasks"], queryFn: () => api.listTasks({}) });
  const healthQuery = useQuery({
    queryKey: ["fleet-health"],
    queryFn: () => api.getFleetHealth({}),
    refetchInterval: POLL_INTERVAL_MS,
    enabled: dashboard.pinnedTaskIds.length > 0,
  });
  const taskById = new Map((tasksQuery.data?.tasks ?? []).map((t) => [t.id, t]));
  const healthById = new Map((healthQuery.data?.rows ?? []).map((r) => [r.taskId, r]));
  const pinned = dashboard.pinnedTaskIds.flatMap((id) => {
    const t = taskById.get(id);
    return t ? [t] : [];
  });
  const missing = dashboard.pinnedTaskIds.filter((id) => !taskById.get(id));

  return (
    <div className="flex flex-col gap-4">
      {dashboard.pinnedTaskIds.length > 0 && (
        <section aria-label={`Pinned programmes on ${dashboard.name}`}>
          <h3 className="mb-2 text-sm font-bold">
            Pinned programmes{" "}
            <span className="font-normal text-[var(--dim)]">
              — live status, health and wave progress
            </span>
          </h3>
          {tasksQuery.isPending && (
            <p className="text-sm text-[var(--dim)]">Loading pinned programmes…</p>
          )}
          <ul className="grid gap-3 sm:grid-cols-2">
            {pinned.map((task) => {
              const health = healthById.get(task.id);
              return (
                <li key={task.id}>
                  <button
                    type="button"
                    onClick={() => onOpen(task.id)}
                    className="block h-full w-full rounded-[var(--radius)] border p-4 text-left"
                    style={{ background: "var(--surface)", borderColor: "var(--border)" }}
                    aria-label={`Open pinned task: ${task.title}`}
                  >
                    <div className="flex items-start justify-between gap-3">
                      <h4 className="text-base font-semibold leading-snug">{task.title}</h4>
                      {health && (
                        <span
                          className="shrink-0 rounded-full px-2.5 py-0.5 text-xs font-bold tabular-nums"
                          style={{
                            border: `1px solid ${healthColor(health.healthScore)}`,
                            color: healthColor(health.healthScore),
                          }}
                        >
                          {health.healthScore}
                        </span>
                      )}
                    </div>
                    <div className="mt-1.5">
                      <StatusLine status={task.status} line={task.statusLine} manual={task.statusManual} />
                    </div>
                    <LivenessBadge liveness={task.liveness} />
                    <p className="mt-2 text-xs text-[var(--dim)]">
                      Last activity {formatTime(task.lastActivityAt)}
                    </p>
                    <WaveProgress task={task} />
                  </button>
                </li>
              );
            })}
          </ul>
          {missing.length > 0 && (
            <p className="mt-2 text-[13px]" style={{ color: "var(--warn)" }} role="status">
              Pinned task{missing.length === 1 ? "" : "s"} {missing.map((id) => `#${id}`).join(", ")}{" "}
              no longer exist — the pin stays in this dashboard&apos;s config until you edit it.
            </p>
          )}
        </section>
      )}
      {dashboard.widgets.map((w) => {
        switch (w) {
          case "fleetHealth":
            return <DashboardFleetHealthWidget key={w} onOpen={onOpen} />;
          case "telemetry":
            return <DashboardTelemetryWidget key={w} />;
          case "anomalies":
            return <DashboardAnomaliesWidget key={w} onOpen={onOpen} />;
          case "digestSummary":
            return <DashboardDigestWidget key={w} />;
          case "patterns":
            return <DashboardPatternsWidget key={w} />;
          default:
            return null;
        }
      })}
    </div>
  );
}

function DashboardsView({ onOpen }: { onOpen: (id: number) => void }) {
  const queryClient = useQueryClient();
  const dashboardsQuery = useQuery({
    queryKey: ["dashboards"],
    queryFn: () => api.listDashboards({}),
  });
  const tasksQuery = useQuery({ queryKey: ["tasks"], queryFn: () => api.listTasks({}) });
  const dashboards = dashboardsQuery.data?.dashboards ?? [];
  const [selectedId, setSelectedId] = useState<number | null>(null);
  const selected = dashboards.find((d) => d.id === selectedId) ?? dashboards[0] ?? null;

  const [editingId, setEditingId] = useState<number | null>(null);
  const [formName, setFormName] = useState("");
  const [formPins, setFormPins] = useState<number[]>([]);
  const [formWidgets, setFormWidgets] = useState<DashboardWidgetKind[]>(["fleetHealth"]);
  const [formError, setFormError] = useState("");
  const [saveNote, setSaveNote] = useState("");
  const [confirmDelete, setConfirmDelete] = useState(false);

  const resetForm = () => {
    setEditingId(null);
    setFormName("");
    setFormPins([]);
    setFormWidgets(["fleetHealth"]);
    setFormError("");
  };

  const save = useMutation({
    mutationFn: async () =>
      editingId !== null
        ? await api.saveDashboard({
            id: editingId,
            name: formName.trim(),
            pinnedTaskIds: formPins,
            widgets: formWidgets,
          })
        : await api.saveDashboard({
            name: formName.trim(),
            pinnedTaskIds: formPins,
            widgets: formWidgets,
          }),
    onSuccess: (r) => {
      setSaveNote(`Dashboard “${r.dashboard.name}” saved.`);
      setFormError("");
      setSelectedId(r.dashboard.id);
      setConfirmDelete(false);
      if (editingId === null) resetForm();
      else setEditingId(null);
    },
    onError: (e) => {
      setSaveNote("");
      setFormError(e instanceof Error ? e.message : "Couldn't save the dashboard.");
    },
    onSettled: () => queryClient.invalidateQueries({ queryKey: ["dashboards"] }),
  });

  const remove = useMutation({
    mutationFn: async (dashboardId: number) => await api.deleteDashboard({ dashboardId }),
    onSuccess: () => {
      setSelectedId(null);
      setConfirmDelete(false);
      resetForm();
    },
    onError: (e) =>
      setFormError(e instanceof Error ? e.message : "Couldn't delete the dashboard."),
    onSettled: () => queryClient.invalidateQueries({ queryKey: ["dashboards"] }),
  });

  const startEdit = (d: DashboardItem) => {
    setEditingId(d.id);
    setFormName(d.name);
    setFormPins(d.pinnedTaskIds);
    setFormWidgets(d.widgets);
    setFormError("");
    setSaveNote("");
    setConfirmDelete(false);
  };

  const togglePin = (id: number) =>
    setFormPins((pins) => (pins.includes(id) ? pins.filter((p) => p !== id) : [...pins, id]));
  const toggleWidget = (w: DashboardWidgetKind) =>
    setFormWidgets((ws) => (ws.includes(w) ? ws.filter((x) => x !== w) : [...ws, w]));

  return (
    <section aria-label="Custom dashboards" className="flex flex-col gap-4">
      <p className="text-sm leading-relaxed text-[var(--dim)]">
        A dashboard saves config only — a name, pinned programmes, and a widget selection. The
        pinned cards and widgets are computed live every time this view renders; nothing about
        the fleet is snapshotted into a dashboard.
      </p>

      {dashboardsQuery.isPending && (
        <p className="py-4 text-sm text-[var(--dim)]">Loading dashboards…</p>
      )}
      {dashboardsQuery.error && (
        <p className="py-4 text-sm" style={{ color: "var(--danger)" }}>
          Couldn&apos;t load dashboards. Reopen the Space to try again.
        </p>
      )}

      {dashboards.length > 0 && (
        <div className="flex flex-wrap items-center gap-1.5" role="group" aria-label="Saved dashboards">
          {dashboards.map((d) => (
            <button
              key={d.id}
              type="button"
              aria-pressed={selected?.id === d.id}
              aria-label={`Show dashboard: ${d.name}`}
              onClick={() => {
                setSelectedId(d.id);
                setConfirmDelete(false);
              }}
              className="rounded-full px-3.5 py-1.5 text-sm font-medium"
              style={
                selected?.id === d.id
                  ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
                  : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
              }
            >
              {d.name}
            </button>
          ))}
        </div>
      )}

      {selected && (
        <>
          <div className="flex flex-wrap items-center gap-2">
            <h2 className="text-lg font-semibold">{selected.name}</h2>
            <span className="text-xs text-[var(--dim)]">
              {selected.pinnedTaskIds.length} pinned · {selected.widgets.length} widget
              {selected.widgets.length === 1 ? "" : "s"} · updated {formatTime(selected.updatedAt)}
            </span>
            <span className="flex gap-1.5">
              <button
                type="button"
                onClick={() => startEdit(selected)}
                className="rounded-full border px-3 py-1 text-[13px] font-medium"
                style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
                aria-label={`Edit dashboard: ${selected.name}`}
              >
                Edit
              </button>
              {confirmDelete ? (
                <>
                  <button
                    type="button"
                    onClick={() => remove.mutate(selected.id)}
                    disabled={remove.isPending}
                    className="rounded-full px-3 py-1 text-[13px] font-semibold disabled:opacity-50"
                    style={{ background: "var(--danger)", color: "#2b0606", minHeight: "2.25rem" }}
                    aria-label={`Confirm delete dashboard: ${selected.name}`}
                  >
                    {remove.isPending ? "Deleting…" : "Confirm delete"}
                  </button>
                  <button
                    type="button"
                    onClick={() => setConfirmDelete(false)}
                    className="rounded-full border px-3 py-1 text-[13px]"
                    style={{ borderColor: "var(--border)", color: "var(--dim)", minHeight: "2.25rem" }}
                  >
                    Keep
                  </button>
                </>
              ) : (
                <button
                  type="button"
                  onClick={() => setConfirmDelete(true)}
                  className="rounded-full border px-3 py-1 text-[13px]"
                  style={{ borderColor: "var(--border)", color: "var(--danger)", minHeight: "2.25rem" }}
                  aria-label={`Delete dashboard: ${selected.name}`}
                >
                  Delete
                </button>
              )}
            </span>
          </div>
          <p className="text-[13px] text-[var(--dim)]">
            Deleting removes only this dashboard&apos;s config — the pinned programmes and their
            threads are untouched.
          </p>
          <DashboardRender dashboard={selected} onOpen={onOpen} />
        </>
      )}

      {dashboardsQuery.data && dashboards.length === 0 && (
        <p
          className="rounded-[var(--radius)] border border-dashed p-5 text-center text-sm text-[var(--dim)]"
          style={{ borderColor: "var(--border)" }}
        >
          No dashboards yet — build the first one below: name it, pin the programmes you watch,
          and pick the live widgets it should carry.
        </p>
      )}

      <form
        aria-label={editingId !== null ? "Edit dashboard" : "New dashboard"}
        className="rounded-[var(--radius)] border p-4"
        style={{ background: "var(--surface)", borderColor: "var(--border)" }}
        onSubmit={(e) => {
          e.preventDefault();
          if (!formName.trim()) {
            setFormError("Give the dashboard a name.");
            return;
          }
          if (formWidgets.length === 0) {
            setFormError("Pick at least one widget.");
            return;
          }
          setFormError("");
          save.mutate();
        }}
      >
        <h2 className="text-base font-semibold">
          {editingId !== null ? "Edit dashboard" : "New dashboard"}
        </h2>
        <label className="mt-3 flex flex-col gap-1 text-xs text-[var(--dim)]">
          Dashboard name
          <input
            {...FIELDS.saveDashboard.name}
            className="rounded-xl border px-3 py-2 text-base outline-none placeholder:text-[var(--dim)]"
            style={{ background: "var(--surface-2)", borderColor: "var(--border)", color: "var(--text)", minHeight: "2.5rem" }}
            placeholder="e.g. Morning watch"
            value={formName}
            onChange={(e) => setFormName(e.target.value)}
          />
        </label>

        <fieldset className="mt-4">
          <legend className="text-xs font-semibold text-[var(--dim)]">Widgets (computed live)</legend>
          <div className="mt-1.5 flex flex-wrap gap-1.5">
            {DASHBOARD_WIDGET_DEFS.map((w) => {
              const on = formWidgets.includes(w.key);
              return (
                <button
                  key={w.key}
                  type="button"
                  aria-pressed={on}
                  aria-label={`Widget: ${w.label} — ${w.blurb}`}
                  onClick={() => toggleWidget(w.key)}
                  className="rounded-full px-3 py-1.5 text-[13px] font-medium"
                  style={
                    on
                      ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
                      : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
                  }
                >
                  {w.label}
                </button>
              );
            })}
          </div>
        </fieldset>

        <fieldset className="mt-4">
          <legend className="text-xs font-semibold text-[var(--dim)]">
            Pinned programmes ({formPins.length} pinned)
          </legend>
          {tasksQuery.isPending && (
            <p className="mt-1.5 text-sm text-[var(--dim)]">Loading programmes…</p>
          )}
          <ul className="mt-1.5 flex max-h-64 flex-col gap-1 overflow-y-auto pr-1">
            {(tasksQuery.data?.tasks ?? []).map((t) => {
              const on = formPins.includes(t.id);
              return (
                <li key={t.id}>
                  <label
                    className="flex cursor-pointer items-center gap-2.5 rounded-lg border px-3 py-2 text-sm"
                    style={{
                      borderColor: on ? "var(--accent)" : "var(--border)",
                      background: "var(--surface-2)",
                      minHeight: "2.5rem",
                    }}
                  >
                    <input
                      type="checkbox"
                      checked={on}
                      onChange={() => togglePin(t.id)}
                      aria-label={`Pin programme: ${t.title}`}
                      className="h-4 w-4 shrink-0"
                    />
                    <span className="min-w-0">
                      <span className="block truncate font-medium">{t.title}</span>
                      <span className="block truncate text-xs text-[var(--dim)]">
                        {t.statusLine}
                      </span>
                    </span>
                  </label>
                </li>
              );
            })}
          </ul>
          {tasksQuery.data && tasksQuery.data.tasks.length === 0 && (
            <p className="mt-1.5 text-sm text-[var(--dim)]">
              No programmes to pin yet — a dashboard of widgets alone still works.
            </p>
          )}
        </fieldset>

        {formError && (
          <p className="mt-3 text-sm" style={{ color: "var(--danger)" }} role="alert">
            {formError}
          </p>
        )}
        {saveNote && (
          <p className="mt-3 text-sm" style={{ color: "var(--accent)" }} role="status">
            {saveNote}
          </p>
        )}
        <div className="mt-4 flex flex-wrap gap-2">
          <button
            type="submit"
            disabled={save.isPending}
            className="rounded-full px-4 py-2 text-sm font-semibold disabled:opacity-50"
            style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.5rem" }}
          >
            {save.isPending ? "Saving…" : editingId !== null ? "Save changes" : "Save dashboard"}
          </button>
          {editingId !== null && (
            <button
              type="button"
              onClick={resetForm}
              className="rounded-full border px-4 py-2 text-sm"
              style={{ borderColor: "var(--border)", color: "var(--dim)", minHeight: "2.5rem" }}
            >
              Cancel edit
            </button>
          )}
        </div>
      </form>
    </section>
  );
}

// — API surface (Wave 18) ————————————————————————————————————————————————
// The documented external-ingestion contract, rendered from getApiSurface
// so the page can never drift from what the server documents: the actions
// an external tool may call to log work, their arguments, a copyable
// example invocation per action, and the authentication model stated
// honestly (no token in Space data — see the server contract).

function CopyTextButton({ text, label }: { text: string; label: string }) {
  const [copied, setCopied] = useState(false);
  return (
    <button
      type="button"
      onClick={async () => {
        try {
          await navigator.clipboard.writeText(text);
          setCopied(true);
        } catch {
          setCopied(false);
        }
      }}
      className="rounded-full border px-3 py-1 text-[13px] font-medium"
      style={{ borderColor: "var(--border)", minHeight: "2rem" }}
      aria-label={label}
    >
      {copied ? "Copied ✓" : "Copy"}
    </button>
  );
}

function ApiView() {
  const q = useQuery({ queryKey: ["api-surface"], queryFn: () => api.getApiSurface({}) });
  const surface: ApiSurfaceData | undefined = q.data?.surface;
  return (
    <section aria-label="API surface" className="flex flex-col gap-4">
      {q.isPending && <p className="py-6 text-sm text-[var(--dim)]">Loading the API contract…</p>}
      {q.error && (
        <p className="py-6 text-sm" style={{ color: "var(--danger)" }}>
          Couldn&apos;t load the API contract. Reopen the Space to try again.
        </p>
      )}
      {surface && (
        <>
          <div
            className="rounded-[var(--radius)] border p-4"
            style={{ background: "var(--surface)", borderColor: "var(--border)" }}
            role="region"
            aria-label="Authentication model"
          >
            <h2 className="text-base font-semibold">Authentication model</h2>
            <p className="mt-2 text-sm font-medium leading-relaxed">{surface.authModel.summary}</p>
            <p className="mt-2 text-sm leading-relaxed text-[var(--dim)]">
              {surface.authModel.detail}
            </p>
            <div className="mt-3 flex flex-wrap gap-1.5">
              <span
                className="rounded-full px-2.5 py-1 text-xs font-bold"
                style={{ border: "1px solid var(--warn)", color: "var(--warn)" }}
              >
                Token stored in Space data: NO
              </span>
              <span
                className="rounded-full px-2.5 py-1 text-xs font-medium"
                style={{ border: "1px solid var(--border)", color: "var(--dim)" }}
              >
                Token check location: {surface.authModel.tokenCheckLocation}
              </span>
            </div>
          </div>

          <div
            className="rounded-[var(--radius)] border p-4"
            style={{ background: "var(--surface)", borderColor: "var(--border)" }}
            role="region"
            aria-label="Invocation envelope"
          >
            <h2 className="text-base font-semibold">How a call is made</h2>
            <p className="mt-2 text-sm leading-relaxed">{surface.invocation.envelope}</p>
            <div className="mt-3 mb-1.5 flex items-center gap-2">
              <span className="text-[13px] font-medium">Envelope example</span>
              <CopyTextButton
                text={surface.invocation.envelopeExampleJson}
                label="Copy the invocation envelope example"
              />
            </div>
            <pre
              className="overflow-auto whitespace-pre-wrap break-all rounded-xl border p-3 font-mono text-[11px] leading-relaxed"
              style={{ background: "var(--surface-2)", borderColor: "var(--border)" }}
              aria-label="Invocation envelope example JSON"
            >
              {surface.invocation.envelopeExampleJson}
            </pre>
            <p className="mt-2 text-[13px] leading-relaxed text-[var(--dim)]">
              {surface.invocation.note}
            </p>
          </div>

          <h2 className="text-base font-semibold">
            Ingestion actions{" "}
            <span className="text-sm font-normal text-[var(--dim)]">
              — contract generated {formatTime(surface.generatedAt)}
            </span>
          </h2>
          {surface.actions.map((a) => (
            <article
              key={a.name}
              className="rounded-[var(--radius)] border p-4"
              style={{ background: "var(--surface)", borderColor: "var(--border)" }}
              aria-label={`API action: ${a.name}`}
            >
              <h3 className="font-mono text-base font-bold">{a.name}</h3>
              <p className="mt-1.5 text-sm leading-relaxed">{a.purpose}</p>
              <div className="mt-3 overflow-x-auto">
                <table className="w-full min-w-[520px] border-collapse text-left text-sm" aria-label={`Arguments for ${a.name}`}>
                  <thead>
                    <tr style={{ borderBottom: "1px solid var(--border)" }}>
                      <th scope="col" className="py-2 pr-3 text-xs font-semibold text-[var(--dim)]">Argument</th>
                      <th scope="col" className="py-2 pr-3 text-xs font-semibold text-[var(--dim)]">Type</th>
                      <th scope="col" className="py-2 pr-3 text-xs font-semibold text-[var(--dim)]">Required</th>
                      <th scope="col" className="py-2 text-xs font-semibold text-[var(--dim)]">Notes</th>
                    </tr>
                  </thead>
                  <tbody>
                    {a.args.map((arg) => (
                      <tr key={arg.name} style={{ borderBottom: "1px solid var(--border)" }}>
                        <td className="py-2 pr-3 font-mono text-[13px] font-medium">{arg.name}</td>
                        <td className="py-2 pr-3 text-[13px] text-[var(--dim)]">{arg.type}</td>
                        <td className="py-2 pr-3">
                          <span
                            className="rounded-full px-2 py-0.5 text-[11px] font-bold"
                            style={
                              arg.required
                                ? { background: "var(--accent)", color: "var(--on-accent)" }
                                : { border: "1px solid var(--border)", color: "var(--dim)" }
                            }
                          >
                            {arg.required ? "REQUIRED" : "optional"}
                          </span>
                        </td>
                        <td className="py-2 text-[13px] leading-relaxed">{arg.description}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
              <p className="mt-2.5 text-[13px] text-[var(--dim)]">
                Returns <span className="font-mono text-[var(--text)]">{a.returns}</span>
              </p>
              <div className="mt-3 mb-1.5 flex items-center gap-2">
                <span className="text-[13px] font-medium">Example invocation</span>
                <CopyTextButton
                  text={a.exampleJson}
                  label={`Copy the example invocation for ${a.name}`}
                />
              </div>
              <pre
                className="overflow-auto whitespace-pre-wrap break-all rounded-xl border p-3 font-mono text-[11px] leading-relaxed"
                style={{ background: "var(--surface-2)", borderColor: "var(--border)" }}
                aria-label={`Example invocation for ${a.name}`}
              >
                {a.exampleJson}
              </pre>
            </article>
          ))}

          <div
            className="rounded-[var(--radius)] border p-4"
            style={{ background: "var(--surface)", borderColor: "var(--border)" }}
          >
            <h2 className="text-sm font-bold">Notes</h2>
            <ul className="mt-2 flex list-disc flex-col gap-1.5 pl-5 text-sm leading-relaxed text-[var(--dim)]">
              {surface.notes.map((n) => (
                <li key={n}>{n}</li>
              ))}
            </ul>
          </div>
        </>
      )}
    </section>
  );
}

// — Live activity ticker (Wave 21) ———————————————————————————————————————————
// A slim strip at the top of the fleet/list view streaming the fleet's
// latest call events: tool-call starts and completions, status changes and
// lane actions across every task, newest first, from getRecentActivity.
// It refreshes on the same push/poll beat as the list itself — the list's
// data stamp changing refetches it, and its own refetch interval matches
// the view's transport. Clicking an item opens that task at that entry.
type ActivityItem = ApiResponse<typeof api, "getRecentActivity">["items"][number];

function activityLabel(item: ActivityItem): string {
  if (item.kind === "tool_call") {
    const verb =
      item.toolStatus === "running" ? "started" : item.toolStatus === "error" ? "failed" : "completed";
    return `${item.toolName ?? "tool call"} ${verb}`;
  }
  if (item.kind === "lane_action") return "Lane action";
  if (item.kind === "edit") return "Code edit";
  return "Status change";
}

function activityDotColor(item: ActivityItem): string {
  if (item.kind === "tool_call") {
    if (item.toolStatus === "error") return "var(--danger)";
    if (item.toolStatus === "running") return "var(--warn)";
    return "var(--accent)";
  }
  if (item.kind === "edit") return "var(--accent)";
  return "var(--dim)";
}

function ActivityTicker({
  onOpen,
  transport,
  refreshKey,
}: {
  onOpen: (id: number, entryId?: number) => void;
  transport: Transport;
  refreshKey: string;
}) {
  const queryClient = useQueryClient();
  const q = useQuery({
    queryKey: ["recent-activity"],
    queryFn: () => api.getRecentActivity({}),
    refetchInterval: transport === "live" ? WATCHDOG_INTERVAL_MS : POLL_INTERVAL_MS,
  });
  useEffect(() => {
    if (refreshKey) void queryClient.invalidateQueries({ queryKey: ["recent-activity"] });
  }, [refreshKey, queryClient]);
  const items = q.data?.items ?? [];
  if (items.length === 0) return null;
  return (
    <section
      aria-label="Live fleet activity"
      className="mb-4 overflow-hidden rounded-[var(--radius)] border"
      style={{ background: "var(--surface)", borderColor: "var(--border)" }}
    >
      <div className="flex items-center gap-2 overflow-x-auto px-3 py-2">
        <span className="flex shrink-0 items-center gap-1.5 text-xs font-semibold text-[var(--dim)]">
          <span
            aria-hidden
            className="ath-presence-live inline-block h-2 w-2 rounded-full"
            style={{ background: "var(--accent)" }}
          />
          Live activity
        </span>
        {items.slice(0, 12).map((item, i) => (
          <button
            key={item.entryId}
            type="button"
            onClick={() => onOpen(item.taskId, item.entryId)}
            className="ath-ticker-item flex shrink-0 items-center gap-2 rounded-full border px-3 py-1.5 text-xs"
            style={{
              borderColor: "var(--border)",
              background: "var(--surface-2)",
              minHeight: "2rem",
              animationDelay: `${Math.min(i * 40, 400)}ms`,
            }}
            aria-label={`Open ${item.taskTitle}: ${activityLabel(item)}`}
            title={item.summary}
          >
            <span
              aria-hidden
              className="inline-block h-2 w-2 shrink-0 rounded-full"
              style={{ background: activityDotColor(item) }}
            />
            <span className="max-w-[150px] truncate font-semibold">{item.taskTitle}</span>
            <span className="text-[var(--dim)]">{activityLabel(item)}</span>
            <span className="tabular-nums text-[var(--dim)]">
              {formatClock(new Date(item.createdAt))}
            </span>
          </button>
        ))}
      </div>
    </section>
  );
}

function TaskListRow({
  task,
  spark,
  healthScore,
  onOpen,
  cursorActive,
}: {
  task: TaskSummary;
  spark: SparklineRow | undefined;
  healthScore: number | null;
  onOpen: (id: number) => void;
  cursorActive?: boolean;
}) {
  const rowRef = useRef<HTMLButtonElement>(null);
  // Keyboard cursor (Wave 23): keep the j/k-highlighted row in view.
  useEffect(() => {
    if (cursorActive) rowRef.current?.scrollIntoView({ block: "nearest" });
  }, [cursorActive]);
  return (
    <li>
      <button
        ref={rowRef}
        type="button"
        onClick={() => onOpen(task.id)}
        className={`block w-full rounded-[var(--radius)] border p-4 text-left transition-colors${cursorActive ? " ath-kbd-cursor" : ""}`}
        style={{ background: "var(--surface)", borderColor: "var(--border)" }}
        aria-label={`Open task: ${task.title}`}
        aria-current={cursorActive || undefined}
      >
        <div className="flex items-start justify-between gap-3">
          <span className="flex min-w-0 items-center gap-2">
            <PresenceDot status={task.status} liveness={task.liveness} />
            <HoverCard
              card={<TaskHoverContent task={task} healthScore={healthScore} />}
              cardLabel={`Details for task ${task.title}`}
            >
              <h2 className="min-w-0 text-base font-semibold leading-snug">{task.title}</h2>
            </HoverCard>
          </span>
          <span className="ath-data shrink-0 text-xs text-[var(--dim)]">
            #{task.id} · {formatTime(task.updatedAt)}
          </span>
        </div>
        <div className="mt-1.5">
          <StatusLine status={task.status} line={task.statusLine} manual={task.statusManual} />
        </div>
        <LivenessBadge liveness={task.liveness} />
        <TrackerConflictBadge trackerSync={task.trackerSync} />
        {task.currentActivity && (
          <p className="mt-2 flex items-center gap-2 text-[13px] font-medium" style={{ color: "var(--warn)" }}>
            <PulsingDot />
            <span className="min-w-0">
              Currently running: <span className="ath-data">{task.currentActivity.toolName}</span> —{" "}
              <span className="font-normal">{task.currentActivity.summary}</span>{" "}
              · <LiveElapsed startedAt={task.currentActivity.startedAt} />
            </span>
          </p>
        )}
        <p className="mt-2 line-clamp-2 text-sm text-[var(--dim)]">{task.promptPreview}</p>
        <p className="ath-data mt-2 text-xs text-[var(--dim)]">
          Last activity {formatTime(task.lastActivityAt)} · updated {formatTime(task.updatedAt)}
        </p>
        <WaveProgress task={task} />
        <SparklinePair spark={spark} />
      </button>
    </li>
  );
}

// — Wave 24: Kanban board ———————————————————————————————————————————————————
// Programmes in four status lanes. A drag (or the per-card move menu) is a
// REAL status request: the drop calls setTaskStatus, the card waits in the
// target lane marked "Saving…" until the refreshed list confirms the new
// status from the server, and a failure clears the pending move — the card
// falls back to its original lane — with an error toast. Nothing here ever
// moves a card cosmetically. Dropping into Done goes through a confirm
// step first, because setTaskStatus is a manual override: a programme is
// only complete when every wave is ticked.
const BOARD_COLUMNS: { status: TaskStatus; label: string }[] = [
  { status: "running", label: "Running" },
  { status: "blocked", label: "Blocked" },
  { status: "waiting", label: "Waiting" },
  { status: "done", label: "Done" },
];

function BoardCard({
  task,
  saving,
  onOpen,
  onMove,
  onDragTrackStart,
  onDragTrackEnd,
}: {
  task: TaskSummary;
  saving: boolean;
  onOpen: (id: number) => void;
  onMove: (task: TaskSummary, to: TaskStatus) => void;
  onDragTrackStart: (id: number) => void;
  onDragTrackEnd: () => void;
}) {
  return (
    <li>
      <article
        draggable={!saving}
        onDragStart={(e) => {
          e.dataTransfer.setData("text/plain", String(task.id));
          e.dataTransfer.effectAllowed = "move";
          onDragTrackStart(task.id);
        }}
        onDragEnd={onDragTrackEnd}
        className="rounded-xl border p-3"
        style={{
          background: "var(--surface-2)",
          borderColor: "var(--border)",
          opacity: saving ? 0.65 : 1,
          cursor: saving ? "wait" : "grab",
        }}
        aria-label={`Programme card: ${task.title}, status ${task.status}${saving ? ", move saving" : ""}. Drag to another column, or use the move menu.`}
      >
        <div className="flex items-start justify-between gap-2">
          <button
            type="button"
            onClick={() => onOpen(task.id)}
            className="min-w-0 text-left text-sm font-semibold leading-snug underline-offset-2 hover:underline"
            style={{ minHeight: "2rem" }}
            aria-label={`Open task: ${task.title}`}
          >
            <span className="line-clamp-2">{task.title}</span>
          </button>
          <span className="ath-data shrink-0 text-[11px] text-[var(--dim)]">#{task.id}</span>
        </div>
        <div className="mt-1">
          <StatusLine status={task.status} line={task.statusLine} manual={task.statusManual} />
        </div>
        <p className="ath-data mt-1.5 text-[11px] text-[var(--dim)]">
          {task.wavesDone}/{task.waveTotal} waves · {task.entryCount}{" "}
          {task.entryCount === 1 ? "entry" : "entries"} · updated {formatTime(task.updatedAt)}
        </p>
        {saving ? (
          <p className="mt-2 text-xs font-medium" style={{ color: "var(--warn)" }} role="status">
            Saving — waiting for the server to confirm…
          </p>
        ) : (
          <label className="mt-2 flex items-center gap-2 text-xs text-[var(--dim)]">
            <span className="sr-only">Move {task.title} to another column</span>
            <select
              aria-label={`Move "${task.title}" to another column`}
              value=""
              onChange={(e) => {
                if (e.target.value) onMove(task, e.target.value as TaskStatus);
              }}
              className="w-full rounded-lg border px-2 py-1 text-xs"
              style={{
                background: "var(--surface)",
                borderColor: "var(--border)",
                color: "var(--text)",
                minHeight: "2rem",
              }}
            >
              <option value="" disabled>
                Move to…
              </option>
              {BOARD_COLUMNS.filter((c) => c.status !== task.status).map((c) => (
                <option key={c.status} value={c.status}>
                  {c.label}
                </option>
              ))}
            </select>
          </label>
        )}
      </article>
    </li>
  );
}

function BoardView({
  tasks,
  onOpen,
  onNotify,
}: {
  tasks: TaskSummary[];
  onOpen: (id: number) => void;
  onNotify: (message: string, kind: ToastKind) => void;
}) {
  const queryClient = useQueryClient();
  const [overStatus, setOverStatus] = useState<TaskStatus | null>(null);
  const [dragTaskId, setDragTaskId] = useState<number | null>(null);
  const [pendingMove, setPendingMove] = useState<{ taskId: number; to: TaskStatus } | null>(null);
  const [confirmDoneTask, setConfirmDoneTask] = useState<TaskSummary | null>(null);

  // The pending move clears only when the refreshed list shows the task at
  // its target status — the server confirming is what settles the card.
  useEffect(() => {
    if (!pendingMove) return;
    const t = tasks.find((x) => x.id === pendingMove.taskId);
    if (t && t.status === pendingMove.to) setPendingMove(null);
  }, [tasks, pendingMove]);

  const move = useMutation({
    mutationFn: async (args: { taskId: number; status: TaskStatus }) =>
      await api.setTaskStatus(args),
    onSuccess: (_result, args) => {
      const t = tasks.find((x) => x.id === args.taskId);
      onNotify(
        `Status set to ${args.status.toUpperCase()} — "${t?.title ?? "Programme"}" is recorded in its thread as a status entry.`,
        "success",
      );
    },
    onError: (e, args) => {
      const t = tasks.find((x) => x.id === args.taskId);
      setPendingMove(null);
      onNotify(
        `Couldn't move "${t?.title ?? "that programme"}" to ${args.status.toUpperCase()} — it stays in its original column. ${e instanceof Error ? e.message : "Try again."}`,
        "block",
      );
    },
    onSettled: () => {
      queryClient.invalidateQueries({ queryKey: ["tasks"] });
    },
  });

  const requestMove = (task: TaskSummary, to: TaskStatus) => {
    if (move.isPending || pendingMove) return;
    if (to === task.status) return;
    if (to === "done") {
      setConfirmDoneTask(task);
      return;
    }
    setPendingMove({ taskId: task.id, to });
    move.mutate({ taskId: task.id, status: to });
  };

  const confirmDone = () => {
    const task = confirmDoneTask;
    if (!task) return;
    setConfirmDoneTask(null);
    setPendingMove({ taskId: task.id, to: "done" });
    move.mutate({ taskId: task.id, status: "done" });
  };

  useEffect(() => {
    if (!confirmDoneTask) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") setConfirmDoneTask(null);
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [confirmDoneTask]);

  const statusOf = (t: TaskSummary): TaskStatus =>
    pendingMove?.taskId === t.id ? pendingMove.to : t.status;

  return (
    <div>
      <p className="mb-3 text-sm text-[var(--dim)]">
        Drag a card to another column — or use its move menu — and the move is sent as a real
        status request. The card settles only where the server confirms; a failed move returns it
        to its original column. Every move is recorded as a status entry in the programme&apos;s
        thread.
      </p>
      <div className="grid grid-cols-1 gap-3 sm:grid-cols-2 xl:grid-cols-4">
        {BOARD_COLUMNS.map((col) => {
          const colTasks = tasks.filter((t) => statusOf(t) === col.status);
          const isOver = overStatus === col.status;
          return (
            <section
              key={col.status}
              aria-label={`${col.label} column, ${colTasks.length} ${colTasks.length === 1 ? "programme" : "programmes"}`}
              className={`rounded-[var(--radius)] border p-3 ${isOver ? "ath-board-over" : ""}`}
              style={{
                background: "var(--surface)",
                borderColor: isOver ? statusColor(col.status) : "var(--border)",
                borderTop: `3px solid ${statusColor(col.status)}`,
                minHeight: "10rem",
              }}
              onDragOver={(e) => {
                e.preventDefault();
                e.dataTransfer.dropEffect = "move";
                setOverStatus(col.status);
              }}
              onDragLeave={() => setOverStatus((s) => (s === col.status ? null : s))}
              onDrop={(e) => {
                e.preventDefault();
                setOverStatus(null);
                const raw = e.dataTransfer.getData("text/plain");
                const id = Number(raw) || dragTaskId;
                setDragTaskId(null);
                if (!id) return;
                const task = tasks.find((t) => t.id === id);
                if (task) requestMove(task, col.status);
              }}
            >
              <h2 className="flex items-center gap-2 text-sm font-semibold">
                <span
                  aria-hidden
                  className="inline-block h-2 w-2 rounded-full"
                  style={{ background: statusColor(col.status) }}
                />
                {col.label}
                <span className="ath-data text-xs font-normal text-[var(--dim)]">{colTasks.length}</span>
              </h2>
              {colTasks.length === 0 ? (
                <p className="mt-3 text-[13px] text-[var(--dim)]">
                  No programmes here — drop one in, or move it from its card menu.
                </p>
              ) : (
                <ul className="mt-3 flex flex-col gap-2.5">
                  {colTasks.map((task) => (
                    <BoardCard
                      key={task.id}
                      task={task}
                      saving={pendingMove?.taskId === task.id}
                      onOpen={onOpen}
                      onMove={requestMove}
                      onDragTrackStart={setDragTaskId}
                      onDragTrackEnd={() => {
                        setDragTaskId(null);
                        setOverStatus(null);
                      }}
                    />
                  ))}
                </ul>
              )}
            </section>
          );
        })}
      </div>

      {confirmDoneTask && (
        <div
          className="fixed inset-0 z-40 flex items-end justify-center p-4 pb-safe sm:items-center"
          style={{ background: "rgba(0, 0, 0, 0.55)" }}
          role="alertdialog"
          aria-modal="true"
          aria-labelledby="ath-board-done-title"
          aria-describedby="ath-board-done-desc"
          onClick={() => setConfirmDoneTask(null)}
        >
          <div
            className="w-full max-w-md rounded-[var(--radius)] border p-5"
            style={{ background: "var(--surface)", borderColor: "var(--border)" }}
            onClick={(e) => e.stopPropagation()}
          >
            <h2 id="ath-board-done-title" className="text-lg font-semibold leading-snug">
              Set “{confirmDoneTask.title}” to Done?
            </h2>
            <p id="ath-board-done-desc" className="mt-2 text-sm leading-relaxed text-[var(--dim)]">
              A programme is only complete when every wave is ticked — this one has{" "}
              {confirmDoneTask.wavesDone} of {confirmDoneTask.waveTotal}{" "}
              {confirmDoneTask.waveTotal === 1 ? "wave" : "waves"} ticked. Setting Done here sets a
              manual status override: the status line keeps showing the wave counts, and the change
              is recorded as a status entry in the task&apos;s thread.
            </p>
            <div className="mt-4 flex flex-wrap justify-end gap-2">
              <button
                type="button"
                onClick={() => setConfirmDoneTask(null)}
                className="rounded-full border px-4 py-2 text-sm font-medium"
                style={{ borderColor: "var(--border)", minHeight: "2.5rem" }}
              >
                Cancel
              </button>
              <button
                type="button"
                autoFocus
                onClick={confirmDone}
                className="rounded-full px-4 py-2 text-sm font-semibold"
                style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.5rem" }}
              >
                Set Done — manual override
              </button>
            </div>
          </div>
        </div>
      )}
    </div>
  );
}

function TaskList({
  onOpen,
  onNew,
  onCommission,
  onOpenPalette,
  onNotify,
  viewRequest,
  upliftRequest,
  shortcutsSuspended,
  viewPrefs,
  onViewPrefsChange,
  prefsPersisted,
}: {
  onOpen: (id: number, entryId?: number) => void;
  onNew: () => void;
  onCommission: () => void;
  onOpenPalette: () => void;
  onNotify: (message: string, kind: ToastKind) => void;
  viewRequest: { view: ListView; nonce: number } | null;
  upliftRequest: { sessionId: string; nonce: number } | null;
  shortcutsSuspended: boolean;
  viewPrefs: ViewPrefs;
  onViewPrefsChange: (next: ViewPrefs) => void;
  prefsPersisted: boolean;
}) {
  const [listView, setListView] = useState<ListView>("programmes");
  const [showDisplay, setShowDisplay] = useState(false);
  const [headerSearch, setHeaderSearch] = useState("");
  const [searchSeed, setSearchSeed] = useState("");
  // Glance mode: a manual override wins; with no override it auto-applies
  // at narrow (phone) widths and stays off on wide screens.
  const [glanceOverride, setGlanceOverride] = useState<boolean | null>(null);
  const [narrow, setNarrow] = useState<boolean>(
    () => typeof window !== "undefined" && window.matchMedia("(max-width: 640px)").matches,
  );
  useEffect(() => {
    const mq = window.matchMedia("(max-width: 640px)");
    const onChange = (e: MediaQueryListEvent) => setNarrow(e.matches);
    mq.addEventListener("change", onChange);
    return () => mq.removeEventListener("change", onChange);
  }, []);
  const glance = glanceOverride ?? narrow;
  // Command-palette navigation: a view request from the palette switches
  // the tab and drops glance mode so the requested view is what lands.
  useEffect(() => {
    if (viewRequest) {
      setListView(viewRequest.view);
      setGlanceOverride(false);
    }
  }, [viewRequest]);
  // Fleet-wide push subscription: any task change anywhere re-reads the list
  // the moment it lands. Polling stays as the fallback (and a slow watchdog
  // while live) — see useLiveUpdates.
  const { transport, noteDataStamp } = useLiveUpdates({});
  const tasks = useQuery({
    queryKey: ["tasks"],
    queryFn: () => api.listTasks({}),
    refetchInterval: transport === "live" ? WATCHDOG_INTERVAL_MS : POLL_INTERVAL_MS,
  });
  const sparklines = useQuery({
    queryKey: ["sparklines"],
    queryFn: () => api.getSparklines({}),
    refetchInterval: transport === "live" ? WATCHDOG_INTERVAL_MS : POLL_INTERVAL_MS,
  });
  const sparkByTask = new Map((sparklines.data?.tasks ?? []).map((s) => [s.taskId, s]));
  const fleetHealth = useQuery({
    queryKey: ["fleet-health"],
    queryFn: () => api.getFleetHealth({}),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const healthByTask = new Map(
    (fleetHealth.data?.rows ?? []).map((r) => [r.taskId, r.healthScore]),
  );
  const data = tasks.data;
  // Report real data changes so the live channel can prove (or lose) itself.
  const listStamp = data
    ? data.tasks.map((t) => `${t.id}:${t.updatedAt}:${t.entryCount}:${t.statusLine}`).join("|")
    : "";
  useEffect(() => {
    if (listStamp) noteDataStamp(listStamp);
  }, [listStamp, noteDataStamp]);
  // Toast on landings and blocks (Wave 21): each refreshed list is compared
  // against the previous render's snapshot — a wave count that went up, a
  // task that newly reads blocked, or a task that newly completed. The
  // first load only seeds the snapshot, so opening the Space never
  // replays history as notifications.
  const prevTasksRef = useRef<Map<number, { wavesDone: number; status: TaskStatus }> | null>(null);
  useEffect(() => {
    if (!data) return;
    const prev = prevTasksRef.current;
    prevTasksRef.current = new Map(
      data.tasks.map((t) => [t.id, { wavesDone: t.wavesDone, status: t.status }]),
    );
    if (!prev) return;
    for (const t of data.tasks) {
      const before = prev.get(t.id);
      if (!before) continue;
      if (t.status === "blocked" && before.status !== "blocked") {
        onNotify(`Blocked — "${t.title}": ${t.statusLine}`, "block");
      } else if (t.status === "done" && before.status !== "done") {
        onNotify(`Programme complete — "${t.title}" has ticked every wave.`, "success");
      } else if (t.wavesDone > before.wavesDone) {
        onNotify(
          `Wave landed — "${t.title}": ${t.wavesDone} of ${t.waveTotal} waves ticked.`,
          "success",
        );
      }
    }
  }, [data, onNotify]);
  // Keyboard cursor for the programme list (Wave 23): j/k move, Enter
  // opens. Only live on the programmes tab in full view, never while
  // typing or while a dialog (palette / shortcuts) is up — the App-level
  // handler owns the rest of the shortcut map.
  const [cursor, setCursor] = useState(0);
  const taskCount = data?.tasks.length ?? 0;
  useEffect(() => {
    setCursor(0);
  }, [listView]);
  useEffect(() => {
    if (cursor > 0 && cursor >= taskCount) setCursor(Math.max(0, taskCount - 1));
  }, [cursor, taskCount]);
  useEffect(() => {
    if (listView !== "programmes" || glance || shortcutsSuspended) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.metaKey || e.ctrlKey || e.altKey || isTypingTarget(e.target)) return;
      const items = tasks.data?.tasks ?? [];
      if (items.length === 0) return;
      if (e.key === "j") {
        e.preventDefault();
        setCursor((c) => Math.min(c + 1, items.length - 1));
      } else if (e.key === "k") {
        e.preventDefault();
        setCursor((c) => Math.max(c - 1, 0));
      } else if (e.key === "Enter") {
        // A focused button or link keeps its native Enter behaviour.
        if (
          e.target instanceof HTMLElement &&
          (e.target.tagName === "BUTTON" || e.target.tagName === "A")
        )
          return;
        const task = items[cursor];
        if (task) {
          e.preventDefault();
          onOpen(task.id);
        }
      }
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [listView, glance, shortcutsSuspended, tasks.data, cursor, onOpen]);
  const now = useNow();
  const updatedAt = tasks.dataUpdatedAt ? new Date(tasks.dataUpdatedAt) : null;
  const staleSecs = updatedAt ? Math.max(0, Math.round((now - updatedAt.getTime()) / 1000)) : null;

  return (
    <main className={`mx-auto w-full px-4 pb-10 ${listView === "board" ? "max-w-6xl" : listView === "telemetry" || listView === "dashboards" || listView === "api" || listView === "uplift" || listView === "ide" ? "max-w-5xl" : "max-w-3xl"}`}>
      <div className="flex flex-wrap items-end justify-between gap-3 pb-4 pt-6">
        <div className="min-w-[220px] flex-1">
          <h1 className="text-2xl font-semibold leading-tight">
            {glance
              ? "Glance"
              : listView === "board"
                ? "Board"
              : listView === "telemetry"
                ? "Fleet telemetry"
                : listView === "fleet"
                  ? "Fleet"
                  : listView === "search"
                    ? "Search"
                    : listView === "enterprise"
                      ? "Enterprise"
                      : listView === "timeline"
                        ? "Timeline"
                        : listView === "anomalies"
                          ? "Anomalies"
                          : listView === "dependencies"
                            ? "Dependencies"
                            : listView === "approvals"
                              ? "Approvals"
                              : listView === "budgets"
                                ? "Budgets"
                                : listView === "digest"
                                  ? "Digest"
                                  : listView === "verify"
                                    ? "Verify"
                                    : listView === "decisions"
                                      ? "Decisions"
                                      : listView === "health"
                                        ? "Health"
                                        : listView === "bushealth"
                                          ? "Bus & Health"
                                          : listView === "bridges"
                                          ? "Bridges"
                                          : listView === "subscriptions"
                                            ? "Subscriptions"
                                            : listView === "patterns"
                                              ? "Patterns"
                                              : listView === "dashboards"
                                                ? "Dashboards"
                                                : listView === "templates"
                                                  ? "Templates"
                                                  : listView === "commands"
                                                    ? "Commands"
                                                    : listView === "uplift"
                                                      ? "Uplift"
                                                      : listView === "ide"
                                                        ? "IDE"
                                                        : listView === "api"
                                                      ? "API surface"
                                                      : "Programmes"}
          </h1>
          {!glance && (
            <>
              <p className="mt-1 text-sm text-[var(--dim)]">
                Omega Prime — every prompt, followed from the raw ask to the last ticked
                wave.
              </p>
              <p className="mt-1 flex items-center gap-1.5 text-xs text-[var(--dim)]" aria-live="polite">
                <TransportBadge transport={transport} />
                last updated {updatedAt ? formatClock(updatedAt) : "…"}
                {staleSecs !== null && staleSecs > 6 ? ` (${staleSecs}s ago)` : ""}
                {" · "}entries appear as sessions report them
              </p>
            </>
          )}
        </div>
        <div className="flex shrink-0 gap-2">
          <button
            type="button"
            onClick={onOpenPalette}
            aria-label="Open command palette (Control or Command K)"
            className="rounded-full px-4 py-2 text-sm font-medium"
            style={{ border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.5rem" }}
          >
            ⌘K Commands
          </button>
          <button
            type="button"
            aria-pressed={showDisplay}
            aria-expanded={showDisplay}
            aria-label="Display settings: density, text size and entry times"
            onClick={() => setShowDisplay((v) => !v)}
            className="rounded-full px-4 py-2 text-sm font-medium"
            style={
              showDisplay
                ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.5rem" }
                : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.5rem" }
            }
          >
            Display
          </button>
          <button
            type="button"
            aria-pressed={glance}
            onClick={() => setGlanceOverride(!glance)}
            className="rounded-full px-4 py-2 text-sm font-medium"
            style={
              glance
                ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.5rem" }
                : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.5rem" }
            }
          >
            {glance ? "Full view" : "Glance"}
          </button>
          {!glance && (
            <>
              <button
                type="button"
                onClick={onCommission}
                aria-label="Start a task: commission a new programme for main-seat pickup"
                className="rounded-full px-4 py-2 text-sm font-semibold"
                style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.5rem" }}
              >
                Start a task
              </button>
              <button
                type="button"
                onClick={onNew}
                className="rounded-full px-4 py-2 text-sm font-medium"
                style={{ border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.5rem" }}
              >
                + New prompt
              </button>
            </>
          )}
        </div>
      </div>

      {showDisplay && (
        <div className="mb-3">
          <DisplaySettings
            prefs={viewPrefs}
            onChange={onViewPrefsChange}
            persisted={prefsPersisted}
          />
        </div>
      )}

      {!glance && (
        <ActivityTicker onOpen={onOpen} transport={transport} refreshKey={listStamp} />
      )}

      {!glance && (
      <form
        className="mb-3 flex gap-2"
        aria-label="Global search"
        onSubmit={(e) => {
          e.preventDefault();
          if (!headerSearch.trim()) return;
          setSearchSeed(headerSearch.trim());
          setListView("search");
        }}
      >
        <label htmlFor="header-search" className="sr-only">
          Search all entries
        </label>
        <input
          id="header-search"
          className="min-w-0 flex-1 rounded-full border px-4 py-2 text-sm outline-none placeholder:text-[var(--dim)]"
          style={{ background: "var(--surface)", borderColor: "var(--border)", minHeight: "2.5rem" }}
          placeholder="Search all entries, tool calls and summaries…"
          value={headerSearch}
          onChange={(e) => setHeaderSearch(e.target.value)}
        />
        <button
          type="submit"
          className="shrink-0 rounded-full border px-4 py-2 text-sm font-medium"
          style={{ borderColor: "var(--border)", minHeight: "2.5rem" }}
        >
          Search
        </button>
      </form>
      )}

      {!glance && (
      <div className="mb-4 flex flex-wrap gap-1.5" role="tablist" aria-label="Task list views">
        <button
          type="button"
          role="tab"
          aria-selected={listView === "programmes"}
          onClick={() => setListView("programmes")}
          className="rounded-full px-3.5 py-1.5 text-sm font-medium"
          style={
            listView === "programmes"
              ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
              : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
          }
        >
          Programmes
        </button>
        <button
          type="button"
          role="tab"
          aria-selected={listView === "board"}
          onClick={() => setListView("board")}
          className="rounded-full px-3.5 py-1.5 text-sm font-medium"
          style={
            listView === "board"
              ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
              : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
          }
        >
          Board
        </button>
        <button
          type="button"
          role="tab"
          aria-selected={listView === "fleet"}
          onClick={() => setListView("fleet")}
          className="rounded-full px-3.5 py-1.5 text-sm font-medium"
          style={
            listView === "fleet"
              ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
              : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
          }
        >
          Fleet
        </button>
        <button
          type="button"
          role="tab"
          aria-selected={listView === "telemetry"}
          onClick={() => setListView("telemetry")}
          className="rounded-full px-3.5 py-1.5 text-sm font-medium"
          style={
            listView === "telemetry"
              ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
              : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
          }
        >
          Fleet telemetry
        </button>
        <button
          type="button"
          role="tab"
          aria-selected={listView === "search"}
          onClick={() => setListView("search")}
          className="rounded-full px-3.5 py-1.5 text-sm font-medium"
          style={
            listView === "search"
              ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
              : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
          }
        >
          Search
        </button>
        <button
          type="button"
          role="tab"
          aria-selected={listView === "enterprise"}
          onClick={() => setListView("enterprise")}
          className="rounded-full px-3.5 py-1.5 text-sm font-medium"
          style={
            listView === "enterprise"
              ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
              : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
          }
        >
          Enterprise
        </button>
        <button
          type="button"
          role="tab"
          aria-selected={listView === "timeline"}
          onClick={() => setListView("timeline")}
          className="rounded-full px-3.5 py-1.5 text-sm font-medium"
          style={
            listView === "timeline"
              ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
              : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
          }
        >
          Timeline
        </button>
        <button
          type="button"
          role="tab"
          aria-selected={listView === "anomalies"}
          onClick={() => setListView("anomalies")}
          className="rounded-full px-3.5 py-1.5 text-sm font-medium"
          style={
            listView === "anomalies"
              ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
              : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
          }
        >
          Anomalies
        </button>
        <button
          type="button"
          role="tab"
          aria-selected={listView === "dependencies"}
          onClick={() => setListView("dependencies")}
          className="rounded-full px-3.5 py-1.5 text-sm font-medium"
          style={
            listView === "dependencies"
              ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
              : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
          }
        >
          Dependencies
        </button>
        <button
          type="button"
          role="tab"
          aria-selected={listView === "approvals"}
          onClick={() => setListView("approvals")}
          className="rounded-full px-3.5 py-1.5 text-sm font-medium"
          style={
            listView === "approvals"
              ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
              : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
          }
        >
          Approvals
        </button>
        <button
          type="button"
          role="tab"
          aria-selected={listView === "budgets"}
          onClick={() => setListView("budgets")}
          className="rounded-full px-3.5 py-1.5 text-sm font-medium"
          style={
            listView === "budgets"
              ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
              : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
          }
        >
          Budgets
        </button>
        <button
          type="button"
          role="tab"
          aria-selected={listView === "digest"}
          onClick={() => setListView("digest")}
          className="rounded-full px-3.5 py-1.5 text-sm font-medium"
          style={
            listView === "digest"
              ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
              : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
          }
        >
          Digest
        </button>
        <button
          type="button"
          role="tab"
          aria-selected={listView === "verify"}
          onClick={() => setListView("verify")}
          className="rounded-full px-3.5 py-1.5 text-sm font-medium"
          style={
            listView === "verify"
              ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
              : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
          }
        >
          Verify
        </button>
        <button
          type="button"
          role="tab"
          aria-selected={listView === "decisions"}
          onClick={() => setListView("decisions")}
          className="rounded-full px-3.5 py-1.5 text-sm font-medium"
          style={
            listView === "decisions"
              ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
              : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
          }
        >
          Decisions
        </button>
        <button
          type="button"
          role="tab"
          aria-selected={listView === "health"}
          onClick={() => setListView("health")}
          className="rounded-full px-3.5 py-1.5 text-sm font-medium"
          style={
            listView === "health"
              ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
              : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
          }
        >
          Health
        </button>
        <button
          type="button"
          role="tab"
          aria-selected={listView === "bushealth"}
          onClick={() => setListView("bushealth")}
          className="rounded-full px-3.5 py-1.5 text-sm font-medium"
          style={
            listView === "bushealth"
              ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
              : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
          }
        >
          Bus &amp; Health
        </button>
        <button
          type="button"
          role="tab"
          aria-selected={listView === "bridges"}
          onClick={() => setListView("bridges")}
          className="rounded-full px-3.5 py-1.5 text-sm font-medium"
          style={
            listView === "bridges"
              ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
              : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
          }
        >
          Bridges
        </button>
        <button
          type="button"
          role="tab"
          aria-selected={listView === "subscriptions"}
          onClick={() => setListView("subscriptions")}
          className="rounded-full px-3.5 py-1.5 text-sm font-medium"
          style={
            listView === "subscriptions"
              ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
              : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
          }
        >
          Subscriptions
        </button>
        <button
          type="button"
          role="tab"
          aria-selected={listView === "patterns"}
          onClick={() => setListView("patterns")}
          className="rounded-full px-3.5 py-1.5 text-sm font-medium"
          style={
            listView === "patterns"
              ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
              : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
          }
        >
          Patterns
        </button>
        <button
          type="button"
          role="tab"
          aria-selected={listView === "dashboards"}
          onClick={() => setListView("dashboards")}
          className="rounded-full px-3.5 py-1.5 text-sm font-medium"
          style={
            listView === "dashboards"
              ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
              : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
          }
        >
          Dashboards
        </button>
        <button
          type="button"
          role="tab"
          aria-selected={listView === "templates"}
          onClick={() => setListView("templates")}
          className="rounded-full px-3.5 py-1.5 text-sm font-medium"
          style={
            listView === "templates"
              ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
              : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
          }
        >
          Templates
        </button>
        <button
          type="button"
          role="tab"
          aria-selected={listView === "commands"}
          onClick={() => setListView("commands")}
          className="rounded-full px-3.5 py-1.5 text-sm font-medium"
          style={
            listView === "commands"
              ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
              : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
          }
        >
          Commands
        </button>
        <button
          type="button"
          role="tab"
          aria-selected={listView === "uplift"}
          onClick={() => setListView("uplift")}
          className="rounded-full px-3.5 py-1.5 text-sm font-medium"
          style={
            listView === "uplift"
              ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
              : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
          }
        >
          Uplift
        </button>
        <button
          type="button"
          role="tab"
          aria-selected={listView === "ide"}
          onClick={() => setListView("ide")}
          className="rounded-full px-3.5 py-1.5 text-sm font-medium"
          style={
            listView === "ide"
              ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
              : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
          }
        >
          IDE
        </button>
        <button
          type="button"
          role="tab"
          aria-selected={listView === "api"}
          onClick={() => setListView("api")}
          className="rounded-full px-3.5 py-1.5 text-sm font-medium"
          style={
            listView === "api"
              ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }
              : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2.25rem" }
          }
        >
          API
        </button>
      </div>
      )}

      <div key={glance ? "glance" : listView} className="ath-view-enter">
      {glance ? (
        <GlanceView onOpen={onOpen} />
      ) : listView === "patterns" ? (
        <PatternsView onOpen={onOpen} />
      ) : listView === "dashboards" ? (
        <DashboardsView onOpen={onOpen} />
      ) : listView === "api" ? (
        <ApiView />
      ) : listView === "commands" ? (
        <CommandsView />
      ) : listView === "uplift" ? (
        <UpliftView
          requestedSessionId={upliftRequest?.sessionId ?? null}
          requestNonce={upliftRequest?.nonce}
        />
      ) : listView === "ide" ? (
        <IdeView />
      ) : listView === "bridges" ? (
        <BridgesView />
      ) : listView === "subscriptions" ? (
        <SubscriptionsView />
      ) : listView === "health" ? (
        <HealthView onOpen={onOpen} />
      ) : listView === "bushealth" ? (
        <BusHealthView onOpen={onOpen} onToast={onNotify} />
      ) : listView === "decisions" ? (
        <DecisionsView onOpen={onOpen} />
      ) : listView === "verify" ? (
        <VerifyView onOpen={onOpen} />
      ) : listView === "digest" ? (
        <DigestView onOpen={onOpen} />
      ) : listView === "budgets" ? (
        <BudgetsView onOpen={onOpen} />
      ) : listView === "approvals" ? (
        <ApprovalsView onOpen={onOpen} />
      ) : listView === "anomalies" ? (
        <AnomaliesView onOpen={onOpen} />
      ) : listView === "dependencies" ? (
        <DependenciesView onOpen={onOpen} />
      ) : listView === "telemetry" ? (
        <FleetTelemetryView onOpen={onOpen} />
      ) : listView === "fleet" ? (
        <>
          <FleetCommandView onOpen={onOpen} />
          <BusPanel />
          <SelfAuditPanel />
        </>
      ) : listView === "templates" ? (
        <TemplatesView />
      ) : listView === "search" ? (
        <SearchView onOpen={onOpen} initialQuery={searchSeed} />
      ) : listView === "timeline" ? (
        <FleetTimelineView onOpen={onOpen} />
      ) : listView === "enterprise" ? (
        <EnterpriseView
          viewPrefs={viewPrefs}
          onViewPrefsChange={onViewPrefsChange}
          prefsPersisted={prefsPersisted}
        />
      ) : listView === "board" ? (
        tasks.isPending ? (
          <BoardSkeleton />
        ) : tasks.error ? (
          <SceneState
            glyph="alert"
            danger
            title="The board couldn't load"
            line="The programme list didn't come back, so no lane can be drawn. Nothing was changed — retry the load."
            actionLabel="Retry"
            onAction={() => tasks.refetch()}
          />
        ) : data && data.tasks.length === 0 ? (
          <SceneState
            glyph="inbox"
            title="No prompts tracked yet"
            line="The board fills in as programmes are tracked — each one lands in the lane its status puts it in."
            actionLabel="Track a prompt"
            onAction={onNew}
          />
        ) : (
          <BoardView tasks={data?.tasks ?? []} onOpen={onOpen} onNotify={onNotify} />
        )
      ) : (
        <>
      {tasks.isPending && <TaskListSkeleton />}
      {tasks.error && (
        <SceneState
          glyph="alert"
          danger
          title="Couldn't load tasks"
          line="The programme list didn't come back. Nothing was changed — retry the load, or reopen the Space if it keeps failing."
          actionLabel="Retry"
          onAction={() => tasks.refetch()}
        />
      )}
      {data && data.tasks.length === 0 && (
        <SceneState
          glyph="inbox"
          title="No prompts tracked yet"
          line="Start one and it becomes a card here. Open it and you get the whole conversation: the prompt, its uplift, every tool call and result, the wave TODO — and a reply box that's always there."
          actionLabel="Track a prompt"
          onAction={onNew}
        />
      )}

      <ul className="flex flex-col gap-3">
        {data?.tasks.map((task, i) => (
          <TaskListRow
            key={task.id}
            task={task}
            spark={sparkByTask.get(task.id)}
            healthScore={healthByTask.get(task.id) ?? null}
            onOpen={onOpen}
            cursorActive={i === cursor}
          />
        ))}
      </ul>
        </>
      )}
      </div>
    </main>
  );
}

const fieldClass =
  "w-full rounded-xl border px-3 py-2 text-base outline-none placeholder:text-[var(--dim)]";
const fieldStyle = { background: "var(--surface)", borderColor: "var(--border)" } as const;

function NewTaskForm({
  onCancel,
  onCreated,
}: {
  onCancel: () => void;
  onCreated: (id: number) => void;
}) {
  const queryClient = useQueryClient();
  const [title, setTitle] = useState("");
  const [prompt, setPrompt] = useState("");
  const [uplift, setUplift] = useState("");
  const [waves, setWaves] = useState<{ title: string; detail: string }[]>([{ title: "", detail: "" }]);
  const [error, setError] = useState("");

  const create = useMutation({
    mutationFn: async () =>
      await api.createTask({
        title: title.trim(),
        prompt: prompt.trim(),
        ...(uplift.trim() ? { upliftedPrompt: uplift.trim() } : {}),
        waves: waves
          .filter((w) => w.title.trim())
          .map((w) => ({ title: w.title.trim(), detail: w.detail.trim() })),
      }),
    onSuccess: ({ id }) => {
      queryClient.invalidateQueries({ queryKey: ["tasks"] });
      onCreated(id);
    },
    onError: (e) => setError(e instanceof Error ? e.message : "Couldn't create the task."),
  });

  const submit = (event: FormEvent) => {
    event.preventDefault();
    if (!title.trim()) return setError("Give the task a title.");
    if (!prompt.trim()) return setError("Paste the prompt you ran.");
    if (!waves.some((w) => w.title.trim())) return setError("Add at least one wave.");
    setError("");
    create.mutate();
  };

  return (
    <main className="mx-auto w-full max-w-3xl px-4 pb-10">
      <div className="flex items-center gap-3 pb-4 pt-6">
        <button
          type="button"
          onClick={onCancel}
          aria-label="Back to task list"
          className="rounded-full border px-3 py-1.5 text-sm"
          style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
        >
          ← Tasks
        </button>
        <h1 className="text-xl font-semibold">Track a new prompt</h1>
      </div>

      <form onSubmit={submit} className="flex flex-col gap-4">
        <div>
          <label htmlFor="nt-title" className="mb-1 block text-sm font-medium">
            Title
          </label>
          <input
            id="nt-title"
            {...FIELDS.createTask.title}
            className={fieldClass}
            style={fieldStyle}
            placeholder="e.g. Omp → Muse migration"
            value={title}
            onChange={(e) => setTitle(e.target.value)}
          />
        </div>
        <div>
          <label htmlFor="nt-prompt" className="mb-1 block text-sm font-medium">
            The prompt you ran
          </label>
          <textarea
            id="nt-prompt"
            {...FIELDS.createTask.prompt}
            className={fieldClass}
            style={fieldStyle}
            rows={4}
            placeholder="/gsd-poteto …"
            value={prompt}
            onChange={(e) => setPrompt(e.target.value)}
          />
        </div>
        <div>
          <label htmlFor="nt-uplift" className="mb-1 block text-sm font-medium">
            Uplifted prompt <span className="font-normal text-[var(--dim)]">(optional)</span>
          </label>
          <textarea
            id="nt-uplift"
            {...FIELDS.createTask.upliftedPrompt}
            className={fieldClass}
            style={fieldStyle}
            rows={4}
            placeholder="The uplifted spec, if one was produced"
            value={uplift}
            onChange={(e) => setUplift(e.target.value)}
          />
        </div>

        <fieldset>
          <legend className="mb-1 text-sm font-medium">Waves</legend>
          <p className="mb-2 text-[13px] text-[var(--dim)]">
            Every wave starts as RUNNING. Tick each one as it lands — the task only reads as
            complete when all of them are ticked.
          </p>
          <div className="flex flex-col gap-2">
            {waves.map((wave, i) => (
              <div key={i} className="flex items-start gap-2">
                <span className="pt-2 text-xs font-medium text-[var(--dim)]">{i + 1}.</span>
                <div className="flex flex-1 flex-col gap-1.5">
                  <input
                    {...FIELDS.createTask.waves.title}
                    aria-label={`Wave ${i + 1} title`}
                    className={fieldClass}
                    style={fieldStyle}
                    placeholder={`Wave ${i + 1} title`}
                    value={wave.title}
                    onChange={(e) =>
                      setWaves((ws) => ws.map((w, j) => (j === i ? { ...w, title: e.target.value } : w)))
                    }
                  />
                  <input
                    {...FIELDS.createTask.waves.detail}
                    aria-label={`Wave ${i + 1} detail`}
                    className={fieldClass}
                    style={fieldStyle}
                    placeholder="What this wave delivers (optional)"
                    value={wave.detail}
                    onChange={(e) =>
                      setWaves((ws) => ws.map((w, j) => (j === i ? { ...w, detail: e.target.value } : w)))
                    }
                  />
                </div>
                {waves.length > 1 && (
                  <button
                    type="button"
                    aria-label={`Remove wave ${i + 1}`}
                    className="rounded-lg border px-2.5 text-sm"
                    style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
                    onClick={() => setWaves((ws) => ws.filter((_, j) => j !== i))}
                  >
                    ✕
                  </button>
                )}
              </div>
            ))}
          </div>
          <button
            type="button"
            onClick={() => setWaves((ws) => [...ws, { title: "", detail: "" }])}
            className="mt-2 rounded-full border px-3 py-1.5 text-sm"
            style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
          >
            + Add wave
          </button>
        </fieldset>

        {error && (
          <p role="alert" className="text-sm" style={{ color: "var(--danger)" }}>
            {error}
          </p>
        )}
        <div className="flex gap-2">
          <button
            type="submit"
            disabled={create.isPending}
            className="rounded-full px-5 py-2 text-sm font-semibold disabled:opacity-50"
            style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.5rem" }}
          >
            {create.isPending ? "Creating…" : "Start tracking"}
          </button>
          <button
            type="button"
            onClick={onCancel}
            className="rounded-full border px-4 py-2 text-sm"
            style={{ borderColor: "var(--border)", minHeight: "2.5rem" }}
          >
            Cancel
          </button>
        </div>
      </form>
    </main>
  );
}

// — Commission form (Wave 35) ——————————————————————————————————————————————
// "Start a task": commissions a new programme the way the Wave 2
// scaffolding does — prompt, optional uplift, one wave title per line.
// Submitting does NOT start any agent: it creates the task in Omega
// Prime and records the handoff (a thread status entry + a
// task.commissioned bus event) for the main seat to pick up. The copy on
// the form says exactly that, before and after submission.
function CommissionForm({
  onCancel,
  onCreated,
}: {
  onCancel: () => void;
  onCreated: (id: number) => void;
}) {
  const queryClient = useQueryClient();
  const [title, setTitle] = useState("");
  const [prompt, setPrompt] = useState("");
  const [uplift, setUplift] = useState("");
  const [waveLines, setWaveLines] = useState("");
  const [error, setError] = useState("");

  const commission = useMutation({
    mutationFn: async () =>
      await api.commissionTask({
        ...(title.trim() ? { title: title.trim() } : {}),
        prompt: prompt.trim(),
        ...(uplift.trim() ? { upliftedPrompt: uplift.trim() } : {}),
        waves: waveLines
          .split("\n")
          .map((l) => l.trim())
          .filter((l) => l.length > 0)
          .map((t) => ({ title: t })),
      }),
    onSuccess: ({ id }) => {
      queryClient.invalidateQueries({ queryKey: ["tasks"] });
      onCreated(id);
    },
    onError: (e) => setError(e instanceof Error ? e.message : "Couldn't commission the task."),
  });

  const submit = (event: FormEvent) => {
    event.preventDefault();
    if (!prompt.trim()) return setError("Paste the programme prompt.");
    if (!waveLines.split("\n").some((l) => l.trim())) return setError("Add at least one wave — one wave title per line.");
    setError("");
    commission.mutate();
  };

  return (
    <main className="mx-auto w-full max-w-3xl px-4 pb-10">
      <div className="flex items-center gap-3 pb-4 pt-6">
        <button
          type="button"
          onClick={onCancel}
          aria-label="Back to task list"
          className="rounded-full border px-3 py-1.5 text-sm"
          style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
        >
          ← Tasks
        </button>
        <h1 className="text-xl font-semibold">Start a task</h1>
      </div>

      <p className="mb-4 rounded-[var(--radius)] border px-4 py-3 text-sm leading-relaxed" style={{ background: "var(--surface)", borderColor: "var(--border)" }}>
        Commissioning records the programme here and queues a handoff for the main seat.
        Omega Prime cannot spawn agents — nothing starts until the main seat picks the
        commission up and creates the tracked parent, one tracked child per wave, and the
        programme state file. The new task's thread opens with that handoff record, marked
        “Commissioned from the Harness — awaiting main-seat pickup”.
      </p>

      <form onSubmit={submit} className="flex flex-col gap-4">
        <div>
          <label htmlFor="cf-title" className="mb-1 block text-sm font-medium">
            Title <span className="font-normal text-[var(--dim)]">(optional — taken from the prompt's first line if blank)</span>
          </label>
          <input
            id="cf-title"
            {...FIELDS.commissionTask.title}
            className={fieldClass}
            style={fieldStyle}
            placeholder="e.g. Omp → Muse migration"
            value={title}
            onChange={(e) => setTitle(e.target.value)}
          />
        </div>
        <div>
          <label htmlFor="cf-prompt" className="mb-1 block text-sm font-medium">
            Programme prompt
          </label>
          <textarea
            id="cf-prompt"
            {...FIELDS.commissionTask.prompt}
            className={fieldClass}
            style={fieldStyle}
            rows={5}
            placeholder="/gsd-poteto …"
            value={prompt}
            onChange={(e) => setPrompt(e.target.value)}
          />
        </div>
        <div>
          <label htmlFor="cf-uplift" className="mb-1 block text-sm font-medium">
            Uplifted prompt <span className="font-normal text-[var(--dim)]">(optional)</span>
          </label>
          <textarea
            id="cf-uplift"
            {...FIELDS.commissionTask.upliftedPrompt}
            className={fieldClass}
            style={fieldStyle}
            rows={4}
            placeholder="The uplifted spec, if one was produced"
            value={uplift}
            onChange={(e) => setUplift(e.target.value)}
          />
        </div>
        <div>
          <label htmlFor="cf-waves" className="mb-1 block text-sm font-medium">
            Waves
          </label>
          <p className="mb-2 text-[13px] text-[var(--dim)]">
            One wave title per line. The waves start pending and the task waits until the
            main seat picks the commission up.
          </p>
          <textarea
            id="cf-waves"
            className={fieldClass}
            style={fieldStyle}
            rows={5}
            placeholder={"Wave 1 — set up\nWave 2 — build\nWave 3 — verify and ship"}
            value={waveLines}
            onChange={(e) => setWaveLines(e.target.value)}
          />
        </div>

        {error && (
          <p role="alert" className="text-sm" style={{ color: "var(--danger)" }}>
            {error}
          </p>
        )}
        <div className="flex gap-2">
          <button
            type="submit"
            disabled={commission.isPending}
            className="rounded-full px-5 py-2 text-sm font-semibold disabled:opacity-50"
            style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.5rem" }}
          >
            {commission.isPending ? "Commissioning…" : "Commission task"}
          </button>
          <button
            type="button"
            onClick={onCancel}
            className="rounded-full border px-4 py-2 text-sm"
            style={{ borderColor: "var(--border)", minHeight: "2.5rem" }}
          >
            Cancel
          </button>
        </div>
      </form>
    </main>
  );
}

type LaneActionType = "pause" | "resume" | "nudge" | "rebrief";

function LaneActionsPanel({ taskId, onDone }: { taskId: number; onDone: () => void }) {
  const [note, setNote] = useState("");
  const [confirmation, setConfirmation] = useState("");
  const [error, setError] = useState("");
  const dispatch = useMutation({
    mutationFn: async (actionType: LaneActionType) =>
      await api.dispatchLaneAction({
        taskId,
        actionType,
        ...(note.trim() ? { note: note.trim() } : {}),
      }),
    onSuccess: (r, actionType) => {
      const label =
        actionType === "pause"
          ? "Pause"
          : actionType === "resume"
            ? "Resume"
            : actionType === "nudge"
              ? "Nudge"
              : "Re-brief";
      setConfirmation(
        `${label} dispatched — recorded as thread entry #${r.entryId}: ${r.effect}.`,
      );
      setError("");
      setNote("");
    },
    onError: (e) => {
      setConfirmation("");
      setError(e instanceof Error ? e.message : "Couldn't dispatch that lane action.");
    },
    onSettled: onDone,
  });
  const buttons: { type: LaneActionType; label: string }[] = [
    { type: "pause", label: "Pause" },
    { type: "resume", label: "Resume" },
    { type: "nudge", label: "Nudge" },
    { type: "rebrief", label: "Re-brief" },
  ];
  return (
    <div
      className="mt-3 rounded-[var(--radius)] border px-3.5 py-2.5"
      style={{ background: "var(--surface)", borderColor: "var(--border)" }}
      aria-label="Lane actions"
    >
      <p className="text-sm font-bold">Lane actions</p>
      <p className="mt-0.5 text-[13px] text-[var(--dim)]">
        A dispatch is recorded on this thread and queued for the owning lane to pick up via the
        reconcile/sentinel path — this Space can&apos;t message other chats directly. Pause also
        sets this task to Waiting here; Resume clears a Waiting status unless the task is blocked.
      </p>
      <div className="mt-2 flex flex-wrap items-center gap-2">
        <label htmlFor="lane-action-note" className="sr-only">
          Note for the lane (optional)
        </label>
        <input
          id="lane-action-note"
          {...FIELDS.dispatchLaneAction.note}
          type="text"
          className="min-w-0 flex-1 rounded-lg border px-2.5 py-1.5 text-[13px] outline-none placeholder:text-[var(--dim)]"
          style={{ background: "var(--surface-2)", borderColor: "var(--border)", color: "var(--text)", minHeight: "2.25rem" }}
          placeholder="Note for the lane (optional)"
          value={note}
          onChange={(e) => setNote(e.target.value)}
        />
        {buttons.map((b) => (
          <button
            key={b.type}
            type="button"
            disabled={dispatch.isPending}
            onClick={() => dispatch.mutate(b.type)}
            aria-label={`${b.label} this task's lane`}
            className="rounded-full border px-3.5 py-1.5 text-[13px] font-medium disabled:opacity-50"
            style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
          >
            {b.label}
          </button>
        ))}
      </div>
      {confirmation && (
        <p role="status" className="mt-2 text-[13px]" style={{ color: "var(--accent)" }}>
          {confirmation}
        </p>
      )}
      {error && (
        <p role="alert" className="mt-2 text-[13px]" style={{ color: "var(--danger)" }}>
          {error}
        </p>
      )}
    </div>
  );
}

type SimulationData = ApiResponse<typeof api, "simulateScenario">["simulation"];
type BudgetRowData = ApiResponse<typeof api, "getBudgets">["budgets"][number];

function formatEtaDays(days: number | null): string {
  if (days === null) return "cannot be estimated yet";
  if (days === 0) return "0 days (already complete)";
  return `${days} day${days === 1 ? "" : "s"}`;
}

function SimulatePanel({ taskId }: { taskId: number }) {
  const [pauseDraft, setPauseDraft] = useState("");
  const [slipDraft, setSlipDraft] = useState("");
  const [formError, setFormError] = useState("");
  const [result, setResult] = useState<SimulationData | null>(null);
  const simulate = useMutation({
    mutationFn: async (args: { pauseDays: number; slipDays: number }) =>
      await api.simulateScenario({ taskId, ...args }),
    onSuccess: (r) => {
      setResult(r.simulation);
      setFormError("");
    },
    onError: (e) =>
      setFormError(e instanceof Error ? e.message : "Couldn't run that simulation."),
  });
  const run = (event: FormEvent) => {
    event.preventDefault();
    const pauseDays = pauseDraft.trim() === "" ? 0 : Number(pauseDraft);
    const slipDays = slipDraft.trim() === "" ? 0 : Number(slipDraft);
    if (
      !Number.isInteger(pauseDays) ||
      !Number.isInteger(slipDays) ||
      pauseDays < 0 ||
      slipDays < 0 ||
      pauseDays + slipDays <= 0
    ) {
      setFormError("Enter a pause or a slip of at least one whole day.");
      return;
    }
    setFormError("");
    simulate.mutate({ pauseDays, slipDays });
  };
  return (
    <div
      className="mt-3 rounded-[var(--radius)] border px-3.5 py-2.5"
      style={{ background: "var(--surface)", borderColor: "var(--border)" }}
      aria-label="What-if simulation"
    >
      <p className="text-sm font-bold">Simulate — what if this programme slips?</p>
      <p className="mt-0.5 text-[13px] text-[var(--dim)]">
        Read-only: nothing is changed or stored. Every figure is an estimate on the velocity basis
        shown, using the same computation as Fleet health.
      </p>
      <form className="mt-2 flex flex-wrap items-end gap-2" onSubmit={run}>
        <label className="flex flex-col gap-1 text-[13px] text-[var(--dim)]" htmlFor="sim-pause">
          Pause (days)
          <input
            id="sim-pause"
            {...FIELDS.simulateScenario.pauseDays}
            type="number"
            inputMode="numeric"
            className="w-24 rounded-lg border px-2 py-1 text-[13px] outline-none"
            style={{ background: "var(--surface-2)", borderColor: "var(--border)", color: "var(--text)", minHeight: "2.25rem" }}
            placeholder="0"
            value={pauseDraft}
            onChange={(e) => setPauseDraft(e.target.value)}
          />
        </label>
        <label className="flex flex-col gap-1 text-[13px] text-[var(--dim)]" htmlFor="sim-slip">
          Current wave slips (days)
          <input
            id="sim-slip"
            {...FIELDS.simulateScenario.slipDays}
            type="number"
            inputMode="numeric"
            className="w-24 rounded-lg border px-2 py-1 text-[13px] outline-none"
            style={{ background: "var(--surface-2)", borderColor: "var(--border)", color: "var(--text)", minHeight: "2.25rem" }}
            placeholder="0"
            value={slipDraft}
            onChange={(e) => setSlipDraft(e.target.value)}
          />
        </label>
        <button
          type="submit"
          disabled={simulate.isPending}
          className="rounded-full px-3.5 py-1.5 text-[13px] font-semibold disabled:opacity-50"
          style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }}
        >
          {simulate.isPending ? "Simulating…" : "Run simulation"}
        </button>
        {formError && (
          <span role="alert" className="text-[13px]" style={{ color: "var(--danger)" }}>
            {formError}
          </span>
        )}
      </form>
      {result && (
        <div className="mt-3 rounded-xl border px-3 py-2.5" style={{ borderColor: "var(--border)", background: "var(--surface-2)" }} role="status" aria-label="Simulation result">
          <p className="text-sm">
            <span className="font-semibold">Velocity (estimate):</span> {result.velocityPerDay}{" "}
            waves/day · {result.wavesDone} of {result.wavesTotal} waves ticked,{" "}
            {result.wavesRemaining} remaining
          </p>
          <p className="mt-1 text-[13px] text-[var(--dim)]">{result.velocityBasis}</p>
          <div className="mt-2 grid gap-2 sm:grid-cols-2">
            <p className="rounded-lg border px-3 py-2 text-sm" style={{ borderColor: "var(--border)" }}>
              <span className="block text-xs font-semibold text-[var(--dim)]">ETA BEFORE (ESTIMATE)</span>
              {formatEtaDays(result.etaDaysBefore)}
              {result.etaDateBefore && result.etaDaysBefore !== 0 ? (
                <span className="text-[var(--dim)]"> · {formatTime(result.etaDateBefore)}</span>
              ) : null}
            </p>
            <p className="rounded-lg border px-3 py-2 text-sm" style={{ borderColor: "var(--warn)" }}>
              <span className="block text-xs font-semibold text-[var(--dim)]">
                ETA AFTER +{result.totalDelayDays} DAY{result.totalDelayDays === 1 ? "" : "S"} (ESTIMATE)
              </span>
              {formatEtaDays(result.etaDaysAfter)}
              {result.etaDateAfter && result.etaDaysAfter !== 0 ? (
                <span className="text-[var(--dim)]"> · {formatTime(result.etaDateAfter)}</span>
              ) : null}
            </p>
          </div>
          <p className="mt-2 text-sm font-semibold">Downstream impact</p>
          <p className="mt-0.5 text-[13px] text-[var(--dim)]">{result.downstreamNote}</p>
          {result.downstream.length > 0 && (
            <ul className="mt-1.5 flex flex-col gap-1.5">
              {result.downstream.map((d) => (
                <li key={d.taskId} className="rounded-lg border px-3 py-2 text-[13px]" style={{ borderColor: "var(--border)" }}>
                  <span className="font-semibold">{d.title}</span>{" "}
                  <span className="text-[var(--dim)]">
                    ({d.status} · {d.wavesDone}/{d.wavesTotal} waves · velocity estimate{" "}
                    {d.velocityPerDay}/day)
                  </span>
                  <span className="mt-0.5 block">
                    ETA estimate {formatEtaDays(d.etaDaysBefore)} → {formatEtaDays(d.etaDaysAfter)}
                    {d.delayDays > 0 ? ` (+${d.delayDays} days)` : ""}
                    {d.evidenceEntryIds.length > 0
                      ? ` · evidenced by entr${d.evidenceEntryIds.length === 1 ? "y" : "ies"} ${d.evidenceEntryIds.map((id) => `#${id}`).join(", ")}`
                      : " · edge evidenced in a tracker record"}
                  </span>
                </li>
              ))}
            </ul>
          )}
        </div>
      )}
    </div>
  );
}

function BudgetUsageBars({ budget }: { budget: BudgetRowData }) {
  const u = budget.usage;
  const bars: { label: string; text: string; fraction: number | null; breached: boolean }[] = [];
  if (budget.maxCalls !== null) {
    bars.push({
      label: "Tool calls",
      text: `${u.callCount} of ${budget.maxCalls} max`,
      fraction: budget.maxCalls > 0 ? u.callCount / budget.maxCalls : null,
      breached: budget.breachedMetrics.includes("maxCalls"),
    });
  }
  if (budget.maxErrorRate !== null) {
    bars.push({
      label: "Error rate",
      text:
        u.errorRate === null
          ? `no completed calls yet · max ${(budget.maxErrorRate * 100).toFixed(1)}%`
          : `${(u.errorRate * 100).toFixed(1)}% (${u.errorCalls} of ${u.completedCalls} completed) of ${(budget.maxErrorRate * 100).toFixed(1)}% max`,
      fraction:
        u.errorRate !== null && budget.maxErrorRate > 0 ? u.errorRate / budget.maxErrorRate : null,
      breached: budget.breachedMetrics.includes("maxErrorRate"),
    });
  }
  if (budget.maxDurationMinutes !== null) {
    bars.push({
      label: "Elapsed since budget set",
      text: `${u.elapsedMinutes}m of ${budget.maxDurationMinutes}m max`,
      fraction: budget.maxDurationMinutes > 0 ? u.elapsedMinutes / budget.maxDurationMinutes : null,
      breached: budget.breachedMetrics.includes("maxDurationMinutes"),
    });
  }
  if (bars.length === 0) return null;
  return (
    <div className="mt-2 flex flex-col gap-2">
      {bars.map((b) => {
        const pct = b.fraction === null ? 0 : Math.min(100, Math.round(b.fraction * 100));
        const color = b.breached
          ? "var(--danger)"
          : b.fraction !== null && b.fraction > 0.8
            ? "var(--warn)"
            : "var(--accent)";
        return (
          <div key={b.label}>
            <p className="flex flex-wrap justify-between gap-x-2 text-[13px]">
              <span className="font-medium">{b.label}</span>
              <span className="text-[var(--dim)]">
                {b.text}
                {b.fraction !== null ? ` · ${Math.round(b.fraction * 100)}% of budget` : ""}
              </span>
            </p>
            <div
              className="mt-1 h-2 overflow-hidden rounded-full"
              style={{ background: "var(--surface-2)", border: "1px solid var(--border)" }}
              role="progressbar"
              aria-label={`${b.label}: ${b.text}`}
              aria-valuemin={0}
              aria-valuemax={100}
              aria-valuenow={pct}
            >
              <div className="h-full" style={{ width: `${pct}%`, background: color }} />
            </div>
          </div>
        );
      })}
    </div>
  );
}

function BudgetPanel({ taskId, onDone }: { taskId: number; onDone?: () => void }) {
  const queryClient = useQueryClient();
  const budgetsQuery = useQuery({
    queryKey: ["budgets"],
    queryFn: () => api.getBudgets({}),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const budget: BudgetRowData | null =
    budgetsQuery.data?.budgets.find((b) => b.taskId === taskId) ?? null;
  const [callsDraft, setCallsDraft] = useState("");
  const [rateDraft, setRateDraft] = useState("");
  const [durationDraft, setDurationDraft] = useState("");
  const [formError, setFormError] = useState("");
  const [notice, setNotice] = useState("");
  const loadedKey = budget ? `${budget.id}:${budget.updatedAt}` : "none";
  const [syncedKey, setSyncedKey] = useState("");
  useEffect(() => {
    if (syncedKey === loadedKey) return;
    setSyncedKey(loadedKey);
    setCallsDraft(budget?.maxCalls !== null && budget?.maxCalls !== undefined ? String(budget.maxCalls) : "");
    setRateDraft(
      budget?.maxErrorRate !== null && budget?.maxErrorRate !== undefined
        ? String(Math.round(budget.maxErrorRate * 10000) / 100)
        : "",
    );
    setDurationDraft(
      budget?.maxDurationMinutes !== null && budget?.maxDurationMinutes !== undefined
        ? String(budget.maxDurationMinutes)
        : "",
    );
  }, [loadedKey, syncedKey, budget]);

  const invalidateBudgets = () => {
    queryClient.invalidateQueries({ queryKey: ["budgets"] });
    onDone?.();
  };
  const save = useMutation({
    mutationFn: async (args: {
      maxCalls: number | null;
      maxErrorRate: number | null;
      maxDurationMinutes: number | null;
    }) => await api.setBudget({ taskId, ...args }),
    onSuccess: () => {
      setNotice("Budget saved. Usage and breaker state are computed live from the entry log.");
      setFormError("");
    },
    onError: (e) => setFormError(e instanceof Error ? e.message : "Couldn't save that budget."),
    onSettled: invalidateBudgets,
  });
  const acknowledge = useMutation({
    mutationFn: async (budgetId: number) => await api.acknowledgeBudgetTrip({ budgetId }),
    onSuccess: (r) => {
      setNotice(
        `Trip acknowledged — recorded on the task thread as entry #${r.entryId}. The dispatch tells the owning lane to pause; this Space cannot itself stop another lane's work, and no status was changed automatically.`,
      );
      setFormError("");
    },
    onError: (e) =>
      setFormError(e instanceof Error ? e.message : "Couldn't acknowledge that trip."),
    onSettled: invalidateBudgets,
  });

  const submit = (event: FormEvent) => {
    event.preventDefault();
    const maxCalls = callsDraft.trim() === "" ? null : Number(callsDraft);
    const ratePct = rateDraft.trim() === "" ? null : Number(rateDraft);
    const maxDurationMinutes = durationDraft.trim() === "" ? null : Number(durationDraft);
    if (maxCalls === null && ratePct === null && maxDurationMinutes === null) {
      setFormError("Set at least one limit: calls, error rate, or duration. Clear a field to remove that limit.");
      return;
    }
    if (
      (maxCalls !== null && (!Number.isInteger(maxCalls) || maxCalls <= 0)) ||
      (maxDurationMinutes !== null && (!Number.isInteger(maxDurationMinutes) || maxDurationMinutes <= 0)) ||
      (ratePct !== null && (Number.isNaN(ratePct) || ratePct < 0 || ratePct > 100))
    ) {
      setFormError("Calls and duration must be whole numbers above zero; error rate is a percentage between 0 and 100.");
      return;
    }
    setFormError("");
    save.mutate({
      maxCalls,
      maxErrorRate: ratePct === null ? null : Math.round(ratePct * 100) / 10000,
      maxDurationMinutes,
    });
  };

  const tripped = budget?.state === "tripped";
  return (
    <div
      className="mt-3 rounded-[var(--radius)] border px-3.5 py-2.5"
      style={{
        background: "var(--surface)",
        borderColor: tripped ? "var(--danger)" : "var(--border)",
      }}
      aria-label="Budget and circuit breaker"
    >
      <p className="flex flex-wrap items-center gap-2 text-sm">
        <span className="font-bold">Budget</span>
        {budget ? (
          tripped ? (
            <span
              className="inline-flex items-center rounded-full px-2.5 py-0.5 text-xs font-bold"
              style={{ background: "var(--danger)", color: "#2b0606" }}
              role="status"
            >
              CIRCUIT BREAKER TRIPPED
            </span>
          ) : (
            <span
              className="inline-flex items-center rounded-full px-2.5 py-0.5 text-xs font-bold"
              style={{ color: "var(--accent)", border: "1px solid var(--accent)" }}
              role="status"
            >
              WITHIN BUDGET
            </span>
          )
        ) : (
          <span className="text-[13px] text-[var(--dim)]">No budget set for this task yet.</span>
        )}
      </p>
      <p className="mt-0.5 text-[13px] text-[var(--dim)]">
        Usage is computed live from the entry log. The breaker trips when usage exceeds a set
        limit — it changes no status by itself; acknowledging a trip records a dispatch telling
        the owning lane to pause.
      </p>
      {budgetsQuery.isPending && <p className="mt-2 text-[13px] text-[var(--dim)]">Loading budget…</p>}
      {budget && (
        <>
          <BudgetUsageBars budget={budget} />
          <p className="mt-1.5 text-xs text-[var(--dim)]">{budget.usage.elapsedBasis}</p>
          {tripped && budget.breachedDetail && (
            <div className="mt-2 rounded-xl border px-3 py-2.5" style={{ borderColor: "var(--danger)", background: "var(--surface-2)" }} role="alert">
              <p className="text-sm font-semibold" style={{ color: "var(--danger)" }}>
                Breached: {budget.breachedDetail}
              </p>
              <button
                type="button"
                disabled={acknowledge.isPending}
                onClick={() => acknowledge.mutate(budget.id)}
                aria-label={`Acknowledge budget trip for ${budget.taskTitle}`}
                className="mt-2 rounded-full px-3.5 py-1.5 text-[13px] font-semibold disabled:opacity-50"
                style={{ background: "var(--danger)", color: "#2b0606", minHeight: "2.25rem" }}
              >
                {acknowledge.isPending ? "Recording…" : "Acknowledge trip — dispatch pause to the lane"}
              </button>
            </div>
          )}
        </>
      )}
      <form className="mt-3 flex flex-wrap items-end gap-2" onSubmit={submit} aria-label="Budget editor">
        <label className="flex flex-col gap-1 text-[13px] text-[var(--dim)]" htmlFor={`budget-calls-${taskId}`}>
          Max tool calls
          <input
            id={`budget-calls-${taskId}`}
            {...FIELDS.setBudget.maxCalls}
            type="number"
            inputMode="numeric"
            className="w-28 rounded-lg border px-2 py-1 text-[13px] outline-none"
            style={{ background: "var(--surface-2)", borderColor: "var(--border)", color: "var(--text)", minHeight: "2.25rem" }}
            placeholder="No limit"
            value={callsDraft}
            onChange={(e) => setCallsDraft(e.target.value)}
          />
        </label>
        <label className="flex flex-col gap-1 text-[13px] text-[var(--dim)]" htmlFor={`budget-rate-${taskId}`}>
          Max error rate (%)
          <input
            id={`budget-rate-${taskId}`}
            type="number"
            inputMode="decimal"
            step="any"
            className="w-28 rounded-lg border px-2 py-1 text-[13px] outline-none"
            style={{ background: "var(--surface-2)", borderColor: "var(--border)", color: "var(--text)", minHeight: "2.25rem" }}
            placeholder="No limit"
            value={rateDraft}
            onChange={(e) => setRateDraft(e.target.value)}
          />
        </label>
        <label className="flex flex-col gap-1 text-[13px] text-[var(--dim)]" htmlFor={`budget-duration-${taskId}`}>
          Max duration (minutes)
          <input
            id={`budget-duration-${taskId}`}
            {...FIELDS.setBudget.maxDurationMinutes}
            type="number"
            inputMode="numeric"
            className="w-32 rounded-lg border px-2 py-1 text-[13px] outline-none"
            style={{ background: "var(--surface-2)", borderColor: "var(--border)", color: "var(--text)", minHeight: "2.25rem" }}
            placeholder="No limit"
            value={durationDraft}
            onChange={(e) => setDurationDraft(e.target.value)}
          />
        </label>
        <button
          type="submit"
          disabled={save.isPending}
          className="rounded-full border px-3.5 py-1.5 text-[13px] font-medium disabled:opacity-50"
          style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
        >
          {save.isPending ? "Saving…" : budget ? "Update budget" : "Set budget"}
        </button>
      </form>
      {notice && (
        <p role="status" className="mt-2 text-[13px]" style={{ color: "var(--accent)" }}>
          {notice}
        </p>
      )}
      {formError && (
        <p role="alert" className="mt-2 text-[13px]" style={{ color: "var(--danger)" }}>
          {formError}
        </p>
      )}
    </div>
  );
}

function BudgetsView({ onOpen }: { onOpen: (id: number) => void }) {
  const budgetsQuery = useQuery({
    queryKey: ["budgets"],
    queryFn: () => api.getBudgets({}),
    refetchInterval: POLL_INTERVAL_MS,
  });
  const tasksQuery = useQuery({ queryKey: ["tasks"], queryFn: () => api.listTasks({}) });
  if (budgetsQuery.isPending) {
    return <p className="py-8 text-sm text-[var(--dim)]">Loading budgets…</p>;
  }
  if (budgetsQuery.error || !budgetsQuery.data) {
    return (
      <p className="py-8 text-sm" style={{ color: "var(--danger)" }}>
        Couldn&apos;t load budgets. Reopen the Space to try again.
      </p>
    );
  }
  const budgets = budgetsQuery.data.budgets;
  const budgetedIds = new Set(budgets.map((b) => b.taskId));
  const withoutBudget = (tasksQuery.data?.tasks ?? []).filter((t) => !budgetedIds.has(t.id));
  const trippedCount = budgets.filter((b) => b.state === "tripped").length;
  return (
    <section aria-label="Budgets and circuit breakers">
      <p className="mb-3 text-sm text-[var(--dim)]">
        One budget per programme, evaluated live from the entry log. A tripped breaker changes
        nothing by itself — acknowledging it records a dispatch on the task thread telling the
        owning lane to pause, because this Space cannot itself stop another lane&apos;s work.
        {trippedCount > 0
          ? ` ${trippedCount} budget${trippedCount === 1 ? " is" : "s are"} currently tripped.`
          : ""}
      </p>
      {budgets.length === 0 ? (
        <p className="mb-5 rounded-[var(--radius)] border border-dashed p-5 text-center text-sm text-[var(--dim)]" style={{ borderColor: "var(--border)" }}>
          No budgets set yet. Open a programme and set one in its Budget panel.
        </p>
      ) : (
        <ul className="mb-5 flex flex-col gap-3">
          {budgets.map((b) => (
            <li key={b.id}>
              <button
                type="button"
                onClick={() => onOpen(b.taskId)}
                className="mb-1 text-left text-sm font-semibold underline decoration-dotted underline-offset-4"
                aria-label={`Open task: ${b.taskTitle}`}
              >
                {b.taskTitle}
              </button>
              <BudgetPanel taskId={b.taskId} />
            </li>
          ))}
        </ul>
      )}
      {withoutBudget.length > 0 && (
        <>
          <h2 className="mb-2 text-base font-semibold">No budget set ({withoutBudget.length})</h2>
          <ul className="flex flex-col gap-1.5">
            {withoutBudget.map((t) => (
              <li key={t.id}>
                <button
                  type="button"
                  onClick={() => onOpen(t.id)}
                  className="text-left text-sm underline decoration-dotted underline-offset-4"
                  aria-label={`Open task to set a budget: ${t.title}`}
                >
                  {t.title}
                </button>
                <span className="ml-2 text-xs text-[var(--dim)]">{t.statusLine}</span>
              </li>
            ))}
          </ul>
        </>
      )}
    </section>
  );
}

// Only http(s) URLs may become hrefs at render sinks (PR #135 review
// F-91): the server filters evidence URLs on read, and the sink
// re-checks so no producer of the evidence shape can hand a view a
// javascript: href. Returns "" for anything not http(s).
function safeHttpHref(url: string | null | undefined): string {
  if (!url) return "";
  // Parse, don't pattern-match (PR #135 review F-96): the regex let
  // control-character tricks through; URL parsing canonicalises and
  // the protocol check is exact. The canonical href is returned.
  try {
    const parsed = new URL(url.trim());
    return parsed.protocol === "http:" || parsed.protocol === "https:" ? parsed.href : "";
  } catch {
    return "";
  }
}

function escapeHtml(text: string): string {
  return text
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}

// Assembles the programme pack into ONE self-contained HTML file: inline
// styles, no external assets, nothing fetched. The summary section is the
// sanitised status page payload; the decisions and evidence sections are
// the full record and carry the "full record — Space members" label.
function buildPackHtml(pack: ProgrammePackData): string {
  const sp = pack.statusPage;
  const waveRows = pack.waves
    .map(
      (w) =>
        `<tr><td>${w.position}</td><td>${escapeHtml(w.title)}</td><td>${escapeHtml(w.status)}</td><td>${escapeHtml(formatTime(w.createdAt))}</td><td>${escapeHtml(formatTime(w.updatedAt))}</td><td>${w.completedAt ? escapeHtml(formatTime(w.completedAt)) : "—"}</td></tr>`,
    )
    .join("\n");
  const milestones =
    sp.milestones.length === 0
      ? "<p>None yet.</p>"
      : `<ul>${sp.milestones
          .map(
            (m) =>
              `<li>Wave ${m.position} — ${escapeHtml(m.title)} · ${escapeHtml(formatTime(m.completedAt))}</li>`,
          )
          .join("")}</ul>`;
  const decisions =
    pack.decisions.length === 0
      ? "<p>No decisions recorded for this programme.</p>"
      : `<ul>${pack.decisions
          .map(
            (d) =>
              `<li><strong>${escapeHtml(d.ruling)}</strong>${d.context ? ` — ${escapeHtml(d.context)}` : ""}<br><small>Decided by ${escapeHtml(d.decidedBy)} · ${escapeHtml(formatTime(d.createdAt))}</small></li>`,
          )
          .join("")}</ul>`;
  const evidence =
    pack.evidence.length === 0
      ? "<p>No evidence attached.</p>"
      : `<ul>${pack.evidence
          .map((ev) => {
            // The scheme is validated at this sink (PR #135 review
            // F-58), not just trusted from the server: only http(s)
            // URLs become hrefs in the downloaded file; anything else
            // renders as inert text.
            const safeUrl = safeHttpHref(ev.url) || null;
            const link = safeUrl
              ? ` · <a href="${escapeHtml(safeUrl)}">${escapeHtml(safeUrl)}</a>`
              : ev.url
                ? ` · ${escapeHtml(ev.url)}`
                : "";
            const text = ev.textValue ? `<br>${escapeHtml(ev.textValue)}` : "";
            return `<li>[${escapeHtml(ev.kind)}] ${escapeHtml(ev.label)}${link}${text}<br><small>Attached ${escapeHtml(formatTime(ev.createdAt))} · entry #${ev.entryId}</small></li>`;
          })
          .join("")}</ul>`;
  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>Programme pack — ${escapeHtml(sp.title)}</title>
<style>
  body { font-family: Georgia, "Times New Roman", serif; color: #1a1a1a; max-width: 760px; margin: 40px auto; padding: 0 20px; line-height: 1.55; }
  h1 { font-size: 26px; margin-bottom: 4px; }
  h2 { font-size: 18px; margin-top: 32px; border-bottom: 1px solid #ccc; padding-bottom: 4px; }
  .status { color: #444; }
  .label { display: inline-block; font-size: 12px; letter-spacing: 0.04em; text-transform: uppercase; border: 1px solid #999; border-radius: 999px; padding: 2px 10px; color: #555; }
  table { border-collapse: collapse; width: 100%; font-size: 14px; }
  th, td { border: 1px solid #ddd; padding: 6px 8px; text-align: left; }
  pre { white-space: pre-wrap; font-family: inherit; font-size: 14px; background: #f7f7f5; border: 1px solid #e2e2e0; border-radius: 8px; padding: 14px; }
  code { font-family: ui-monospace, Menlo, monospace; font-size: 12px; word-break: break-all; }
  small { color: #666; }
  @media print { body { margin: 0 auto; } }
</style>
</head>
<body>
<h1>${escapeHtml(sp.title)}</h1>
<p class="status">${escapeHtml(sp.statusLine)} · Status: ${escapeHtml(sp.status)} · Last activity ${escapeHtml(formatTime(sp.lastActivityAt))}</p>
<p><small>Programme pack generated ${escapeHtml(formatTime(pack.generatedAt))}. The summary below is the sanitised stakeholder status page. Sections marked "${escapeHtml(pack.fullRecordLabel)}" are the full record.</small></p>
${sp.blockSummary ? `<h2>Current block</h2><p>${escapeHtml(sp.blockSummary)}</p>` : ""}
<h2>Waves</h2>
<table>
<thead><tr><th>#</th><th>Wave</th><th>Status</th><th>Created</th><th>Updated</th><th>Completed</th></tr></thead>
<tbody>
${waveRows}
</tbody>
</table>
<h2>Milestones</h2>
${milestones}
<h2>Post-mortem draft</h2>
<pre>${escapeHtml(pack.postmortem.draftText)}</pre>
<h2>Decisions <span class="label">${escapeHtml(pack.fullRecordLabel)}</span></h2>
${decisions}
<h2>Evidence <span class="label">${escapeHtml(pack.fullRecordLabel)}</span></h2>
${evidence}
<h2>Audit chain</h2>
<p>${escapeHtml(pack.chain.verifiedLine)}</p>
${pack.chain.headHash ? `<p>Head hash: <code>${escapeHtml(pack.chain.headHash)}</code></p>` : ""}
</body>
</html>`;
}

function PackPanel({ taskId }: { taskId: number }) {
  const [pack, setPack] = useState<ProgrammePackData | null>(null);
  const [error, setError] = useState("");

  const load = useMutation({
    mutationFn: async () => await api.getProgrammePack({ taskId }),
    onSuccess: (r) => {
      setPack(r.pack);
      setError("");
    },
    onError: (e) =>
      setError(e instanceof Error ? e.message : "Couldn't load the programme pack."),
  });

  const downloadHtml = () => {
    if (!pack) return;
    const blob = new Blob([buildPackHtml(pack)], { type: "text/html" });
    const url = URL.createObjectURL(blob);
    const a = document.createElement("a");
    a.href = url;
    a.download = `task-${taskId}-programme-pack.html`;
    a.click();
    URL.revokeObjectURL(url);
  };

  const sp = pack?.statusPage;

  return (
    <section
      aria-label="Programme pack"
      className="mb-6 mt-3 rounded-[var(--radius)] border p-4"
      style={{ background: "var(--surface)", borderColor: "var(--border)" }}
    >
      <div className="flex flex-wrap items-center justify-between gap-2">
        <h2 className="text-sm font-semibold">
          Programme pack{" "}
          <span className="font-normal text-[var(--dim)]">— the self-contained dossier</span>
        </h2>
        <div className="flex flex-wrap gap-2">
          <button
            type="button"
            disabled={load.isPending}
            onClick={() => load.mutate()}
            className="rounded-full px-3.5 py-1.5 text-[13px] font-semibold disabled:opacity-50"
            style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }}
          >
            {load.isPending ? "Assembling…" : pack ? "Refresh pack" : "Assemble pack"}
          </button>
          {pack && (
            <button
              type="button"
              onClick={downloadHtml}
              className="rounded-full border px-3 py-1 text-[13px] font-medium"
              style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
              aria-label="Download the programme pack as a single self-contained HTML file"
            >
              Download HTML
            </button>
          )}
        </div>
      </div>
      <p className="mt-2 text-[13px] leading-relaxed text-[var(--dim)]">
        One printable dossier: the sanitised status summary (the same sanitisation as the
        status page), the waves with their times, the post-mortem draft, the audit-chain
        status, and — labelled “full record — Space members” — the decision log and evidence
        list. Download HTML assembles a single self-contained file with inline styles and no
        external assets.
      </p>
      {error && (
        <p className="mt-2 text-sm" style={{ color: "var(--danger)" }} role="alert">
          {error}
        </p>
      )}
      {pack && sp && (
        <div className="mt-3 flex flex-col gap-4">
          <div>
            <h3 className="text-[13px] font-semibold">Summary — sanitised, as on the status page</h3>
            <p className="mt-1 text-sm font-medium">{sp.title}</p>
            <p className="text-sm" style={{ color: statusColor(sp.status) }}>
              {sp.statusLine}
            </p>
            <p className="mt-0.5 text-[13px] text-[var(--dim)]">
              {sp.wavesDone} of {sp.waveTotal} waves ticked · last activity {formatTime(sp.lastActivityAt)}
            </p>
            {sp.blockSummary && (
              <p className="mt-1 text-[13px]" style={{ color: "var(--danger)" }}>
                Blocked: {sp.blockSummary}
              </p>
            )}
          </div>
          <div>
            <h3 className="text-[13px] font-semibold">Waves</h3>
            <ul className="mt-1.5 flex flex-col">
              {pack.waves.map((w) => (
                <li
                  key={w.position}
                  className="flex items-start justify-between gap-3 border-b py-2 text-sm last:border-b-0"
                  style={{ borderColor: "var(--border)" }}
                >
                  <span>
                    Wave {w.position} — {w.title}
                  </span>
                  <span className="shrink-0 text-right text-[13px] text-[var(--dim)]">
                    <span className="capitalize" style={{ color: statusColor(w.status) }}>
                      {w.status}
                    </span>
                    <br />
                    created {formatTime(w.createdAt)}
                    {w.completedAt ? ` · done ${formatTime(w.completedAt)}` : ` · updated ${formatTime(w.updatedAt)}`}
                  </span>
                </li>
              ))}
              {pack.waves.length === 0 && <li className="py-2 text-sm text-[var(--dim)]">No waves.</li>}
            </ul>
          </div>
          <div>
            <h3 className="text-[13px] font-semibold">Post-mortem draft</h3>
            <p className="mt-1 text-[13px] text-[var(--dim)]">{pack.postmortem.disclaimer}</p>
            <pre
              className="mt-1.5 max-h-80 overflow-auto whitespace-pre-wrap rounded-xl border p-3 text-[13px] leading-relaxed"
              style={{ background: "var(--surface-2)", borderColor: "var(--border)" }}
              aria-label="Post-mortem draft text"
            >
              {pack.postmortem.draftText}
            </pre>
          </div>
          <div>
            <h3 className="text-[13px] font-semibold">
              Decisions{" "}
              <span className="font-normal capitalize" style={{ color: "var(--warn)" }}>
                — {pack.fullRecordLabel}
              </span>
            </h3>
            {pack.decisions.length === 0 ? (
              <p className="mt-1 text-sm text-[var(--dim)]">No decisions recorded for this programme.</p>
            ) : (
              <ul className="mt-1.5 flex flex-col gap-2">
                {pack.decisions.map((d) => (
                  <li key={d.id} className="text-sm">
                    <span className="font-medium">{d.ruling}</span>
                    {d.context ? <span className="text-[var(--dim)]"> — {d.context}</span> : null}
                    <span className="block text-xs text-[var(--dim)]">
                      Decided by {d.decidedBy} · {formatTime(d.createdAt)}
                    </span>
                  </li>
                ))}
              </ul>
            )}
          </div>
          <div>
            <h3 className="text-[13px] font-semibold">
              Evidence{" "}
              <span className="font-normal capitalize" style={{ color: "var(--warn)" }}>
                — {pack.fullRecordLabel}
              </span>
            </h3>
            {pack.evidence.length === 0 ? (
              <div className="mt-1.5 flex items-center gap-3 rounded-xl border border-dashed px-3.5 py-3" style={{ borderColor: "var(--border)" }} role="status">
                <SceneGlyph kind="clip" />
                <p className="text-sm text-[var(--dim)]">
                  <span className="font-medium text-[var(--text)]">No evidence attached yet.</span>{" "}
                  Receipts, CI runs and PR links pin to individual thread entries — use “Attach
                  evidence” under any entry and it lands in this record.
                </p>
              </div>
            ) : (
              <ul className="mt-1.5 flex flex-col gap-2">
                {pack.evidence.map((ev) => (
                  <li key={ev.id} className="text-sm">
                    <span className="font-medium">
                      [{EVIDENCE_KIND_LABELS[ev.kind]}] {ev.label}
                    </span>
                    {safeHttpHref(ev.url) ? (
                      <>
                        {" · "}
                        <a
                          href={safeHttpHref(ev.url)}
                          target="_blank"
                          rel="noreferrer"
                          className="underline"
                          style={{ color: "var(--accent)" }}
                        >
                          {ev.url}
                        </a>
                      </>
                    ) : ev.url ? (
                      <>{" · "}{ev.url}</>
                    ) : null}
                    {ev.textValue ? <span className="block text-[13px] text-[var(--dim)]">{ev.textValue}</span> : null}
                    <span className="block text-xs text-[var(--dim)]">
                      Attached {formatTime(ev.createdAt)} · entry #{ev.entryId}
                    </span>
                  </li>
                ))}
              </ul>
            )}
          </div>
          <div>
            <h3 className="text-[13px] font-semibold">Audit chain</h3>
            <p
              className="mt-1 text-sm"
              style={{
                color:
                  pack.chain.verified === false
                    ? "var(--danger)"
                    : pack.chain.verified
                      ? "var(--accent)"
                      : "var(--dim)",
              }}
              role="status"
            >
              {pack.chain.verifiedLine}
            </p>
            {pack.chain.headHash && (
              <p className="mt-0.5 break-all font-mono text-[11px] text-[var(--dim)]">
                Head hash: {pack.chain.headHash}
              </p>
            )}
          </div>
        </div>
      )}
    </section>
  );
}

function PostmortemPanel({
  taskId,
  taskStatus,
  onRecorded,
}: {
  taskId: number;
  taskStatus: TaskStatus;
  onRecorded: () => void;
}) {
  const [draft, setDraft] = useState<PostmortemData | null>(null);
  const [error, setError] = useState("");
  const [recordedNote, setRecordedNote] = useState("");

  const generate = useMutation({
    mutationFn: async () => await api.generatePostmortem({ taskId }),
    onSuccess: (r) => {
      setDraft(r.postmortem);
      setError("");
    },
    onError: (e) =>
      setError(e instanceof Error ? e.message : "Couldn't generate the post-mortem."),
  });

  const record = useMutation({
    mutationFn: async () => await api.recordPostmortem({ taskId }),
    onSuccess: (r) => {
      setDraft(r.postmortem);
      setError("");
      setRecordedNote(
        `Post-mortem recorded on this task's thread as entry #${r.entryId} via recordPostmortem.`,
      );
      onRecorded();
    },
    onError: (e) =>
      setError(e instanceof Error ? e.message : "Couldn't record the post-mortem."),
  });

  return (
    <section
      aria-label="Post-mortem"
      className="mb-6 mt-3 rounded-[var(--radius)] border p-4"
      style={{ background: "var(--surface)", borderColor: "var(--border)" }}
    >
      <div className="flex flex-wrap items-center justify-between gap-2">
        <h2 className="text-sm font-semibold">
          Post-mortem{" "}
          <span className="font-normal text-[var(--dim)]">— generated from the programme record</span>
        </h2>
        <div className="flex flex-wrap gap-2">
          <button
            type="button"
            disabled={generate.isPending}
            onClick={() => {
              setRecordedNote("");
              generate.mutate();
            }}
            className="rounded-full px-3.5 py-1.5 text-[13px] font-semibold disabled:opacity-50"
            style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }}
          >
            {generate.isPending ? "Generating…" : "Generate post-mortem"}
          </button>
          <button
            type="button"
            disabled={record.isPending}
            onClick={() => record.mutate()}
            className="rounded-full border px-3 py-1 text-[13px] font-medium disabled:opacity-50"
            style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
            aria-label="Record post-mortem on this task's thread"
          >
            {record.isPending ? "Recording…" : "Record on thread"}
          </button>
        </div>
      </div>
      <p className="mt-2 text-[13px] leading-relaxed text-[var(--dim)]">
        Draft generated from the programme record — lessons are extracted from recorded
        block/failure entries, not authored analysis. Generating is read-only; recording appends
        the draft to this thread via recordPostmortem, which is how the coordinator files it when
        a programme completes.
      </p>
      {taskStatus === "done" && (
        <p className="mt-2 text-[13px]" style={{ color: "var(--accent)" }} role="status">
          This programme is done — a post-mortem can now be generated.
        </p>
      )}
      {error && (
        <p className="mt-2 text-sm" style={{ color: "var(--danger)" }} role="alert">
          {error}
        </p>
      )}
      {recordedNote && (
        <p className="mt-2 text-sm" style={{ color: "var(--accent)" }} role="status">
          {recordedNote}
        </p>
      )}
      {draft && (
        <div className="mt-3 flex flex-col gap-4">
          <p className="rounded-xl border px-3.5 py-2.5 text-[13px] leading-relaxed" style={{ borderColor: "var(--warn)", background: "var(--surface-2)" }} role="status">
            {draft.disclaimer}
          </p>
          <div>
            <h3 className="text-[13px] font-semibold">Timeline</h3>
            <p className="mt-1 text-sm text-[var(--dim)]">
              Created {formatTime(draft.timeline.createdAt)} · last activity{" "}
              {formatTime(draft.timeline.lastActivityAt)} · total duration{" "}
              {draft.timeline.totalDurationLabel} ({draft.timeline.totalDurationMinutes} minutes) ·{" "}
              {draft.timeline.wavesDone} of {draft.timeline.waveTotal} waves ticked
            </p>
            <ul className="mt-1.5 flex flex-col">
              {draft.timeline.waves.map((w) => (
                <li
                  key={w.position}
                  className="flex items-center justify-between gap-3 border-b py-2 text-sm last:border-b-0"
                  style={{ borderColor: "var(--border)" }}
                >
                  <span>
                    Wave {w.position} — {w.title}
                  </span>
                  <span className="shrink-0 text-[13px] capitalize" style={{ color: statusColor(w.status) }}>
                    {w.status}
                    {w.completedAt ? ` · ${formatTime(w.completedAt)}` : ""}
                  </span>
                </li>
              ))}
              {draft.timeline.waves.length === 0 && (
                <li className="py-2 text-sm text-[var(--dim)]">No waves recorded.</li>
              )}
            </ul>
          </div>
          <div>
            <h3 className="text-[13px] font-semibold">Blocks ({draft.blocks.length})</h3>
            {draft.blocks.length === 0 ? (
              <p className="mt-1 text-sm text-[var(--dim)]">No blocked periods recorded.</p>
            ) : (
              <ul className="mt-1.5 flex flex-col gap-2">
                {draft.blocks.map((b) => (
                  <li key={b.entryId} className="rounded-xl border px-3 py-2 text-sm" style={{ borderColor: "var(--border)", background: "var(--surface-2)" }}>
                    <span className="text-xs text-[var(--dim)]">
                      Entry #{b.entryId} · from {formatTime(b.startedAt)}
                      {b.ongoing ? " · still blocked" : b.endedAt ? ` · to ${formatTime(b.endedAt)}` : ""}
                      {b.durationLabel ? ` · duration ${b.durationLabel}` : ""}
                    </span>
                    <span className="mt-0.5 block leading-relaxed">{b.excerpt}</span>
                  </li>
                ))}
              </ul>
            )}
          </div>
          <div>
            <h3 className="text-[13px] font-semibold">Decisions ({draft.decisions.length})</h3>
            {draft.decisions.length === 0 ? (
              <p className="mt-1 text-sm text-[var(--dim)]">No decisions recorded for this programme.</p>
            ) : (
              <ul className="mt-1.5 flex flex-col gap-2">
                {draft.decisions.map((d, i) => (
                  <li key={`${d.source}-${d.id ?? "x"}-${d.entryId ?? i}`} className="rounded-xl border px-3 py-2 text-sm" style={{ borderColor: "var(--border)", background: "var(--surface-2)" }}>
                    <span className="text-xs text-[var(--dim)]">
                      {d.source === "decision_log" ? `Decision #${d.id ?? "?"}` : "Approval resolution"}
                      {d.entryId !== null ? ` · entry #${d.entryId}` : ""} · {formatTime(d.createdAt)}
                      {d.decidedBy ? ` · decided by ${d.decidedBy}` : ""}
                    </span>
                    <span className="mt-0.5 block font-medium leading-relaxed">{d.ruling}</span>
                    {d.context && <span className="mt-0.5 block text-[13px] leading-relaxed text-[var(--dim)]">{d.context}</span>}
                  </li>
                ))}
              </ul>
            )}
          </div>
          <div>
            <h3 className="text-[13px] font-semibold">Gate / verification history ({draft.gateHistory.length})</h3>
            {draft.gateHistory.length === 0 ? (
              <p className="mt-1 text-sm text-[var(--dim)]">No verification runs, probe runs, or audit chain recorded.</p>
            ) : (
              <ul className="mt-1.5 flex flex-col gap-2">
                {draft.gateHistory.map((g, i) => (
                  <li key={`${g.kind}-${g.entryId ?? "current"}-${i}`} className="rounded-xl border px-3 py-2 text-sm" style={{ borderColor: "var(--border)", background: "var(--surface-2)" }}>
                    <span className="text-xs font-semibold capitalize text-[var(--dim)]">
                      {g.kind.replace("_", " ")}
                      {g.entryId !== null ? ` · entry #${g.entryId}` : ""} · {formatTime(g.at)}
                    </span>
                    <span className="mt-0.5 block leading-relaxed">{g.summary}</span>
                  </li>
                ))}
              </ul>
            )}
          </div>
          <div>
            <h3 className="text-[13px] font-semibold">Lessons — extracted only ({draft.lessons.length})</h3>
            <p className="mt-0.5 text-[13px] text-[var(--dim)]">
              Verbatim-shortened excerpts of recorded block and failure entries. Nothing here is
              authored analysis.
            </p>
            {draft.lessons.length === 0 ? (
              <p className="mt-1 text-sm text-[var(--dim)]">No block or failure excerpts recorded — no lessons can be extracted.</p>
            ) : (
              <ul className="mt-1.5 flex flex-col gap-2">
                {draft.lessons.map((l) => (
                  <li key={l.entryId} className="rounded-xl border px-3 py-2 text-sm" style={{ borderColor: "var(--border)", background: "var(--surface-2)" }}>
                    <span className="text-xs font-semibold capitalize" style={{ color: l.kind === "block" ? "var(--danger)" : "var(--warn)" }}>
                      {l.kind} · entry #{l.entryId} · {formatTime(l.at)}
                    </span>
                    <span className="mt-0.5 block leading-relaxed">{l.excerpt}</span>
                  </li>
                ))}
              </ul>
            )}
          </div>
          <div>
            <h3 className="text-[13px] font-semibold">Full draft</h3>
            <pre
              className="mt-1.5 max-h-96 overflow-auto whitespace-pre-wrap break-words rounded-xl border p-3 text-[12px] leading-relaxed"
              style={{ background: "var(--surface-2)", borderColor: "var(--border)" }}
              aria-label="Post-mortem draft text"
            >
              {draft.draftText}
            </pre>
          </div>
        </div>
      )}
    </section>
  );
}

function PatternsView({ onOpen }: { onOpen: (id: number, entryId?: number) => void }) {
  const patternsQuery = useQuery({
    queryKey: ["patterns"],
    queryFn: () => api.minePatterns({}),
  });
  const data: PatternsData | undefined = patternsQuery.data;
  const clusters: PatternClusterItem[] = data?.clusters ?? [];
  return (
    <section aria-label="Pattern mining" className="flex flex-col gap-4">
      <div
        className="rounded-[var(--radius)] border px-3.5 py-3"
        style={{ background: "var(--surface)", borderColor: "var(--warn)" }}
        role="status"
      >
        <p className="text-sm font-bold">Candidate systemic fixes — surfaced for the owner, NOT commissioned</p>
        <p className="mt-1 text-[13px] leading-relaxed text-[var(--dim)]">
          Mining clusters block and failure causes by shared key terms across programmes. It
          creates nothing and commissions nothing: each cluster below is a candidate systemic
          fix — surfaced for the owner, NOT commissioned — until the owner rules on it.
        </p>
        {data && (
          <p className="mt-1 text-[13px] text-[var(--dim)]">
            Scanned {data.totalEntriesScanned} block/failure entr{data.totalEntriesScanned === 1 ? "y" : "ies"} across{" "}
            {data.totalTasksScanned} programmes · mined {formatTime(data.generatedAt)} · a term only
            appears when at least two programmes are affected.
          </p>
        )}
      </div>
      {patternsQuery.isPending && <p className="py-6 text-sm text-[var(--dim)]">Mining patterns…</p>}
      {patternsQuery.error && (
        <p className="py-6 text-sm" style={{ color: "var(--danger)" }}>
          Couldn&apos;t mine patterns. Reopen the Space to try again.
        </p>
      )}
      {data && clusters.length === 0 && (
        <p
          className="rounded-[var(--radius)] border border-dashed p-5 text-center text-sm text-[var(--dim)]"
          style={{ borderColor: "var(--border)" }}
        >
          No shared term reached the threshold — no block or failure cause is recorded in two or
          more programmes, so there is no candidate pattern to surface.
        </p>
      )}
      {clusters.length > 0 && (
        <ul className="flex flex-col gap-3">
          {clusters.map((c) => (
            <li
              key={c.term}
              className="rounded-[var(--radius)] border p-4"
              style={{ background: "var(--surface)", borderColor: "var(--border)" }}
            >
              <div className="flex flex-wrap items-center gap-2">
                <span
                  className="rounded-full px-2.5 py-0.5 text-xs font-bold"
                  style={{ background: "var(--warn)", color: "#2b1d06" }}
                >
                  {c.term}
                </span>
                <span className="text-xs text-[var(--dim)]">
                  {c.affectedCount} programmes affected · {c.occurrenceCount} occurrence
                  {c.occurrenceCount === 1 ? "" : "s"}
                </span>
              </div>
              <p className="mt-1.5 text-[13px] font-medium" style={{ color: "var(--warn)" }}>
                {c.framing}
              </p>
              <p className="mt-2 text-[13px] font-semibold">Affected programmes</p>
              <div className="mt-1 flex flex-wrap gap-1.5">
                {c.affectedTasks.map((t) => (
                  <button
                    key={t.taskId}
                    type="button"
                    onClick={() => onOpen(t.taskId)}
                    className="rounded-full border px-2.5 py-1 text-xs font-medium underline decoration-dotted underline-offset-4"
                    style={{ borderColor: "var(--border)", minHeight: "2rem" }}
                    aria-label={`Open programme: ${t.taskTitle}`}
                  >
                    {t.taskTitle}
                  </button>
                ))}
              </div>
              <p className="mt-3 text-[13px] font-semibold">Evidence</p>
              <ul className="mt-1 flex flex-col gap-1.5">
                {c.excerpts.map((x) => (
                  <li key={x.entryId} className="text-sm leading-relaxed">
                    <button
                      type="button"
                      onClick={() => onOpen(x.taskId, x.entryId)}
                      className="font-medium underline decoration-dotted underline-offset-4"
                      style={{ minHeight: "1.75rem" }}
                      aria-label={`Open ${x.taskTitle} at evidence entry ${x.entryId}`}
                    >
                      Entry #{x.entryId}
                    </button>{" "}
                    <span className="text-[var(--dim)]">
                      · {x.taskTitle} · {formatTime(x.at)} —
                    </span>{" "}
                    {x.excerpt}
                  </li>
                ))}
              </ul>
              {c.evidenceEntryIds.length > c.excerpts.length && (
                <p className="mt-1 text-xs text-[var(--dim)]">
                  All evidence entry ids: {c.evidenceEntryIds.map((id) => `#${id}`).join(", ")}
                </p>
              )}
            </li>
          ))}
        </ul>
      )}
    </section>
  );
}

function StatusPagePanel({ taskId }: { taskId: number }) {
  const [open, setOpen] = useState(false);
  const pageQuery = useQuery({
    queryKey: ["status-page", taskId],
    queryFn: () => api.getStatusPage({ taskId }),
    enabled: open,
  });
  const page: StatusPageData | undefined = pageQuery.data?.page;
  return (
    <section
      aria-label="Status page"
      className="mb-6 mt-3 rounded-[var(--radius)] border p-4"
      style={{ background: "var(--surface)", borderColor: "var(--border)" }}
    >
      <div className="flex flex-wrap items-center justify-between gap-2">
        <h2 className="text-sm font-semibold">
          Status page{" "}
          <span className="font-normal text-[var(--dim)]">— stakeholder view — sanitised</span>
        </h2>
        <button
          type="button"
          aria-expanded={open}
          onClick={() => setOpen(!open)}
          className="rounded-full border px-3 py-1 text-[13px] font-medium"
          style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
        >
          {open ? "Hide status page" : "Show status page"}
        </button>
      </div>
      {open && (
        <div className="mt-3">
          <p className="text-[13px] text-[var(--dim)]">
            This is an in-Space page: public share links are unavailable for this Space, so the
            status page is viewable by Space members only. It shows no prompts, tool calls or
            internal notes — credential-shaped strings are redacted.
          </p>
          {pageQuery.isPending && <p className="mt-3 text-sm text-[var(--dim)]">Loading status page…</p>}
          {pageQuery.error && (
            <p className="mt-3 text-sm" style={{ color: "var(--danger)" }}>
              Couldn't load the status page.
            </p>
          )}
          {page && (
            <div className="mt-3 flex flex-col gap-3">
              <div>
                <p className="text-base font-semibold leading-snug">{page.title}</p>
                <div className="mt-1.5">
                  <StatusLine status={page.status} line={page.statusLine} />
                </div>
                <p className="mt-1 text-xs text-[var(--dim)]">
                  Last activity {formatTime(page.lastActivityAt)} · {page.wavesDone} of{" "}
                  {page.waveTotal} waves done
                </p>
              </div>
              {page.blockSummary && (
                <div
                  className="rounded-xl border px-3.5 py-2.5"
                  style={{ borderColor: "var(--danger)", background: "var(--surface-2)" }}
                  role="status"
                >
                  <p className="text-sm font-semibold" style={{ color: "var(--danger)" }}>
                    Currently blocked
                  </p>
                  <p className="mt-0.5 text-sm">{page.blockSummary}</p>
                </div>
              )}
              <div>
                <h3 className="text-[13px] font-semibold">Waves</h3>
                <ul className="mt-1 flex flex-col">
                  {page.waves.map((w) => (
                    <li
                      key={w.position}
                      className="flex items-center justify-between gap-3 border-b py-2 text-sm last:border-b-0"
                      style={{ borderColor: "var(--border)" }}
                    >
                      <span>
                        Wave {w.position} — {w.title}
                      </span>
                      <span className="shrink-0 capitalize" style={{ color: statusColor(w.status) }}>
                        {w.status}
                      </span>
                    </li>
                  ))}
                  {page.waves.length === 0 && (
                    <li className="py-2 text-sm text-[var(--dim)]">No waves yet.</li>
                  )}
                </ul>
              </div>
              <div>
                <h3 className="text-[13px] font-semibold">Milestones</h3>
                {page.milestones.length === 0 ? (
                  <p className="mt-1 text-sm text-[var(--dim)]">No waves completed yet.</p>
                ) : (
                  <ul className="mt-1 flex flex-col gap-1">
                    {page.milestones.map((m) => (
                      <li key={m.position} className="text-sm">
                        <span style={{ color: "var(--accent)" }}>✓</span> Wave {m.position} —{" "}
                        {m.title}{" "}
                        <span className="text-[var(--dim)]">· {formatTime(m.completedAt)}</span>
                      </li>
                    ))}
                  </ul>
                )}
              </div>
            </div>
          )}
        </div>
      )}
    </section>
  );
}

function bridgeStatusStyle(status: BridgeChannel["status"]): { label: string; color: string } {
  switch (status) {
    case "connected":
      return { label: "Connected", color: "var(--accent)" };
    case "linked-pending":
      return { label: "Linked — consumer pending", color: "var(--warn)" };
    default:
      return { label: "Not connected", color: "var(--dim)" };
  }
}

function BridgesView() {
  const bridgesQuery = useQuery({
    queryKey: ["bridge-status"],
    queryFn: () => api.getBridgeStatus({}),
  });
  const channels = bridgesQuery.data?.channels ?? [];
  return (
    <div>
      <p className="mb-3 text-sm text-[var(--dim)]">
        Channels programme events can be mirrored to. Only channels with a real bridge are listed
        as connected — anything else is named as not connected.
      </p>
      {bridgesQuery.isPending && <p className="py-6 text-sm text-[var(--dim)]">Loading bridges…</p>}
      {bridgesQuery.error && (
        <p className="py-6 text-sm" style={{ color: "var(--danger)" }}>
          Couldn't load bridge status.
        </p>
      )}
      <ul className="flex flex-col gap-3">
        {channels.map((channel) => {
          const style = bridgeStatusStyle(channel.status);
          return (
            <li
              key={channel.id}
              className="rounded-[var(--radius)] border p-4"
              style={{ background: "var(--surface)", borderColor: "var(--border)" }}
            >
              <div className="flex flex-wrap items-center justify-between gap-2">
                <h2 className="text-base font-semibold">{channel.name}</h2>
                <span
                  className="rounded-full px-2 py-0.5 text-xs font-bold"
                  style={{ color: style.color, border: `1px solid ${style.color}` }}
                >
                  {style.label}
                </span>
              </div>
              <p className="mt-1.5 text-sm text-[var(--dim)]">{channel.note}</p>
            </li>
          );
        })}
      </ul>
    </div>
  );
}

function SubscriptionFeed({ subscriptionId }: { subscriptionId: number }) {
  const feedQuery = useQuery({
    queryKey: ["subscription-feed", subscriptionId],
    queryFn: () => api.getSubscriptionFeed({ subscriptionId }),
  });
  const feed: SubscriptionFeedData | undefined = feedQuery.data;
  if (feedQuery.isPending) return <p className="mt-2 text-sm text-[var(--dim)]">Loading feed…</p>;
  if (feedQuery.error)
    return (
      <p className="mt-2 text-sm" style={{ color: "var(--danger)" }}>
        Couldn't load this feed.
      </p>
    );
  if (!feed) return null;
  return (
    <div className="mt-2">
      {feed.events.length === 0 ? (
        <p className="text-sm text-[var(--dim)]">
          No milestone or block events for this task since the subscription was created.
        </p>
      ) : (
        <ul className="flex flex-col gap-1.5">
          {feed.events.map((event) => (
            <li key={event.entryId} className="text-sm">
              <span
                className="font-semibold capitalize"
                style={{ color: event.type === "blocks" ? "var(--danger)" : "var(--accent)" }}
              >
                {event.type === "blocks" ? "Block" : "Milestone"}
              </span>{" "}
              {event.summary}{" "}
              <span className="text-[var(--dim)]">· {formatTime(event.at)}</span>
            </li>
          ))}
        </ul>
      )}
    </div>
  );
}

function SubscriptionsView() {
  const queryClient = useQueryClient();
  const tasksQuery = useQuery({ queryKey: ["tasks"], queryFn: () => api.listTasks({}) });
  const subsQuery = useQuery({
    queryKey: ["subscriptions"],
    queryFn: () => api.listSubscriptions({}),
  });
  const [taskId, setTaskId] = useState<number | "">("");
  const [subscriber, setSubscriber] = useState("");
  const [wantMilestones, setWantMilestones] = useState(true);
  const [wantBlocks, setWantBlocks] = useState(true);
  const [formError, setFormError] = useState("");
  const [openFeedId, setOpenFeedId] = useState<number | null>(null);

  const invalidateSubs = () =>
    queryClient.invalidateQueries({ queryKey: ["subscriptions"] });

  const subscribe = useMutation({
    mutationFn: async (args: {
      taskId: number;
      subscriber: string;
      events: ("milestones" | "blocks")[];
    }) => await api.subscribe(args),
    onError: (e) =>
      setFormError(e instanceof Error ? e.message : "Couldn't create the subscription."),
    onSuccess: () => {
      setSubscriber("");
      setFormError("");
    },
    onSettled: invalidateSubs,
  });

  const unsubscribe = useMutation({
    mutationFn: async (subscriptionId: number) => await api.unsubscribe({ subscriptionId }),
    onError: () => {},
    onSettled: invalidateSubs,
  });

  const subscriptions: SubscriptionItem[] = subsQuery.data?.subscriptions ?? [];
  const taskOptions = tasksQuery.data?.tasks ?? [];

  return (
    <div>
      <form
        aria-label="Create subscription"
        className="mb-4 rounded-[var(--radius)] border p-4"
        style={{ background: "var(--surface)", borderColor: "var(--border)" }}
        onSubmit={(e) => {
          e.preventDefault();
          if (taskId === "") {
            setFormError("Pick a programme to follow.");
            return;
          }
          if (!subscriber.trim()) {
            setFormError("Give the subscriber a label.");
            return;
          }
          const events: ("milestones" | "blocks")[] = [
            ...(wantMilestones ? (["milestones"] as const) : []),
            ...(wantBlocks ? (["blocks"] as const) : []),
          ];
          if (events.length === 0) {
            setFormError("Follow at least one event class — milestones or blocks.");
            return;
          }
          setFormError("");
          subscribe.mutate({ taskId, subscriber: subscriber.trim(), events });
        }}
      >
        <h2 className="text-sm font-semibold">New subscription</h2>
        <div className="mt-3 flex flex-col gap-3">
          <label className="flex flex-col gap-1 text-[13px] text-[var(--dim)]">
            Programme
            <select
              aria-label="Programme to follow"
              value={taskId}
              onChange={(e) => setTaskId(e.target.value === "" ? "" : Number(e.target.value))}
              className="rounded-lg border px-2 py-1.5 text-sm"
              style={{
                background: "var(--surface-2)",
                borderColor: "var(--border)",
                color: "var(--text)",
                minHeight: "2.5rem",
              }}
            >
              <option value="">Choose a programme…</option>
              {taskOptions.map((t) => (
                <option key={t.id} value={t.id}>
                  {t.title}
                </option>
              ))}
            </select>
          </label>
          <label className="flex flex-col gap-1 text-[13px] text-[var(--dim)]">
            Subscriber label
            <input
              {...FIELDS.subscribe.subscriber}
              className="rounded-lg border px-3 py-2 text-sm outline-none placeholder:text-[var(--dim)]"
              style={{
                background: "var(--surface-2)",
                borderColor: "var(--border)",
                color: "var(--text)",
                minHeight: "2.5rem",
              }}
              placeholder="e.g. Stakeholder — weekly review"
              value={subscriber}
              onChange={(e) => setSubscriber(e.target.value)}
            />
          </label>
          <fieldset className="flex flex-wrap gap-4">
            <legend className="text-[13px] text-[var(--dim)]">Events</legend>
            <label className="flex items-center gap-2 text-sm">
              <input
                type="checkbox"
                aria-label="Follow milestones"
                checked={wantMilestones}
                onChange={(e) => setWantMilestones(e.target.checked)}
              />
              Milestones
            </label>
            <label className="flex items-center gap-2 text-sm">
              <input
                type="checkbox"
                aria-label="Follow blocks"
                checked={wantBlocks}
                onChange={(e) => setWantBlocks(e.target.checked)}
              />
              Blocks
            </label>
          </fieldset>
          {formError && (
            <p role="alert" className="text-[13px]" style={{ color: "var(--danger)" }}>
              {formError}
            </p>
          )}
          <div>
            <button
              type="submit"
              disabled={subscribe.isPending}
              className="rounded-full px-4 py-2 text-sm font-semibold disabled:opacity-50"
              style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.5rem" }}
            >
              {subscribe.isPending ? "Subscribing…" : "Subscribe"}
            </button>
          </div>
        </div>
      </form>

      {subsQuery.isPending && <p className="py-6 text-sm text-[var(--dim)]">Loading subscriptions…</p>}
      {subsQuery.error && (
        <p className="py-6 text-sm" style={{ color: "var(--danger)" }}>
          Couldn't load subscriptions.
        </p>
      )}
      {subsQuery.data && subscriptions.length === 0 && (
        <div
          className="rounded-[var(--radius)] border border-dashed p-6 text-center"
          style={{ borderColor: "var(--border)" }}
        >
          <p className="text-base font-medium">No subscriptions yet</p>
          <p className="mx-auto mt-1 max-w-sm text-sm text-[var(--dim)]">
            Subscribe a stakeholder label to a programme's milestones and blocks, then open its
            feed to see the events that have actually landed since.
          </p>
        </div>
      )}
      <ul className="flex flex-col gap-3">
        {subscriptions.map((sub) => (
          <li
            key={sub.id}
            className="rounded-[var(--radius)] border p-4"
            style={{ background: "var(--surface)", borderColor: "var(--border)" }}
          >
            <div className="flex flex-wrap items-start justify-between gap-2">
              <div className="min-w-0">
                <h2 className="text-base font-semibold leading-snug">{sub.subscriber}</h2>
                <p className="mt-0.5 text-sm text-[var(--dim)]">
                  {sub.taskTitle} · since {formatTime(sub.createdAt)}
                </p>
                <p className="mt-1 flex flex-wrap gap-1.5">
                  {sub.events.map((eventClass) => (
                    <span
                      key={eventClass}
                      className="rounded-full border px-2 py-0.5 text-xs capitalize"
                      style={{ borderColor: "var(--border)", color: "var(--dim)" }}
                    >
                      {eventClass}
                    </span>
                  ))}
                </p>
              </div>
              <div className="flex shrink-0 gap-2">
                <button
                  type="button"
                  aria-expanded={openFeedId === sub.id}
                  onClick={() => setOpenFeedId(openFeedId === sub.id ? null : sub.id)}
                  className="rounded-full border px-3 py-1 text-[13px] font-medium"
                  style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
                >
                  {openFeedId === sub.id ? "Hide feed" : "View feed"}
                </button>
                <button
                  type="button"
                  aria-label={`Remove subscription for ${sub.subscriber}`}
                  disabled={unsubscribe.isPending}
                  onClick={() => unsubscribe.mutate(sub.id)}
                  className="rounded-full border px-3 py-1 text-[13px] disabled:opacity-50"
                  style={{ borderColor: "var(--border)", color: "var(--danger)", minHeight: "2.25rem" }}
                >
                  Remove
                </button>
              </div>
            </div>
            {openFeedId === sub.id && <SubscriptionFeed subscriptionId={sub.id} />}
          </li>
        ))}
      </ul>
    </div>
  );
}

// — Wave 24: per-thread window + scroll memory ——————————————————————————————
// A long thread renders in windows of THREAD_WINDOW_STEP entries (latest
// first, "show earlier" grows the window). Each thread's window size and
// scroll offset are remembered — in this module for the session and in
// local storage across visits — so leaving a task and coming back, or a
// push/poll refresh landing, never loses the reader's place.
const THREAD_WINDOW_STEP = 60;
const THREAD_MEMORY_KEY = "ath-thread-memory-v1";
type ThreadMemory = { windowSize: number; scrollY: number };
const threadMemory = new Map<number, ThreadMemory>();
let threadMemoryLoaded = false;

function loadThreadMemory(): void {
  if (threadMemoryLoaded) return;
  threadMemoryLoaded = true;
  try {
    const raw = window.localStorage.getItem(THREAD_MEMORY_KEY);
    if (!raw) return;
    const parsed = JSON.parse(raw) as Record<string, Partial<ThreadMemory>>;
    for (const [key, value] of Object.entries(parsed)) {
      const id = Number(key);
      if (!Number.isFinite(id)) continue;
      threadMemory.set(id, {
        windowSize:
          typeof value.windowSize === "number" && value.windowSize > 0
            ? value.windowSize
            : THREAD_WINDOW_STEP,
        scrollY: typeof value.scrollY === "number" && value.scrollY > 0 ? value.scrollY : 0,
      });
    }
  } catch {
    // Storage unavailable: the in-memory map still covers the session.
  }
}

function getThreadMemory(taskId: number): ThreadMemory | undefined {
  loadThreadMemory();
  return threadMemory.get(taskId);
}

function saveThreadMemory(taskId: number, patch: Partial<ThreadMemory>): void {
  loadThreadMemory();
  const prev = threadMemory.get(taskId) ?? { windowSize: THREAD_WINDOW_STEP, scrollY: 0 };
  threadMemory.set(taskId, { ...prev, ...patch });
  try {
    const entries = [...threadMemory.entries()].slice(-40);
    window.localStorage.setItem(THREAD_MEMORY_KEY, JSON.stringify(Object.fromEntries(entries)));
  } catch {
    // Session-only memory is still better than none.
  }
}

// — Recent edits strip (Wave 35) ————————————————————————————————————————————
// A compact per-task summary of the latest recorded edit events (kind
// "edit" entries): file + time, newest first. Fed ONLY from recorded
// edit events — the Space has no file-system access, so with none
// recorded the strip says so rather than implying coverage.
function RecentEditsStrip({ entries }: { entries: Entry[] }) {
  const edits = entries.filter((e) => e.kind === "edit").slice(-5).reverse();
  return (
    <section
      aria-label="Recent edits"
      className="mt-3 rounded-[var(--radius)] border px-3.5 py-3"
      style={{ background: "var(--surface)", borderColor: "var(--border)" }}
    >
      <p className="text-sm font-bold">Recent edits</p>
      <p className="mt-0.5 text-xs text-[var(--dim)]">
        Edits are recorded by the working session as they happen — live-as-reported.
      </p>
      {edits.length === 0 ? (
        <p className="mt-2 text-sm text-[var(--dim)]">
          No edits recorded for this task yet — recorded edits will appear here as the working
          session reports them.
        </p>
      ) : (
        <ul className="mt-2 flex flex-col gap-1.5">
          {edits.map((e) => {
            const summary =
              e.body.split("\n").map((l) => l.trim()).find((l) => l.length > 0) ?? "";
            return (
              <li key={e.id} className="flex flex-wrap items-baseline gap-x-2 gap-y-0.5 text-[13px]">
                <span className="ath-data break-all font-medium">{e.callSummary ?? "file"}</span>
                <span className="text-[var(--dim)]">{formatRelativeTime(e.createdAt)}</span>
                {summary && <span className="w-full text-[var(--dim)]">{summary}</span>}
              </li>
            );
          })}
        </ul>
      )}
    </section>
  );
}

// — Wave 36: Issues panel (Linear / Notion tree) ———————————————————————————
// Renders the latest recorded issue-tree snapshot for the task, nested and
// indented. The Space has no live connector access: the tree arrives as a
// recorded snapshot from the tracking gateway, and the header says so.
function IssueTreeNodes({ nodes, depth }: { nodes: IssueTreeNodeItem[]; depth: number }) {
  return (
    <ul className="flex flex-col gap-1.5" aria-label={depth === 0 ? "Issue tree" : undefined}>
      {nodes.map((node, i) => (
        <li key={`${node.key}-${i}`} style={{ marginLeft: depth > 0 ? 18 : 0 }}>
          <div
            className="flex flex-wrap items-center gap-x-2 gap-y-1 rounded-lg border px-2.5 py-1.5"
            style={{ borderColor: "var(--border)", background: "var(--surface-2)" }}
          >
            <span className="ath-data text-xs font-bold">{node.key}</span>
            {node.url ? (
              <a
                href={node.url}
                target="_blank"
                rel="noreferrer"
                className="text-sm font-medium underline decoration-dotted underline-offset-2"
                aria-label={`Open ${node.key} in Linear: ${node.title}`}
              >
                {node.title}
              </a>
            ) : (
              // The read-side sanitiser drops non-http(s) URLs to ""
              // (PR #135 review F-82): render the title as inert text
              // — an empty href would reload the Space and lose state.
              <span className="text-sm font-medium">{node.title}</span>
            )}
            {node.notionUrl && (
              <a
                href={node.notionUrl}
                target="_blank"
                rel="noreferrer"
                className="text-xs underline decoration-dotted underline-offset-2 text-[var(--dim)]"
                aria-label={`Open ${node.key} in Notion`}
              >
                Notion ↗
              </a>
            )}
            {node.status && (
              <span
                className="rounded-full border px-2 py-0.5 text-[11px] font-semibold"
                style={{ borderColor: "var(--border)", color: "var(--dim)" }}
              >
                {node.status}
              </span>
            )}
          </div>
          {node.children.length > 0 && <div className="mt-1.5"><IssueTreeNodes nodes={node.children} depth={depth + 1} /></div>}
        </li>
      ))}
    </ul>
  );
}

function IssuesPanel({ taskId }: { taskId: number }) {
  const q = useQuery({
    queryKey: ["issue-tree", taskId],
    queryFn: () => api.getIssueTree({ taskId }),
  });
  const tree = q.data && q.data.recorded ? q.data.tree : null;
  return (
    <section
      aria-label="Issues — Linear and Notion tree"
      className="mt-3 rounded-[var(--radius)] border px-3.5 py-3"
      style={{ background: "var(--surface)", borderColor: "var(--border)" }}
    >
      <h2 className="text-sm font-semibold">Issues — Linear / Notion</h2>
      <p className="mt-1 text-xs text-[var(--dim)]">
        Recorded from the tracking gateway by a Muse session — the Space has no live connector access.
      </p>
      {q.isPending && <p className="mt-2 text-sm text-[var(--dim)]">Loading the recorded issue tree…</p>}
      {q.error && (
        <p className="mt-2 text-sm" style={{ color: "var(--danger)" }} role="alert">
          The recorded issue tree could not be loaded. Nothing was changed — reload the task to retry.
        </p>
      )}
      {q.data && !tree && (
        <p className="mt-2 text-sm text-[var(--dim)]">
          No issue tree recorded for this task yet. When a Muse session records one from the tracking
          gateway, the nested Linear issues — with their Notion pages alongside — appear here.
        </p>
      )}
      {tree && (
        <>
          <p className="ath-data mt-2 text-xs text-[var(--dim)]">
            Recorded {formatTime(tree.recordedAt)} · by {tree.recordedBy}
            {tree.sourceNote ? ` · ${tree.sourceNote}` : ""}
          </p>
          <div className="mt-2.5">
            <IssueTreeNodes nodes={tree.issues} depth={0} />
          </div>
        </>
      )}
    </section>
  );
}

// — Wave 36: The Planner ————————————————————————————————————————————————————
// Replaces the wave TODO in the task detail. Sits directly above the
// composer (the chat/entry bar), is minimizable / normal / maximized for
// the session, and turns the wave list into a plan the owner can act on:
// resequence and split apply for real through recordPlannerAction, and a
// blocked wave's move-past owner-switch raises a real approval — the
// Planner itself decides nothing.
type PlannerMode = "minimized" | "normal" | "maximized";
const PLANNER_MODE_CYCLE: Record<PlannerMode, PlannerMode> = {
  minimized: "normal",
  normal: "maximized",
  maximized: "minimized",
};
const PLANNER_MODE_LABEL: Record<PlannerMode, string> = {
  minimized: "Minimized",
  normal: "Normal",
  maximized: "Maximized",
};

function PlannerWaveRow({
  taskId,
  wave,
  waves,
  onDone,
  onNotify,
}: {
  taskId: number;
  wave: Wave;
  waves: Wave[];
  onDone: () => void;
  onNotify: (message: string, kind: ToastKind) => void;
}) {
  const [splitOpen, setSplitOpen] = useState(false);
  const [splitTitle, setSplitTitle] = useState("");
  const [splitError, setSplitError] = useState("");
  const [ownerOpen, setOwnerOpen] = useState(false);
  const [ownerQuestion, setOwnerQuestion] = useState("");
  const [ownerOptionA, setOwnerOptionA] = useState("");
  const [ownerOptionB, setOwnerOptionB] = useState("");
  const [ownerError, setOwnerError] = useState("");

  const setWave = useMutation({
    mutationFn: async (status: WaveStatus) => await api.setWaveStatus({ waveId: wave.id, status }),
    // A rejected status change must be visible (PR #135 review
    // F-83): silently reverting reads as a successful tick.
    onError: (e) =>
      onNotify(e instanceof Error ? e.message : "The wave status change was rejected.", "block"),
    onSettled: onDone,
  });
  const planner = useMutation({
    mutationFn: async (args: { action: "resequence" | "split" | "owner-switch"; payload: Record<string, unknown> }) =>
      await api.recordPlannerAction({ taskId, waveId: wave.id, action: args.action, payload: args.payload }),
    onError: () => {},
  });

  const idx = waves.findIndex((w) => w.id === wave.id);
  const prevWave = idx > 0 ? waves[idx - 1] : undefined;
  const nextWave = idx >= 0 && idx < waves.length - 1 ? waves[idx + 1] : undefined;
  const canResequence = wave.status !== "done";
  const canMoveEarlier = canResequence && prevWave !== undefined && prevWave.status !== "done";
  const canMoveLater = canResequence && nextWave !== undefined && nextWave.status !== "done";
  const canSplit = wave.status !== "done";
  const blocked = wave.status === "blocked";
  const done = wave.status === "done";

  const doSplit = () => {
    if (!splitTitle.trim()) {
      setSplitError("Give the new wave a title.");
      return;
    }
    setSplitError("");
    planner.mutate(
      { action: "split", payload: { newTitle: splitTitle.trim() } },
      {
        onSuccess: (r) => {
          setSplitOpen(false);
          setSplitTitle("");
          onNotify(`Wave split — new pending wave created (#${r.newWaveId ?? "?"}).`, "success");
          onDone();
        },
        onError: (e) => setSplitError(e instanceof Error ? e.message : "The split could not be recorded."),
      },
    );
  };

  const doOwnerSwitch = () => {
    if (!ownerQuestion.trim()) {
      setOwnerError("Write the decision the owner must make.");
      return;
    }
    const options = [ownerOptionA.trim(), ownerOptionB.trim()]
      .filter((label) => label.length > 0)
      .map((label) => ({ label, consequence: "" }));
    if (options.length < 1) {
      setOwnerError("Give the owner at least one option to choose.");
      return;
    }
    setOwnerError("");
    planner.mutate(
      { action: "owner-switch", payload: { question: ownerQuestion.trim(), options } },
      {
        onSuccess: (r) => {
          setOwnerOpen(false);
          setOwnerQuestion("");
          setOwnerOptionA("");
          setOwnerOptionB("");
          onNotify(
            `Owner decision raised — approval #${r.approvalId ?? "?"} is pending in the approval inbox. Nothing has been decided.`,
            "info",
          );
          onDone();
        },
        onError: (e) => setOwnerError(e instanceof Error ? e.message : "The approval could not be raised."),
      },
    );
  };

  return (
    <li
      className="border-b py-3 last:border-b-0"
      style={{ borderColor: "var(--border)" }}
      aria-label={`Plan wave ${wave.position}: ${wave.title}, status ${wave.status}`}
    >
      <div className="flex items-start gap-3">
        <button
          type="button"
          role="checkbox"
          aria-checked={done}
          aria-label={`Tick wave ${wave.position}: ${wave.title}`}
          onClick={() => setWave.mutate(done ? "running" : "done")}
          className="flex h-9 w-9 shrink-0 items-center justify-center rounded-full border text-sm font-semibold"
          style={{
            borderColor: done ? "var(--accent)" : "var(--border)",
            background: done ? "var(--accent)" : "transparent",
            color: done ? "var(--on-accent)" : "var(--dim)",
          }}
        >
          {done ? "✓" : wave.position}
        </button>
        <div className="min-w-0 flex-1">
          <p className="text-sm font-medium leading-snug" style={done ? { color: "var(--dim)", textDecoration: "line-through" } : undefined}>
            Wave {wave.position} — {wave.title}
          </p>
          {wave.detail && <p className="mt-0.5 text-[13px] text-[var(--dim)]">{wave.detail}</p>}
          <p className="mt-1 flex flex-wrap items-center gap-2">
            <span
              className="rounded-full border px-2 py-0.5 text-[11px] font-bold uppercase"
              style={{ borderColor: "var(--border)", color: statusColor(wave.status) }}
            >
              {wave.status}
            </span>
            <label className="sr-only" htmlFor={`planner-wave-status-${wave.id}`}>
              Status for wave {wave.position}
            </label>
            <select
              id={`planner-wave-status-${wave.id}`}
              value={wave.status}
              onChange={(e) => setWave.mutate(e.target.value as WaveStatus)}
              className="rounded-lg border px-2 py-1 text-[13px] capitalize"
              style={{ background: "var(--surface-2)", borderColor: "var(--border)", color: statusColor(wave.status), minHeight: "2rem" }}
            >
              {WAVE_STATUSES.map((s) => (
                <option key={s} value={s}>{s}</option>
              ))}
            </select>
          </p>

          {blocked && (
            <div
              className="mt-2 rounded-lg border px-3 py-2.5"
              style={{ borderColor: "var(--warn)", background: "var(--surface-2)" }}
              role="status"
              aria-label={`Unblock condition for wave ${wave.position}`}
            >
              <p className="text-xs font-bold" style={{ color: "var(--warn)" }}>Unblock condition</p>
              <p className="mt-1 text-[13px] leading-relaxed">
                {wave.blockReason ?? "Recorded as blocked — no block reason is on the record for this wave."}
              </p>
              <p className="mt-1.5 text-xs text-[var(--dim)]">
                Move past it: resequence this wave later in the plan, split it so the unblocked part can
                proceed, or ask the owner to decide — the options below apply for real.
              </p>
            </div>
          )}

          <div className="mt-2 flex flex-wrap gap-1.5">
            {canResequence && (
              <>
                <button
                  type="button"
                  disabled={!canMoveEarlier || planner.isPending}
                  aria-label={`Move wave ${wave.position} earlier in the plan`}
                  onClick={() =>
                    planner.mutate(
                      { action: "resequence", payload: { direction: "earlier" } },
                      { onSuccess: () => { onNotify(`Wave ${wave.position} moved earlier in the plan.`, "success"); onDone(); } },
                    )
                  }
                  className="rounded-full border px-3 py-1 text-[13px] font-medium disabled:opacity-40"
                  style={{ borderColor: "var(--border)", minHeight: "2rem" }}
                >
                  ↑ Earlier
                </button>
                <button
                  type="button"
                  disabled={!canMoveLater || planner.isPending}
                  aria-label={`Move wave ${wave.position} later in the plan`}
                  onClick={() =>
                    planner.mutate(
                      { action: "resequence", payload: { direction: "later" } },
                      { onSuccess: () => { onNotify(`Wave ${wave.position} moved later in the plan.`, "success"); onDone(); } },
                    )
                  }
                  className="rounded-full border px-3 py-1 text-[13px] font-medium disabled:opacity-40"
                  style={{ borderColor: "var(--border)", minHeight: "2rem" }}
                >
                  ↓ Later
                </button>
              </>
            )}
            {canSplit && (
              <button
                type="button"
                aria-expanded={splitOpen}
                aria-label={`Split wave ${wave.position} into two waves`}
                onClick={() => setSplitOpen((v) => !v)}
                className="rounded-full border px-3 py-1 text-[13px] font-medium"
                style={{ borderColor: "var(--border)", minHeight: "2rem" }}
              >
                Split wave
              </button>
            )}
            {blocked && (
              <button
                type="button"
                aria-expanded={ownerOpen}
                aria-label={`Ask the owner to decide how to move past blocked wave ${wave.position}`}
                onClick={() => setOwnerOpen((v) => !v)}
                className="rounded-full px-3 py-1 text-[13px] font-semibold"
                style={{ background: "var(--warn)", color: "#1a1200", minHeight: "2rem" }}
              >
                Ask owner to decide
              </button>
            )}
          </div>

          {splitOpen && canSplit && (
            <form
              className="mt-2 flex flex-col gap-2"
              onSubmit={(e) => { e.preventDefault(); doSplit(); }}
              aria-label={`Split wave ${wave.position}`}
            >
              <label className="text-[13px] text-[var(--dim)]" htmlFor={`split-title-${wave.id}`}>
                New wave title — the original keeps its title with a part marker and stays wave {wave.position}; the new wave is created pending right after it.
              </label>
              <input
                id={`split-title-${wave.id}`}
                aria-label="New wave title for the split"
                className={fieldClass}
                style={{ background: "var(--surface-2)", borderColor: "var(--border)" }}
                placeholder="What the new wave delivers"
                value={splitTitle}
                onChange={(e) => setSplitTitle(e.target.value)}
              />
              {splitError && <p role="alert" className="text-[13px]" style={{ color: "var(--danger)" }}>{splitError}</p>}
              <div className="flex gap-2">
                <button type="submit" disabled={planner.isPending} className="rounded-full px-3.5 py-1.5 text-[13px] font-semibold disabled:opacity-50" style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2rem" }}>
                  Split into two waves
                </button>
                <button type="button" onClick={() => setSplitOpen(false)} className="rounded-full border px-3 py-1.5 text-[13px]" style={{ borderColor: "var(--border)", minHeight: "2rem" }}>
                  Cancel
                </button>
              </div>
            </form>
          )}

          {ownerOpen && blocked && (
            <form
              className="mt-2 flex flex-col gap-2"
              onSubmit={(e) => { e.preventDefault(); doOwnerSwitch(); }}
              aria-label={`Owner decision for wave ${wave.position}`}
            >
              <label className="text-[13px] text-[var(--dim)]" htmlFor={`owner-question-${wave.id}`}>
                The decision the owner must make — this raises a pending approval in the approval inbox and decides nothing here.
              </label>
              <input
                id={`owner-question-${wave.id}`}
                aria-label="Decision question for the owner"
                className={fieldClass}
                style={{ background: "var(--surface-2)", borderColor: "var(--border)" }}
                placeholder="e.g. Skip this wave, resequence it, or wait for the dependency?"
                value={ownerQuestion}
                onChange={(e) => setOwnerQuestion(e.target.value)}
              />
              <input
                aria-label="First option for the owner"
                className={fieldClass}
                style={{ background: "var(--surface-2)", borderColor: "var(--border)" }}
                placeholder="Option A"
                value={ownerOptionA}
                onChange={(e) => setOwnerOptionA(e.target.value)}
              />
              <input
                aria-label="Second option for the owner"
                className={fieldClass}
                style={{ background: "var(--surface-2)", borderColor: "var(--border)" }}
                placeholder="Option B (optional)"
                value={ownerOptionB}
                onChange={(e) => setOwnerOptionB(e.target.value)}
              />
              {ownerError && <p role="alert" className="text-[13px]" style={{ color: "var(--danger)" }}>{ownerError}</p>}
              <div className="flex gap-2">
                <button type="submit" disabled={planner.isPending} className="rounded-full px-3.5 py-1.5 text-[13px] font-semibold disabled:opacity-50" style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2rem" }}>
                  Raise approval
                </button>
                <button type="button" onClick={() => setOwnerOpen(false)} className="rounded-full border px-3 py-1.5 text-[13px]" style={{ borderColor: "var(--border)", minHeight: "2rem" }}>
                  Cancel
                </button>
              </div>
            </form>
          )}
          {planner.error && !splitOpen && !ownerOpen && (
            <p role="alert" className="mt-1.5 text-[13px]" style={{ color: "var(--danger)" }}>
              {planner.error instanceof Error ? planner.error.message : "That planner move could not be recorded."}
            </p>
          )}
        </div>
      </div>
    </li>
  );
}

function PlannerPanel({
  taskId,
  waves,
  onDone,
  onNotify,
}: {
  taskId: number;
  waves: Wave[];
  onDone: () => void;
  onNotify: (message: string, kind: ToastKind) => void;
}) {
  const [mode, setMode] = useState<PlannerMode>("normal");
  const doneCount = waves.filter((w) => w.status === "done").length;
  const blockedCount = waves.filter((w) => w.status === "blocked").length;
  return (
    <section
      id="task-panel-waves"
      aria-label="Planner"
      className="mb-4 mt-3 rounded-[var(--radius)] border"
      style={{ background: "var(--surface)", borderColor: blockedCount > 0 ? "var(--warn)" : "var(--border)" }}
    >
      <div className="flex flex-wrap items-center gap-x-3 gap-y-2 px-4 pt-3.5">
        <h2 className="text-base font-semibold">
          Planner{" "}
          <span className="text-sm font-normal text-[var(--dim)]">
            — {doneCount} of {waves.length} ticked{blockedCount > 0 ? ` · ${blockedCount} blocked` : ""}
          </span>
        </h2>
        <button
          type="button"
          onClick={() => setMode((m) => PLANNER_MODE_CYCLE[m])}
          aria-label={`Planner view: ${PLANNER_MODE_LABEL[mode]}. Activate to cycle to ${PLANNER_MODE_LABEL[PLANNER_MODE_CYCLE[mode]]}.`}
          className="ml-auto rounded-full border px-3 py-1 text-[13px] font-medium"
          style={{ borderColor: "var(--border)", color: "var(--dim)", minHeight: "2rem" }}
        >
          View: {PLANNER_MODE_LABEL[mode]} ↻
        </button>
      </div>
      <p className="px-4 pb-1 pt-1 text-xs leading-relaxed text-[var(--dim)]">
        Plan changes are recorded here and mirrored into the programme's state file by the owning session
        from the bus event — the Space cannot write host files.
      </p>
      {mode !== "minimized" && (
        <div
          className="overflow-y-auto px-4 pb-3"
          style={{ maxHeight: mode === "maximized" ? "75vh" : "26rem" }}
        >
          <ul className="flex flex-col">
            {waves.map((wave) => (
              <PlannerWaveRow key={wave.id} taskId={taskId} wave={wave} waves={waves} onDone={onDone} onNotify={onNotify} />
            ))}
            {waves.length === 0 && (
              <li className="py-2 text-sm text-[var(--dim)]">No waves yet — add the first one below.</li>
            )}
          </ul>
          <AddWaveForm taskId={taskId} onAdded={onDone} />
        </div>
      )}
    </section>
  );
}

function TaskDetail({
  taskId,
  onBack,
  focusEntryId,
  focusPanel,
  onFocusEntryConsumed,
  onFocusPanelConsumed,
  onOpenPalette,
  onNotify,
  focusMode,
  onToggleFocus,
  viewPrefs,
  onViewPrefsChange,
  prefsPersisted,
  onOpenUplift,
}: {
  taskId: number;
  onBack: () => void;
  focusEntryId?: number | null;
  focusPanel?: string | null;
  onFocusEntryConsumed?: () => void;
  onFocusPanelConsumed?: () => void;
  onOpenPalette: () => void;
  onNotify: (message: string, kind: ToastKind) => void;
  focusMode: boolean;
  onToggleFocus: () => void;
  viewPrefs: ViewPrefs;
  onViewPrefsChange: (next: ViewPrefs) => void;
  prefsPersisted: boolean;
  onOpenUplift?: (sessionId: string) => void;
}) {
  const [showDisplay, setShowDisplay] = useState(false);
  const queryClient = useQueryClient();
  // Per-task push subscription: changes to THIS task (new entries, tool call
  // start/complete, wave and status changes) re-read the thread immediately.
  // Polling stays as the fallback (and a slow watchdog while live).
  const { transport, noteDataStamp } = useLiveUpdates({ taskId });
  const detail = useQuery({
    queryKey: ["task", taskId],
    queryFn: () => api.getTask({ taskId }),
    refetchInterval: transport === "live" ? WATCHDOG_INTERVAL_MS : POLL_INTERVAL_MS,
  });
  const telemetryQuery = useQuery({
    queryKey: ["telemetry", taskId],
    queryFn: () => api.getTelemetry({ taskId }),
    refetchInterval: transport === "live" ? WATCHDOG_INTERVAL_MS : POLL_INTERVAL_MS,
  });
  const telemetryData: TaskTelemetry | null = telemetryQuery.data?.task ?? null;
  const data = detail.data;
  // Report real data changes so the live channel can prove (or lose) itself.
  const detailStamp = data
    ? `${data.task.updatedAt}:${data.entries.length}:${data.entries[data.entries.length - 1]?.id ?? 0}:${data.waves.map((w) => w.status).join(",")}`
    : "";
  useEffect(() => {
    if (detailStamp) noteDataStamp(detailStamp);
  }, [detailStamp, noteDataStamp]);
  // Toast on landings and blocks for this task (Wave 21), plus the one-time
  // completion state: when a refresh shows this task newly done, the header
  // carries a brief mission-control completion banner. The first load only
  // seeds the snapshot — a task that was already done stays quiet.
  const prevDetailRef = useRef<{ wavesDone: number; status: TaskStatus } | null>(null);
  const [celebrate, setCelebrate] = useState(false);
  // The banner's dismiss timer lives in its own effect keyed only on
  // `celebrate` (PR #135 follow-up F-102): arming it inside the notify
  // effect above meant every data refresh cleaned the timer up before
  // it could fire, so the banner never auto-dismissed.
  useEffect(() => {
    if (!celebrate) return;
    const t = setTimeout(() => setCelebrate(false), 7000);
    return () => clearTimeout(t);
  }, [celebrate]);
  useEffect(() => {
    if (!data) return;
    const wavesDone = data.waves.filter((w) => w.status === "done").length;
    const prev = prevDetailRef.current;
    prevDetailRef.current = { wavesDone, status: data.task.status };
    if (!prev) return;
    if (data.task.status === "done" && prev.status !== "done") {
      setCelebrate(true);
      onNotify(`Programme complete — "${data.task.title}" has ticked every wave.`, "success");
    }
    if (data.task.status === "blocked" && prev.status !== "blocked") {
      onNotify(`Blocked — "${data.task.title}": ${data.task.statusLine}`, "block");
    } else if (wavesDone > prev.wavesDone) {
      onNotify(
        `Wave landed — "${data.task.title}": ${wavesDone} of ${data.waves.length} waves ticked.`,
        "success",
      );
    }
  }, [data, onNotify]);
  const now = useNow();
  const fetchedAt = detail.dataUpdatedAt ? new Date(detail.dataUpdatedAt) : null;
  const staleSecs = fetchedAt ? Math.max(0, Math.round((now - fetchedAt.getTime()) / 1000)) : null;
  const threadEndRef = useRef<HTMLDivElement>(null);
  const entryCount = data?.entries.length ?? 0;

  // — Wave 24: thread windowing + scroll memory ——————————————————————————
  const [threadWindowSize, setThreadWindowSize] = useState<number>(
    () => getThreadMemory(taskId)?.windowSize ?? THREAD_WINDOW_STEP,
  );
  const positionedRef = useRef(false);
  const pinnedRef = useRef(false);
  const prependAnchorRef = useRef<{ height: number; y: number } | null>(null);
  // Focus requests already acted on (Wave 74.1 round 2, F-1): each
  // focusEntryId / focusPanel value is honoured exactly once. The refs
  // remember the consumed request so a later data refresh cannot
  // refire the scroll while the parent's state clear is in flight —
  // and so the panel jump's 80ms timer, once armed, is never cancelled
  // by an unrelated fetch cycle. A ref resets when its focus value
  // clears, so a later identical request is honoured again.
  const handledEntryFocusRef = useRef<number | null>(null);
  const handledPanelFocusRef = useRef<string | null>(null);
  const panelFocusTimerRef = useRef<number | null>(null);

  useEffect(() => {
    saveThreadMemory(taskId, { windowSize: threadWindowSize });
  }, [taskId, threadWindowSize]);

  // Remember this thread's scroll offset as the reader moves, and whether
  // they are pinned to the latest entry (within 240px of the bottom).
  useEffect(() => {
    let ticking = false;
    const onScroll = () => {
      if (ticking) return;
      ticking = true;
      requestAnimationFrame(() => {
        ticking = false;
        const doc = document.documentElement;
        pinnedRef.current = doc.scrollHeight - (window.scrollY + window.innerHeight) < 240;
        saveThreadMemory(taskId, { scrollY: window.scrollY });
      });
    };
    window.addEventListener("scroll", onScroll, { passive: true });
    return () => window.removeEventListener("scroll", onScroll);
  }, [taskId]);

  // Growing the window prepends older entries above the reader: shift the
  // offset by exactly the height they added so the page appears unmoved.
  useEffect(() => {
    const anchor = prependAnchorRef.current;
    if (!anchor) return;
    prependAnchorRef.current = null;
    const delta = document.documentElement.scrollHeight - anchor.height;
    if (delta > 0) window.scrollTo(0, anchor.y + delta);
  }, [threadWindowSize]);

  useEffect(() => {
    if (!data || entryCount === 0) return;
    // A deep link (e.g. from the Verify report) lands on its entry,
    // growing the window first when the entry sits above it. Once the
    // positioning has acted, the focus is CONSUMED (PR #135 follow-up
    // F-103): clearing it in the parent stops every later poll/push
    // refresh from snapping the reader back to the linked entry. The
    // request is also marked handled HERE (Wave 74.1 round 2, F-1) so
    // this effect — which necessarily re-runs on every data refresh —
    // can never act on the same focus request twice, even before the
    // parent's clear lands.
    if (focusEntryId == null) {
      handledEntryFocusRef.current = null;
    } else if (handledEntryFocusRef.current !== focusEntryId) {
      const idx = data.entries.findIndex((e) => e.id === focusEntryId);
      if (idx >= 0 && entryCount - idx > threadWindowSize) {
        setThreadWindowSize(entryCount - idx + 10);
        return;
      }
      const el = document.getElementById(`thread-entry-${focusEntryId}`);
      if (el) {
        el.scrollIntoView({ block: "center" });
        positionedRef.current = true;
        handledEntryFocusRef.current = focusEntryId;
        onFocusEntryConsumed?.();
        return;
      }
      if (idx < 0) {
        // The linked entry is not in this thread (stale link): consume
        // the focus so it is not retried on every refresh.
        handledEntryFocusRef.current = focusEntryId;
        onFocusEntryConsumed?.();
      }
    }
    // First positioning for this visit: restore the remembered offset for
    // this thread, or open at the latest entry as before.
    if (!positionedRef.current) {
      positionedRef.current = true;
      const saved = getThreadMemory(taskId);
      if (saved && saved.scrollY > 0) {
        window.scrollTo(0, saved.scrollY);
      } else {
        threadEndRef.current?.scrollIntoView({ block: "end" });
      }
      return;
    }
    // Later refreshes never move a reader who has scrolled up; a reader
    // pinned to the bottom stays with the newest entry.
    if (pinnedRef.current) {
      threadEndRef.current?.scrollIntoView({ block: "end" });
    }
  }, [data, entryCount, focusEntryId, taskId, threadWindowSize, onFocusEntryConsumed]);

  const showEarlierEntries = () => {
    prependAnchorRef.current = {
      height: document.documentElement.scrollHeight,
      y: window.scrollY,
    };
    setThreadWindowSize((w) => w + THREAD_WINDOW_STEP);
  };

  // Command-palette panel jumps land on the named panel once the task has
  // loaded (panels are anchored by id: waves, panels, telemetry, thread).
  // The focus is consumed once the jump has fired (PR #135 follow-up
  // F-103), so later refreshes do not re-scroll to the panel.
  //
  // Round 2 (F-1): the timer is armed exactly once per focus request
  // and is NOT owned by this effect's cleanup. The previous form
  // returned clearTimeout as the cleanup of an effect that depended on
  // `data`, so any fetch landing within the 80ms window cancelled the
  // scroll — and the re-run armed a fresh timer whose fate depended on
  // the next poll. Now the armed timer lives in a ref, the effect only
  // arms it when this request has not been handled yet, and it is
  // cleared only on unmount or when a different panel is requested.
  useEffect(() => {
    if (!focusPanel) {
      handledPanelFocusRef.current = null;
      return;
    }
    if (!data) return;
    if (handledPanelFocusRef.current === focusPanel) return;
    handledPanelFocusRef.current = focusPanel;
    const panel = focusPanel;
    if (panelFocusTimerRef.current != null) {
      window.clearTimeout(panelFocusTimerRef.current);
    }
    panelFocusTimerRef.current = window.setTimeout(() => {
      panelFocusTimerRef.current = null;
      document
        .getElementById(`task-panel-${panel}`)
        ?.scrollIntoView({ block: "start" });
      onFocusPanelConsumed?.();
    }, 80);
  }, [focusPanel, data, onFocusPanelConsumed]);

  useEffect(
    () => () => {
      if (panelFocusTimerRef.current != null) {
        window.clearTimeout(panelFocusTimerRef.current);
        panelFocusTimerRef.current = null;
      }
    },
    [],
  );

  const invalidate = () => {
    queryClient.invalidateQueries({ queryKey: ["task", taskId] });
    queryClient.invalidateQueries({ queryKey: ["tasks"] });
    queryClient.invalidateQueries({ queryKey: ["telemetry", taskId] });
    queryClient.invalidateQueries({ queryKey: ["telemetry-fleet"] });
  };

  const completeCall = useMutation({
    mutationFn: async (args: { callId: number; body: string; toolStatus: "ok" | "error" }) =>
      await api.completeToolCall({ taskId, ...args }),
    onError: (e) =>
      onNotify(e instanceof Error ? e.message : "The tool-call completion was rejected.", "block"),
    onSettled: invalidate,
  });

  const setTaskStatus = useMutation({
    mutationFn: async (status: TaskStatus | null) => await api.setTaskStatus({ taskId, status }),
    onError: (e) =>
      onNotify(e instanceof Error ? e.message : "The task status change was rejected.", "block"),
    onSettled: invalidate,
  });
  // Wave 24: setting Done from the status control takes the same confirm
  // step as a board drop into the Done lane — Done is a manual override,
  // and a programme is only complete when every wave is ticked.
  const [confirmDoneStatus, setConfirmDoneStatus] = useState(false);

  const [slaDraft, setSlaDraft] = useState("");
  const [slaError, setSlaError] = useState("");
  const setSla = useMutation({
    mutationFn: async (value: number | null) =>
      await api.setSlaLimit({ taskId, slaLimitMinutes: value }),
    onError: (e) => setSlaError(e instanceof Error ? e.message : "Couldn't set the SLA limit."),
    onSuccess: () => {
      setSlaDraft("");
      setSlaError("");
    },
    onSettled: invalidate,
  });

  // — Audit chain (Wave 4) ————————————————————————————————————————————————
  type VerifyOut = ApiResponse<typeof api, "verifyChain">;
  type ReceiptOut = ApiResponse<typeof api, "exportReceipt">["receipt"];
  const [verifyResult, setVerifyResult] = useState<VerifyOut | null>(null);
  const [receipt, setReceipt] = useState<ReceiptOut | null>(null);
  const [receiptError, setReceiptError] = useState("");
  const [copied, setCopied] = useState(false);

  const startChain = useMutation({
    mutationFn: async () => await api.initChain({ taskId }),
    onSuccess: () => setVerifyResult(null),
    onError: () => {},
    onSettled: invalidate,
  });

  const runVerify = useMutation({
    mutationFn: async () => await api.verifyChain({ taskId }),
    onSuccess: (r) => setVerifyResult(r),
    onError: () => {},
  });

  const runExport = useMutation({
    mutationFn: async () => await api.exportReceipt({ taskId }),
    onSuccess: (r) => {
      setReceipt(r.receipt);
      setReceiptError("");
      setCopied(false);
    },
    onError: (e) =>
      setReceiptError(e instanceof Error ? e.message : "Couldn't export the receipt."),
  });

  const receiptJson = receipt ? JSON.stringify(receipt, null, 2) : "";
  const copyReceipt = async () => {
    try {
      await navigator.clipboard.writeText(receiptJson);
      setCopied(true);
    } catch {
      setCopied(false);
    }
  };
  const downloadReceipt = () => {
    const blob = new Blob([receiptJson], { type: "application/json" });
    const url = URL.createObjectURL(blob);
    const a = document.createElement("a");
    a.href = url;
    a.download = `task-${taskId}-audit-receipt.json`;
    a.click();
    URL.revokeObjectURL(url);
  };

  const remove = useMutation({
    mutationFn: async () => await api.deleteTask({ taskId }),
    onSuccess: () => {
      queryClient.invalidateQueries({ queryKey: ["tasks"] });
      onBack();
    },
    onError: () => {},
  });
  // Wave 36: click-to-rename. The editor writes through renameTask, which
  // updates the task record's own title field — the field every surface
  // (list, detail header, Board) reads.
  const [editingTitle, setEditingTitle] = useState(false);
  const [titleDraft, setTitleDraft] = useState("");
  const [titleError, setTitleError] = useState("");
  const rename = useMutation({
    mutationFn: async (title: string) => await api.renameTask({ taskId, title }),
    onSuccess: (r) => {
      setEditingTitle(false);
      setTitleError("");
      onNotify(`Renamed — "${r.oldTitle}" is now "${r.newTitle}".`, "success");
    },
    onError: (e) => setTitleError(e instanceof Error ? e.message : "The rename could not be saved."),
    onSettled: invalidate,
  });
  const saveTitle = () => {
    if (!titleDraft.trim()) {
      setTitleError("Give the task a title.");
      return;
    }
    setTitleError("");
    rename.mutate(titleDraft.trim());
  };
  const [confirmDelete, setConfirmDelete] = useState(false);
  const [threadView, setThreadView] = useState<"thread" | "tree">("thread");

  return (
    <div
      className={`mx-auto flex min-h-screen w-full flex-col px-4 ${focusMode ? "max-w-4xl" : "max-w-3xl"}`}
    >
      {focusMode ? (
        // Focus mode (Wave 23): the fleet chrome collapses to one slim bar
        // naming the programme and the way out — button or Esc.
        <div
          className="sticky top-0 z-20 -mx-4 flex items-center gap-3 px-4 pb-2 pt-4"
          style={{ background: "var(--bg)" }}
        >
          <span className="ath-data min-w-0 truncate text-xs text-[var(--dim)]">
            FOCUS · #{taskId}
            {data ? ` · ${data.task.title}` : ""}
          </span>
          <button
            type="button"
            onClick={onToggleFocus}
            aria-label="Exit focus mode (Escape)"
            className="ml-auto shrink-0 rounded-full px-3.5 py-1.5 text-sm font-semibold"
            style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }}
          >
            Exit focus (Esc)
          </button>
        </div>
      ) : (
        <div className="flex flex-wrap items-center gap-3 pb-2 pt-6">
          <button
            type="button"
            onClick={onBack}
            aria-label="Back to task list"
            className="rounded-full border px-3 py-1.5 text-sm"
            style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
          >
            ← Tasks
          </button>
          {data && (
            <span className="ath-data text-xs text-[var(--dim)]">
              #{taskId} · started {formatTime(data.task.createdAt)}
            </span>
          )}
          <span className="ml-auto flex gap-2">
            <button
              type="button"
              aria-pressed={showDisplay}
              aria-expanded={showDisplay}
              aria-label="Display settings: density, text size and entry times"
              onClick={() => setShowDisplay((v) => !v)}
              className="rounded-full border px-3 py-1.5 text-sm font-medium"
              style={{ borderColor: "var(--border)", color: "var(--dim)", minHeight: "2.25rem" }}
            >
              Display
            </button>
            <button
              type="button"
              onClick={onToggleFocus}
              aria-pressed={focusMode}
              aria-label="Enter focus mode: hide the fleet chrome and show only this programme"
              className="rounded-full border px-3 py-1.5 text-sm font-medium"
              style={{ borderColor: "var(--border)", color: "var(--dim)", minHeight: "2.25rem" }}
            >
              Focus
            </button>
            <button
              type="button"
              onClick={onOpenPalette}
              aria-label="Open command palette (Control or Command K)"
              className="rounded-full border px-3 py-1.5 text-sm font-medium"
              style={{ borderColor: "var(--border)", color: "var(--dim)", minHeight: "2.25rem" }}
            >
              ⌘K Commands
            </button>
          </span>
        </div>
      )}
      {showDisplay && !focusMode && (
        <div className="pb-3">
          <DisplaySettings
            prefs={viewPrefs}
            onChange={onViewPrefsChange}
            persisted={prefsPersisted}
          />
        </div>
      )}

      {detail.isPending && <TaskDetailSkeleton />}
      {detail.error && (
        <SceneState
          glyph="alert"
          danger
          title="Couldn't load this task"
          line="The thread didn't come back. Nothing was changed — retry the load, or go back to the list and reopen it."
          actionLabel="Retry"
          onAction={() => detail.refetch()}
        />
      )}

      {data && (
        <>
          <header className="pb-4">
            <h1 className="flex items-center gap-2.5 text-2xl font-semibold leading-tight">
              <PresenceDot status={data.task.status} liveness={data.task.liveness} />
              {editingTitle ? (
                <span className="flex min-w-0 flex-1 flex-wrap items-center gap-2">
                  <input
                    {...FIELDS.renameTask.title}
                    aria-label="Task title"
                    autoFocus
                    className="min-w-[200px] flex-1 rounded-lg border px-2.5 py-1.5 text-xl font-semibold outline-none"
                    style={{ background: "var(--surface-2)", borderColor: "var(--accent)", color: "var(--text)", minHeight: "2.5rem" }}
                    value={titleDraft}
                    onChange={(e) => setTitleDraft(e.target.value)}
                    onKeyDown={(e) => {
                      if (e.key === "Enter") { e.preventDefault(); saveTitle(); }
                      // Escape only cancels the rename (PR #135 review
                      // F-19): stop it reaching the App-level Escape
                      // handler, which would also navigate back.
                      if (e.key === "Escape") { e.stopPropagation(); setEditingTitle(false); setTitleError(""); }
                    }}
                  />
                  <button
                    type="button"
                    disabled={rename.isPending}
                    onClick={saveTitle}
                    className="rounded-full px-3.5 py-1.5 text-sm font-semibold disabled:opacity-50"
                    style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }}
                  >
                    Save name
                  </button>
                  <button
                    type="button"
                    onClick={() => { setEditingTitle(false); setTitleError(""); }}
                    className="rounded-full border px-3 py-1.5 text-sm"
                    style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
                  >
                    Cancel
                  </button>
                  {titleError && (
                    <span role="alert" className="w-full text-[13px] font-normal" style={{ color: "var(--danger)" }}>
                      {titleError}
                    </span>
                  )}
                </span>
              ) : (
                <button
                  type="button"
                  aria-label={`Rename task: ${data.task.title}. Activate to edit the title.`}
                  title="Click to rename"
                  onClick={() => { setTitleDraft(data.task.title); setTitleError(""); setEditingTitle(true); }}
                  className="min-w-0 rounded-lg px-1 -mx-1 text-left underline decoration-dotted decoration-[var(--dim)] underline-offset-4 hover:decoration-[var(--accent)]"
                  style={{ minHeight: "2.5rem" }}
                >
                  {data.task.title}
                </button>
              )}
            </h1>
            {celebrate && data.task.status === "done" && (
              <div
                className="ath-celebrate mt-3 rounded-[var(--radius)] border px-3.5 py-2.5"
                style={{ background: "var(--surface)", borderColor: "var(--accent)" }}
                role="status"
              >
                <p className="text-sm font-semibold" style={{ color: "var(--accent)" }}>
                  Programme complete
                </p>
                <p className="mt-0.5 text-[13px] text-[var(--dim)]">
                  All {data.waves.length} {data.waves.length === 1 ? "wave" : "waves"} ticked —{" "}
                  {data.task.title} has landed. The post-mortem panel below can capture the run.
                </p>
              </div>
            )}
            <p className="mt-1.5 flex flex-wrap items-center gap-x-2 gap-y-1 text-xs text-[var(--dim)]" aria-live="polite">
              <TransportBadge transport={transport} />
              <span>
                {transport === "live" ? "Live feed" : "Feed"} — last updated{" "}
                {fetchedAt ? formatClock(fetchedAt) : "…"}
                {staleSecs !== null && staleSecs > 6 ? ` (${staleSecs}s ago)` : ""} · last activity{" "}
                {formatTime(data.task.lastActivityAt)}
              </span>
            </p>
            <p className="mt-1 text-xs text-[var(--dim)]">
              Calls appear here when the owning session reports them at start and at end — a running
              call with an old last-activity time has gone quiet.
            </p>
            {data.task.currentActivity && (
              <div
                className="mt-3 flex items-center gap-2.5 rounded-[var(--radius)] border px-3.5 py-2.5 text-sm"
                style={{ borderColor: "var(--warn)", background: "var(--surface)" }}
                role="status"
              >
                <PulsingDot />
                <p className="min-w-0 font-medium" style={{ color: "var(--warn)" }}>
                  Currently running: <span className="ath-data">{data.task.currentActivity.toolName}</span> —{" "}
                  <span className="font-normal text-[var(--text)]">{data.task.currentActivity.summary}</span>{" "}
                  · <LiveElapsed startedAt={data.task.currentActivity.startedAt} />
                </p>
              </div>
            )}
            <div className="mt-2 flex flex-wrap items-center gap-x-4 gap-y-2">
              <StatusLine status={data.task.status} line={data.task.statusLine} manual={data.task.statusManual} />
              <label className="flex items-center gap-2 text-[13px] text-[var(--dim)]">
                Task status
                <select
                  aria-label="Set task status"
                  value={data.task.statusManual ? data.task.status : "auto"}
                  onChange={(e) => {
                    const next = e.target.value === "auto" ? null : (e.target.value as TaskStatus);
                    if (next === "done") {
                      setConfirmDoneStatus(true);
                      return;
                    }
                    setConfirmDoneStatus(false);
                    setTaskStatus.mutate(next);
                  }}
                  className="rounded-lg border px-2 py-1 text-[13px] capitalize"
                  style={{ background: "var(--surface)", borderColor: "var(--border)", color: "var(--text)", minHeight: "2.25rem" }}
                >
                  <option value="auto">From waves</option>
                  <option value="waiting">Waiting</option>
                  <option value="running">Running</option>
                  <option value="blocked">Blocked</option>
                  <option value="done">Done</option>
                </select>
              </label>
            </div>
            {confirmDoneStatus && data.task.status !== "done" && (
              <div
                className="mt-2.5 flex flex-wrap items-center gap-x-3 gap-y-2 rounded-[var(--radius)] border px-3.5 py-2.5"
                style={{ background: "var(--surface)", borderColor: "var(--warn)" }}
                role="alertdialog"
                aria-label="Confirm setting this task to Done"
              >
                <p className="min-w-[220px] flex-1 text-[13px] leading-relaxed">
                  A programme is only complete when every wave is ticked — this one has{" "}
                  {data.waves.filter((w) => w.status === "done").length} of {data.waves.length}{" "}
                  ticked. Setting Done sets a manual status override; the status line keeps showing
                  the wave counts.
                </p>
                <button
                  type="button"
                  autoFocus
                  disabled={setTaskStatus.isPending}
                  onClick={() => {
                    setConfirmDoneStatus(false);
                    setTaskStatus.mutate("done");
                  }}
                  className="rounded-full px-3.5 py-1.5 text-[13px] font-semibold disabled:opacity-50"
                  style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }}
                >
                  Set Done — manual override
                </button>
                <button
                  type="button"
                  onClick={() => setConfirmDoneStatus(false)}
                  className="rounded-full border px-3.5 py-1.5 text-[13px] font-medium"
                  style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
                >
                  Cancel
                </button>
              </div>
            )}
            {data.task.status === "done" && (
              <p className="mt-2 text-[13px]" style={{ color: "var(--accent)" }} role="status">
                This programme is set to done — a post-mortem can now be generated in the
                Post-mortem panel below.
              </p>
            )}
            <LaneActionsPanel taskId={taskId} onDone={invalidate} />
            {data.task.status === "running" && (
              <div
                className="mt-3 rounded-[var(--radius)] border px-3.5 py-2.5"
                style={{
                  background: "var(--surface)",
                  borderColor:
                    data.task.liveness.state === "stalled"
                      ? "var(--danger)"
                      : data.task.liveness.state === "feed-dark"
                        ? "var(--warn)"
                        : "var(--border)",
                }}
                role="status"
                aria-label={`Liveness: ${livenessLabel(data.task.liveness.state)}, last activity ${formatAgeMinutes(data.task.liveness.ageMinutes)} ago, SLA limit ${data.task.liveness.limitMinutes} minutes`}
              >
                <p className="flex flex-wrap items-center gap-x-2.5 gap-y-1 text-sm">
                  <span
                    className="inline-flex items-center gap-1.5 rounded-full px-2 py-0.5 text-xs font-bold"
                    style={{
                      color: livenessColor(data.task.liveness.state),
                      border: `1px solid ${livenessColor(data.task.liveness.state)}`,
                    }}
                  >
                    {data.task.liveness.state === "live" && <PulsingDot color="var(--accent)" />}
                    {livenessLabel(data.task.liveness.state)}
                  </span>
                  <span className="text-[var(--dim)]">
                    Last activity {formatAgeMinutes(data.task.liveness.ageMinutes)} ago · SLA limit{" "}
                    {data.task.liveness.limitMinutes}m · feed dark after{" "}
                    {data.task.liveness.feedDarkAfterMinutes}m
                    {data.task.slaLimitMinutes === null ? " (global default)" : " (per-task)"}
                  </span>
                </p>
                <form
                  className="mt-2 flex flex-wrap items-center gap-2"
                  onSubmit={(e) => {
                    e.preventDefault();
                    const value = Number(slaDraft);
                    if (!slaDraft.trim() || !Number.isInteger(value) || value <= 0) {
                      setSlaError("Enter a whole number of minutes above zero.");
                      return;
                    }
                    setSlaError("");
                    setSla.mutate(value);
                  }}
                >
                  <label htmlFor="sla-limit" className="text-[13px] text-[var(--dim)]">
                    SLA limit (minutes)
                  </label>
                  <input
                    id="sla-limit"
                    {...FIELDS.setSlaLimit.slaLimitMinutes}
                    type="number"
                    inputMode="numeric"
                    className="w-24 rounded-lg border px-2 py-1 text-[13px] outline-none"
                    style={{ background: "var(--surface-2)", borderColor: "var(--border)", color: "var(--text)", minHeight: "2.25rem" }}
                    placeholder={String(data.task.liveness.limitMinutes)}
                    value={slaDraft}
                    onChange={(e) => setSlaDraft(e.target.value)}
                  />
                  <button
                    type="submit"
                    disabled={setSla.isPending}
                    className="rounded-full border px-3 py-1 text-[13px] font-medium disabled:opacity-50"
                    style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
                  >
                    Set SLA
                  </button>
                  {data.task.slaLimitMinutes !== null && (
                    <button
                      type="button"
                      disabled={setSla.isPending}
                      onClick={() => setSla.mutate(null)}
                      className="rounded-full border px-3 py-1 text-[13px] disabled:opacity-50"
                      style={{ borderColor: "var(--border)", color: "var(--dim)", minHeight: "2.25rem" }}
                    >
                      Use default (120m)
                    </button>
                  )}
                  {slaError && (
                    <span role="alert" className="text-[13px]" style={{ color: "var(--danger)" }}>
                      {slaError}
                    </span>
                  )}
                </form>
              </div>
            )}
            {(() => {
              const chain = data.task.chain;
              const mismatch =
                verifyResult !== null && verifyResult.reason !== "no-chain" && !verifyResult.ok;
              const verified = verifyResult?.ok === true;
              const notStarted = !chain.started || verifyResult?.reason === "no-chain";
              return (
                <div
                  className="mt-3 rounded-[var(--radius)] border px-3.5 py-2.5"
                  style={{
                    background: "var(--surface)",
                    borderColor: mismatch ? "var(--danger)" : "var(--border)",
                  }}
                  role="status"
                  aria-label={
                    mismatch
                      ? `Audit chain mismatch at entry ${verifyResult?.firstMismatchEntryId ?? "?"}`
                      : verified
                        ? `Audit chain verified, ${verifyResult?.entriesChecked ?? 0} entries checked`
                        : notStarted
                          ? "Audit chain not started"
                          : "Audit chain active, not yet verified in this view"
                  }
                >
                  <p className="flex flex-wrap items-center gap-x-2.5 gap-y-1 text-sm">
                    {mismatch ? (
                      <span className="font-bold" style={{ color: "var(--danger)" }}>
                        Audit chain: MISMATCH at entry #{verifyResult?.firstMismatchEntryId ?? "?"}
                        {verifyResult?.reason ? ` (${verifyResult.reason})` : ""}
                      </span>
                    ) : verified ? (
                      <span className="font-bold" style={{ color: "var(--accent)" }}>
                        Audit chain: verified ✓ ({verifyResult?.entriesChecked ?? 0}{" "}
                        {verifyResult?.entriesChecked === 1 ? "entry" : "entries"})
                      </span>
                    ) : notStarted ? (
                      <span className="font-bold text-[var(--dim)]">Audit chain: NOT STARTED</span>
                    ) : (
                      <span className="font-bold">
                        Audit chain: active — {chain.chainedCount} chained{" "}
                        {chain.chainedCount === 1 ? "entry" : "entries"}
                        <span className="font-normal text-[var(--dim)]">
                          {" "}
                          · head #{chain.headEntryId ?? "—"} · not verified yet in this view
                        </span>
                      </span>
                    )}
                  </p>
                  <div className="mt-2 flex flex-wrap gap-2">
                    {!chain.started && (
                      <button
                        type="button"
                        disabled={startChain.isPending}
                        onClick={() => startChain.mutate()}
                        className="rounded-full px-3 py-1 text-[13px] font-semibold disabled:opacity-50"
                        style={{
                          background: "var(--accent)",
                          color: "var(--on-accent)",
                          minHeight: "2.25rem",
                        }}
                      >
                        {startChain.isPending ? "Starting…" : "Start audit chain"}
                      </button>
                    )}
                    <button
                      type="button"
                      disabled={runVerify.isPending}
                      onClick={() => runVerify.mutate()}
                      className="rounded-full border px-3 py-1 text-[13px] font-medium disabled:opacity-50"
                      style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
                    >
                      {runVerify.isPending ? "Verifying…" : "Verify chain"}
                    </button>
                    <button
                      type="button"
                      disabled={runExport.isPending}
                      onClick={() => runExport.mutate()}
                      className="rounded-full border px-3 py-1 text-[13px] font-medium disabled:opacity-50"
                      style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
                    >
                      {runExport.isPending ? "Exporting…" : "Export receipt"}
                    </button>
                  </div>
                  {receiptError && (
                    <p role="alert" className="mt-2 text-[13px]" style={{ color: "var(--danger)" }}>
                      {receiptError}
                    </p>
                  )}
                  {receipt && (
                    <div className="mt-3">
                      <div className="mb-1.5 flex flex-wrap items-center gap-2">
                        <span className="text-[13px] font-medium">Audit receipt</span>
                        <button
                          type="button"
                          onClick={copyReceipt}
                          className="rounded-full border px-3 py-1 text-[13px]"
                          style={{ borderColor: "var(--border)", minHeight: "2rem" }}
                        >
                          {copied ? "Copied ✓" : "Copy JSON"}
                        </button>
                        <button
                          type="button"
                          onClick={downloadReceipt}
                          className="rounded-full border px-3 py-1 text-[13px]"
                          style={{ borderColor: "var(--border)", minHeight: "2rem" }}
                        >
                          Download JSON
                        </button>
                        <button
                          type="button"
                          onClick={() => setReceipt(null)}
                          className="rounded-full border px-3 py-1 text-[13px] text-[var(--dim)]"
                          style={{ borderColor: "var(--border)", minHeight: "2rem" }}
                        >
                          Close
                        </button>
                      </div>
                      <pre
                        className="max-h-80 overflow-auto whitespace-pre-wrap break-all rounded-xl border p-3 font-mono text-[11px] leading-relaxed"
                        style={{ background: "var(--surface-2)", borderColor: "var(--border)" }}
                        aria-label="Audit receipt JSON"
                      >
                        {receiptJson}
                      </pre>
                    </div>
                  )}
                </div>
              );
            })()}
            <ExternalTrackersPanel trackerSync={data.task.trackerSync} />
            <ToolsPanel onNotify={onNotify} />
            <UpliftTaskPanel taskId={taskId} onOpenUplift={onOpenUplift} />
            <SwarmTaskPanel taskId={taskId} onNotify={onNotify} />
            <CiTaskPanel taskId={taskId} />
            <SubstrateTaskPanel taskId={taskId} onNotify={onNotify} />
            <IssuesPanel taskId={taskId} />
            <RecentEditsStrip entries={data.entries} />
            {telemetryData ? (
              <div id="task-panel-telemetry" className="contents">
                <TelemetryPanel telemetry={telemetryData} />
              </div>
            ) : telemetryQuery.isPending ? (
              <div
                className="mt-3 rounded-[var(--radius)] border px-3.5 py-3"
                style={{ background: "var(--surface)", borderColor: "var(--border)" }}
                role="status"
                aria-label="Telemetry loading"
              >
                <p className="text-sm font-bold">Telemetry</p>
                <p className="mt-1 text-sm text-[var(--dim)]">Loading telemetry…</p>
              </div>
            ) : telemetryQuery.error ? (
              <div
                className="mt-3 rounded-[var(--radius)] border px-3.5 py-3"
                style={{ background: "var(--surface)", borderColor: "var(--border)" }}
                role="status"
                aria-label="Telemetry unavailable"
              >
                <p className="text-sm font-bold">Telemetry</p>
                <p className="mt-1 text-sm text-[var(--dim)]">Telemetry unavailable — could not load from the entry log.</p>
              </div>
            ) : null}
          </header>

          <div id="task-panel-panels" className="contents">
            <SimulatePanel taskId={taskId} />
            <BudgetPanel taskId={taskId} onDone={invalidate} />
            <StatusPagePanel taskId={taskId} />
            <PostmortemPanel taskId={taskId} taskStatus={data.task.status} onRecorded={invalidate} />
            <PackPanel taskId={taskId} />
          </div>

          <ReplayPanel taskId={taskId} entries={data.entries} />

          <section id="task-panel-thread" aria-label="Thread" className="flex flex-1 flex-col gap-4 pb-4">
            <div className="flex items-center gap-1.5" role="tablist" aria-label="Thread view">
              <button
                type="button"
                role="tab"
                aria-selected={threadView === "thread"}
                onClick={() => setThreadView("thread")}
                className="rounded-full px-3 py-1 text-[13px] font-medium"
                style={
                  threadView === "thread"
                    ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2rem" }
                    : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2rem" }
                }
              >
                Thread
              </button>
              <button
                type="button"
                role="tab"
                aria-selected={threadView === "tree"}
                onClick={() => setThreadView("tree")}
                className="rounded-full px-3 py-1 text-[13px] font-medium"
                style={
                  threadView === "tree"
                    ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2rem" }
                    : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2rem" }
                }
              >
                Call tree
              </button>
              {threadView === "tree" && (
                <span className="text-xs text-[var(--dim)]">Tool calls grouped by wave, then session</span>
              )}
            </div>
            {threadView === "tree" ? (
              <CallTreeView entries={data.entries} waves={data.waves} />
            ) : (
            <>
            {data.entries.length > threadWindowSize && (
              <div className="flex flex-col items-center gap-1">
                <button
                  type="button"
                  onClick={showEarlierEntries}
                  className="rounded-full border px-4 py-1.5 text-[13px] font-medium"
                  style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
                  aria-label={`Show earlier entries: ${data.entries.length - threadWindowSize} of ${data.entries.length} entries are above the current window`}
                >
                  ↑ Show earlier entries
                </button>
                <span className="ath-data text-xs text-[var(--dim)]">
                  Showing the latest {threadWindowSize} of {data.entries.length} entries — the
                  window and your scroll position are remembered for this thread
                </span>
              </div>
            )}
            {data.entries.slice(-threadWindowSize).map((entry) => (
              <div
                key={entry.id}
                id={`thread-entry-${entry.id}`}
                className="flex flex-col gap-1.5 rounded-[var(--radius)]"
                style={
                  focusEntryId === entry.id
                    ? { outline: "2px solid var(--accent)", outlineOffset: "4px" }
                    : undefined
                }
              >
                <ThreadEntry
                  entry={entry}
                  onCompleteCall={(callId, body, toolStatus) =>
                    completeCall.mutate({ callId, body, toolStatus })
                  }
                />
                <EvidenceBar entry={entry} onAttached={invalidate} />
              </div>
            ))}
            <div ref={threadEndRef} />
            </>
            )}
          </section>

          <PlannerPanel taskId={taskId} waves={data.waves} onDone={invalidate} onNotify={onNotify} />

          <Composer taskId={taskId} hasUplift={data.task.upliftedPrompt !== null} onSent={invalidate} />

          <div className="pb-8 pt-2 text-center">
            {confirmDelete ? (
              <span className="inline-flex items-center gap-2 text-sm">
                <span className="text-[var(--dim)]">Delete this task and its whole thread?</span>
                <button
                  type="button"
                  onClick={() => remove.mutate()}
                  className="font-semibold"
                  style={{ color: "var(--danger)", minHeight: "2.25rem" }}
                >
                  Delete
                </button>
                <button
                  type="button"
                  onClick={() => setConfirmDelete(false)}
                  className="text-[var(--dim)]"
                  style={{ minHeight: "2.25rem" }}
                >
                  Keep
                </button>
              </span>
            ) : (
              <button
                type="button"
                onClick={() => setConfirmDelete(true)}
                className="text-xs text-[var(--dim)] underline"
                style={{ minHeight: "2.25rem" }}
              >
                Delete this task
              </button>
            )}
          </div>
        </>
      )}
    </div>
  );
}

function AddWaveForm({ taskId, onAdded }: { taskId: number; onAdded: () => void }) {
  const [open, setOpen] = useState(false);
  const [title, setTitle] = useState("");
  const [detail, setDetail] = useState("");
  const [error, setError] = useState("");
  const add = useMutation({
    mutationFn: async () => await api.addWave({ taskId, title: title.trim(), detail: detail.trim() }),
    onSuccess: () => {
      setTitle("");
      setDetail("");
      setOpen(false);
      onAdded();
    },
    onError: (e) => setError(e instanceof Error ? e.message : "Couldn't add the wave."),
  });

  if (!open) {
    return (
      <button
        type="button"
        onClick={() => setOpen(true)}
        className="mt-3 rounded-full border px-3 py-1.5 text-sm"
        style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
      >
        + Add wave
      </button>
    );
  }
  return (
    <form
      className="mt-3 flex flex-col gap-2"
      onSubmit={(e) => {
        e.preventDefault();
        if (!title.trim()) return setError("Give the wave a title.");
        setError("");
        add.mutate();
      }}
    >
      <input
        {...FIELDS.addWave.title}
        aria-label="New wave title"
        className={fieldClass}
        style={{ background: "var(--surface-2)", borderColor: "var(--border)" }}
        placeholder="Wave title"
        value={title}
        onChange={(e) => setTitle(e.target.value)}
      />
      <input
        {...FIELDS.addWave.detail}
        aria-label="New wave detail"
        className={fieldClass}
        style={{ background: "var(--surface-2)", borderColor: "var(--border)" }}
        placeholder="What this wave delivers (optional)"
        value={detail}
        onChange={(e) => setDetail(e.target.value)}
      />
      {error && (
        <p role="alert" className="text-sm" style={{ color: "var(--danger)" }}>
          {error}
        </p>
      )}
      <div className="flex gap-2">
        <button
          type="submit"
          disabled={add.isPending}
          className="rounded-full px-4 py-1.5 text-sm font-semibold disabled:opacity-50"
          style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }}
        >
          Add wave
        </button>
        <button
          type="button"
          onClick={() => setOpen(false)}
          className="rounded-full border px-3 py-1.5 text-sm"
          style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
        >
          Cancel
        </button>
      </div>
    </form>
  );
}

// Short audit-chain hash shown on chained entries: "#" glyph + the first
// 10 hex chars of the entry hash; the full hashes ride in the title.
function HashTag({ entry }: { entry: Entry }) {
  if (!entry.entryHash) return null;
  return (
    <span
      className="inline-flex items-center gap-1 font-mono text-[11px] text-[var(--dim)]"
      title={`entry #${entry.id} hash ${entry.entryHash} · prev ${entry.prevHash ?? ""}`}
    >
      <span aria-hidden className="font-bold" style={{ color: "var(--accent)" }}>
        #
      </span>
      {entry.entryHash.slice(0, 10)}…
    </span>
  );
}

function EntryMeta({
  label,
  time,
  accent,
  entry,
}: {
  label: string;
  time: string;
  accent?: boolean;
  entry?: Entry;
}) {
  return (
    <p className="mb-1 flex items-baseline gap-2 text-xs">
      <span className="font-semibold" style={accent ? { color: "var(--accent)" } : { color: "var(--dim)" }}>
        {label}
      </span>
      <span className="ath-data text-[var(--dim)]">{time}</span>
      {entry && (
        <HoverCard card={<EntryHoverContent entry={entry} />} cardLabel={`Entry ${entry.id} details`}>
          <span
            tabIndex={0}
            className="cursor-help rounded font-mono text-[11px] text-[var(--dim)] underline decoration-dotted underline-offset-2 outline-none"
          >
            #{entry.id}
          </span>
        </HoverCard>
      )}
      {entry && <CopyReceiptButton entry={entry} timeLabel={time} />}
    </p>
  );
}

function CompleteCallForm({
  entryId,
  onComplete,
}: {
  entryId: number;
  onComplete: (callId: number, body: string, toolStatus: "ok" | "error") => void;
}) {
  const [open, setOpen] = useState(false);
  const [result, setResult] = useState("");
  const [outcome, setOutcome] = useState<"ok" | "error">("ok");
  if (!open) {
    return (
      <button
        type="button"
        onClick={() => setOpen(true)}
        className="mt-2 rounded-full border px-3 py-1 text-[13px] font-medium"
        style={{ borderColor: "var(--border)", minHeight: "2rem" }}
      >
        Mark complete…
      </button>
    );
  }
  return (
    <form
      className="mt-2 flex flex-col gap-2"
      onSubmit={(e) => {
        e.preventDefault();
        if (!result.trim()) return;
        onComplete(entryId, result.trim(), outcome);
      }}
    >
      <textarea
        aria-label="Tool call result"
        className="w-full rounded-xl border px-3 py-2 text-sm outline-none placeholder:text-[var(--dim)]"
        style={{ background: "var(--surface-2)", borderColor: "var(--border)" }}
        rows={2}
        placeholder="What came back"
        value={result}
        onChange={(e) => setResult(e.target.value)}
      />
      <div className="flex gap-2">
        <label className="sr-only" htmlFor={`complete-outcome-${entryId}`}>
          Outcome
        </label>
        <select
          id={`complete-outcome-${entryId}`}
          value={outcome}
          onChange={(e) => setOutcome(e.target.value as "ok" | "error")}
          className="rounded-lg border px-2 py-1 text-[13px]"
          style={{ background: "var(--surface-2)", borderColor: "var(--border)", minHeight: "2.25rem" }}
        >
          <option value="ok">Result ✓</option>
          <option value="error">Error ✕</option>
        </select>
        <button
          type="submit"
          className="rounded-full px-4 py-1.5 text-[13px] font-semibold"
          style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }}
        >
          Complete call
        </button>
        <button
          type="button"
          onClick={() => setOpen(false)}
          className="rounded-full border px-3 py-1.5 text-[13px]"
          style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
        >
          Cancel
        </button>
      </div>
    </form>
  );
}

function EvidenceBar({ entry, onAttached }: { entry: Entry; onAttached: () => void }) {
  const [open, setOpen] = useState(false);
  const [kind, setKind] = useState<EvidenceKind>("receipt");
  const [label, setLabel] = useState("");
  const [url, setUrl] = useState("");
  const [textValue, setTextValue] = useState("");
  const [formError, setFormError] = useState("");
  const attach = useMutation({
    mutationFn: async (args: {
      entryId: number;
      kind: EvidenceKind;
      label: string;
      url?: string;
      textValue?: string;
    }) => await api.attachEvidence(args),
    onSuccess: () => {
      setOpen(false);
      setKind("receipt");
      setLabel("");
      setUrl("");
      setTextValue("");
      setFormError("");
    },
    onError: (e) =>
      setFormError(e instanceof Error ? e.message : "Couldn't attach that evidence."),
    onSettled: onAttached,
  });

  const submit = (event: FormEvent) => {
    event.preventDefault();
    if (!label.trim()) {
      setFormError("Give the evidence a label — what it proves, in a few words.");
      return;
    }
    if (!url.trim() && !textValue.trim()) {
      setFormError("Evidence needs a URL or a text value — add one (or both).");
      return;
    }
    setFormError("");
    attach.mutate({
      entryId: entry.id,
      kind,
      label: label.trim(),
      ...(url.trim() ? { url: url.trim() } : {}),
      ...(textValue.trim() ? { textValue: textValue.trim() } : {}),
    });
  };

  const inputClass =
    "w-full rounded-lg border px-2.5 py-1.5 text-[13px] outline-none placeholder:text-[var(--dim)]";
  const inputStyle = { background: "var(--surface-2)", borderColor: "var(--border)" } as const;

  return (
    <div className="flex flex-col items-start gap-1.5 px-1">
      {entry.evidence.length > 0 && (
        <ul className="flex flex-wrap gap-1.5" aria-label={`Evidence attached to entry ${entry.id}`}>
          {entry.evidence.map((ev) => (
            <li
              key={ev.id}
              className="inline-flex max-w-full flex-wrap items-center gap-1.5 rounded-full border px-2.5 py-1 text-xs"
              style={{ background: "var(--surface)", borderColor: "var(--accent)" }}
            >
              <span
                className="rounded-full px-1.5 py-px text-[10px] font-bold uppercase tracking-wide"
                style={{ background: "var(--accent)", color: "var(--on-accent)" }}
              >
                {EVIDENCE_KIND_LABELS[ev.kind]}
              </span>
              <span className="font-medium">{ev.label}</span>
              {safeHttpHref(ev.url) ? (
                <a
                  href={safeHttpHref(ev.url)}
                  target="_blank"
                  rel="noreferrer"
                  className="break-all underline"
                  style={{ color: "var(--accent)" }}
                >
                  {ev.url}
                </a>
              ) : ev.url ? (
                <span className="break-all">{ev.url}</span>
              ) : null}
              {ev.textValue && <span className="break-words text-[var(--dim)]">{ev.textValue}</span>}
            </li>
          ))}
        </ul>
      )}
      {!open ? (
        <button
          type="button"
          onClick={() => setOpen(true)}
          className="rounded-full border px-3 py-1 text-xs font-medium text-[var(--dim)]"
          style={{ borderColor: "var(--border)", minHeight: "2rem" }}
          aria-label={`Attach evidence to entry ${entry.id}`}
        >
          + Attach evidence
        </button>
      ) : (
        <form
          className="flex w-full max-w-xl flex-col gap-2 rounded-xl border p-3"
          style={{ background: "var(--surface)", borderColor: "var(--border)" }}
          onSubmit={submit}
          aria-label={`Attach evidence to entry ${entry.id}`}
        >
          <div className="flex flex-wrap gap-2">
            <label className="flex flex-col gap-1 text-xs text-[var(--dim)]">
              Kind
              <select
                value={kind}
                onChange={(e) => setKind(e.target.value as EvidenceKind)}
                className="rounded-lg border px-2 py-1 text-[13px]"
                style={{ background: "var(--surface-2)", borderColor: "var(--border)", minHeight: "2.25rem" }}
                aria-label="Evidence kind"
              >
                {EVIDENCE_KINDS.map((k) => (
                  <option key={k} value={k}>
                    {EVIDENCE_KIND_LABELS[k]}
                  </option>
                ))}
              </select>
            </label>
            <label className="flex min-w-[180px] flex-1 flex-col gap-1 text-xs text-[var(--dim)]">
              Label
              <input
                {...FIELDS.attachEvidence.label}
                className={inputClass}
                style={inputStyle}
                placeholder="What this proves — e.g. PR #37 merged"
                value={label}
                onChange={(e) => setLabel(e.target.value)}
              />
            </label>
          </div>
          <label className="flex flex-col gap-1 text-xs text-[var(--dim)]">
            URL (stored exactly as given — never fetched by the Space)
            <input
              {...FIELDS.attachEvidence.url}
              className={inputClass}
              style={inputStyle}
              placeholder="https://…"
              value={url}
              onChange={(e) => setUrl(e.target.value)}
            />
          </label>
          <label className="flex flex-col gap-1 text-xs text-[var(--dim)]">
            Text value (a hash, a run id, an exit line…)
            <input
              {...FIELDS.attachEvidence.textValue}
              className={inputClass}
              style={inputStyle}
              placeholder="e.g. exit 0 · sha 89fd7de"
              value={textValue}
              onChange={(e) => setTextValue(e.target.value)}
            />
          </label>
          {formError && (
            <p className="text-[13px]" style={{ color: "var(--danger)" }} role="alert">
              {formError}
            </p>
          )}
          <div className="flex gap-2">
            <button
              type="submit"
              className="rounded-full px-4 py-1.5 text-[13px] font-semibold"
              style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.25rem" }}
              disabled={attach.isPending}
            >
              {attach.isPending ? "Attaching…" : "Attach evidence"}
            </button>
            <button
              type="button"
              onClick={() => {
                setOpen(false);
                setFormError("");
              }}
              className="rounded-full border px-3 py-1.5 text-[13px]"
              style={{ borderColor: "var(--border)", minHeight: "2.25rem" }}
            >
              Cancel
            </button>
          </div>
        </form>
      )}
    </div>
  );
}

function ThreadEntry({
  entry,
  onCompleteCall,
}: {
  entry: Entry;
  onCompleteCall?: (callId: number, body: string, toolStatus: "ok" | "error") => void;
}) {
  const timeMode = useContext(TimeModeContext);
  const time = formatEntryTime(entry.createdAt, timeMode);

  if (entry.kind === "chain_genesis") {
    return (
      <article aria-label="Audit chain started" className="flex flex-col items-center px-2">
        <div
          className="w-full max-w-[92%] rounded-[var(--radius)] border px-4 py-3 text-center sm:max-w-[85%]"
          style={{ background: "var(--surface)", borderColor: "var(--accent)" }}
        >
          <p className="text-xs font-bold tracking-wide" style={{ color: "var(--accent)" }}>
            AUDIT CHAIN STARTED
          </p>
          <p className="mt-1 whitespace-pre-wrap break-all font-mono text-[11px] leading-relaxed text-[var(--dim)]">
            {entry.body}
          </p>
          <p className="mt-1.5 flex items-center justify-center gap-2">
            <HashTag entry={entry} />
            <span className="text-xs text-[var(--dim)]">{time}</span>
            <CopyReceiptButton entry={entry} timeLabel={time} />
          </p>
        </div>
      </article>
    );
  }

  if (entry.kind === "lane_action") {
    return (
      <article className="flex flex-col items-start" aria-label="Lane action dispatched from this Space">
        <EntryMeta label="Lane action · dispatched from this Space" time={time} entry={entry} />
        <div
          className="w-full max-w-[92%] rounded-2xl rounded-bl-md border px-4 py-3 text-sm leading-relaxed sm:max-w-[85%]"
          style={{ background: "var(--surface)", borderColor: "var(--warn)" }}
        >
          <RichBody body={entry.body} />
          {entry.entryHash && (
            <p className="mt-1.5">
              <HashTag entry={entry} />
            </p>
          )}
        </div>
      </article>
    );
  }

  if (entry.kind === "edit") {
    // Wave 35: a code edit recorded by the working session. callSummary
    // carries the file path (shown prominently, mono); the body is the
    // summary followed by the unified diff, which RichBody renders with
    // the Wave 22 diff colouring.
    return (
      <article className="flex flex-col items-start" aria-label={`Code edit: ${entry.callSummary ?? "file"}`}>
        <EntryMeta label="Code edit · recorded by the working session" time={time} entry={entry} />
        <div
          className="w-full max-w-[92%] rounded-2xl rounded-bl-md border px-4 py-3 sm:max-w-[85%]"
          style={{ background: "var(--surface)", borderColor: "var(--border)" }}
        >
          {entry.callSummary && (
            <p className="ath-data mb-1.5 break-all text-[13px] font-semibold" aria-label="Edited file">
              {entry.callSummary}
            </p>
          )}
          <div className="text-sm leading-relaxed">
            <Expandable text={entry.body} previewChars={600}>
              <RichBody body={entry.body} />
            </Expandable>
          </div>
          {entry.entryHash && (
            <p className="mt-1.5">
              <HashTag entry={entry} />
            </p>
          )}
        </div>
      </article>
    );
  }

  if (entry.kind === "status") {
    return (
      <div className="flex items-center gap-3 px-2" role="note" aria-label={`Status change: ${entry.body}`}>
        <span className="h-px flex-1" style={{ background: "var(--border)" }} />
        <p className="flex items-center gap-2 text-center text-xs text-[var(--dim)]">
          <span>
            {entry.body} · {time} {entry.entryHash && <HashTag entry={entry} />}
          </span>
          <CopyReceiptButton entry={entry} timeLabel={time} />
        </p>
        <span className="h-px flex-1" style={{ background: "var(--border)" }} />
      </div>
    );
  }

  if (entry.kind === "tool_call") {
    const status = entry.toolStatus ?? "ok";
    const running = status === "running";
    const startedAt = entry.startedAt ?? entry.createdAt;
    const statusColorHex = status === "ok" ? "var(--accent)" : status === "error" ? "var(--danger)" : "var(--warn)";
    // Once a call lands, body holds the result and callSummary holds what it
    // was called with; while running, body IS the call description.
    const showSummary = entry.callSummary !== null && entry.callSummary !== entry.body;
    return (
      <article className="flex flex-col items-start" aria-label={`Tool call: ${entry.toolName ?? "tool"}`}>
        <EntryMeta label={`Tool call · ${entry.toolName ?? "tool"}`} time={time} entry={entry} />
        <div
          className="w-full max-w-[92%] rounded-2xl rounded-bl-md border px-4 py-3 sm:max-w-[85%]"
          style={{
            background: "var(--surface)",
            borderColor: running ? "var(--warn)" : "var(--border)",
          }}
        >
          <p className="mb-1.5 flex flex-wrap items-center gap-2">
            {running ? (
              <span
                className="inline-flex items-center gap-1.5 rounded-full px-2 py-0.5 text-xs font-semibold"
                style={{ color: "var(--warn)", border: "1px solid var(--warn)" }}
                role="status"
              >
                <PulsingDot />
                RUNNING · <LiveElapsed startedAt={startedAt} />
              </span>
            ) : (
              <span
                className="rounded-full px-2 py-0.5 text-xs font-semibold"
                style={{ color: statusColorHex, border: `1px solid ${statusColorHex}` }}
              >
                {status === "ok" ? "Result ✓" : "Error ✕"}
                {entry.durationMs !== null && entry.durationMs > 0
                  ? ` · took ${formatDuration(entry.durationMs)}`
                  : ""}
              </span>
            )}
            <span className="text-xs text-[var(--dim)]">started {formatEntryTime(startedAt, timeMode)}</span>
            <HashTag entry={entry} />
          </p>
          {entry.seat || entry.sessionId || entry.model ? (
            <p className="mb-1.5 flex flex-wrap gap-x-2 gap-y-0.5 text-xs text-[var(--dim)]" aria-label="Tool call attribution">
              {entry.seat && (
                <span>
                  Seat: <span className="font-medium text-[var(--text)]">{entry.seat}</span>
                </span>
              )}
              {entry.sessionId && (
                <span>
                  Session: <span className="font-medium text-[var(--text)]">{entry.sessionId}</span>
                </span>
              )}
              {entry.model && (
                <span>
                  Model: <span className="font-medium text-[var(--text)]">{entry.model}</span>
                </span>
              )}
            </p>
          ) : (
            <p className="mb-1.5 text-xs italic text-[var(--dim)]">unattributed</p>
          )}
          {showSummary && (
            <p className="mb-1.5 text-[13px] text-[var(--dim)]">
              <span className="font-medium">Called with:</span>{" "}
              <span className="whitespace-pre-wrap break-words">{entry.callSummary}</span>
            </p>
          )}
          <div className="text-sm leading-relaxed">
            {running && !showSummary ? (
              <RichBody body={entry.body} />
            ) : running ? (
              <p className="text-[var(--dim)]">Waiting for the result…</p>
            ) : (
              <Expandable text={entry.body} previewChars={360}>
                <RichBody body={entry.body} />
              </Expandable>
            )}
          </div>
          {running && onCompleteCall && <CompleteCallForm entryId={entry.id} onComplete={onCompleteCall} />}
        </div>
      </article>
    );
  }

  if (entry.kind === "prompt" || entry.kind === "reply") {
    return (
      <article className="flex flex-col items-end">
        <EntryMeta label={entry.kind === "prompt" ? "You · the prompt" : "You · reply"} time={time} entry={entry} />
        <div
          className="max-w-[92%] whitespace-pre-wrap break-words rounded-2xl rounded-br-md px-4 py-3 text-[15px] leading-relaxed sm:max-w-[80%]"
          style={{ background: "var(--surface-2)" }}
        >
          <RichBody body={entry.body} />
        </div>
        {entry.entryHash && (
          <p className="mt-1 pr-1">
            <HashTag entry={entry} />
          </p>
        )}
      </article>
    );
  }

  if (entry.kind === "uplift") {
    return (
      <article className="flex flex-col items-start">
        <EntryMeta label="Uplifted prompt" time={time} accent entry={entry} />
        <div
          className="w-full max-w-[92%] rounded-2xl rounded-bl-md border px-4 py-3 text-sm leading-relaxed sm:max-w-[85%]"
          style={{ background: "var(--surface)", borderColor: "var(--border)" }}
        >
          <Expandable text={entry.body}>
            <RichBody body={entry.body} />
          </Expandable>
          {entry.entryHash && (
            <p className="mt-1.5">
              <HashTag entry={entry} />
            </p>
          )}
        </div>
      </article>
    );
  }

  // update / note — the agent speaking in the thread
  return (
    <article className="flex flex-col items-start">
      <EntryMeta label="Agent" time={time} entry={entry} />
      <div
        className="max-w-[92%] whitespace-pre-wrap break-words rounded-2xl rounded-bl-md border px-4 py-3 text-[15px] leading-relaxed sm:max-w-[80%]"
        style={{ background: "var(--surface)", borderColor: "var(--border)" }}
      >
        <RichBody body={entry.body} />
        {entry.entryHash && (
          <span className="mt-1.5 block">
            <HashTag entry={entry} />
          </span>
        )}
      </div>
    </article>
  );
}

type ComposerMode = "reply" | "tool" | "update" | "uplift";

const composerTextareaClass =
  "max-h-40 min-h-[2.75rem] w-full resize-y rounded-xl border px-3 py-2 text-base outline-none placeholder:text-[var(--dim)]";
const composerTextareaStyle = { background: "var(--surface-2)", borderColor: "var(--border)" } as const;

function Composer({
  taskId,
  hasUplift,
  onSent,
}: {
  taskId: number;
  hasUplift: boolean;
  onSent: () => void;
}) {
  const [mode, setMode] = useState<ComposerMode>("reply");
  const [replyBody, setReplyBody] = useState("");
  const [toolBody, setToolBody] = useState("");
  const [updateBody, setUpdateBody] = useState("");
  const [upliftBody, setUpliftBody] = useState("");
  const [toolName, setToolName] = useState("");
  const [toolStatus, setToolStatus] = useState<"ok" | "error" | "running">("ok");
  const [toolSeat, setToolSeat] = useState("");
  const [toolSession, setToolSession] = useState("");
  const [toolModel, setToolModel] = useState("");
  const [error, setError] = useState("");

  const body = mode === "reply" ? replyBody : mode === "tool" ? toolBody : mode === "update" ? updateBody : upliftBody;

  const send = useMutation({
    mutationFn: async (): Promise<unknown> => {
      if (mode === "reply") return await api.postReply({ taskId, body: replyBody.trim() });
      if (mode === "tool")
        return await api.logToolCall({
          taskId,
          toolName: toolName.trim(),
          body: toolBody.trim(),
          toolStatus,
          ...(toolStatus === "running" ? { summary: toolBody.trim() } : {}),
          ...(toolSeat.trim() ? { seat: toolSeat.trim() } : {}),
          ...(toolSession.trim() ? { sessionId: toolSession.trim() } : {}),
          ...(toolModel.trim() ? { model: toolModel.trim() } : {}),
        });
      if (mode === "update") return await api.logUpdate({ taskId, body: updateBody.trim() });
      return await api.setUpliftedPrompt({ taskId, upliftedPrompt: upliftBody.trim() });
    },
    onSuccess: () => {
      setReplyBody("");
      setToolBody("");
      setUpdateBody("");
      setUpliftBody("");
      setToolName("");
      setToolSeat("");
      setToolSession("");
      setToolModel("");
      setError("");
      onSent();
    },
    onError: (e) => setError(e instanceof Error ? e.message : "Couldn't post that."),
  });

  const submit = (event: FormEvent) => {
    event.preventDefault();
    if (!body.trim()) return setError("Write something first.");
    if (mode === "tool" && !toolName.trim()) return setError("Name the tool that was called.");
    setError("");
    send.mutate();
  };

  const modes: { key: ComposerMode; label: string }[] = [
    { key: "reply", label: "Reply" },
    { key: "tool", label: "Tool call" },
    { key: "update", label: "Update" },
    { key: "uplift", label: hasUplift ? "Re-uplift" : "Add uplift" },
  ];

  return (
    <div className="sticky bottom-0 pb-safe" style={{ background: "var(--bg)" }}>
      <form
        onSubmit={submit}
        className="rounded-t-[var(--radius)] border border-b-0 p-3"
        style={{ background: "var(--surface)", borderColor: "var(--border)" }}
      >
        <div className="mb-2 flex flex-wrap gap-1.5" role="tablist" aria-label="Message type">
          {modes.map((m) => (
            <button
              key={m.key}
              type="button"
              role="tab"
              aria-selected={mode === m.key}
              onClick={() => setMode(m.key)}
              className="rounded-full px-3 py-1 text-[13px] font-medium"
              style={
                mode === m.key
                  ? { background: "var(--accent)", color: "var(--on-accent)", minHeight: "2rem" }
                  : { border: "1px solid var(--border)", color: "var(--dim)", minHeight: "2rem" }
              }
            >
              {m.label}
            </button>
          ))}
        </div>

        {mode === "tool" && (
          <div className="mb-2 flex gap-2">
            <input
              {...FIELDS.logToolCall.toolName}
              aria-label="Tool name"
              className="min-w-0 flex-1 rounded-xl border px-3 py-2 text-sm outline-none placeholder:text-[var(--dim)]"
              style={composerTextareaStyle}
              placeholder="Tool name, e.g. realm exec"
              value={toolName}
              onChange={(e) => setToolName(e.target.value)}
            />
            <label className="sr-only" htmlFor="tool-status">
              Tool result status
            </label>
            <select
              id="tool-status"
              value={toolStatus}
              onChange={(e) => setToolStatus(e.target.value as "ok" | "error" | "running")}
              className="rounded-xl border px-2 py-1 text-[13px]"
              style={{ background: "var(--surface-2)", borderColor: "var(--border)", minHeight: "2.25rem" }}
            >
              <option value="ok">Result ✓</option>
              <option value="error">Error ✕</option>
              <option value="running">Running…</option>
            </select>
          </div>
        )}

        {mode === "tool" && (
          <div className="mb-2 flex flex-wrap gap-2">
            <input
              {...FIELDS.logToolCall.seat}
              aria-label="Seat (optional attribution)"
              className="min-w-0 flex-1 rounded-xl border px-3 py-2 text-sm outline-none placeholder:text-[var(--dim)]"
              style={composerTextareaStyle}
              placeholder="Seat (optional), e.g. coordinator"
              value={toolSeat}
              onChange={(e) => setToolSeat(e.target.value)}
            />
            <input
              {...FIELDS.logToolCall.sessionId}
              aria-label="Session (optional attribution)"
              className="min-w-0 flex-1 rounded-xl border px-3 py-2 text-sm outline-none placeholder:text-[var(--dim)]"
              style={composerTextareaStyle}
              placeholder="Session (optional)"
              value={toolSession}
              onChange={(e) => setToolSession(e.target.value)}
            />
            <input
              {...FIELDS.logToolCall.model}
              aria-label="Model (optional attribution)"
              className="min-w-0 flex-1 rounded-xl border px-3 py-2 text-sm outline-none placeholder:text-[var(--dim)]"
              style={composerTextareaStyle}
              placeholder="Model (optional)"
              value={toolModel}
              onChange={(e) => setToolModel(e.target.value)}
            />
          </div>
        )}

        {mode === "reply" && (
          <textarea
            {...FIELDS.postReply.body}
            aria-label="Reply to this task"
            className={composerTextareaClass}
            style={composerTextareaStyle}
            rows={2}
            placeholder="Reply to this programme…"
            value={replyBody}
            onChange={(e) => setReplyBody(e.target.value)}
          />
        )}
        {mode === "tool" && (
          <textarea
            {...FIELDS.logToolCall.body}
            aria-label="Tool call and its result"
            className={composerTextareaClass}
            style={composerTextareaStyle}
            rows={2}
            placeholder="What was called, and what came back"
            value={toolBody}
            onChange={(e) => setToolBody(e.target.value)}
          />
        )}
        {mode === "update" && (
          <textarea
            {...FIELDS.logUpdate.body}
            aria-label="Progress update"
            className={composerTextareaClass}
            style={composerTextareaStyle}
            rows={2}
            placeholder="Progress update, receipt, or blocker…"
            value={updateBody}
            onChange={(e) => setUpdateBody(e.target.value)}
          />
        )}
        {mode === "uplift" && (
          <textarea
            {...FIELDS.setUpliftedPrompt.upliftedPrompt}
            aria-label="Uplifted prompt"
            className={composerTextareaClass}
            style={composerTextareaStyle}
            rows={2}
            placeholder="The uplifted prompt"
            value={upliftBody}
            onChange={(e) => setUpliftBody(e.target.value)}
          />
        )}

        <div className="mt-2 flex items-center justify-between gap-2">
          {error ? (
            <p role="alert" className="text-sm" style={{ color: "var(--danger)" }}>
              {error}
            </p>
          ) : (
            <span />
          )}
          <button
            type="submit"
            disabled={send.isPending}
            className="shrink-0 rounded-full px-5 py-2 text-sm font-semibold disabled:opacity-50"
            style={{ background: "var(--accent)", color: "var(--on-accent)", minHeight: "2.5rem" }}
          >
            {send.isPending ? "Posting…" : "Post"}
          </button>
        </div>
      </form>
    </div>
  );
}
