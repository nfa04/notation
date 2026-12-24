import 'package:url_launcher/url_launcher.dart';

/// Opens [url] in the browser of the system.
Future<void> openInBrowser(Uri url) => launchUrl(url, mode: LaunchMode.externalApplication);
