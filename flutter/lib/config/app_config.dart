/// Non-secret client configuration.
///
/// Values are supplied at build time with `--dart-define`. Never put API keys,
/// service-role keys or MCP secrets in the client: the backend holds all secrets.
/// `SUPABASE_ANON_KEY` and `NEXT_PUBLIC_SUPABASE_URL` are supplied at build time;
/// no secret value is hardcoded in this source file.
class AppConfig {
  const AppConfig._();

  /// Backend API base URL (Render), overridable with `--dart-define=API_BASE_URL`.
  static String get apiBaseUrl {
    final raw = const String.fromEnvironment(
      'API_BASE_URL',
      defaultValue: 'https://dhira-9g8m.onrender.com',
    ).trim();
    final base = raw.isEmpty ? 'https://dhira-9g8m.onrender.com' : raw;
    return base.endsWith('/') ? base.substring(0, base.length - 1) : base;
  }

  static String get supabaseUrl {
    // `NEXT_PUBLIC_SUPABASE_URL` is the preferred env alias; `SUPABASE_URL`
    // remains supported for older build scripts.
    final aliasRaw = const String.fromEnvironment(
      'NEXT_PUBLIC_SUPABASE_URL',
      defaultValue: '',
    ).trim();
    final legacyRaw = const String.fromEnvironment(
      'SUPABASE_URL',
      defaultValue: '',
    ).trim();
    final raw = aliasRaw.isNotEmpty
        ? aliasRaw
        : (legacyRaw.isNotEmpty ? legacyRaw : 'https://bgyebnjrrkifaqdylxry.supabase.co');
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

  /// Local development convenience only. Leave empty in production builds.
  static String get devUserId =>
      const String.fromEnvironment('DEV_USER_ID', defaultValue: '');

  static const String productName = 'DHIRA';

  static bool get hasPublicAuthConfig => supabaseUrl.isNotEmpty && supabaseAnonKey.isNotEmpty;
}
