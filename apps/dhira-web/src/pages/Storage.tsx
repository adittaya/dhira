/**
 * Dhira storage page.
 * Generates Tigris presigned URLs for upload and download.
 * Follows DeepSeek Harness form design exactly.
 */

import { useState } from 'react'
import { api } from '../lib/api'
import { StorageForm } from '../components/StorageForm'

export function Storage() {
  const [uploadKey, setUploadKey] = useState('')
  const [uploadContentType, setUploadContentType] = useState('')
  const [downloadKey, setDownloadKey] = useState('')
  const [uploadResult, setUploadResult] = useState<{ url: string; method: string } | null>(null)
  const [downloadResult, setDownloadResult] = useState<{ url: string } | null>(null)
  const [loading, setLoading] = useState(false)
  const [error, setError] = useState<string | null>(null)

  const handleGenerateUpload = async (key: string, contentType?: string) => {
    setLoading(true)
    setError(null)
    try {
      const result = await api.presignedUpload({ objectKey: key, contentType: contentType || undefined })
      setUploadResult(result)
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Failed to generate upload URL')
    } finally {
      setLoading(false)
    }
  }

  const handleGenerateDownload = async (key: string) => {
    setLoading(true)
    setError(null)
    try {
      const result = await api.presignedDownload({ objectKey: key })
      setDownloadResult(result)
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Failed to generate download URL')
    } finally {
      setLoading(false)
    }
  }

  return (
    <div className="page">
      <div className="page-header">
        <h1 className="page-title">Storage</h1>
        <p className="page-subtitle">
          Generate Tigris presigned URLs for direct browser-to-storage transfers
        </p>
      </div>

      {error && <div className="alert alert-error">{error}</div>}

      <StorageForm
        onGenerateUpload={handleGenerateUpload}
        onGenerateDownload={handleGenerateDownload}
        uploadResult={uploadResult}
        downloadResult={downloadResult}
        loading={loading}
        uploadKey={uploadKey}
        uploadContentType={uploadContentType}
        downloadKey={downloadKey}
        setUploadKey={setUploadKey}
        setUploadContentType={setUploadContentType}
        setDownloadKey={setDownloadKey}
      />
    </div>
  )
}
