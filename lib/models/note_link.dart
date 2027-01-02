/// `[title](note:id)`, the way a link to a note is written.
String noteLink(String id, String title) {
  final label = title.trim().isEmpty ? 'Untitled' : title.trim().replaceAll('[', '(').replaceAll(']', ')');
  return '[$label](note:$id)';
}
