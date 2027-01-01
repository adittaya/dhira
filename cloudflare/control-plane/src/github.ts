import type { Env } from "./types.ts";
import { envInt, envStr, sanitizeText, timedFetch } from "./util.ts";

const GITHUB_API = "https://api.github.com";
const API_VERSION = "2022-11-28";

export interface GitHubUser {
  login: string;
  email: string | null;
}

export interface GitHubCodespace {
  id: string;
  name: string;
  state: string;
  repository: string;
  machine: string | null;
  web_url: string | null;
}

export interface GitHubRepositoryPermissions {
  admin?: boolean;
  maintain?: boolean;
  push?: boolean;
  triage?: boolean;
  pull?: boolean;
}

export interface GitHubRepository {
  id: number;
  full_name: string;
  private: boolean;
  default_branch: string | null;
  html_url: string | null;
  permissions: GitHubRepositoryPermissions | null;
}

export interface GitHubResult<T> {
  ok: boolean;
  status: number;
  data: T | null;
  error: string | null;
  rateLimited: boolean;
}

function githubHeaders(token: string): Headers {
  return new Headers({
    Authorization: `Bearer ${token}`,
    Accept: "application/vnd.github+json",
    "X-GitHub-Api-Version": API_VERSION,
    "User-Agent": "dhira-control-plane",
    "Content-Type": "application/json",
  });
}

async function githubFetch<T>(
  token: string,
  path: string,
  init: RequestInit = {},
  timeoutMs = 20000,
): Promise<GitHubResult<T>> {
  try {
    const response = await timedFetch(
      path.startsWith("http") ? path : `${GITHUB_API}${path}`,
      {
        ...init,
        headers: {
          ...Object.fromEntries(githubHeaders(token)),
          ...(init.headers ? Object.fromEntries(new Headers(init.headers)) : {}),
        },
      },
      timeoutMs,
    );
    const rateLimited = response.status === 429 || (
      response.status === 403 && (response.headers.get("x-ratelimit-remaining") === "0" || response.headers.get("retry-after") !== null)
    );
    let data: unknown = null;
    const text = await response.text().catch(() => "");
    if (text) {
      try {
        data = JSON.parse(text);
      } catch {
        data = null;
      }
    }
    if (!response.ok) {
      const body = data && typeof data === "object" ? data as { message?: string } : null;
      const message = body?.message ?? (text ? text.slice(0, 500) : "") ?? "";
      return {
        ok: false,
        status: response.status,
        data: data as T | null,
        error: sanitizeText(`GitHub API ${response.status}: ${message || response.statusText}`, 1000),
        rateLimited,
      };
    }
    return { ok: true, status: response.status, data: data as T, error: null, rateLimited: false };
  } catch (err) {
    return {
      ok: false,
      status: 0,
      data: null,
      error: sanitizeText(`GitHub API request failed: ${err instanceof Error ? err.message : String(err)}`, 1000),
      rateLimited: false,
    };
  }
}

export async function validateGitHubToken(token: string): Promise<
  { ok: true; user: GitHubUser } | { ok: false; status: number; error: string; rateLimited: boolean }
> {
  const result = await githubFetch<{ login?: string; email?: string | null }>(token, "/user");
  if (!result.ok || !result.data?.login) {
    return {
      ok: false,
      status: result.status,
      error: result.error ?? "GitHub token validation failed",
      rateLimited: result.rateLimited,
    };
  }
  return { ok: true, user: { login: result.data.login, email: result.data.email ?? null } };
}

