/**
 * Cloudflare Pages Function — Middleware
 * Injects the Dhira API base URL (from VITE_API_BASE_URL env var) into
 * every HTML response so the frontend knows which Codespace backend to call.
 *
 * This runs on every request. When the GitHub Action updates VITE_API_BASE_URL
 * and redeploys, the new URL is automatically injected into all served pages.
 */

export async function onRequest(context) {
  const { request, next } = context
  const apiBaseUrl = context.env.VITE_API_BASE_URL || '/api'

  const response = await next()

  // Only modify HTML responses
  const contentType = response.headers.get('content-type') || ''
  if (!contentType.includes('text/html')) {
    return response
  }

  // Clone the response so we can modify the body
  const newResponse = new Response(response.body, response)
  const html = await newResponse.text()

  // Inject the config script before the app.js script tag
  const configScript = `<script>window.__DHIRA_API_BASE__ = ${JSON.stringify(apiBaseUrl)};</script>`
  const injectedHtml = html.replace(
    '<script src="./app.js"></script>',
    configScript + '\n    <script src="./app.js"></script>'
  )

  return new Response(injectedHtml, {
    status: newResponse.status,
    statusText: newResponse.statusText,
    headers: newResponse.headers,
  })
}
