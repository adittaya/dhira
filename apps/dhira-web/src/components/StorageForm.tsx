/**
 * Storage form — presigned upload/download URL generator.
 */

interface StorageFormProps {
  onGenerateUpload: (key: string, contentType?: string) => Promise<void>
  onGenerateDownload: (key: string) => Promise<void>
  uploadResult: { url: string; method: string } | null
  downloadResult: { url: string } | null
  loading: boolean
  uploadKey: string
  uploadContentType: string
  downloadKey: string
  setUploadKey: (v: string) => void
  setUploadContentType: (v: string) => void
  setDownloadKey: (v: string) => void
}

export function StorageForm(props: StorageFormProps) {
  const {
    onGenerateUpload,
    onGenerateDownload,
    uploadResult,
    downloadResult,
    loading,
    uploadKey,
    uploadContentType,
    downloadKey,
    setUploadKey,
    setUploadContentType,
    setDownloadKey,
  } = props

  const handleUpload = async (e: React.FormEvent) => {
    e.preventDefault()
    await onGenerateUpload(uploadKey, uploadContentType || undefined)
  }

  const handleDownload = async (e: React.FormEvent) => {
    e.preventDefault()
    await onGenerateDownload(downloadKey)
  }

  return (
    <div className="grid grid-cols-2">
      <div className="card">
        <div className="card-header">
          <div className="card-title">Presigned Upload URL</div>
        </div>
        <form onSubmit={handleUpload} style={{ display: 'flex', flexDirection: 'column', gap: '1rem' }}>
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
            {loading ? 'Generating…' : 'Generate Upload URL'}
          </button>
        </form>
        {uploadResult && (
          <div style={{ marginTop: '1.5rem', padding: '1rem', background: '#111827', borderRadius: '0.5rem', border: '1px solid #334155' }}>
            <div style={{ fontSize: '0.75rem', fontWeight: 600, color: '#94a3b8', marginBottom: '0.5rem', textTransform: 'uppercase' }}>Upload Result</div>
            <div style={{ fontFamily: 'monospace', fontSize: '0.75rem', color: '#cbd5e1', wordBreak: 'break-all', marginBottom: '0.5rem' }}>{uploadResult.url}</div>
            <div style={{ fontFamily: 'monospace', fontSize: '0.75rem', color: '#94a3b8' }}>{uploadResult.method}</div>
          </div>
        )}
      </div>

      <div className="card">
        <div className="card-header">
          <div className="card-title">Presigned Download URL</div>
        </div>
        <form onSubmit={handleDownload} style={{ display: 'flex', flexDirection: 'column', gap: '1rem' }}>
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
            {loading ? 'Generating…' : 'Generate Download URL'}
          </button>
        </form>
        {downloadResult && (
          <div style={{ marginTop: '1.5rem', padding: '1rem', background: '#111827', borderRadius: '0.5rem', border: '1px solid #334155' }}>
            <div style={{ fontSize: '0.75rem', fontWeight: 600, color: '#94a3b8', marginBottom: '0.5rem', textTransform: 'uppercase' }}>Download Result</div>
            <div style={{ fontFamily: 'monospace', fontSize: '0.75rem', color: '#cbd5e1', wordBreak: 'break-all' }}>{downloadResult.url}</div>
          </div>
        )}
      </div>
    </div>
  )
}
