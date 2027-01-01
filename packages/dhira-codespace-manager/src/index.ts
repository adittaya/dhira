/**
 * Codespace manager Cordis plugin (`ctx.codespaceManager`).
 * Manages GitHub Codespace lifecycle: start, monitor, URL registration, health checks.
 * @module @dhira/dsh-codespace-manager
 */

import { Context, Service, ServiceInit, ServiceDispose } from '@dhira/dsh-cordis'
import {
  type WorkerRegistry,
  type WorkerRegistration,
  type EnvironmentType,
  githubAccountId,
  workerId,
  commitSha,
  workerUrl,
} from '@dhira/dsh-shared'
import { HarnessError } from '@deepseek-ai/dsh-error'

declare module '@deepseek-ai/cordis' {
  interface Context {
    codespaceManager: CodespaceManager
  }
}

/** Failure codes for codespace manager operations. */
export type CodespaceManagerErrorCode =
  | 'CODESPACE_NOT_FOUND'
  | 'START_FAILED'
  | 'GITHUB_API_ERROR'
  | 'INVALID_TOKEN'
  | 'URL_REGISTRATION_FAILED'

export class CodespaceManagerError extends HarnessError {
  declare readonly code: CodespaceManagerErrorCode

  constructor(message: string, code: CodespaceManagerErrorCode, options?: ErrorOptions) {
    super(message, code, options)
    this.name = 'CodespaceManagerError'
  }
}

/** Configuration for a single Codespace account. */
export interface CodespaceAccountConfig {
  /** Account identifier (e.g. 'codespace-1', 'codespace-2'). */
  readonly accountId: string
  /** GitHub access token for this account. */
  readonly token: string
  /** GitHub username associated with this token. */
  readonly githubUsername: string
}

/** Options for creating the codespace manager plugin. */
export interface CodespaceManagerOptions {
  /** GitHub admin token (Render only). */
  readonly adminToken: string | null
  /** Repository owner. */
  readonly repositoryOwner: string
  /** Repository name. */
  readonly repositoryName: string
  /** Individual Codespace account configurations. */
  readonly codespaceAccounts: CodespaceAccountConfig[]
  /** Worker registry service (injected). */
  readonly workerRegistry: WorkerRegistry
  /** Whether this instance runs on Render (true) or Codespace (false). */
  readonly isRender: boolean
}

/** Result of starting a Codespace. */
export interface StartCodespaceResult {
  /** Codespace id. */
  readonly codespaceId: string
  /** Account id. */
  readonly accountId: string
  /** Current status. */
  readonly status: 'starting' | 'running' | 'stopped' | 'error'
  /** Error message if any. */
  readonly error: string | null
}

/** Cordis service for codespace management. */
export class CodespaceManager extends Service {
  static readonly unit = 'codespaceManager'

  private readonly adminToken: string | null
  private readonly repositoryOwner: string
  private readonly repositoryName: string
  private readonly codespaceAccounts: Map<string, CodespaceAccountConfig>
  private readonly workerRegistry: WorkerRegistry
  private readonly isRender: boolean
  private startTimers: Map<string, ReturnType<typeof setTimeout>> = new Map()

  constructor(ctx: Context, options: CodespaceManagerOptions) {
    super(ctx, 'codespaceManager')
    this.adminToken = options.adminToken
    this.repositoryOwner = options.repositoryOwner
    this.repositoryName = options.repositoryName
    this.codespaceAccounts = new Map(
      options.codespaceAccounts.map(acc => [acc.accountId, acc]),
    )
    this.workerRegistry = options.workerRegistry
    this.isRender = options.isRender
  }

  /** [ServiceInit] — log configuration. */
  async [ServiceInit](): Promise<void> {
    this.ctx.logger.info(
      `dhira-codespace-manager: initialized (isRender=${this.isRender}, accounts=${this.codespaceAccounts.size})`,
    )
  }

  /** [ServiceDispose] — clear timers. */
  async [ServiceDispose](): Promise<void> {
    for (const timer of this.startTimers.values()) {
      clearTimeout(timer)
    }
    this.startTimers.clear()
  }

  /**
   * Get the GitHub API base URL.
   */
  private get githubApiBase(): string {
    return 'https://api.github.com'
  }

  /**
   * Make an authenticated GitHub API request.
   */
  private async githubRequest(
    token: string,
    path: string,
    options: RequestInit = {},
  ): Promise<Response> {
    const url = `${this.githubApiBase}${path}`
    const response = await fetch(url, {
      ...options,
      headers: {
        ...options.headers,
        Authorization: `Bearer ${token}`,
        'X-GitHub-Api-Version': '2022-11-28',
        Accept: 'application/vnd.github+json',
        'User-Agent': 'dhira-codespace-manager',
      },
    })
    if (!response.ok) {
      const body = await response.text().catch(() => '')
      throw new CodespaceManagerError(
        `GitHub API error ${response.status} for ${path}: ${body}`,
        'GITHUB_API_ERROR',
      )
    }
    return response
  }

