/**
 * Cloudflare Pages Function: proxies Supabase Auth endpoints through
 * dhira.pages.dev/auth/v1/* so the browser never shows the
 * qzuhxpgphlnzfrrlvggq.supabase.co project domain during Google OAuth.
 *
 * Routes:
 *   /auth/v1/authorize?provider=google&... -> proxied to Supabase
 *   /auth/v1/callback?code=...              -> proxied to Supabase
 *   /auth/v1/token?grant_type=...           -> proxied to Supabase
 *   /auth/v1/logout                         -> proxied to Supabase
 *
 * Setup (Supabase Dashboard → Authentication → URLs):
 *   Site URL: https://dhira.pages.dev
 *   Additional redirect URLs:
 *     https://dhira.pages.dev/auth/v1/callback
 *   Authentication → Providers → Google → Redirect URI:
 *     https://dhira.pages.dev/auth/v1/callback
 *
 * The SUPABASE_PROJECT_URL must be set as a Pages environment variable or
 * replaced below with the actual project URL.
 */

const SUPABASE_PROJECT_URL =
  "https://qzuhxpgphlnzfrrlvggq.supabase.co";

const PAGES_ORIGIN = "https://dhira.pages.dev";

function supabaseAuthUrl(pathname: string, search: string): string {
  return `${SUPABASE_PROJECT_URL}${pathname}${search ? `?${search}` : ""}`;
}

function rewriteLocation(location: string | null): string | null {
  if (!location) return null;
  // Rewrite Supabase callback URLs to our Pages domain so the browser
  // never shows the supabase.co domain during the OAuth dance.
  if (location.startsWith(`${SUPABASE_PROJECT_URL}/auth/v1/callback`)) {
    return location.replace(SUPABASE_PROJECT_URL, PAGES_ORIGIN);
  }
  return location;
}

function filterHeaders(
  headers: Headers,
  opts: { request?: boolean; response?: boolean } = {},
): Record<string, string> {
  const out: Record<string, string> = {};
  headers.forEach((value, key) => {
    const lk = key.toLowerCase();
    // Never forward hop-by-hop headers.
    if (
      lk === "connection" ||
      lk === "keep-alive" ||
      lk === "proxy-authenticate" ||
      lk === "proxy-authorization" ||
      lk === "te" ||
      lk === "transfer-encoding" ||
      lk === "upgrade"
    ) {
      return;
    }
    // On the response, rewrite cookie domains away from supabase.co so the
    // browser accepts them on dhira.pages.dev.
    if (opts.response && lk === "set-cookie") {
      out[key] = value.replace(
        /Domain=qzuhxpgphlnzfrrlvggq\.supabase\.co;/gi,
        "",
      );
      return;
    }
    out[key] = value;
  });
  return out;
}

export const onRequest = async (context: {
  request: Request;
  next: () => Promise<Response>;
}): Promise<Response> => {
  const { request } = context;
  const url = new URL(request.url);
  const pathname = url.pathname; // e.g. /auth/v1/authorize
  const search = url.search; // e.g. ?provider=google&...

  const target = supabaseAuthUrl(pathname, search);

  const init: RequestInit = {
    method: request.method,
    headers: filterHeaders(request.headers, { request: true }),
  };

  if (request.method === "POST" || request.method === "PUT") {
    init.body = await request.arrayBuffer();
  }

  let response: Response;
  try {
    response = await fetch(target, init);
  } catch (err) {
    return new Response(
      JSON.stringify({ error: "supabase_proxy_unreachable", message: String(err) }),
      { status: 502, headers: { "content-type": "application/json" } },
    );
  }

  const responseHeaders = filterHeaders(response.headers, { response: true });

  // Rewrite redirect Location headers.
  const location = response.headers.get("location");
  if (location) {
    responseHeaders["location"] = rewriteLocation(location) ?? location;
  }

  return new Response(response.body, {
    status: response.status,
    statusText: response.statusText,
    headers: responseHeaders,
  });
};
