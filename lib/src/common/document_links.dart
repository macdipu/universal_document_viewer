import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'document_viewer_strings.dart';

/// The link schemes the viewers hand to the platform. Anything else
/// (`javascript:`, `file:`, `intent:`, ...) is never opened.
const Set<String> openableLinkSchemes = {'http', 'https', 'mailto', 'tel'};

/// Turns a link target written in a document into an address the viewer may
/// open, or null when it must not be opened.
///
/// - Surrounding whitespace is trimmed.
/// - A bare host such as `www.example.com` or `example.com/page` gets
///   `https://` in front, the way browsers treat it.
/// - A bare e-mail address gets `mailto:`.
/// - Only [openableLinkSchemes] are allowed.
Uri? normalizeExternalLink(String? target) {
  if (target == null) return null;
  var text = target.trim();
  if (text.isEmpty || text.startsWith('#')) return null;
  // A bare host with a port ("www.example.com:8080") also looks like
  // "scheme:", so check for a host first.
  final hasScheme = !_looksLikeHost(text) && RegExp(r'^[a-zA-Z][a-zA-Z0-9+.\-]*:').hasMatch(text);
  if (!hasScheme) {
    if (RegExp(r'^[^\s@/]+@[^\s@/.]+(?:\.[^\s@/.]+)*\.[A-Za-z]{2,}$').hasMatch(text)) {
      text = 'mailto:$text';
    } else if (_looksLikeHost(text)) {
      text = 'https://$text';
    } else {
      return null;
    }
  }
  final uri = Uri.tryParse(text);
  if (uri == null || !openableLinkSchemes.contains(uri.scheme.toLowerCase())) return null;
  if ((uri.scheme == 'http' || uri.scheme == 'https') && uri.host.isEmpty) return null;
  return uri;
}

// File names that look like hosts ("notes.md", "report.docx") are relative
// links to files, not web addresses.
const _fileExtensions = {
  'pdf', 'doc', 'docx', 'docm', 'dot', 'dotx', 'xls', 'xlsx', 'xlsm', 'csv', 'ppt', 'pptx', 'pptm', //
  'odt', 'ods', 'odp', 'rtf', 'txt', 'md', 'markdown', 'htm', 'html', 'xml', 'json', 'png', 'jpg', //
  'jpeg', 'gif', 'svg', 'webp', 'zip', 'exe', 'dll', 'bat', 'sh', 'js', 'py', 'dart',
};

bool _looksLikeHost(String text) {
  final match = RegExp(r'^([a-zA-Z0-9\-]+(?:\.[a-zA-Z0-9\-]+)*\.([a-zA-Z]{2,}))(?:[/:?#]|$)').firstMatch(text);
  if (match == null) return false;
  if (match.group(1)!.toLowerCase().startsWith('www.')) return true;
  return !_fileExtensions.contains(match.group(2)!.toLowerCase());
}

/// Opens [target] (a document's link address) outside the app.
///
/// Normalizes it with [normalizeExternalLink], awaits the platform, and never
/// throws. When the link can't be opened it shows
/// [DocumentViewerStrings.linkCouldNotOpen] in the nearest [ScaffoldMessenger]
/// (if there is one) and returns false.
Future<bool> openExternalLink(BuildContext context, String? target) async {
  final uri = normalizeExternalLink(target);
  var opened = false;
  if (uri != null) {
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      opened = false;
    }
  }
  if (!opened && context.mounted) showLinkFailure(context);
  return opened;
}

/// Tells the reader a link didn't work, in the nearest [ScaffoldMessenger]
/// if there is one. Used for internal links whose target is missing too.
void showLinkFailure(BuildContext context) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(DocumentViewerStrings.of(context).linkCouldNotOpen)));
}