function parseRepository(raw: Record<string, unknown>, fallbackFullName: string): GitHubRepository | null {
  if (typeof raw.id !== "number" || !Number.isFinite(raw.id)) return null;
  const permissionsRaw = raw.permissions;
  let permissions: GitHubRepositoryPermissions | null = null;
  if (permissionsRaw && typeof permissionsRaw === "object") {
    const p = permissionsRaw as Record<string, unknown>;
    permissions = {};
    for (const key of ["admin", "maintain", "push", "triage", "pull"] as const) {
      if (typeof p[key] === "boolean") permissions[key] = p[key];
    }
  }
  return {
    id: raw.id,
    full_name: typeof raw.full_name === "string" && raw.full_name ? raw.full_name : fallbackFullName,
    private: raw.private === true,
    default_branch: typeof raw.default_branch === "string" ? raw.default_branch : null,
    html_url: typeof raw.html_url === "string" ? raw.html_url : null,
    permissions,
  };
}

/**
 * Resolve the configured GitHub repository for a token. A Codespace can only
 * be created against a repository that exists and is accessible to the token,
 * so provisioning and account eligibility both use this check.
 */
export async function getRepository(
  token: string,
  repository: string,
): Promise<GitHubResult<GitHubRepository>> {
  const [owner, repo] = repository.split("/");
  if (!owner || !repo) {
    return { ok: false, status: 400, data: null, error: "GITHUB_REPOSITORY must be owner/repo", rateLimited: false };
  }
  const result = await githubFetch<Record<string, unknown>>(
    token,
    `/repos/${encodeURIComponent(owner)}/${encodeURIComponent(repo)}`,
  );
  if (!result.ok) {
    return { ok: false, status: result.status, data: null, error: result.error, rateLimited: result.rateLimited };
  }
  const parsed = result.data ? parseRepository(result.data, `${owner}/${repo}`) : null;
  if (!parsed) {
    return {
      ok: false,
      status: result.status,
      data: null,
      error: "GitHub returned an invalid repository payload",
      rateLimited: false,
    };
  }
  return { ok: true, status: result.status, data: parsed, error: null, rateLimited: false };
}

function parseCodespace(raw: Record<string, unknown>): GitHubCodespace | null {
  const name = typeof raw.name === "string" ? raw.name : "";
  if (!name) return null;
  const repository = (raw.repository as { full_name?: string } | undefined)?.full_name ?? "";
  const machine = (raw.machine as { name?: string } | undefined)?.name ?? null;
  return {
    id: String(raw.id ?? name),
    name,
    state: typeof raw.state === "string" ? raw.state : "Unknown",
    repository,
    machine,
    web_url: typeof raw.web_url === "string" ? raw.web_url : null,
  };
}

export interface GitHubRepositoryInvitation {
  id: number;
  repository: string;
  permission: string | null;
}

/**
 * Invite a deploy account to the configured repository using the admin PAT.
 * The admin token is only used for repository/account access management and
 * never to create, start or inspect Codespaces.
 */
export async function addRepositoryCollaborator(
  adminToken: string,
  repository: string,
  username: string,
  permission: "pull" | "push" | "maintain" | "admin" = "push",
): Promise<GitHubResult<{ invited: boolean }>> {
  const [owner, repo] = repository.split("/");
  if (!owner || !repo) {
    return { ok: false, status: 400, data: null, error: "repository must be owner/repo", rateLimited: false };
  }
  if (!username) {
    return { ok: false, status: 400, data: null, error: "GitHub username required", rateLimited: false };
  }
  const result = await githubFetch<Record<string, unknown>>(
    adminToken,
    `/repos/${encodeURIComponent(owner)}/${encodeURIComponent(repo)}/collaborators/${encodeURIComponent(username)}`,
    { method: "PUT", body: JSON.stringify({ permission }) },
    20000,
  );
  if (!result.ok) {
    return { ok: false, status: result.status, data: null, error: result.error, rateLimited: result.rateLimited };
  }
  return {
    ok: true,
    status: result.status,
    data: { invited: result.status === 201 },
    error: null,
    rateLimited: false,
  };
}

