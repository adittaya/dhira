/// Platform-aware URL helpers used by the Google sign-in redirect flow.
///
/// Web uses the current tab (required so Supabase can return the session to the
/// same window). Native platforms fall back to `url_launcher`.
export 'platform_url_stub.dart' if (dart.library.html) 'platform_url_web.dart';
