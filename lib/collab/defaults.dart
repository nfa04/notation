import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;

/// The signalling server that live sessions use unless the person chooses their own
/// (Settings → Live collaboration). Put the address of your deployed server here, with `wss://`:
/// for the Cloudflare Worker (github.com/nfa04/note-signaling-cf-worker) that is
/// `wss://uninotes-signaling.<account>.workers.dev` (or your own domain on it).
///
/// Empty means there is no built-in server, and each person has to enter one.
const String builtInSignalingServer = 'wss://uninotes-signaling.noel-aeby.workers.dev';

/// The app registration at Dropbox (https://www.dropbox.com/developers/apps): "Scoped access", with the permissions files.content.write,
/// files.content.read, files.metadata.read, sharing.write and sharing.read, and `notation://oauth/dropbox` as the redirect URI. Empty
/// means Dropbox is not offered.
///
/// The access type is "App folder" (the app sees only its own folder; enough for link copies and the sync) or "Full Dropbox". Sharing a
/// folder with other people needs **Full Dropbox**: an app folder app can neither share its folder nor reach what is shared with the
/// person, and the access type of an app cannot be changed afterwards, so it is a registration of its own. Set [dropboxFullAccess] when the
/// key above is such a one.
const String dropboxAppKey = '';

/// Whether [dropboxAppKey] is an app with the access type "Full Dropbox" (see above): then sharing with people is on from the start.
const bool dropboxFullAccess = false;

/// The app registration at Microsoft (Azure portal, App registrations): "Personal Microsoft accounts" (or any), a
/// "Mobile and desktop" redirect URI `notation://oauth/onedrive`, and the delegated permissions Files.ReadWrite.AppFolder
/// and offline_access. Empty means OneDrive is not offered.
const String oneDriveClientId = '';

/// The app registrations at Google (Cloud Console, APIs & Services, Credentials) for Google Drive, one per kind of device, as Google wants
/// a different OAuth client type for each. All empty means Google Drive is listed as "not set up in this build" (the person can enter a
/// client of their own). The steps, the scope (`drive.file` only) and where each value goes are in docs/google-drive-setup.md.
///
/// * Linux, Windows and macOS: client type "Desktop app" (the return is a short-lived loopback address `http://127.0.0.1:<port>`).
///   Google hands such a client a "secret" that its token address asks for; it is not a secret that protects anything (the app ships
///   with it), which is why it is allowed to be here.
/// * Android: client type "Android" (package name + SHA-1 of the signing key); no secret.
/// * iOS: client type "iOS" (bundle id); no secret.
///
/// The browser version is not offered Google Drive (Google needs an https return address of a page of the app's own for it).
const String googleDriveDesktopClientId = '';
const String googleDriveDesktopClientSecret = '';
const String googleDriveAndroidClientId = '';
const String googleDriveIosClientId = '';

/// The registration of this build for the kind of device that runs it: the client id (empty when none) and the secret (empty when the
/// client type has none).
({String id, String secret}) googleDriveRegistration() {
  if (kIsWeb) return (id: '', secret: '');
  if (Platform.isAndroid) return (id: googleDriveAndroidClientId, secret: '');
  if (Platform.isIOS) return (id: googleDriveIosClientId, secret: '');
  return (id: googleDriveDesktopClientId, secret: googleDriveDesktopClientSecret);
}
