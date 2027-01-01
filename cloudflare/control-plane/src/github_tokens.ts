/**
 * GitHub deploy-account token resolution.
 *
 * Deploy-account PATs come only from Cloudflare Worker Secrets
 * (`GITHUB_TOKEN_1`, `GITHUB_TOKEN_2`, `GITHUB_TOKEN_3`). There is no vault
 * or Admin Panel-managed deploy token source: persistent application
 * credentials live in GitHub Codespaces Secrets, and Fleet Manager GitHub
 * management tokens live only as Worker secrets.
 *
 * Fleet account records (eligibility, quotas, lifecycle) are unchanged: they
 * keep referencing `pat_index`, and every token lookup goes through here so
 * Worker-secret-managed accounts work for discovery, selection, creation,
 * reuse, start/stop and deletion.
 */
import type { Env } from "./types.ts";

/** Maximum number of GitHub deploy account token slots (Worker secrets N=1..16). */
export const MAX_GITHUB_DEPLOY_TOKENS = 16;

export interface ResolvedGitHubToken {
  token: string;
  /** Always "env-secret" (Worker secret GITHUB_TOKEN_N). */
  source: "env-secret";
  patIndex: number;
}

/** Env-secret token for an index (sync, no vault access). */
export function envGitHubTokenForPatIndex(env: Env, patIndex: number | null | undefined): string | null {
  if (!patIndex || patIndex < 1) return null;
  const key = `GITHUB_TOKEN_${patIndex}`;
  const raw = (env as unknown as Record<string, unknown>)[key];
  if (typeof raw !== "string") return null;
  const token = raw.trim();
  return token || null;
}

/**
 * Resolve the deploy token for a PAT index. Only Worker secret `GITHUB_TOKEN_N`
 * is supported; there is no vault fallback.
 */
export async function resolveGitHubTokenForPatIndex(
  env: Env,
  patIndex: number | null | undefined,
): Promise<ResolvedGitHubToken | null> {
  if (!patIndex || patIndex < 1) return null;
  const envToken = envGitHubTokenForPatIndex(env, patIndex);
  if (envToken) return { token: envToken, source: "env-secret", patIndex };
  return null;
}

/** Plain token accessor for call sites that only need the string. */
export async function githubTokenForPatIndexAsync(
  env: Env,
  patIndex: number | null | undefined,
): Promise<string | null> {
  return (await resolveGitHubTokenForPatIndex(env, patIndex))?.token ?? null;
}

/** Env-configured PAT indices (sync). */
export function configuredEnvGitHubPatIndices(env: Env): number[] {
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

/** All configured PAT indices (Worker secrets only). */
export async function resolveGitHubPatIndices(env: Env): Promise<number[]> {
  return configuredEnvGitHubPatIndices(env);
}