export async function listRepositoryInvitations(token: string): Promise<GitHubResult<GitHubRepositoryInvitation[]>> {
  const result = await githubFetch<Array<Record<string, unknown>>>(token, "/user/repository_invitations?per_page=100");
  if (!result.ok) {
    return { ok: false, status: result.status, data: null, error: result.error, rateLimited: result.rateLimited };
  }
  const items = (Array.isArray(result.data) ? result.data : [])
    .map((raw): GitHubRepositoryInvitation | null => {
      const id = Number(raw.id);
      const repo = raw.repository as { full_name?: string } | undefined;
      if (!Number.isFinite(id) || !repo?.full_name) return null;
      const permissions = typeof raw.permissions === "string" ? raw.permissions : null;
      return { id, repository: repo.full_name, permission: permissions };
    })
    .filter((item): item is GitHubRepositoryInvitation => Boolean(item));
  return { ok: true, status: result.status, data: items, error: null, rateLimited: false };
}

export async function acceptRepositoryInvitation(
  token: string,
  invitationId: number,
): Promise<GitHubResult<{ accepted: true }>> {
  const result = await githubFetch<unknown>(
    token,
    `/user/repository_invitations/${encodeURIComponent(String(invitationId))}`,
    { method: "PATCH" },
    20000,
  );
  if (!result.ok) {
    return { ok: false, status: result.status, data: null, error: result.error, rateLimited: result.rateLimited };
  }
  return { ok: true, status: result.status, data: { accepted: true }, error: null, rateLimited: false };
}

export async function listCodespaces(token: string): Promise<GitHubResult<GitHubCodespace[]>> {
  const result = await githubFetch<{ codespaces?: Record<string, unknown>[] }>(
    token,
    "/user/codespaces?per_page=100",
  );
  if (!result.ok) {
    return { ok: false, status: result.status, data: null, error: result.error, rateLimited: result.rateLimited };
  }
  const items = (result.data?.codespaces ?? []).map(parseCodespace).filter((item): item is GitHubCodespace => Boolean(item));
  return { ok: true, status: result.status, data: items, error: null, rateLimited: false };
}

export async function getCodespace(token: string, name: string): Promise<GitHubResult<GitHubCodespace>> {
  const result = await githubFetch<Record<string, unknown>>(token, `/user/codespaces/${encodeURIComponent(name)}`);
  if (!result.ok) {
    return { ok: false, status: result.status, data: null, error: result.error, rateLimited: result.rateLimited };
  }
  const parsed = result.data ? parseCodespace(result.data) : null;
  if (!parsed) {
    return { ok: false, status: result.status, data: null, error: "GitHub returned an invalid codespace payload", rateLimited: false };
  }
  return { ok: true, status: result.status, data: parsed, error: null, rateLimited: false };
}

export async function createCodespace(
  token: string,
  env: Env,
  repository: string,
): Promise<GitHubResult<GitHubCodespace>> {
  const repoInfo = await getRepository(token, repository);
  if (!repoInfo.ok || !repoInfo.data) {
    return {
      ok: false,
      status: repoInfo.status,
      data: null,
      error: repoInfo.error ?? "Repository lookup failed",
      rateLimited: repoInfo.rateLimited,
    };
  }
  const machine = envStr(env, "GITHUB_CODESPACE_MACHINE", "basicLinux32gb") || "basicLinux32gb";
  const body: Record<string, unknown> = {
    repository_id: repoInfo.data.id,
    machine,
  };
  const devcontainerPath = envStr(env, "GITHUB_DEVCONTAINER_PATH");
  if (devcontainerPath) body.devcontainer_path = devcontainerPath;

  let result = await githubFetch<Record<string, unknown>>(token, "/user/codespaces", {
    method: "POST",
    body: JSON.stringify(body),
  }, 30000);
  // Some GitHub token types reject devcontainer_path; retry without it once.
  if (!result.ok && result.status === 422 && body.devcontainer_path) {
    delete body.devcontainer_path;
    result = await githubFetch<Record<string, unknown>>(token, "/user/codespaces", {
      method: "POST",
      body: JSON.stringify(body),
    }, 30000);
  }
  if (!result.ok) {
    return { ok: false, status: result.status, data: null, error: result.error, rateLimited: result.rateLimited };
  }
  const parsed = result.data ? parseCodespace(result.data) : null;
  if (!parsed) {
    return { ok: false, status: result.status, data: null, error: "GitHub create codespace returned no codespace name", rateLimited: false };
  }
  return { ok: true, status: result.status, data: parsed, error: null, rateLimited: false };
}

