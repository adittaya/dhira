/**
 * Tigris storage Cordis plugin (`ctx.tigrisStorage`).
 * Provides object storage via Tigris with presigned URLs for direct browser transfers.
 * @module @dhira/dsh-tigris-storage
 */

import { Context, Service, ServiceInit, ServiceDispose } from '@dhira/dsh-cordis'
import {
  type TigrisConfig,
  validateTigrisEnv,
  generatePresignedUploadUrl,
  generatePresignedDownloadUrl,
} from '@dhira/dsh-shared'

declare module '@deepseek-ai/cordis' {
  interface Context {
    tigrisStorage: TigrisStorage
  }
}

/** Options for creating the Tigris storage plugin. */
export interface TigrisStorageOptions {
  /** Tigris configuration (from env vars). */
  readonly config: TigrisConfig
}

/** Presigned URL result for client-side upload/download. */
export interface PresignedUrlResult {
  /** The presigned URL. */
  readonly url: string
  /** HTTP method (PUT for upload, GET for download). */
  readonly method: string
  /** Object key in the bucket. */
  readonly objectKey: string
  /** Expiry timestamp (epoch ms). */
  readonly expiresAt: number
}

/** Cordis service for Tigris storage. */
export class TigrisStorage extends Service {
  static readonly unit = 'tigrisStorage'

  private readonly config: TigrisConfig

  constructor(ctx: Context, options: TigrisStorageOptions) {
    super(ctx, 'tigrisStorage')
    this.config = options.config
  }

  /** [ServiceInit] — validate configuration. */
  async [ServiceInit](): Promise<void> {
    this.ctx.logger.info(
      `dhira-tigris-storage: initialized (bucket=${this.config.bucket}, endpoint=${this.config.endpoint})`,
    )
  }

  /** [ServiceDispose] — nothing to clean up. */
  async [ServiceDispose](): Promise<void> {
    this.ctx.logger.info('dhira-tigris-storage: disposed')
  }

  /**
   * Generate a presigned upload URL for direct browser-to-Tigris transfer.
   * The browser PUTs the file directly to Tigris, bypassing backend compute.
   */
  getPresignedUploadUrl(
    objectKey: string,
    contentType: string,
    expirySeconds?: number,
  ): PresignedUrlResult {
    const result = generatePresignedUploadUrl(this.config, objectKey, contentType)
    const expiresAt = Date.now() + (expirySeconds ?? this.config.presignedUrlExpirySeconds) * 1000
    return {
      url: result.url,
      method: result.method,
      objectKey: result.objectKey,
      expiresAt,
    }
  }

  /**
   * Generate a presigned download URL for direct browser download from Tigris.
   */
  getPresignedDownloadUrl(
    objectKey: string,
    expirySeconds?: number,
  ): PresignedUrlResult {
    const result = generatePresignedDownloadUrl(this.config, objectKey)
    const expiresAt = Date.now() + (expirySeconds ?? this.config.presignedUrlExpirySeconds) * 1000
    return {
      url: result.url,
      method: result.method,
      objectKey: result.objectKey,
      expiresAt,
    }
  }

  /**
   * Validate Tigris configuration from environment variables.
   * Call this during app startup to fail fast if credentials are missing.
   */
  static validateEnv(): TigrisConfig {
    return validateTigrisEnv(
      process.env.TIGRIS_ENDPOINT,
      process.env.TIGRIS_ACCESS_KEY_ID,
      process.env.TIGRIS_SECRET_ACCESS_KEY,
      process.env.TIGRIS_BUCKET,
    )
  }

  /** Get the configured bucket name. */
  getBucket(): string {
    return this.config.bucket
  }

  /** Get the configured endpoint. */
  getEndpoint(): string {
    return this.config.endpoint
  }

  /** Effect registration for Cordis lifecycle. */
  registerEffect(): () => void {
    return this.ctx.effect(async () => {
      await this[ServiceInit]()
    }, 'tigrisStorage.init')
  }
}

export default TigrisStorage
export type { TigrisStorageOptions, PresignedUrlResult }
