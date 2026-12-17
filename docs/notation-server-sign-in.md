# Notation Server sign-in: keys and wire format

The app derives everything from the password on the device; the server is only ever sent the `auth_key`.
Test vectors: `test/vectors/server_auth_vectors.json` (checked by `test/server_auth_vectors_test.dart`; run it with
`UPDATE_VECTORS=1` to rewrite the file). Code: `lib/collab/notation_server_account.dart`.

1. **Address**: `https://` when no scheme was typed, scheme and host in lower case, the port only when it is not 443/80, no closing
   slash, path kept. `http` is accepted for localhost only.
2. **User name**: trimmed and lower-cased (the server lower-cases it too).
3. **Salt** (32 bytes): `SHA-256("notation-server salt v2" "\n" kdf_salt "\n" username)` (UTF-8, `\n` = 0x0A), where `kdf_salt` is the random text the server shows in `GET /api/info`. It does not depend on the address, so one account opens from every address of the server (localhost, a tunnel, a domain). A server from before `kdf_salt` existed (the field is missing) uses `SHA-256("notation-server salt v1" "\n" address "\n" username)` with the normalised address instead.
4. **Argon2id** (version 0x13): password as typed in UTF-8 (no normalisation), the salt above, 64 MiB (65536 KiB), 3 passes, 1 lane,
   32 bytes out. About a second on a desktop, a few on a phone; run on another isolate (`runApart`).
5. **HKDF-SHA256** (RFC 5869) over the 32 bytes, empty salt, 32 bytes each:
   - info `notation-server auth v1` gives the `auth_key`, sent as base64url without padding (43 characters);
   - info `notation-server keybag v1` gives the keybag key, never sent.
6. **Keybag** (stored by the server as base64url, opaque to it): UTF-8 JSON `{"v":1,"profile_secret":"<base64url, 32 bytes>"}`
   (the key is left out when the device has no profile secret yet), sealed with the keybag key by XChaCha20-Poly1305
   (`SecureBox` format: 24-byte random nonce, cipher text, 16-byte tag) with the associated data
   `notation-server-keybag-v1|<normalised username>`. It is the same idea as the sealed profile secret in the recovery-key file of
   `cloud_sign_in.dart`; the password takes the place of the recovery key. Sign-in opens it and gets the profile secret, so a new
   device joins the profile. A keybag that cannot be fetched or does not open FAILS the sign-in (the new token is revoked again, nothing changes on the
   device); an empty one (account made by the admin) is fine. The secret is then adopted by the device sync (`adoptServerProfile`: a
   device with another profile of its own is asked first).
7. **Rooms and sync**: WebSockets to the server carry the device token as the subprotocol `notation-token.<token>` (only to the
   account's own server, only under `/api/`; `ReconnectingSocket.tokenFor`). The signalling address of the server is `wss://host/api`.
   A readable account joins the live room of a note over `ServerRoomChannel` (`lib/collab/server_room.dart`).

The password cannot be changed yet: the salt does not change, but a new password gives new keys, so the keybag would have to be
re-sealed and uploaded with `PUT /api/keybag` (`base_version`).