export interface EnsureRepositoryOptions {
  templateRepository?: string | null;
  private?: boolean;
  description?: string;
}

export async function createRepositoryFromTemplate(
  token: string,
  templateRepository: string,
  targetRepository: string,
  options: { private?: boolean; description?: string } = {},
): Promise<GitHubResult<GitHubRepository>> {
  const [templateOwner, templateRepo] = templateRepository.split("/");
  const [owner, repo] = targetRepository.split("/");
  if (!templateOwner || !templateRepo) {
    return { ok: false, status: 400, data: null, error: "GITHUB_REPOSITORY_TEMPLATE must be owner/repo", rateLimited: false };
  }
  if (!owner || !repo) {
    return { ok: false, status: 400, data: null, error: "GITHUB_REPOSITORY must be owner/repo", rateLimited: false };
  }
  const body: Record<string, unknown> = {
    owner,
    name: repo,
    private: options.private !== false,
  };
  if (options.description) body.description = options.description;
  const result = await githubFetch<Record<string, unknown>>(
    token,
    `/repos/${encodeURIComponent(templateOwner)}/${encodeURIComponent(templateRepo)}/generate`,
    { method: "POST", body: JSON.stringify(body) },
    30000,
  );
  if (!result.ok) {
    return { ok: false, status: result.status, data: null, error: result.error, rateLimited: result.rateLimited };
  }
  const parsed = result.data ? parseRepository(result.data, targetRepository) : null;
  if (parsed) return { ok: true, status: result.status, data: parsed, error: null, rateLimited: false };
  const fallback = await getRepository(token, targetRepository);
  if (fallback.ok) return fallback;
  return {
    ok: false,
    status: result.status,
    data: null,
    error: fallback.error ?? "GitHub created the repository but returned no repository details",
    rateLimited: false,
  };
}

/**
 * Ensure the configured repository exists for an account token. When
 * GITHUB_REPOSITORY_TEMPLATE is configured and the repository is missing (404),
 * it is generated from that template. Without a template, missing repositories
 * fail with an actionable error instead of an empty repo that lacks the
 * devcontainer/backend code required by the Codespace.
 */
export async function ensureRepository(
  token: string,
  repository: string,
  options: EnsureRepositoryOptions = {},
): Promise<{ result: GitHubResult<GitHubRepository>; created: boolean }> {
  const existing = await getRepository(token, repository);
  if (existing.ok) return { result: existing, created: false };
  if (existing.status !== 404 || !options.templateRepository) {
    return { result: existing, created: false };
  }
  const created = await createRepositoryFromTemplate(token, options.templateRepository, repository, {
    private: options.private,
    description: options.description,
  });
  if (created.ok) return { result: created, created: true };
  return {
    result: {
      ok: false,
      status: created.status,
      data: null,
      error: `Repository ${repository} is missing and creation from template ${options.templateRepository} failed: ${created.error ?? `HTTP ${created.status}`}`,
      rateLimited: created.rateLimited,
    },
    created: false,
  };
}

export function repositoryTemplateFromEnv(env: Env): string {
  return envStr(env, "GITHUB_REPOSITORY_TEMPLATE");
}

export function repositoryPrivateFromEnv(env: Env): boolean {
  const raw = envStr(env, "GITHUB_REPOSITORY_PRIVATE", "true").toLowerCase();
  return !["false", "0", "no", "off"].includes(raw);
}

