# Notation privacy policy

*Last updated: 2026-12-28*

Notation is a free, open-source app (AGPL-3.0-or-later). The author offers no accounts for it, and it has no advertising, no analytics tools and no tracking. The author keeps no database of users and stores none of your notes. This policy covers the released versions and the ones in preparation; where they differ, it says so. It says what data reaches the author's services, what reaches other parties, and what you decide yourself.

**Short version:** the author runs three things on the internet: the **website** (with the web version of the app), which only delivers files; the **extension store**, a list of reviewed extensions the app reads when you browse it or have installed an extension from it; and a *signalling server*, a meeting point that lets your devices find each other when you use live collaboration or device sync. The web host keeps access logs with IP addresses for up to 90 days; the signalling server stores nothing permanent. Everything else stays on your device, or goes to another party when you use a feature that needs it (all of them are listed below), under that party's own rules.

## Who is responsible

Noel Aeby (the "author"), the controller under the GDPR. Contact: mail@noelaeby.me, or an issue at https://github.com/nfa04/notation.

## What stays on your device

Your notes, drawings, PDFs, images, flashcards, quizzes, sound recordings and their transcripts, tasks, reminders, courses and grades, a record of what you answered when studying, conversations with the assistant and settings are stored in the app's own folder on your device. Notes you lock (with a passcode or a passphrase) are encrypted with AES-256-GCM under a random key of their own, which only your passcode or passphrase can open; while a locked note is open its content is also in the app's database, and it is removed from there when the note is put away (or, after a crash, when the app next starts). Flashcards, quiz questions, practice-exam questions, your edits of knowledge graphs and the study-plan summaries made from a locked note are encrypted with it, in the same way; its points are removed from saved knowledge graphs, its parts in study plans are renamed (also in their to-dos and calendar events), and the assistant chat about it is deleted. When your devices sync or a folder is shared, the study content of a locked note travels only in its encrypted copy, also while the note is open. Questions and answers in *other* assistant chats that drew on the note are taken out of them while it is locked and kept encrypted with a key in the system keystore (not with your passcode or passphrase); they come back when the note is open. Versions up to 0.2.2 do not do this: there the chat across all notes may still quote a locked note. Not found are answers that quote the note without being recorded as drawing on it, and text you copied into other notes. A note locked by an earlier version takes them in the next time it is opened and closed; a device that had them before it received the lock keeps its copy readable until the note is opened and closed there; and backups made earlier keep what they held. If you allow the device's fingerprint, face or screen lock to open a note, that note's key (never your passcode or passphrase) is kept in the system keystore: on Android and iOS the keystore itself enforces biometrics per operation, while on desktop (macOS, Windows, Linux) the key sits in the regular OS keystore and the biometric prompt is enforced by the app. A short passcode is easier to guess than a long passphrase. Handwriting, maths, text and speech recognition, and the built-in AI models, run on the device; recorded sound and your writing are not sent anywhere for that. They do travel with your notes where you sync, share or export them, and what was read or transcribed can be sent to an AI provider if you add one (see below). The app also keeps a log of its own errors on the device (error messages and technical details such as where in the program an error happened, not what a note says); after the app closed unexpectedly it offers to show you that log, and you may copy it or open a prefilled report on GitHub in your browser, which you can read and change first. The app never sends this log by itself, and you can turn it off in Settings.

If you correct what the app read of your handwriting, those corrections are kept with the note. Versions after 0.2.2 can also learn your handwriting from them: this trains a small personal model on your device, by itself while the device is charging and idle (on by default only on devices with enough memory, and you can turn it off). The model stays on that device and is not sent anywhere.

Deleting the app deletes the data in its folder, except on systems that keep an app's folder after removal (Windows and Linux may), and not what you exported, backed up or synced elsewhere. The backup of your operating system may include the app's data: on an iPhone or iPad this is iCloud Backup, if you use it, and on a Mac Time Machine. On Android the app switches the system's backup off. None of this reaches the author.

