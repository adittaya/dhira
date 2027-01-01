// ignore_for_file: avoid_web_libraries_in_flutter
import 'dart:html' as html;

/// Fragment Supabase appended to the redirect URL (e.g. `#access_token=...`).
String currentUrlFragment() => html.window.location.hash;

/// Current page path (e.g. `/auth/callback` or `/app/`).
String currentUrlPathname() => html.window.location.pathname ?? '';

/// Current page URL search/query string (e.g. `?code=...`).
String currentUrlSearch() => html.window.location.search ?? '';

/// Clear the URL search/query string after consuming the OAuth code.
void clearUrlSearch() {
  final location = html.window.location;
  html.window.history.replaceState(null, '', '${location.pathname}${location.hash}');
}

/// Remove the token-bearing fragment after it has been consumed.
void clearUrlFragment() {
  final location = html.window.location;
  html.window.history.replaceState(null, '', '${location.pathname}${location.search}');
}

/// Navigate in the current tab so the OAuth response returns to this app.
Future<void> navigateToExternal(String url) async {
  html.window.location.assign(url);
}
