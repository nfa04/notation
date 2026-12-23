import 'dart:convert';
import 'dart:typed_data';

import '../ai/origin.dart';
import '../collab/nextcloud_storage.dart';
import '../data/settings_repository.dart';
import '../l10n/language.dart';
import '../nativeshare/native_share_provider.dart' show NativeShareException;
import '../nativeshare/nextcloud_shares.dart';
import 'image_export.dart' show ImagePreset;
import 'note_export_service.dart';
import 'export_scene.dart' show ExportScene;
import 'note_pictures.dart' show picturePage;
import 'published_page.dart';

/// Where a note was published: the file in the person's own cloud and, when the server made one, the public link to it.
class PublishedNote {
  /// The file, relative to the account's files (`Notation published/Title 1a2b3c4d.html`).
  final String path;

  /// The id of the public link on the server, and the address people open (null: the server made no link).
  final String? shareId;
  final String? url;
  final DateTime at;

  const PublishedNote(this.path, {this.shareId, this.url, required this.at});

  String toJson() => jsonEncode({'path': path, 'share': shareId, 'url': url, 'at': at.millisecondsSinceEpoch});

  static PublishedNote? fromJson(String? text) {
    if (text == null) return null;
    try {
      final j = jsonDecode(text);
      if (j is! Map || j['path'] is! String) return null;
      return PublishedNote(j['path'] as String, shareId: j['share'] as String?, url: j['url'] as String?, at: DateTime.fromMillisecondsSinceEpoch((j['at'] as num?)?.toInt() ?? 0));
    } catch (_) {
      return null;
    }
  }
}

/// A note as the page that is published, with the name its file has.
class PublishedPage {
  final String title, fileName;
  final Uint8List bytes;
  const PublishedPage(this.title, this.fileName, this.bytes);
}

/// Publishes a note as one web page: into a folder the person picks, or into their own Nextcloud with a public link. Nothing goes
/// anywhere else; there is no server of ours.
class NotePublisher {
  final NoteExportService exporter;

  /// The Nextcloud account (null: there is none to upload to).
  final NextcloudStorage? cloud;
  final SettingsRepository settings;

  NotePublisher(this.exporter, this.settings, {this.cloud});

  /// The folder of the account the pages are put in.
  static const folder = 'Notation published';

  static String _key(String noteId) => 'published:$noteId';

  /// Whether a page can be uploaded to an account now.
  bool get canUpload => cloud?.available ?? false;

  /// The note as a web page. A locked note or a missing one gives an [ExportException].
  Future<PublishedPage> page(String noteId) async {
    final scene = await exporter.scene(noteId); // (refuses a locked note)
    try {
      final pages = <Uint8List>[];
      for (final i in scene.picturePages) {
        // the written document is text on the page; its sheet is a picture only when there is more on it
        if (scene.isDocumentPage(i) && !_hasMoreThanDocument(scene, i)) continue;
        pages.add(await picturePage(scene, i, ImagePreset.web, seeThrough: false));
      }
      final title = scene.title;
      final written = scene.hasDocument ? originCopy(scene.document, await scene.originNotes?.call()) : null;
      return PublishedPage(
        title,
        publishedFileName(title, noteId),
        Uint8List.fromList(utf8.encode(publishedPageHtml(
          title: title,
          document: written?.text ?? '',
          attributes: written?.attributes.toList() ?? const [],
          pages: pages,
          language: AppLanguage.instance.code,
        ))),
      );
    } finally {
      scene.dispose();
    }
  }

  static bool _hasMoreThanDocument(ExportScene scene, int i) =>
      (scene.allStrokes[i] ?? const []).isNotEmpty || (scene.textBoxes[i] ?? const []).isNotEmpty || (scene.highlights[i] ?? const []).isNotEmpty || (scene.images[i] ?? const []).isNotEmpty;

  /// What is known of the note's published page, or null.
  Future<PublishedNote?> published(String noteId) async => PublishedNote.fromJson(await settings.get(_key(noteId)));

  /// Puts the page of the note in the account (the same file and link when it was published before) and makes the public link when the
  /// server offers them. [linkProblem] of the result says why there is no link.
  Future<({PublishedNote note, String? linkProblem})> publishToCloud(String noteId) async {
    final storage = cloud;
    if (storage == null || !storage.available) throw ExportException(tr('Connect a Nextcloud in the settings under Sync and sharing first.'));
    final page = await this.page(noteId);
    final before = await published(noteId);
    final path = before?.path ?? '$folder/${page.fileName}';
    await storage.folderFor(folder).write(path.substring(folder.length + 1), page.bytes);

    final shares = NextcloudShares(storage);
    var shareId = before?.shareId, url = before?.url;
    String? problem;
    if (shareId != null) {
      try {
        if (!await shares.linkExists(shareId)) shareId = url = null;
      } catch (_) {
        // (not sure: kept, the next publish asks again)
      }
    }
    if (shareId == null) {
      try {
        final link = await shares.publicLink(path);
        shareId = link.id;
        url = link.url;
      } on NativeShareException catch (e) {
        problem = e.message;
      }
    }
    final made = PublishedNote(path, shareId: shareId, url: url, at: DateTime.now());
    await settings.set(_key(noteId), made.toJson());
    return (note: made, linkProblem: problem);
  }

  /// Takes the public link down and removes the file from the account.
  Future<void> unpublish(String noteId) async {
    final storage = cloud;
    final was = await published(noteId);
    if (was == null) return;
    if (storage == null || !storage.available) throw ExportException(tr('Connect a Nextcloud in the settings under Sync and sharing first.'));
    final shareId = was.shareId;
    if (shareId != null) await NextcloudShares(storage).removeLink(shareId);
    await storage.folderFor(folder).delete(was.path.substring(folder.length + 1));
    await settings.remove(_key(noteId));
  }
}
