/**
 * Dhira storage page.
 * Generates Tigris presigned URLs for upload and download.
 */

import { useState } from 'react'
import { api } from '../lib/api'

export function Storage() {
  const [uploadKey, setUploadKey] = useState('')
  const [uploadContentType, setUploadContentType] = useState('')
  const [downloadKey, setDownloadKey] = useState('')
  const [uploadResult, setUploadResult] = useState<any>(null)
  const [downloadResult, setDownloadResult] = useState<any>(null)
  const [loading, setLoading] = useState(false)
  const [error, setError] = useState<string | null>(null)

  const handleGenerateUpload = async (e: React.FormEvent) => {
    e.preventDefault()
    setLoading(true)
    setError(null)
    try {
      const result = await api.presignedUpload({ object_key: uploadKey, content_type: uploadContentType || undefined })
      setUploadResult(result)
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Failed to generate upload URL')
    } finally {
      setLoading(false)
    }
  }

  const handleGenerateDownload = async (e: React.FormEvent) => {
    e.preventDefault()
    setLoading(true)
    setError(null)
    try {
      const result = await api.presignedDownload({ object_key: downloadKey })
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
        <p className="page-subtitle">Generate Tigris presigned URLs for direct browser-to-storage transfers</p>
      </div>

      {error && <div className="alert alert-error">{error}</div>}

      <div className="grid grid-cols-2">
        <div className="card">
          <div className="card-header">
            <div className="card-title">Presigned Upload URL</div>
          </div>
          <form onSubmit={handleGenerateUpload} style={{ display: 'flex', flexDirection: 'column', gap: '1rem' }}>
            <div className="form-group">
              <label className="form-label">Object key</label>
              <input
                className="form-input"
                type="text"
                placeholder="e.g. uploads/image.png"
                value={uploadKey}
                onChange={(e) => setUploadKey(e.target.value)}
              />
            </div>
            <div className="form-group">
              <label className="form-label">Content type (optional)</label>
              <input
                className="form-input"
                type="text"
                placeholder="e.g. image/png"
                value={uploadContentType}
                onChange={(e) => setUploadContentType(e.target.value)}
              />
            </div>
            <button type="submit" className="btn btn-primary" disabled={loading}>
              {loading ? 'Generating...' : 'Generate Upload URL'}
            </button>
          </form>
          {uploadResult && (
            <div style={{ marginTop: '1.5rem', padding: '1rem', background: 'var(--dhira-primary)', borderRadius: 'var(--dhira-radius-md)', border: '1px solid var(--dhira-border)' }}>
              <div style={{ fontSize: '0.75rem', fontWeight: 600, color: 'var(--dhira-text-muted)', marginBottom: '0.5rem', textTransform: 'uppercase' }}>
                Upload Result
              </div>
              <div style={{ fontFamily: 'monospace', fontSize: '0.75rem', color: 'var(--dhira-text-secondary)', wordBreak: 'break-all' }}>{uploadResult.url}</div>
              <div style={{ fontFamily: 'monospace', fontSize: '0.75rem', color: 'var(--dhira-text-secondary)' }}>{uploadResult.method}</div>
            </div>
          )}
        </div>

        <div className="card">
          <div className="card-header">
            <div className="card-title">Presigned Download URL</div>
          </div>
          <form onSubmit={handleGenerateDownload} style={{ display: 'flex', flexDirection: 'column', gap: '1rem' }}>
            <div className="form-group">
              <label className="form-label">Object key</label>
              <input
                className="form-input"
                type="text"
                placeholder="e.g. uploads/image.png"
                value={downloadKey}
                onChange={(e) => setDownloadKey(e.target.value)}
              />
            </div>
            <button type="submit" className="btn btn-primary" disabled={loading}>
              {loading ? 'Generating...' : 'Generate Download URL'}
            </button>
          </form>
          {downloadResult && (
            <div style={{ marginTop: '1.5rem', padding: '1rem', background: 'var(--dhira-primary)', borderRadius: 'var(--dhira-radius-md)', border: '1px solid var(--dhira-border)' }}>
              <div style={{ fontSize: '0.75rem', fontWeight: 600, color: 'var(--dhira-text-muted)', marginBottom: '0.5rem', textTransform: 'uppercase' }}>
                Download Result
              </div>
              <div style={{ fontFamily: 'monospace', fontSize: '0.75rem', color: 'var(--dhira-text-secondary)', wordBreak: 'break-all' }}>{downloadResult.url}</div>
            </div>
          )}
        </div>
      </div>
    </div>
  )
}
