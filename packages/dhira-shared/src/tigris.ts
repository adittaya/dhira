/**
 * Tigris object storage client factory for Dhira.
 * Supports direct browser-to-Tigris transfers via cryptographically signed presigned URLs.
 * Uses AWS SDK v3 S3-compatible signing (Tigris is S3-compatible).
 * @module @dhira/dsh-shared/tigris
 */

import { S3Client, GetObjectCommand, PutObjectCommand } from '@aws-sdk/client-s3'
import { getSignedUrl } from '@aws-sdk/s3-request-presigner'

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

/** Create an S3-compatible client configured for Tigris. */
export function createTigrisS3Client(config: TigrisConfig): S3Client {
  return new S3Client({
    region: 'us-east-1',
    endpoint: config.endpoint,
    credentials: {
      accessKeyId: config.accessKeyId,
      secretAccessKey: config.secretAccessKey,
    },
    forcePathStyle: true,
  })
}

/** Validate object key: must be non-empty and not contain path traversal. */
export function validateObjectKey(objectKey: string): void {
  if (!objectKey || objectKey.trim().length === 0) {
    throw new Error('Object key is required')
  }
  if (objectKey.includes('..')) {
    throw new Error('Object key must not contain path traversal sequences')
  }
  if (objectKey.startsWith('/') || objectKey.includes('//')) {
    throw new Error('Object key must not start with slash or contain double slashes')
  }
}

/** Validate content type: must be a valid MIME type if provided. */
export function validateContentType(contentType: string | undefined): void {
  if (contentType === undefined || contentType === '') return
  const mimeRegex = /^[a-zA-Z0-9][a-zA-Z0-9!#&^_`{~-]*\/[a-zA-Z0-9!#&^_`{~-]+$/
  if (!mimeRegex.test(contentType)) {
    throw new Error(`Invalid content type: ${contentType}`)
  }
}

/** Generate a cryptographically signed presigned URL for direct browser upload to Tigris. */
export async function generatePresignedUploadUrl(
  config: TigrisConfig,
  objectKey: string,
  contentType: string,
): Promise<{ url: string; method: string; objectKey: string }> {
  validateObjectKey(objectKey)
  validateContentType(contentType)

  const client = createTigrisS3Client(config)
  const command = new PutObjectCommand({
    Bucket: config.bucket,
    Key: objectKey,
    ContentType: contentType,
  })
  const url = await getSignedUrl(client, command, {
    expiresIn: config.presignedUrlExpirySeconds,
  })
  return {
    url,
    method: 'PUT',
    objectKey,
  }
}

/** Generate a cryptographically signed presigned URL for direct browser download from Tigris. */
export async function generatePresignedDownloadUrl(
  config: TigrisConfig,
  objectKey: string,
): Promise<{ url: string; method: string; objectKey: string }> {
  validateObjectKey(objectKey)

  const client = createTigrisS3Client(config)
  const command = new GetObjectCommand({
    Bucket: config.bucket,
    Key: objectKey,
  })
  const url = await getSignedUrl(client, command, {
    expiresIn: config.presignedUrlExpirySeconds,
  })
  return {
    url,
    method: 'GET',
    objectKey,
  }
}
