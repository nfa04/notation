# Installing Notation

Notation is free software. Pick your system below; every download is on the
[releases page](https://github.com/nfa04/notation/releases/latest).

## <a id="ios"></a>iPhone and iPad (AltStore)

Apple only lets apps outside the App Store run if they are signed with your own Apple ID. [AltStore](https://altstore.io)
does that signing for you and renews it automatically. You need a Mac or Windows PC for the first setup, a free Apple ID
(a separate one for this is a good idea), and a USB cable.

1. **Install AltServer** on the computer from [altstore.io](https://altstore.io) and keep it running (menu bar on a Mac, tray on Windows). On Windows, first install iTunes from the Microsoft Store; iCloud is no longer needed ([AltStore's Windows guide](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows)).
2. **Install AltStore on the device**: connect it by cable, trust the computer, choose *AltServer → Install AltStore → your device* and sign in with your Apple ID. On the device open *Settings → General → VPN & Device Management*, tap the Apple ID and *Trust* it.
3. **Turn on Developer Mode** on the iPhone or iPad: *Settings → Privacy & Security → Developer Mode*, then restart. (The switch only appears once AltStore is installed.)
4. **Add the Notation source**: open AltStore, go to *Sources*, tap **+** and paste

   `https://github.com/nfa04/notation/releases/latest/download/altstore.json`

   (or open this address on the device: `altstore://source?url=https://github.com/nfa04/notation/releases/latest/download/altstore.json`).
5. **Install**: *Browse → Notation → Free*. Updates appear in AltStore when a new version is released.

What to know about the free Apple ID:

* The signature lasts **7 days**. AltStore renews it by itself while the device and the computer running AltServer are on the same Wi-Fi network, so keep AltServer running now and then.
* A free account can have only **3 apps** active at a time (see altstore.io for how AltStore itself is counted) and **10 app IDs per week**.
* Prefer a different tool? Download `Notation-ios-unsigned.ipa` from the releases page and sign it with [Sideloadly](https://sideloadly.io) or Xcode.

## macOS

1. Download `Notation-macos.dmg`, open it and drag **Notation** onto the *Applications* shortcut in the window. (`Notation-macos.zip` holds the same app, if you prefer an archive.)
2. The app is not notarized by Apple (that needs a paid developer account), so macOS refuses the first start. Allow it once:
   * **macOS 15 (Sequoia) and newer:** double-click Notation, close the message, open *System Settings → Privacy & Security*, scroll down to the line about Notation and click **Open Anyway**, then enter your password.
   * **macOS 14 and older:** right-click Notation → **Open** → **Open**.
   * **Any version, in a terminal:** `xattr -cr /Applications/Notation.app`, then open it normally.
3. After that it starts like any other app. A new version is a new download, so the step is needed again after an update.

## Windows

1. Download `Notation-windows-x64-setup.exe` (Intel and AMD) or `Notation-windows-arm64-setup.exe` (ARM, such as Snapdragon laptops; *Settings → System → About → System type* says which) and run it. Windows SmartScreen may say the app is unrecognised, because it is not signed with a paid certificate: choose **More info → Run anyway**.
2. Click through the installer. It installs for your user only (no administrator password) unless you choose otherwise, adds Notation to the Start menu, and installs the Visual C++ runtime if your PC lacks it. Update by running the newer setup; remove it under *Settings → Apps*.
3. Prefer no installer? `Notation-windows-x64.zip` or `Notation-windows-arm64.zip` is the portable version: unzip the whole folder (keep its files together) and run `notation.exe`. It needs the Visual C++ Redistributable ([x64](https://aka.ms/vs/17/release/vc_redist.x64.exe), [arm64](https://aka.ms/vs/17/release/vc_redist.arm64.exe)) if Windows reports a missing `VCRUNTIME140.dll`.
* **GPU acceleration:** Windows builds bundle CPU ONNX Runtime. For a DirectML runtime pack (x64 only; NVIDIA, AMD, and Intel DirectX 12 GPUs), see [gpu-runtime-packs.md](gpu-runtime-packs.md).

## <a id="linux"></a>Linux

Flatpak: download `Notation-linux-x86_64.flatpak` (Intel and AMD) or `Notation-linux-aarch64.flatpak` (64-bit ARM; `uname -m`
says which one your computer is) and run `flatpak install --user` with that file, then start
Notation from the application menu or with `flatpak run io.github.nfa04.notation`.

* **Non-Flatpak `notation://` deep links:** run `tool/install_linux_link_handler.sh` to register the desktop URL handler.
* **GPU acceleration:** Linux builds bundle CPU ONNX Runtime. For NVIDIA CUDA, AMD MIGraphX/ROCm, or Intel OpenVINO runtime packs, see [gpu-runtime-packs.md](gpu-runtime-packs.md).

## Web (self-hosted)

The web build (`web-build` artifact from `.github/workflows/builds.yml`) is self-contained with self-hosted `sqlite3.wasm`, `ort/`, and `web/fallback_fonts/`. Notes and files persist in the browser's Origin Private File System (OPFS) with automatic fallback to IndexedDB (and crash-safe migration from existing IndexedDB storage). Serve it with the headers in `web/.htaccess` (`Cross-Origin-Opener-Policy: same-origin` and `Cross-Origin-Embedder-Policy: credentialless` enable multi-threaded WASM on Chromium/Firefox). Browser-side Nextcloud sync requires CORS headers on your Nextcloud server; see [nextcloud-on-the-web.md](nextcloud-on-the-web.md).

## Android

Download the APK for your device and open it (allow "install unknown apps" for your browser or file manager when
asked):

* `Notation-android-arm64.apk`: almost every phone and tablet from the last decade (64-bit ARM). Take this one if unsure.
* `Notation-android-arm32.apk`: older 32-bit ARM devices.
* `Notation-android-x64.apk`: the Android emulator on a PC, Chromebooks and x86 Android devices.
* `Notation-android-universal.apk`: all three in one file (about 260 MB). Works anywhere, but is much bigger; prefer the one for your device.

Android also ships home-screen widgets (`ButtonsWidget`, `ActionsWidget`), a Quick Settings tile (*New note*), and app icon shortcuts. Store listings (Flathub, F-Droid, Google Play, App Store) are not published yet; see [releasing.md](releasing.md) for current status.

## Check the download

Each release has a `SHA256SUMS.txt` with the checksum of every file. Put it in the folder of your download and run this there:

* Linux: `sha256sum -c --ignore-missing SHA256SUMS.txt`
* macOS: `grep Notation-macos.dmg SHA256SUMS.txt | shasum -a 256 -c`
* Windows (PowerShell): `Get-FileHash Notation-windows-x64-setup.exe`, then compare the result with the line in the file. Upper or lower case makes no difference.
