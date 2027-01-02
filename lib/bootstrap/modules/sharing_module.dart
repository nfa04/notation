import 'package:sqflite_common_ffi/sqflite_ffi.dart' show Database;
import 'package:notation_content/models/authorship.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../automations/automation.dart' show AutomationEvent;
import '../../cloudsync/cloud_sync_service.dart';
import '../../cloudsync/server_devices.dart';
import '../../collab/cloud_share.dart';
import '../../collab/collab_service.dart';
import '../../collab/defaults.dart';
import '../../collab/dropbox_storage.dart';
import '../../collab/google_drive_storage.dart';
import '../../collab/ice_settings.dart';
import '../../collab/live_marker.dart';
import '../../collab/nextcloud_storage.dart';
import '../../collab/notation_server_account.dart';
import '../../collab/notation_server_storage.dart' show NotationServerStorage;
import '../../collab/oauth.dart';
import '../../collab/onedrive_storage.dart';
import '../../collab/reconnecting_socket.dart' show ReconnectingSocket;
import '../../collab/s3_storage.dart';
import '../../collab/share_crypto.dart';
import '../../collab/share_storage.dart';
import '../../data/app_secure_storage.dart';
import '../../devicesync/app_accounts.dart';
import '../../devicesync/device_sync_service.dart';
import '../../devicesync/live_notes.dart';
import '../../devicesync/profile_sync.dart';
import '../../devicesync/server_profile_adoption.dart' show ProfileAdoption, adoptServerProfile;
import '../../devicesync/sync_devices.dart';
import '../../devicesync/sync_keys.dart' show SyncSecret;
import '../../devicesync/sync_library.dart';
import '../../events/event_bus.dart';
import '../../l10n/language.dart';
import '../../nativeshare/dropbox_shares.dart';
import '../../nativeshare/native_share_service.dart';
import '../../nativeshare/nextcloud_shares.dart';
import '../../nativeshare/notation_server_shares.dart';
import '../../nativeshare/onedrive_shares.dart';
import '../../screens/collab_ui.dart' show showJoinAttempt;
import '../../screens/notation_server_settings.dart' show NotationServerSection;
import '../../screens/share_storage_settings.dart' show storageAccountSection;
import '../../sync/caldav_service.dart';
import '../../data/settings_repository.dart';
import '../../data/note_repository.dart';
import '../../data/note_file_service.dart';
import '../../history/note_history.dart';
import '../../data/audio_repository.dart';
import '../../lock/note_lock_service.dart';
import '../../profile/user_profile.dart';
import '../../features/feature.dart';
import '../../citations/citation_service.dart';
import '../../style/app_theme.dart';
import '../../style/accessibility.dart';
import '../../style/stylus_settings.dart';

/// Sharing with other people and syncing with the person's own devices. The services here need each other: what one gets after it was
/// built is a cycle, named in test/wiring_ratchet_test.dart.
class SharingModule {
  final S3Storage s3;
  final NotationServerStorage notationServer;
  final List<OAuthShareStorage> oauthStorages;
  final IceSettings ice;
  final NextcloudStorage nextcloud;
  final CollabService collab;
  final CloudShare share;
  final DeviceSyncService sync;
  final CloudSyncService? cloudSync;
  final NativeShareService nativeShares;

  SharingModule._(this.s3, this.notationServer, this.oauthStorages, this.ice, this.nextcloud, this.collab, this.share, this.sync, this.cloudSync, this.nativeShares);