  /**
   * List all Codespaces for the authenticated account.
   */
  async listCodespaces(token: string): Promise<Array<{ id: string; name: string; state: string }>> {
    const response = await this.githubRequest(token, '/user/codespaces')
    const data = await response.json()
    return Array.isArray(data.codespaces) ? data.codespaces : []
  }

  /**
   * Start a specific Codespace.
   */
  async startCodespace(
    token: string,
    codespaceName: string,
  ): Promise<{ id: string; state: string }> {
    const response = await this.githubRequest(
      token,
      `/user/codespaces/${codespaceName}/start`,
      { method: 'POST' },
    )
    const data = await response.json()
    return { id: data.id, state: data.state }
  }

  /**
   * Stop a specific Codespace.
   */
  async stopCodespace(
    token: string,
    codespaceName: string,
  ): Promise<void> {
    await this.githubRequest(
      token,
      `/user/codespaces/${codespaceName}/stop`,
      { method: 'DELETE' },
    )
  }

  /**
   * Get Codespace details including connection info.
   */
  async getCodespace(
    token: string,
    codespaceName: string,
  ): Promise<{ id: string; name: string; state: string; web_url?: string }> {
    const response = await this.githubRequest(token, `/user/codespaces/${codespaceName}`)
    const data = await response.json()
    return {
      id: data.id,
      name: data.name,
      state: data.state,
      web_url: data.web_url,
    }
  }

  /**
   * Start all configured Codespaces (Render only).
   * Each account starts its own Codespace(s).
   */
  async startAllCodespaces(): Promise<StartCodespaceResult[]> {
    if (!this.isRender) {
      this.ctx.logger.warn('dhira-codespace-manager: startAllCodespaces called from non-Render instance')
      return []
    }

    if (!this.adminToken) {
      this.ctx.logger.warn('dhira-codespace-manager: no admin token, cannot start Codespaces')
      return []
    }

    const results: StartCodespaceResult[] = []

    for (const [accountId, config] of this.codespaceAccounts) {
      try {
        // List Codespaces for this account
        const codespaces = await this.listCodespaces(config.token)
        for (const cs of codespaces) {
          if (cs.state === 'Stopped' || cs.state === 'stopped') {
            try {
              const started = await this.startCodespace(config.token, cs.name)
              results.push({
                codespaceId: started.id,
                accountId,
                status: 'starting',
                error: null,
              })
              this.ctx.logger.info(
                `dhira-codespace-manager: started Codespace ${cs.name} for account ${accountId}`,
              )
            } catch (error) {
              results.push({
                codespaceId: cs.id,
                accountId,
                status: 'error',
                error: error instanceof Error ? error.message : String(error),
              })
            }
          } else {
            results.push({
              codespaceId: cs.id,
              accountId,
              status: cs.state as 'running',
              error: null,
            })
          }
        }
      } catch (error) {
        this.ctx.logger.error(
          `dhira-codespace-manager: failed to list Codespaces for account ${accountId}`,
          error,
        )
      }
    }

    return results
  }

  /**
   * Register a Codespace worker with the worker registry.
   * Called by a Codespace after its backend starts and discovers its URL.
   */
  async registerCodespaceWorker(
    accountId: string,
    codespaceId: string,
    currentUrl: string,
    runningCommitSha: string,
  ): Promise<void> {
    const config = this.codespaceAccounts.get(accountId)
    if (!config) {
      throw new CodespaceManagerError(
        `unknown codespace account: ${accountId}`,
        'CODESPACE_NOT_FOUND',
      )
    }

    const registration: WorkerRegistration = {
      workerId: workerId(`codespace-${codespaceId}`),
      githubAccountId: githubAccountId(accountId),
      codespaceId,
      environmentType: 'codespace',
      currentUrl: workerUrl(currentUrl),
      runningCommitSha: commitSha(runningCommitSha),
    }

    await this.workerRegistry.registerWorker(registration)
    this.ctx.logger.info(
      `dhira-codespace-manager: registered Codespace worker ${codespaceId} at ${currentUrl}`,
    )
  }

  /**
   * Check if this instance is running on Render.
   */
  getIsRender(): boolean {
    return this.isRender
  }

  /**
   * Get all configured codespace account ids.
   */
  getAccountIds(): string[] {
    return Array.from(this.codespaceAccounts.keys())
  }

  /** Effect registration for Cordis lifecycle. */
  registerEffect(): () => void {
    return this.ctx.effect(async () => {
      await this[ServiceInit]()
    }, 'codespaceManager.init')
  }
}

export default CodespaceManager
export type {
  CodespaceManagerOptions,
  CodespaceAccountConfig,
  StartCodespaceResult,
  CodespaceManagerErrorCode,
}
