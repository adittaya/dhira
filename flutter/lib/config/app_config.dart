/// Non-secret client configuration.
///
/// Values are supplied at build time with `--dart-define`. Never put API keys,
/// service-role keys or MCP secrets in the client: the backend holds all secrets.
/// `SUPABASE_ANON_KEY` and `NEXT_PUBLIC_SUPABASE_URL` are supplied at build time;
/// no value is hardcoded in this source file.
class AppConfig {
  const AppConfig._();

  /// Cloudflare control plane Worker URL (build-time define).
  ///
  /// Used to discover the active Codespaces backend URL and temporary
  /// BACKEND_AUTH_TOKEN at runtime. Example:
  ///   https://dhira-control.adityahalder829.workers.dev
  static String get controlPlaneUrl {
    final raw = const String.fromEnvironment(
      'CONTROL_PLANE_URL',
      defaultValue: '',
    ).trim();
    return raw.endsWith('/') ? raw.substring(0, raw.length - 1) : raw;
  }

  /// Backend API base URL.
  ///
  /// At build time this may be unset (empty) — in that case the app discovers
  /// the backend URL dynamically from the Cloudflare control plane on first
  /// launch. When set (local development), it is used directly.
  static String get apiBaseUrl {
    final raw = const String.fromEnvironment(
      'API_BASE_URL',
      defaultValue: '',
    ).trim();
    return raw.endsWith('/') ? raw.substring(0, raw.length - 1) : raw;
  }

  /// Whether the app should discover the backend URL from the control plane
  /// at runtime instead of using a build-time API_BASE_URL.
  static bool get useBackendDiscovery => controlPlaneUrl.isNotEmpty && apiBaseUrl.isEmpty;

  static String get supabaseUrl {
    // `NEXT_PUBLIC_SUPABASE_URL` is the preferred env alias; `SUPABASE_URL`
    // remains supported for older build scripts. Values come from --dart-define.
    final aliasRaw = const String.fromEnvironment(
      'NEXT_PUBLIC_SUPABASE_URL',
      defaultValue: '',
    ).trim();
    final legacyRaw = const String.fromEnvironment(
      'SUPABASE_URL',
      defaultValue: '',
    ).trim();
    final raw = aliasRaw.isNotEmpty ? aliasRaw : legacyRaw;
    return raw.endsWith('/') ? raw.substring(0, raw.length - 1) : raw;
  }

  static String get supabaseAnonKey =>
      const String.fromEnvironment('SUPABASE_ANON_KEY', defaultValue: '');

  /// Where Supabase returns after Google consent. The Flutter app is served at
  /// `/app/`, so Supabase appends the session to that URL as a fragment.
  static String get authRedirectUrl {
    final raw = const String.fromEnvironment('AUTH_REDIRECT_URL', defaultValue: '').trim();
    if (raw.isNotEmpty) return raw;
    final origin = Uri.base.origin;
    return origin.isEmpty ? 'http://localhost:8080/app/' : '$origin/app/';
  }

  /// Google OAuth client ID from Google Cloud Console (build-time define).
  static String get googleClientId =>
      const String.fromEnvironment('GOOGLE_OAUTH_CLIENT_ID', defaultValue: '');

  /// Callback URL where Google redirects after consent. Must match exactly
  /// what is registered in Google Cloud Console:
  ///   https://dhira.pages.dev/auth/callback
  static String get googleRedirectUri {
    final raw = const String.fromEnvironment('AUTH_REDIRECT_URL', defaultValue: '').trim();
    if (raw.isNotEmpty) return raw;
    final origin = Uri.base.origin;
    return origin.isEmpty ? 'http://localhost:8080/auth/callback' : '$origin/auth/callback';
  }

  /// Google OAuth authorization URL — opened directly in the browser so Google
  /// redirects back to dhira.pages.dev/auth/callback, never to
  /// qzuhxpgphlnzfrrlvggq.supabase.co. Uses authorization_code flow so the
  /// code is exchanged server-side by the Cloudflare edge Worker.
  ///
  /// Only `openid` scope is requested here because unverified Google Cloud
  // apps reject `userinfo.email` / `userinfo.profile`. Publish the app as
  // External Production in Google Cloud Console to enable those scopes.
  static String googleAuthorizeUrl(String state) {
    final uri = Uri.https(
      'accounts.google.com',
      '/o/oauth2/v2/auth',
      <String, String>{
        'client_id': googleClientId,
        'redirect_uri': googleRedirectUri,
        'scope': 'openid',
        'response_type': 'code',
        'state': state,
      },
    );
    return uri.toString();
  }

  /// Cloudflare edge Worker endpoint that exchanges the Google authorization
  /// code for tokens, stores them in Supabase, and returns a session token.
  static String get googleExchangeCodeUrl {
    final raw = const String.fromEnvironment(
      'GOOGLE_EXCHANGE_CODE_URL',
      defaultValue: '',
    ).trim();
    if (raw.isNotEmpty) return raw.endsWith('/') ? raw.substring(0, raw.length - 1) : raw;
    return 'https://dhira-edge.adityahalder829.workers.dev/auth/exchange-code';
  }

  /// Local development convenience only. Leave empty in production builds.
  static String get devUserId =>
      const String.fromEnvironment('DEV_USER_ID', defaultValue: '');

  static const String productName = 'DHIRA';

  static bool get hasPublicAuthConfig => supabaseUrl.isNotEmpty && supabaseAnonKey.isNotEmpty;
}