  factory SharingModule({required Database db, required SettingsRepository settings, required NoteRepository repository, required NoteFileService noteFiles, required NoteHistory history, required AudioRepository audio, required NoteLockService locks, required Authorship authorship, required UserProfile profile, required FeatureSettings features, required CitationService citations, required AppTheme appTheme, required AccessibilitySettings accessibility, required StylusSettings stylus, required CalDavService caldav, required EventBus events}) {
    final s3 = S3Storage(settings);
    final notationServer = NotationServerStorage(settings);
    ReconnectingSocket.tokenFor = notationServer.tokenFor;
    // services that need an app registration: always listed; the registration is the build's (collab/defaults.dart)
    // or one the person enters in the settings
    final dropbox = DropboxStorage(appKey: dropboxAppKey, fullAccess: dropboxFullAccess, settings: settings);
    final onedrive = OneDriveStorage(clientId: oneDriveClientId, settings: settings);
    final googleRegistration = googleDriveRegistration();
    final googledrive = GoogleDriveStorage(clientId: googleRegistration.id, clientSecret: googleRegistration.secret, settings: settings);
    final oauthStorages = <OAuthShareStorage>[dropbox, onedrive, googledrive];
    // the relay for connections that cannot be made directly (a mobile network, say); per device, the password in the keystore
    final ice = IceSettings(settings: settings, secret: const KeystoreSecretStore(appSecureStorage, 'ice_relay'));
    final nextcloud = NextcloudStorage(caldav, settings: settings);
    final shareStorages = <ShareStorage>[nextcloud, s3, ...oauthStorages];
    final collab = CollabService(repository, ice: ice, authorship: authorship, history: history);
    final share = CloudShare(
      noteFiles,
      shareStorages,
      markers: LiveMarkers(
        shareStorages,
        const KeystoreSecretStore(appSecureStorage, 'live_markers'),
        // the copies up there are kept up to date with the note
        editedOf: (id) async => (await repository.noteTimes(id))?.edited,
        exportOf: (id, withHistory) => noteFiles.exportBytes(id, shared: true, withHistory: withHistory),
      ),
    );
    collab.attachShare(share);
    collab.useProfile(profile);
    // a note that is open on two of the person's devices, or on a device of someone it is shared with, is worked on live
    final liveNotes = CollabLiveNotes(collab);
    CloudSyncService? cloudSync;
    NativeShareService? nativeSharesRef;
    // what arrives from another device takes a note's place only after what was here is kept in its history
    Future<void> keepBeforeSync(String id) async {
      try {
        if ((await history.list(id)).isNotEmpty) await history.snapshot(id);
      } catch (e) {
        debugPrint('[history] no version was made before a note was synced: $e');
      }
    }

    final sync = DeviceSyncService(
      settings: settings,
      keys: const KeystoreSyncKeys(),
      library: SyncLibrary(db, repository, noteFiles, settings)
        ..beforeContent = keepBeforeSync
        ..afterContent = history.markArrived
        ..onLockChanged = (id, {required locked}) async {
          // a note that was locked on another device is out of this one's database now: what is kept beside it goes too
          if (locked) {
            await history.forgetNote(id);
            await audio.removeAllFor(id);
          }
          await locks.lockReplacedBySync(id);
        },
      profile: ProfileSync(profile),
      serverOf: () => collab.server,
      iceServers: () => ice.servers,
      changes: repository.changes,
      history: history,
      live: liveNotes,
      accounts: AppAccounts(settings: settings, caldav: caldav, s3: s3, dropbox: dropbox, onedrive: onedrive, googledrive: googledrive),
      onSettingsChanged: () {
        // what a sync changed is read again where it is held in memory
        profile.load();
        appTheme.load();
        accessibility.load();
        stylus.load();
        AppLanguage.instance.load();
        features.load();
        citations.load();
        cloudSync?.load();
        nativeSharesRef?.load();
      },
    );
    locks.devicesWithoutLocks = () => [for (final p in sync.peers) if (sync.library.peerLocks.value[p.id] case final Object reads when reads != true) p.name];
    // the devices signed in to the same Notation server account find each other there (see ServerDeviceDirectory)
    final serverDevices = ServerDeviceDirectory(settings: settings, folder: () => notationServer.folderFor(''), available: () => notationServer.available);
    Future<void> exchangeServerDevices() => serverDevices.exchangeFor(sync, cloudSync!);
    // (a sealed account keeps its files sealed when no other device says otherwise)
    Future<void> useServerForCloud() =>
        serverDevices.useForCloud(sync, cloudSync!, providerId: 'notation-server', encryptedWhenAlone: notationServer.mode == 'blind' ? true : null);

    sync.cloud = cloudSync = CloudSyncService(
      settings,
      sync,
      [
        CloudProvider(id: 'nextcloud', label: 'Nextcloud', available: () => nextcloud.available, folderFor: nextcloud.folderFor, changes: nextcloud, capabilities: NextcloudStorage.capabilities,
        setup: (_) => storageAccountSection(nextcloud),),
        CloudProvider(id: 's3', label: tr('S3 storage'), available: () => s3.available, folderFor: s3.folderFor, changes: s3,
        setup: (_) => storageAccountSection(s3),),
        CloudProvider(
          id: 'notation-server',
          label: 'Notation server',
          available: () => notationServer.available,
          folderFor: notationServer.folderFor,
          changes: notationServer,
          capabilities: NotationServerStorage.capabilities,
          beforeRun: exchangeServerDevices,
          setup: (_) => NotationServerSection(
            storage: notationServer,
            profileSecret: () => sync.profileSecret?.bytes,
            deviceName: () => sync.deviceName,
            adoptProfile: (secret, confirm) => adoptServerProfile(
              secret: secret,
              current: sync.profileSecret?.bytes,
              confirmReplace: confirm,
              leave: sync.leave,
              join: (s) async {
                await sync.joinWithSecret(SyncSecret(s), '', '');
              },
            ),
            useForSync: sync.useSignalServer,
            syncServer: () => sync.signalServer,
            releaseSync: sync.releaseSignalServer,
            useForCloud: useServerForCloud,
            cloudInUse: () => cloudSync?.enabled == true && cloudSync?.providerId == 'notation-server',
            ensureProfile: sync.ensureProfile,
            afterSignIn: (taken) async {
              if (taken == ProfileAdoption.kept) return null; // (this device stays in a profile of its own: its sync stays as it is)
              await useServerForCloud();
              return tr('Your notes now sync through this server.');
            },
            collab: collab,
            showJoin: showJoinAttempt,
          ),
        ),
        for (final o in oauthStorages)
          CloudProvider(
            id: o.redirectName,
            label: o.label,
            available: () => o.available,
            folderFor: o.folderFor,
            changes: o,
          setup: (_) => storageAccountSection(o),
          ),
      ],
      changes: repository.changes
    );
    final nativeShares = NativeShareService(
      db: db,
      settings: settings,
      library: sync.library,
      providers: [
        NextcloudShares(nextcloud),
        OneDriveShares(onedrive),
        DropboxShares(dropbox),
        NotationServerShares(notationServer, profileSecret: () async => sync.profileSecret?.bytes),
      ],
      deviceId: () => sync.deviceId,
      deviceName: () => sync.deviceName,
      changes: repository.changes,
      identity: () => sync.identity,
      serverOf: () => collab.server,
      iceServers: () => ice.servers,
      live: liveNotes,
      onReceived: (s) => events.emit(AppEvent(AutomationEvent.shareReceived.name, title: s.name, data: {'name': s.name, 'kind': s.kind.name, 'owner': s.owner})),
    );
    collab.serverRoom = ServerRoomLink(
      offered: () =>
          cloudSync!.serverRoomsOfferedNow(roomsPossible: notationServer.roomsPossible) ||
          (notationServer.roomsPossible && nativeShares.hasWritableServerShare),
      pathOf: (id) async {
        if (notationServer.roomsPossible) {
          final shared = await nativeShares.serverShareForNote(id);
          if (shared != null) {
            return shared.share.outgoing
                ? '${shared.share.place}/${shared.relPath}'
                : 'share:${shared.share.providerShareId}:${shared.relPath}';
          }
        }
        return cloudSync!.serverPathOf(id, roomsPossible: notationServer.roomsPossible);
      },
      join: (path, id) async {
        if (notationServer.roomsPossible) {
          final shared = await nativeShares.serverShareForNote(id);
          if (shared != null) {
            final s = shared.share;
            final blindOnly = s.isSealed || shared.relPath.startsWith('blind/');
            Uint8List? roomSecret;
            if (s.isSealed) {
              roomSecret = await deriveSharedBlindRoomKey(unb64u(s.shareKey!), id);
            } else if (shared.relPath.startsWith('blind/') && s.liveSecret != null) {
              roomSecret = await deriveSharedBlindRoomKey(
                Uint8List.fromList(base64.decode(s.liveSecret!)),
                id,
              );
            }
            return collab.joinServerRoom(
              notationServer,
              s.outgoing ? '${s.place}/${shared.relPath}' : shared.relPath,
              intoNoteId: id,
              shareId: s.outgoing ? null : s.providerShareId,
              blindOnly: blindOnly,
              roomSecret: roomSecret,
            );
          }
        }
        return collab.joinServerRoom(notationServer, path, intoNoteId: id, blindKey: cloudSync!.key);
      },
    );
    collab.nativeShares = nativeShares;
    nativeSharesRef = nativeShares;
    return SharingModule._(s3, notationServer, oauthStorages, ice, nextcloud, collab, share, sync, cloudSync, nativeShares);
  }
}
