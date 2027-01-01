export interface Env {
  CONFIG_KV: KVNamespace;
  RUNNER_DO: DurableObjectNamespace;
  SCHEDULER_DO: DurableObjectNamespace;
  FLEET_DO: DurableObjectNamespace;
  ADMIN_TOKEN: string;
  BACKEND_AUTH_TOKEN_TTL_SECONDS?: string;
  /** Ed25519 private key (base64 PKCS8) used to sign control assertions. */
  CONTROL_SIGNING_KEY?: string;
  CONTROL_SIGNING_KEY_ID?: string;
  /** Master material for the credential vault; falls back to GITHUB_CONFIG_ENCRYPTION_KEY/ADMIN_TOKEN. */
  VAULT_ENCRYPTION_KEY?: string;
  RUNTIME_TOKEN_TTL_SECONDS?: string;
  SCHEDULER_TOKEN?: string;
  GITHUB_REPOSITORY?: string;
  GITHUB_REPOSITORY_TEMPLATE?: string;
  GITHUB_REPOSITORY_PRIVATE?: string;
  GITHUB_CONFIG_ENCRYPTION_KEY?: string;
  GITHUB_CODESPACE_BRANCH?: string;
  GITHUB_CODESPACE_MACHINE?: string;
  GITHUB_MAX_RUNNERS_PER_ACCOUNT?: string;
  PROVISIONING_TIMEOUT_SECONDS?: string;
  IDLE_GRACE_MINUTES?: string;
  CONTROL_PLANE_URL?: string;
  SUPABASE_URL?: string;
  SUPABASE_ANON_KEY?: string;
  SUPABASE_JWT_SECRET?: string;
  BOOTSTRAP_ALLOWED_EMAILS?: string;
  ALLOWED_ORIGINS?: string;
  CODESPACE_POLL_INTERVAL_MS?: string;
  HEALTH_POLL_INTERVAL_MS?: string;
  HEARTBEAT_INTERVAL_MS?: string;
  TOKEN_ACTIVATE_RETRIES?: string;
  TOKEN_ACTIVATE_RETRY_MS?: string;
  RETRY_BACKOFF_MS?: string;
  [key: string]: unknown;
}

export type RunnerStatus =
  | "NOT_CREATED" | "PROVISIONING" | "STARTING" | "DEPLOYING" | "VERIFYING"
  | "READY" | "BUSY" | "IDLE" | "STOPPING" | "STOPPED" | "UNHEALTHY" | "FAILED";

export const VALID_TRANSITIONS: Record<RunnerStatus, RunnerStatus[]> = {
  NOT_CREATED: ["PROVISIONING", "FAILED"],
  PROVISIONING: ["STARTING", "FAILED"],
  STARTING: ["DEPLOYING", "FAILED"],
  DEPLOYING: ["VERIFYING", "FAILED"],
  VERIFYING: ["READY", "FAILED", "UNHEALTHY"],
  READY: ["BUSY", "IDLE", "STOPPING", "UNHEALTHY", "FAILED"],
  BUSY: ["IDLE", "READY", "STOPPING", "UNHEALTHY", "FAILED"],
  IDLE: ["BUSY", "READY", "STOPPING", "UNHEALTHY", "FAILED"],
  STOPPING: ["STOPPED", "FAILED"],
  STOPPED: ["STARTING", "PROVISIONING", "FAILED"],
  UNHEALTHY: ["STARTING", "PROVISIONING", "FAILED"],
  FAILED: ["NOT_CREATED", "PROVISIONING", "FAILED"],
};

export function isValidTransition(from: RunnerStatus, to: RunnerStatus): boolean {
  if (from === to) return true;
  return VALID_TRANSITIONS[from]?.includes(to) ?? false;
}

