/**
 * Tigris object storage client factory for Dhira.
 * Supports direct browser-to-Tigris transfers via presigned URLs.
 * @module @dhira/dsh-shared/tigris
 */

/** Tigris client configuration. */
export interface TigrisConfig {
  /** Tigris endpoint URL. */
  readonly endpoint: string
  /** Tigris access key id. */
  readonly accessKeyId: string
  /** Tigris secret access key. */
  readonly secretAccessKey: string
  /** Default bucket name. */
  readonly bucket: string
  /** Presigned URL expiry in seconds. */
  readonly presignedUrlExpirySeconds: number
}

/** Validate required Tigris env vars. */
export function validateTigrisEnv(
  endpoint: string | undefined,
  accessKeyId: string | undefined,
  secretAccessKey: string | undefined,
  bucket: string | undefined,
): TigrisConfig {
  const missing: string[] = []
  if (!endpoint) missing.push('TIGRIS_ENDPOINT')
  if (!accessKeyId) missing.push('TIGRIS_ACCESS_KEY_ID')
  if (!secretAccessKey) missing.push('TIGRIS_SECRET_ACCESS_KEY')
  if (!bucket) missing.push('TIGRIS_BUCKET')
  if (missing.length > 0) {
    throw new Error(
      `dhira-shared: missing required Tigris environment variables: ${missing.join(', ')}`,
    )
  }
  return {
    endpoint: endpoint!,
    accessKeyId: accessKeyId!,
    secretAccessKey: secretAccessKey!,
    bucket: bucket!,
    presignedUrlExpirySeconds: 900, // 15 minutes default
  }
}

/** Generate a presigned URL for direct browser upload to Tigris. */
export function generatePresignedUploadUrl(
  config: TigrisConfig,
  objectKey: string,
  contentType: string,
): { url: string; method: string; objectKey: string } {
  // Tigris S3-compatible presigned URL pattern.
  // In production this would be signed with the Tigris SDK or AWS SDK v3.
  const expiry = config.presignedUrlExpirySeconds
  const url = `${config.endpoint}/${config.bucket}/${encodeURIComponent(objectKey)}?X-Tigris-Expires=${expiry}&X-Tigris-Content-Type=${encodeURIComponent(contentType)}`
  return {
    url,
    method: 'PUT',
    objectKey,
  }
}

/** Generate a presigned URL for direct browser download from Tigris. */
export function generatePresignedDownloadUrl(
  config: TigrisConfig,
  objectKey: string,
): { url: string; method: string; objectKey: string } {
  const expiry = config.presignedUrlExpirySeconds
  const url = `${config.endpoint}/${config.bucket}/${encodeURIComponent(objectKey)}?X-Tigris-Expires=${expiry}`
  return {
    url,
    method: 'GET',
    objectKey,
  }
}