**ONNX Runtime on Windows.** The on-device models run with Microsoft's ONNX Runtime. In versions up to and including 0.2.2, its Windows version writes technical events about its own use (not your notes) to the diagnostics system of Windows, and Windows may send them to Microsoft depending on your diagnostics settings ([Microsoft's description](https://github.com/microsoft/onnxruntime/blob/v1.28.0/docs/Privacy.md)). Later versions of the app switch these events off.

**A locked note on screen.** While an open locked note is shown, Android 13 and later takes no picture of the app for the list of recent apps, iOS covers the window when you switch away, and on Android the keyboard is asked not to learn from what you type in the note. Your own screenshots work as usual. Older Android versions show the app in the list of recent apps as it is.

## The website and the web version

The website and the web version of the app (under `/live/`) are hosted by **lima-city** (TrafficPlex GmbH, https://www.lima-city.de), a web host in Germany, and delivered through **Cloudflare's** content delivery network. Both act **on the author's behalf** under data processing agreements (Art. 28 GDPR). When you open a page, your browser's request passes through Cloudflare to lima-city. Both receive what any web server receives: your IP address, the address of the page, the time, and what your browser says about itself (its user agent).

lima-city logs every request: the full IP address (not shortened), the date and time, the domain and address requested (with its parameters), the method and protocol, the status of the answer, the amount of data sent, the time it took, the user agent, the language settings, technical features of the encrypted connection, and security information such as why a request was blocked. It keeps these access logs for **up to 90 days**, error logs and request numbers (which can also be tied to IP addresses) for up to seven days, and counters of suspicious requests per IP address for up to one day (https://www.lima-city.de/hilfe/welche-daten-speichert-lima-city-von-webseitenbesuchern). Cloudflare keeps technical logs for the periods in its own documentation (https://www.cloudflare.com/privacypolicy/). The author may look at these logs to find and fix errors, to spot attacks, and to improve the quality of the service; the author does not use them to build profiles of visitors, does not combine them with other data, and does not pass them on.

**Statistics.** lima-city automatically makes basic statistics from these access logs (for example how many pages were requested and how many visitors came, over time), which the author can see in lima-city's administration. They are counts only: they use no cookies, follow no one across sites or visits, and show the author no IP addresses or individual visitors.

*Purpose and legal basis:* delivering the website, keeping it secure, finding errors, and seeing in aggregate how much the site is used in order to improve it. This is the author's legitimate interest (Art. 6(1)(f) GDPR); a website cannot be delivered without your IP address.

**Cookies and storage in your browser.** The website itself sets no cookies and uses no analytics tools, advertising or tracking (only the web host's statistics above, made from its logs). lima-city's protection against bots sets up to three cookies, `_lcp`, `_lcp2` and `_lcp3`. They all hold the same letter for every visitor, only mark that a browser opened a page, loaded a file and ran a script, and expire on 20 March 2034 unless you delete them earlier. Cloudflare may also set a cookie to keep out automated attacks, and asks your browser to report failed connections to the site to Cloudflare (`a.nel.cloudflare.com`). The web version stores your notes and settings in your browser (see below). All of this is strictly necessary to provide the service you asked for, so no consent is needed (§ 25(2) no. 2 TDDDG, and the corresponding rules elsewhere).

**The web version.** The app itself is delivered from the same website. Versions after 0.2.2 load everything the app itself needs from there, including the fonts for other scripts and emoji. Versions up to and including 0.2.2 also load fonts from **Google** (`fonts.gstatic.com`): one when the app starts, and further ones when a text has characters the app's own fonts lack (Chinese or Arabic, for example); some of them also load a part of the drawing engine from `www.gstatic.com`. Google then receives your IP address, your user agent and which file was asked for, not your text. The version you use is shown in the settings. Your notes and settings live **in your browser** (its Origin Private File System, IndexedDB and local storage), not on the server; the server only hands out the app's files and never receives your notes. A browser has no system keystore: if you set up a profile, connect a service or add an AI provider, the secret, access token or API key is kept in the browser's local storage, encrypted with a key that is stored beside it, so anyone who can use your browser profile may be able to read it. There is also a flag ("a profile is set up") that lets the start page send you straight to the app. The author receives none of these. A temporary session is erased from the browser (its OPFS files, IndexedDB databases, local storage and session storage) the next time the page is opened after its tab was closed. Clearing the site's data in your browser deletes everything the web version stored. In the web version, the features in the sections below work the same way: your browser connects directly to the signalling server, to the storage or AI provider you chose, and to the download sources of the models.

## The extension store

The extension store (`store.notation.noelaeby.me`) is a list of extensions the author has reviewed, with their files, signed so the app can check that nothing was changed on the way. It is hosted by **lima-city**, acting on the author's behalf, with the same access logs (up to 90 days), the same bot-protection cookies if you open it in a browser, and the same purpose and legal basis as described above. The store itself has no accounts.

The app contacts it when you open the store, and, only if you have installed at least one extension from it, about once a day in the background to look for updates and for extensions that were withdrawn. It asks for the extensions by name, so the log shows which extensions were asked about. The web version does not use the store. You can instead point the app at another store, or install extensions from a file, and then the author's store is not contacted.

## What the author's signalling server receives

You only touch it if you start a live session, join one, connect your devices for sync, or share a copy of a note by link: while such a copy is valid and the app is running, the app waits on the server so that people who open the link can reach you. The default server is a Cloudflare Worker run by the author (`uninotes-signaling.noel-aeby.workers.dev`), with Cloudflare acting on the author's behalf. You can instead enter your own server in Settings → Sync and sharing → Live collaboration, and then the author receives nothing at all.

What the server can see:

* **Your IP address**, as any server you connect to does, for as long as the connection is open. With automatic device sync switched on, that is as long as the app runs.
* **That a connection exists**, to which *room*, and when it opens and closes. A room name is 32 random-looking hexadecimal characters derived from a secret that only your devices know. It does not reveal who you are, what the note is called, or what is in it. For device sync the room name changes every day, so the server cannot follow a profile from day to day by its name.
* **How many devices are in a room, and how much data they send** (every message is padded to a multiple of 4 096 bytes, to hide what kind of message it is).
* If a relay is needed (two devices that cannot reach each other directly), **short-lived relay credentials** are handed out. The relay is **Cloudflare's TURN service**: it carries the encrypted traffic between your devices, and Cloudflare sees the IP addresses of both devices and how much data they send, but nothing of what the data says. You can instead enter a relay of your own in Settings → Sync and sharing → Live collaboration.

What the server cannot see: your notes, their titles, your name, or the contents of any message. Messages are encrypted on your device with a key that is part of the invitation link and never sent to the server.

What the server stores: **nothing permanent.** No log, no database, no accounts, and no IP address is ever written to storage. A room exists only while a device is in it. To limit how often relay credentials are handed out, the server holds a scrambled form (a hash) of your IP address **in memory only**, for the length of the connection and up to an hour after a relay request; it is lost when the server restarts. A hash of an IP address is not anonymous, because anyone who knows the address can compute it, so treat it as the address itself. The only thing the server writes to storage is a count of how much relay data was used and the names of the relay credentials it handed out, with no addresses and no room names. Cloudflare keeps technical logs for the periods in its own documentation (https://www.cloudflare.com/privacypolicy/). The protocol and two versions of the signalling server that you can run yourself (Node and Dart) are public, in `tool/signaling/` of [the app's repository](https://github.com/nfa04/notation/tree/main/tool/signaling).

*Purpose and legal basis:* connecting your devices when you start or join a session or turn on device sync, and keeping the service secure and its costs bounded. This is the author's legitimate interest in providing the connection you asked for (Art. 6(1)(f) GDPR).

## The people in a live session

When you share a note in a live session, everyone you invite receives what you share (the note, its pages and PDFs, what was read of its handwriting, your changes as you make them), the display name you chose, and which page you are looking at. They receive it directly from the host's device, end-to-end encrypted; the author does not. In a direct connection the devices also learn each other's IP address, unless a relay is used. What they do with it is up to them, and they keep the copy they received.

## Processing outside the EU

Google and Microsoft (the fonts and the diagnostics of versions up to and including 0.2.2, described above) and most of the parties in the table below may process data in the USA, under their own policies. Cloudflare (the content delivery network, the signalling server, the relay and the address lookup below) is also a US company and may process data such as your IP address outside the EU and Switzerland, including in the USA. These transfers rely on Cloudflare's certification under the EU–US Data Privacy Framework and the Swiss–US Data Privacy Framework, and on the standard contractual clauses in Cloudflare's data processing terms. lima-city processes data in Germany.

## Other parties the app can contact

Only when you use the feature in question. Each of these receives at least your IP address and acts on its own account, under its own privacy policy.

| Feature | What is sent, and to whom |
| --- | --- |
| Live collaboration and device sync (direct connection) | To find a route between devices, the app asks **Cloudflare's STUN server** (`stun.cloudflare.com`) for the address the internet sees. Cloudflare receives your IP address. The notes themselves travel end-to-end encrypted, directly from device to device. In versions after 0.2.2, device sync between your own devices also carries the version history of your notes, which includes text and pictures you have since removed; if they sync through a cloud folder, that history is stored there too, always sealed with your sync key. It is never sent when you share a note with someone else, and locked notes have none sent. |
| Models, dictionaries | A download from **Hugging Face** or **GitHub** (including LibreOffice's dictionaries and word lists there), when you switch the feature on. Parts for faster models on a graphics card come from Hugging Face. If the app learns your handwriting (see above), it fetches the files for that by itself the first time. Nothing is sent but what any download sends (your IP address). |
| Example extensions | When you open the list of example extensions, it and the extensions you choose are downloaded from **GitHub** (`raw.githubusercontent.com`). GitHub receives your IP address. |
| Extensions you install | An extension can only reach the websites you allow when you install it (the permission screen names them). If you also allow it to read your notes, it can send them there. Those websites receive what the extension sends them and your IP address. |
| Checking for a new version (off unless you switch it on) | Once a day the app asks **GitHub** (`api.github.com`) for the newest release. GitHub receives your IP address. Builds from an app store and the web version do not have this. |
| Cloud sync and sharing (Dropbox, OneDrive, Google Drive, Nextcloud, S3, CalDAV) | Your notes go to the storage account **you** sign in to, encrypted or not as you configure it. For Google Drive the app asks for one permission only (`drive.file`): it sees just the files it made itself, in a folder "Notation" of your Drive, never the rest of your Drive. Sharing a note with a person who uses the same service puts it in a folder you share there, **not** encrypted: that service can read it. For Dropbox the app asks for its own app folder. For OneDrive it also asks only for its own folder, but sharing with people there needs access to all your OneDrive files, which the app asks for when you switch that on. People you share with see your display name. Access tokens are kept in the system keystore (in the web version: in the browser, see above), and device sync copies them to your other devices over the encrypted connection between them (never through the signalling server, and never to a browser you connected only temporarily). The author never sees them. |
| Sharing a copy by link | The copy is encrypted on your device and stored with the service you connected (Nextcloud, S3, Dropbox, OneDrive or Google Drive), which gives out its public address; the key is only in the link. The service sees the IP address of whoever downloads it. Links last 7 to 30 days. Changes that guests leave are encrypted as well. |
| A Notation Server account (versions after 0.2.2) | A server run by you or somebody you trust; the author runs none for you. It keeps your user name, the names of your devices, times, and the names and sizes of your files. In a *sealed* account it cannot read your notes; in a *readable* account the server and its administrator can. Your password is never sent. Once you are signed in, your devices meet through that server instead of the author's. |
| Calendars you follow by link | The address you enter is asked again about every six hours. Whoever runs it receives your IP address. |
| Keeping a web page | When you give the app the address of a page to keep, it loads that page, and the site receives your IP address. |
| Pictures from the web in a note | Loaded only when you tap them. The site then receives your IP address and the time. |
| Reading aloud | Uses the voices of your system. Some system voices work over the internet; then the maker of the voice receives the text, as set in your system. |
| Citation lookup | The DOI, ISBN or title you look up goes to Crossref, Open Library or doi.org. |
| Look-up panel | Opens Google Translate, DuckDuckGo, Wikipedia or a thesaurus with the word you chose, inside the app (Android, iOS, macOS) or in your browser. Those sites may set their own cookies there. |

## AI providers you add yourself

By default, the AI features run on your device and nothing is sent anywhere.

If you add an external AI provider (an OpenAI-compatible address such as OpenAI, or any other service or your own server), **everything the AI features work on is sent to that provider.** That can be:

* what you type into the chat, the conversation so far, and pictures you attach;
* the content of your notes: typed text, handwriting as it was read, the text of PDFs, transcripts of recordings, **pictures of pages** with your handwriting and images, and passages of *other* notes that fit your question;
* what the assistant looks up with its tools, such as other notes, tasks and calendar events, after you allowed it;
* the notes you make summaries, flashcards, quizzes, translations, study material, a graph or a coaching session from.

**The tutor.** With the tutor switched on for a chat, a short list of what the app knows of your practice goes with each of your questions to the provider: the names of notes (with page numbers) whose content is weak or fading, the chance of remembering it, how long ago you practised it, the name and date of your next exam with its weak topics, and how many flashcards are due. It only holds things from notes that chat may read, never anything of a locked note, and *What the tutor knows about you* in the chat shows it; the switch there turns it off, and the tutor then starts from nothing. An answer you type on a question card goes to the provider when the app cannot mark it itself. **Check my work** first lets the app's own checker judge the lines of the page; for the lines it cannot judge, a picture of the writing and what was read of it go to the provider (not for a locked note), and with the tutor on and a line wrong, what was found goes to it once more so that it can ask you a question.

**Where text came from.** So that the assistant asks before acting on a request that somebody else may have written into a text, the app records with a note that it holds imported, shared or web text. The record stays with the note (also in its file and in sync) and holds no words of it. To tell your own writing from somebody else's, a device that takes over another device's profile remembers the id it had before; that list stays on the device and is in no backup. A note written under an id replaced before the app kept this list is treated as written by somebody else.

**Web, for one question.** Nothing is searched without your tap, unless you chose *Search freely for this question*, which covers further searches for that one answer (five in all), with words the assistant picks; they may hold something from your notes. The search words go to the service named on the card: your AI service's own search, or Wikipedia (which is also told the app's name and the address of its project page, the same for everybody). The pages that are read are opened directly from your device, so their sites see your internet address. The text of those pages goes to your AI service with your question. The words of each search stay in the conversation.

**Whole jobs.** A ready-made job (preparing an exam, catching up on a lecture, a study set, a weekly review) shows its steps, its notes and where their text goes before it starts. After *Start*, each step sends the text of those notes it needs to the provider, one step after the other, also while you are elsewhere in the app. Locked notes are left out. The list of the job (its name, steps, notes and what was made) is kept on this device only and is not synced. A job that was interrupted because the app was closed does not go on by itself: nothing is sent until you tap *Go on*.

**Knowledge graphs.** Making or updating a graph of facts or of concepts sends the text of the notes chosen (typed, handwriting as read, PDF text) to the provider, part by part; notes already read and unchanged are not sent again. For concepts it may also send pairs of names with their definitions or quoted words, to ask whether they are one, and the relations it found with their quoted words, to check them. Naming topics sends words and titles from your notes. Flashcards and quizzes made in a graph send its facts, or the definitions and relations of its concepts. When the assistant looks up a concept, names, definitions and quoted words go to it with the answer. Locked notes are left out of all of this: what was read from a note is deleted when you lock it, and it is taken out of saved graphs.

What is read for graphs (the concepts, facts and relations kept from your notes) is not synced, shared or put in backups. Saved graphs themselves are synced between your devices and are in the library backup, and a graph of concepts holds definitions and quoted words from your notes.

**Reading changed notes in the background** is **off** unless you switch it on in the settings (not available in the web version). Switched on, the app reads changed notes for your concept graphs while you are not using it, without asking each time, up to a number of requests a day that you set (50 unless changed). Your yes is for one place: your device, or the one service chosen when you gave it. If you choose another service, nothing is read until you allow that one. The setting, the service you allowed and the day's count stay on that device: they are not synced or put in backups.

**This can also happen without a question from you:** background reading of notes, if you switched it on (above); a rule you set up under Automations (a summary or flashcards when a note is closed, for example) sends the note each time it runs, and an extension you allowed to use the AI can send what it works on. A locked note is not used for questions about other notes, but if you open it and use the AI in it, its content is sent too. Reading handwriting, transcribing recordings and searching by meaning always stay on your device.

Adding a provider is your decision, and the following applies:

* **You use the provider under its own terms and privacy policy**, which you accept with the provider. The author is not a party to that relationship and is not a controller of what you send there.
* **The author has no influence on, and no responsibility for, what the provider does with your data**: how long it keeps it, whether it uses it to train models, where it processes it, who can read it, or whether it is secure. For OpenAI-compatible chat requests (`/chat/completions`), Notation does not send provider-specific opt-out flags such as `store: false` (it only sets `store: false` on OpenAI's Responses web-search requests), so retention and training depend on your provider's account settings and policy.
* **Read the provider's privacy policy before you add it,** and do not send anything you are not willing to share with that provider. A provider on your own computer or network (for example Ollama on `localhost`) sends nothing to a third party.
* Your API key is stored in the system keystore on your device (in the web version: in the browser, see above) and is sent only to the address you entered.
* You can remove the provider in settings at any time; this stops further sending but cannot recall what was already sent.

**AI agents on your computer.** On Linux, macOS and Windows you can let a program such as Claude Code use your notes (*Settings → Extensions → Connect an AI agent*). It is off until you turn it on, listens on `127.0.0.1` only and needs a token. The agent can then read your notes (never locked ones, including via MCP resources and built-in prompts), tasks, reminders and calendar events, and passes what it reads to the AI service it belongs to, under that service's policy.

Publishing a note as a web page (*Publish...*) is your choice for each note: the page is saved where you pick, or uploaded to your own Nextcloud with a public link. It goes only to your own account and nowhere else, there is no server of the author in between, and anyone who has the link can read that page until you choose *Unpublish*.

The same goes for every other service in this policy that you connect yourself (Dropbox, OneDrive, Google Drive, Nextcloud, S3, and so on): the author is not involved and cannot change their policies.

## Permissions

* **Camera / photos**: scan pages, add pictures, scan a pairing QR code. Pictures are processed on the device; page pictures are sent only to an AI provider you added, as described above.
* **Microphone**: dictation and recording into a note, on the device. It is used only while you record. If you record other people, ask them first; in many countries you must.
* **Calendar**: shows your calendar events next to your tasks, and adds events (also for tasks, study sessions and timetables) to a calendar you chose for that. It can also change or delete events there, for example when you edit one or your study plan changes.
* **Notifications**: reminders you set; they are scheduled on the device, not sent through a server.
* **Biometrics**: unlock notes you locked. The app only learns whether the check succeeded.
* **Local network** (iPhone, iPad, Mac): reach your other devices on the same Wi-Fi directly.
* **Start with the device** (Android): set your reminders again after a restart.
* **Network**: the features above.

Home-screen widgets on phones show your open to-dos, so anyone who sees your screen can read them.

## Required data, automated decisions

Using the website and the app is voluntary. The website cannot be delivered, and devices cannot be connected, without your IP address; everything else is optional. There is no automated decision-making and no profiling.

## Your rights

Under the GDPR (and the Swiss FADP) you have the right to **access** the data about you (Art. 15), to have it **corrected** (Art. 16) or **erased** (Art. 17), to **restrict** its processing (Art. 18), and to receive it in a portable format (Art. 20). To use them, write to the contact above.

**Right to object (Art. 21 GDPR):** where data is processed on the basis of legitimate interest (Art. 6(1)(f)), as for the web server logs and the signalling server, you may object at any time for reasons arising from your particular situation. The author will then stop processing it unless there are compelling legitimate grounds or it is needed for legal claims.

In practice, the only data about you that the author controls are the web host's access and error logs (IP addresses, kept up to 90 and 7 days) and, while you are connected, what the signalling server holds in memory. The author cannot tell which log lines are yours unless you say which IP address and time to look for. Your notes are only on your devices and in the services you chose, so the author cannot access or erase them; deleting the app, or clearing the site's data in your browser, deletes them there.

You also have the right to complain to a data protection authority, in particular in the country where you live or work, or where you think the GDPR was broken.

## Children

The app does not knowingly collect personal data from anyone, including children, and the author offers no accounts.

## Changes

Changes to this policy are shown here with a new date. For significant changes the app's release notes will say so.