export async function startCodespace(token: string, name: string): Promise<GitHubResult<Record<string, unknown>>> {
  return await githubFetch<Record<string, unknown>>(
    token,
    `/user/codespaces/${encodeURIComponent(name)}/start`,
    { method: "POST" },
    30000,
  );
}

export async function stopCodespace(token: string, name: string): Promise<GitHubResult<Record<string, unknown>>> {
  return await githubFetch<Record<string, unknown>>(
    token,
    `/user/codespaces/${encodeURIComponent(name)}/stop`,
    { method: "POST" },
    30000,
  );
}

export async function deleteCodespace(token: string, name: string): Promise<GitHubResult<Record<string, unknown>>> {
  return await githubFetch<Record<string, unknown>>(
    token,
    `/user/codespaces/${encodeURIComponent(name)}`,
    { method: "DELETE" },
    30000,
  );
}

export function isCodespaceAvailable(state: string): boolean {
  return ["Available", "available", "active"].includes(state);
}

export function isCodespaceStopped(state: string): boolean {
  return ["Shutdown", "Stopped", "shutdown", "stopped"].includes(state);
}

export function isCodespaceFailed(state: string): boolean {
  return ["Failed", "Unavailable", "Exporting", "failed", "unavailable"].includes(state);
}

export function isCodespaceTransitional(state: string): boolean {
  return ["Starting", "Provisioning", "Queued", "Created", "Awaiting", "Updating", "Rebuilding", "Unknown", "starting"].includes(state);
}

export async function discoverForwardedUrl(
  token: string,
  codespace: GitHubCodespace,
  port = 8000,
  env?: Env,
): Promise<string> {
  // Prefer a URL reported by the ports API when available.
  try {
    const result = await githubFetch<unknown>(
      token,
      `/user/codespaces/${encodeURIComponent(codespace.name)}/ports?per_page=100`,
      {},
      8000,
    );
    if (result.ok && result.data) {
      const rawList = Array.isArray(result.data)
        ? result.data
        : (Array.isArray((result.data as { ports?: unknown[] }).ports) ? (result.data as { ports: unknown[] }).ports : []);
      for (const item of rawList) {
        if (!item || typeof item !== "object") continue;
        const entry = item as Record<string, unknown>;
        if (Number(entry.port ?? entry.number ?? entry.sourcePort) !== port) continue;
        for (const key of ["browse_url", "browseUrl", "url", "forwarded_url", "forwardUrl"]) {
          const value = entry[key];
          if (typeof value === "string" && value.startsWith("https://")) return value;
        }
      }
    }
  } catch {
    // Ports API is optional; fall back to deterministic Codespaces URL.
  }
  const domain = env ? envStr(env, "CODESPACE_PUBLIC_DOMAIN", "app.github.dev") : "app.github.dev";
  const url = `https://${codespace.name}-${port}.${domain}`;
  return url;
}

export function githubTokenForPatIndex(env: Env, patIndex: number | null | undefined): string | null {
  if (!patIndex || patIndex < 1) return null;
  const key = `GITHUB_TOKEN_${patIndex}`;
  const raw = (env as unknown as Record<string, unknown>)[key];
  if (typeof raw !== "string") return null;
  const token = raw.trim();
  return token || null;
}

export function configuredGitHubPatIndices(env: Env): number[] {
  const indices = new Set<number>();
  for (const key of Object.keys(env)) {
    const match = /^GITHUB_TOKEN_(\d+)$/.exec(key);
    if (match) {
      const value = (env as unknown as Record<string, unknown>)[key];
      if (typeof value === "string" && value.trim()) indices.add(Number.parseInt(match[1], 10));
    }
  }
  return [...indices].filter((index) => Number.isFinite(index) && index > 0).sort((a, b) => a - b);
}

export function maxRunnersPerAccount(env: Env): number {
  return Math.max(1, envInt(env, "GITHUB_MAX_RUNNERS_PER_ACCOUNT", 3));
}