export interface RunnerState {
  id: string;
  scope: string | null;
  workspace_id: string | null;
  assigned_user_id: string | null;
  codespace_id: string | null;
  codespace_name: string | null;
  github_account_login: string | null;
  github_pat_index: number | null;
  status: RunnerStatus;
  backend_url: string | null;
  token_hash: string | null;
  token_expires_at: string | null;
  last_health_check: string | null;
  idle_since: string | null;
  active_task_count: number;
  active_stream_count: number;
  active_lease_count: number;
  background_operation_count: number;
  pending_operation_count: number;
  running_execution_count: number;
  active_http_request_count: number;
  last_meaningful_activity: string | null;
  current_operation_id: string | null;
  last_operation_id: string | null;
  last_error: string | null;
  last_error_stage: string | null;
  created_at: string;
  updated_at: string;
  // ---- Codespace command gateway session (Phase 3) ----
  // Hash of the registered Codespace session GITHUB_TOKEN (never plaintext).
  session_token_hash: string | null;
  // Plaintext session token (GITHUB_TOKEN) - internal use only, never
  // returned by publicRunner(), never logged, short-lived (30 min TTL).
  session_token: string | null;
  // When the registered session token expires.
  session_token_expires_at: string | null;
  // When the session was registered.
  session_registered_at: string | null;
  // Short-lived registration challenge for the Codespace to solve.
  session_challenge: string | null;
  // When the registration challenge expires.
  session_challenge_expires_at: string | null;
  // Discovered private forwarded URL for port 8765 (command gateway).
  command_gateway_url: string | null;
  // Whether the command gateway has been verified ready.
  command_gateway_ready: boolean;
}

export function newRunner(id: string): RunnerState {
  const now = nowIso();
  return {
    id, scope: null, workspace_id: null, assigned_user_id: null,
    codespace_id: null, codespace_name: null, github_account_login: null,
    github_pat_index: null, status: "NOT_CREATED", backend_url: null,
    token_hash: null, token_expires_at: null, last_health_check: null,
    idle_since: null, active_task_count: 0, active_stream_count: 0,
    active_lease_count: 0, background_operation_count: 0,
    pending_operation_count: 0, running_execution_count: 0,
    active_http_request_count: 0, last_meaningful_activity: null,
    current_operation_id: null, last_operation_id: null,
    last_error: null, last_error_stage: null, created_at: now, updated_at: now,
    // Command gateway session fields
    session_token_hash: null,
    session_token: null,
    session_token_expires_at: null,
    session_registered_at: null,
    session_challenge: null,
    session_challenge_expires_at: null,
    command_gateway_url: null,
    command_gateway_ready: false,
  };
}

export type GitHubAccountStatus = "authorized" | "pending" | "revoked" | "rate_limited" | "ineligible";

export interface GitHubAccount {
  id: string;
  login: string;
  email: string | null;
  pat_index: number;
  /** Only deploy accounts can host Codespaces. Repository-admin accounts are never deployable. */
  role?: "deploy" | "repository_admin";
  authorization_status: GitHubAccountStatus;
  eligibility: "eligible" | "ineligible" | "unknown" | "rate_limited";
  available_codespaces: number;
  runner_allocation: number;
  max_runners: number;
  usage_info: Record<string, unknown>;
  last_health_check: string | null;
  last_successful_provisioning: string | null;
  provisioning_failures: number;
  created_at: string;
  updated_at: string;
}

export interface EncryptedSecret {
  version: 1;
  algorithm: "AES-256-GCM";
  iv: string;
  ciphertext: string;
}

export interface GitHubRepositoryMetadata {
  private: boolean;
  default_branch: string | null;
  html_url: string | null;
  permissions: Record<string, boolean> | null;
}

export interface GitHubAdminConfigRecord {
  login: string;
  email: string;
  repository: string;
  token_encrypted: EncryptedSecret;
  repository_metadata: GitHubRepositoryMetadata;
  created_at: string;
  updated_at: string;
  validated_at: string;
}

export interface GitHubAdminConfigPublic {
  configured: boolean;
  source: "admin" | "env";
  admin_login: string | null;
  email: string | null;
  repository: string;
  repository_private: boolean | null;
  repository_default_branch: string | null;
  repository_html_url: string | null;
  repository_permissions: Record<string, boolean> | null;
  token_configured: boolean;
  token_write_only: true;
  validated_at: string | null;
  created_at: string | null;
  updated_at: string | null;
  deploy_accounts_configured: number;
  admin_account_cannot_deploy: true;
}

