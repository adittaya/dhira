import 'package:url_launcher/url_launcher.dart';

/// Native platforms do not have a browser URL fragment to consume.
String currentUrlFragment() => '';

/// Native platforms have no URL pathname.
String currentUrlPathname() => '';

/// Native platforms have no URL search string.
String currentUrlSearch() => '';

/// Native platforms have no URL search to clear.
void clearUrlSearch() {}

/// Native platforms have no fragment to clear.
void clearUrlFragment() {}

/// Open the Google consent screen in the platform browser.
Future<void> navigateToExternal(String url) async {
  final uri = Uri.parse(url);
  if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
    throw Exception('Could not open the Google sign-in page');
  }
}
