/**
 * Dhira frontend application logic.
 * Connects to the Dhira backend HTTP API.
 */

const API_BASE = (typeof window !== 'undefined' && window.__DHIRA_API_BASE__) || '/api';

const app = {
  currentPage: 'dashboard',

  init() {
    this.navigate('dashboard');
    this.loadHealth();
    this.setupForms();
  },

  navigate(page) {
    // Hide all pages
    document.querySelectorAll('.page').forEach(el => el.classList.add('hidden'));
    // Show target page
    const target = document.getElementById(`page-${page}`);
    if (target) target.classList.remove('hidden');
    this.currentPage = page;
  },

  async loadHealth() {
    try {
      const res = await fetch(`${API_BASE}/health`);
      const data = await res.json();
      const el = document.getElementById('health-display');
      el.innerHTML = `
        <div><strong>Status:</strong> ${data.status}</div>
        <div><strong>Worker ID:</strong> ${data.worker_id}</div>
        <div><strong>Environment:</strong> ${data.environment_type}</div>
        <div><strong>Commit SHA:</strong> ${data.commit_sha}</div>
        <div><strong>URL:</strong> ${data.url}</div>
        <div><strong>Timestamp:</strong> ${data.timestamp}</div>
      `;
    } catch (err) {
      document.getElementById('health-display').textContent = 'Failed to load health: ' + err.message;
    }
  },

  async loadWorkers() {
    try {
      const res = await fetch(`${API_BASE}/worker/list`);
      const data = await res.json();
      const tbody = document.getElementById('workers-table-body');
      tbody.innerHTML = '';

      if (!data.workers || data.workers.length === 0) {
        tbody.innerHTML = `<tr><td colSpan="6" style="text-align: center; padding: 3rem; color: var(--dhira-text-muted);">No workers registered yet.</td></tr>`;
        return;
      }

      data.workers.forEach(w => {
        const statusClass = w.status === 'healthy' ? 'status-healthy' : w.status === 'degraded' ? 'status-degraded' : 'status-offline';
        const row = document.createElement('tr');
        row.innerHTML = `
          <td><span style="font-family: monospace; font-size: 0.875rem;">${w.worker_id}</span></td>
          <td>${w.github_account}</td>
          <td><span style="text-transform: capitalize;">${w.environment_type}</span></td>
          <td><span class="status-badge ${statusClass}"><span class="status-dot"></span>${w.status}</span></td>
          <td>${w.last_heartbeat || '—'}</td>
          <td><span style="font-family: monospace; font-size: 0.75rem; color: var(--dhira-text-muted); word-break: break-all;">${w.current_url || '—'}</span></td>
        `;
        tbody.appendChild(row);
      });
    } catch (err) {
      console.error('Failed to load workers:', err);
    }
  },

  setupForms() {
    // Upload form
    document.getElementById('upload-form').addEventListener('submit', async (e) => {
      e.preventDefault();
      const btn = document.getElementById('upload-btn');
      const key = document.getElementById('upload-key').value;
      const contentType = document.getElementById('upload-content-type').value;
      btn.textContent = 'Generating...';
      btn.disabled = true;
      try {
        const body = { object_key: key, ...(contentType ? { content_type: contentType } : {}) };
        const res = await fetch(`${API_BASE}/storage/presigned-upload`, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify(body),
        });
        const result = await res.json();
        document.getElementById('upload-url').textContent = result.url;
        document.getElementById('upload-method').textContent = result.method;
        document.getElementById('upload-result').style.display = 'block';
      } catch (err) {
        alert('Failed to generate upload URL: ' + err.message);
      } finally {
        btn.textContent = 'Generate Upload URL';
        btn.disabled = false;
      }
    });

    // Download form
    document.getElementById('download-form').addEventListener('submit', async (e) => {
      e.preventDefault();
      const btn = document.getElementById('download-btn');
      const key = document.getElementById('download-key').value;
      btn.textContent = 'Generating...';
      btn.disabled = true;
      try {
        const res = await fetch(`${API_BASE}/storage/presigned-download`, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ object_key: key }),
        });
        const result = await res.json();
        document.getElementById('download-url').textContent = result.url;
        document.getElementById('download-result').style.display = 'block';
      } catch (err) {
        alert('Failed to generate download URL: ' + err.message);
      } finally {
        btn.textContent = 'Generate Download URL';
        btn.disabled = false;
      }
    });
  },

  setApiBaseUrl(url) {
    const el = document.getElementById('api-base-url');
    if (el) el.textContent = url;
  }
};

// Status badge styles injected via CSS
const statusBadgeStyles = `
  .status-badge {
    display: inline-flex;
    align-items: center;
    gap: 0.5rem;
    padding: 0.25rem 0.75rem;
    border-radius: var(--dhira-radius-full);
    font-size: 0.75rem;
    font-weight: 500;
  }
  .status-healthy { background: rgba(16, 185, 129, 0.15); color: var(--dhira-success); }
  .status-degraded { background: rgba(245, 158, 11, 0.15); color: var(--dhira-warning); }
  .status-offline { background: rgba(239, 68, 68, 0.15); color: var(--dhira-error); }
  .status-dot {
    width: 0.5rem;
    height: 0.5rem;
    border-radius: 50%;
  }
  .status-healthy .status-dot { background: var(--dhira-success); box-shadow: 0 0 8px var(--dhira-success); }
  .status-degraded .status-dot { background: var(--dhira-warning); }
  .status-offline .status-dot { background: var(--dhira-error); }
`;
const style = document.createElement('style');
style.textContent = statusBadgeStyles;
document.head.appendChild(style);

// Initialize
app.init();
app.setApiBaseUrl(API_BASE);