export type TokenKind = "client" | "runtime";

export interface TokenSession {
  token_hash: string;
  runner_id: string;
  workspace_id: string | null;
  user_id: string | null;
  created_at: string;
  expires_at: string;
  revoked: boolean;
  /** "client" (default) = Flutter/backend access token; "runtime" = Codespace broker token. */
  kind?: TokenKind;
  scopes?: string[];
}

/** Credential vault entry stored encrypted in the Fleet DO. Values never leave the DO decrypted except to authorized runtimes. */
export interface CredentialVaultEntry {
  key: string;
  value_encrypted: EncryptedSecret;
  /** Scope classes allowed to read this entry: "runtime" (Codespace broker),
   *  "manager" (owner/deploy only, never sent to runtimes), "github-deploy"
   *  (Worker Codespace account operations). Default ["runtime"]. */
  scopes: string[];
  enabled: boolean;
  secret: boolean;
  updated_by: string | null;
  updated_at: string;
  /** Optional human label (e.g. GitHub account login/email); never a secret. */
  label?: string | null;
  /** Optional rotation reminder (ISO date); metadata only. */
  rotation_due_at?: string | null;
  last_validated_at?: string | null;
  last_validation_ok?: boolean | null;
  /** Sanitized validation failure reason (never contains the value). */
  last_validation_error?: string | null;
}

export interface LeaseRecord {
  key: string;
  holder: string;
  operation_id: string | null;
  acquired_at: number;
  expires_at: number;
}

export type EventStatus = "pending" | "running" | "success" | "failed" | "retrying" | "skipped" | "info" | "warn";

export interface ControlPlaneEvent {
  event_id: string;
  runner_id?: string;
  operation_id?: string;
  sequence_number?: number;
  event_type: string;
  stage: string;
  action: string;
  status: EventStatus | string;
  message: string;
  timestamp: string;
  duration_ms?: number | null;
  exit_code?: number | null;
  retry_attempt?: number | null;
  details?: Record<string, unknown>;
}

export interface OperationState {
  operation_id: string;
  runner_id: string;
  workspace_id: string | null;
  actor_id: string | null;
  operation_type: string;
  trigger: string;
  status: string;
  current_stage: string;
  current_action: string;
  started_at: string;
  updated_at: string;
  finished_at: string | null;
  duration_ms: number | null;
  exit_code: number | null;
  error: string | null;
  error_stage: string | null;
  retry_count: number;
  recovery_action: string | null;
  recovery_succeeded: boolean | null;
  events_count: number;
  metadata: Record<string, unknown>;
  outbox_batch: number;
  pending_batches: number;
  synced_to_backend: boolean;
}


export interface FleetOperation extends OperationState {
  events: ControlPlaneEvent[];
  synced_event_count: number;
  completion_synced: boolean;
  backend_url: string | null;
}

export interface SchedulerState {
  status: "IDLE" | "SCANNING" | "DISPATCHING" | "ERROR";
  last_scan_at: string | null;
  last_dispatch_at: string | null;
  due_count: number;
  dispatched_count: number;
  failed_count: number;
  created_at: string;
  updated_at: string;
}

export function emptyScheduler(): SchedulerState {
  const now = nowIso();
  return {
    status: "IDLE", last_scan_at: null, last_dispatch_at: null,
    due_count: 0, dispatched_count: 0, failed_count: 0,
    created_at: now, updated_at: now,
  };
}

export function nowIso(): string {
  return new Date().toISOString();
}

export interface FleetStats {
  total_runners: number;
  ready_runners: number;
  busy_runners: number;
  idle_runners: number;
  stopped_runners: number;
  unhealthy_runners: number;
  failed_runners: number;
  total_accounts: number;
  eligible_accounts: number;
  total_codespaces: number;
  active_codespaces: number;
  active_leases: number;
}

export function isTerminalStatus(status: string): boolean {
  return status === "completed" || status === "failed" || status === "cancelled";
}

export function publicRunner(runner: RunnerState): Record<string, unknown> {
  const { token_hash: _tokenHash, session_token: _sessionToken, session_token_hash: _sessionTokenHash, ...rest } = runner;
  return rest;
}
