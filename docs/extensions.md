# Extensions and automations: the API

Notation can be extended with small JavaScript programs. An extension adds **tools** to the menu of selected text and **actions** that
the **automations** can run. This page is the whole of what an extension can see and do. (`lib/extensions/` is the code; the same
reference, shortened, is what the *Create with AI* button gives the AI assistant: `lib/extensions/magic_prompt.dart`.)

- [What an extension is](#what-an-extension-is)
- [manifest.json](#manifestjson)
- [Permissions](#permissions)
- [main.js: tools and actions](#mainjs-tools-and-actions)
- [The `notation` API](#the-notation-api)
- [Brushes](#brushes-no-code)
- [Drawing tools](#drawing-tools-drawadd)
- [Transcript sources](#transcript-sources)
- [Importers](#importers-notesimport)
- [Exports](#exports)
- [Commands](#commands)
- [Settings, secrets and options of actions](#settings-secrets-and-options-of-actions)
- [Asking the person](#asking-the-person)
- [Code blocks](#code-blocks)
- [Reacting to events and kept pages](#reacting-to-events-and-kept-pages)
- [Tools for the assistant](#tools-for-the-assistant)
- [Packages: modules, templates, versions](#packages-modules-templates-versions)
- [The gallery](#the-gallery)
- [The extension store](#the-extension-store)
- [Developing an extension](#developing-an-extension)
- [Where tools and actions run](#where-tools-and-actions-run)
- [Automations](#automations)
- [Limits](#limits)
- [Errors](#errors)
- [Examples](#examples)
- [Installing, switching on, updating](#installing-switching-on-updating)
- [Create with AI](#create-with-ai)

## What an extension is

A folder (or a `.zip` with these files at the top) with two files:

```
manifest.json   what it is called, what it adds, what it asks to be allowed to do
main.js         the script
```

It runs in a sandbox (QuickJS): ECMAScript including `async`/`await` and promises, `JSON`, `Math`, `Date`, `RegExp`, `Map`, `Set` and the other
standard objects. There is **no** network, no file access, no `require`/`import`, no DOM, no `window`, no timers you can rely on, and no
other way out than the one object `notation`. Everything else the script wants has to be given to it by the person, one permission at a
time.

An extension is **off** when it is installed and has **no permission** until the person gives it in *Settings → Extensions*. JavaScript extensions do not run in the web version (`ExtensionService.canRun` is false in the browser; only code-free declarative `brushes` work on the web).

## manifest.json

```json
{
  "id": "word-count",
  "name": "Word count",
  "version": "1.0.0",
  "description": "Counts the words of the selected text.",
  "author": "You",
  "main": "main.js",
  "permissions": ["note.read"],
  "hosts": [],
  "tools":   [{ "id": "count", "title": "Count the words" }],
  "actions": [{ "id": "daily", "title": "Make a daily task" }],
  "events":  []
}
```

| field | required | rules |
|---|---|---|
| `id` | yes | 3 to 64 characters: `a-z`, digits, `.`, `-`, `_`; starts and ends with a letter or digit. Installing the same id again **updates** the extension (it keeps being on or off, and keeps the permissions it still asks for). |
| `name` | yes | up to 60 characters. Shown in the settings and in front of the tool's title in the menu (`Word count: Count the words`). |
| `version` | yes | text, up to 20 characters (`1.0.0`). |
| `description` | no | up to 400 characters. |
| `author` | no | up to 80 characters. |
| `main` | no | the script's file name, a `.js` file next to the manifest (default `main.js`). |
| `permissions` | no | a list of [permissions](#permissions). Unknown ones refuse the manifest. |
| `hosts` | with `network` | the website names it may talk to, e.g. `["api.example.com"]`: no `https://`, no path, no `*`, at most 10. Only with the permission `network` (and `network` needs at least one). |
| `tools` | no | up to 20 entries `{ "id", "title" }`: the id is `a-z`, digits, `-`, `_` (up to 40); the title up to 60 characters. Ids are unique. |
| `actions` | no | the same shape, up to 20. |
| `brushes` | no | up to 20 entries: pens that draw with a look the numbers describe, with no code and no permission. See [Brushes](#brushes-no-code). |
| `drawTools` | with `draw.add` | up to 20 entries `{ "id", "title", "preview" }`: tools of the drawing bar that hand a drag of the pen to the script. See [Drawing tools](#drawing-tools-drawadd). |
| `transcriptSources` | no | up to 20 entries `{ "id", "title", "hint" }` (`hint`: one line, up to 120 characters, saying what it takes): sources of [transcripts](#transcript-sources) for *New note from a transcript*. No permission of its own. |
| `importers` | with `notes.import` | up to 20 entries `{ "id", "title", "accepts", "description" }`: `accepts` is a list of file endings (`".enex"`), `"folder"`, `"zip"` or `"account"` (no files: the script fetches). See [Importers](#importers-notesimport). |
| `exporters` | with `note.read` | up to 20 entries `{ "id", "title", "extension" }` (`"tex"`, no dot): ways to save the open note as a file. See [Exports](#exports). |
| `commands` | no | up to 20 entries `{ "id", "title", "where" }`; `where` is a list of `noteMenu`, `dashboard`, `palette`. See [Commands](#commands). |
| `settings` | no | up to 30 fields `{ "id", "title", "type", "default", "choices" }` (`type`: `text`, `number`, `boolean`, `choice`, `secret`, `date`) the person sets in Settings. See [Settings](#settings-secrets-and-options-of-actions). |
| `actions[].fields` | no | up to 8 fields of the same kind (not `secret`) that the rule of an automation asks for; the script reads them as `ctx.params`. |
| `on` | no | an object of event name to the id of one of its actions, `{ "noteClosed": "tidy" }`: that action runs for the event by itself. See [Reacting](#reacting-to-events-and-kept-pages). |
| `capture` | no | up to 20 entries `{ "id", "title", "sites" }` (`["arxiv.org"]`): handlers for pages that were kept from those websites. |
| `blocks` | no | up to 20 entries `{ "id", "title", "language" }`: a code block of that language is drawn by the extension. See [Code blocks](#code-blocks). |
| `agentTools` | not with `network` | up to 10 entries `{ "id", "title", "description", "args" }`: tools the assistant may call. See [Tools for the assistant](#tools-for-the-assistant). |
| `templates` | no | up to 30 entries `{ "id", "title", "file" }`: a `.md` file of the package that becomes a template for new notes. |
| `modules` | no | up to 10 more `.js` files of the package that run before `main`, in this order. |
| `apiVersion` | no | the version of this API the extension was written for (now `2`; the runtime `notation.version` property remains `1`); one written for a newer version is refused with a reason. |
| `events` | with `events.emit` | the same shape, up to 20: the events the extension [announces](#events-an-extension-announces). Only with the permission `events.emit` (and `events.emit` needs at least one). |

A manifest that is wrong is refused with the reason, and nothing is installed.

## Permissions

Each is asked for in the manifest and given by the person in *Settings → Extensions*. A call without the permission fails with an
error the script can catch (`This extension did not ask for the permission "…"` or `The permission "…" was not given to this extension.`).

| permission | lets the script | calls |
|---|---|---|
| *(none)* | work on the text it is given, show a message, keep a little data of its own | `ctx`, `notation.ui.message`, `notation.storage.*` |
| `note.read` | read the text and the title of the note it is used on, how it is formatted, which pages it has and what is on them | `notation.note.get`, `notation.note.inspect`, `notation.pdf.read`, `notation.pdf.search`, `notation.pages.list`, `notation.textBoxes.list`, `notation.images.list`, `notation.ink.read`, `notation.ink.strokes` |
| `note.write` | insert text into the note, replace the selection or other text, format text, set the title, and place, move and delete text boxes and pictures | `notation.note.insertText`, `notation.note.setTitle`, `notation.selection.replace`, `notation.note.replaceText`, `notation.note.format`, `notation.note.resolveChanges`, `notation.textBoxes.add`, `notation.textBoxes.move`, `notation.textBoxes.delete`, `notation.images.move`, `notation.images.delete` |
| `notes.readAll` | search, list and read **all** of the person's notes, not only the one it is used on, and see folders, tags, links, cards, citations, and where text came from | `notation.notes.search`, `notation.notes.read`, `notation.notes.list`, `notation.notes.links`, `notation.notes.backlinks`, `notation.notes.byTag`, `notation.folders.list`, `notation.tags.list`, `notation.cards.list`, `notation.cards.due`, `notation.citations.search`, `notation.notes.origins`, `notation.notes.citedPlaces` |
| `notes.manage` | create notes and folders, rename folders, and file notes in folders and give them tags | `notation.notes.create`, `notation.note.addTags`, `notation.note.moveToFolder`, `notation.notes.move`, `notation.notes.tag`, `notation.notes.favorite`, `notation.folders.create`, `notation.folders.rename`, `notation.citations.add` |
| `notes.delete` | put notes in the trash and bring them back (nothing is deleted for good) | `notation.notes.trash`, `notation.notes.restore` |
| `pages.edit` | add, delete and move the pages of the note it is used on, and set up their paper | `notation.pages.add`, `notation.pages.delete`, `notation.pages.move`, `notation.pages.setup` |
| `draw.page` | draw lines and shapes on the pages of the note it is used on (directly, not through a drawing tool) | `notation.draw.shape`, `notation.draw.strokes` |
| `calendar.manage` | see the events of the person's calendars and add events to them | `notation.calendar.events`, `notation.calendar.addEvent` |
| `reminders.manage` | set reminders, see the ones the person set and remove them | `notation.reminders.add`, `notation.reminders.list`, `notation.reminders.remove` |
| `cards.add` | make flashcards for spaced-repetition review from the note it is used on | `notation.cards.add` |
| `tasks.add` | add tasks to the calendar | `notation.tasks.add` |
| `tasks.manage` | see the tasks, change them, tick them off and delete them | `notation.tasks.list`, `notation.tasks.complete`, `notation.tasks.update`, `notation.tasks.remove` |
| `clipboard.write` | put text on the clipboard | `notation.clipboard.write` |
| `network` | send https requests to the websites in `hosts` and no others | `notation.network.fetch` |
| `draw.add` | draw lines on the page, with the drawing tools it lists in `drawTools` | `notation.drawTool` (what the handler returns) |
| `notes.import` | bring in notes from other apps and services, with the importers it lists | the handler of an [importer](#importers-notesimport) |
| `ai.use` | ask the AI the person chose in the settings (on the device or on a server; what is asked goes there) | `notation.ai.complete` |
| `assistant.tool` | not for a manifest: what the assistant asks the person when it wants to call a [tool of an extension](#tools-for-the-assistant) | |
| `events.emit` | announce the events it lists in `events`, which automations can react to | `notation.events.emit` |

A tool that only returns a string (or `{ replace, insert, message }`) needs **no** permission: the app puts the result in place itself. Ask
for the least that works.

## main.js: tools and actions

The script runs once per use, from the top; it registers handlers with `notation.tool(id, fn)` and `notation.action(id, fn)`, and then the
handler of the tool or action that was used is called. Every id in the manifest needs a handler with the same id.

```js
// a tool: gets { text } (the selected text)
notation.tool('count', (ctx) => ({ message: ctx.text.trim().split(/\s+/).length + ' words' }));

// an action: gets { event, note: { id, title } }
notation.action('daily', async (ctx) => {
  await notation.tasks.add('Review ' + ctx.note.title, { due: '2026-12-24' });
  return 'task added';
});
```

Handlers may be `async` (return a promise). An error that is thrown (or a promise that rejects) is shown to the person with the extension's name.

### Tools

`notation.tool(id, (ctx) => result)`

- `ctx.text`: the selected text (a string, never empty).
- The **result**:
  - a **string**: it **replaces the selection**;
  - an **object** with any of `replace` (text that replaces the selection), `insert` (text put in **after** the selection) and `message` (shown to the person);
  - nothing (`undefined`/`null`): nothing changes.
- The text is only replaced if the selection is still what it was when the tool started; else the person is told and nothing changes.
- `notation.selection.replace(text)` (needs `note.write`) replaces the selection from inside the handler, e.g. before another `await`.

### Actions

`notation.action(id, (ctx) => result)`

- `ctx.event`: what happened, as the name of the [automation event](#automations) (`appStarted`, `noteCreated`, `noteOpened`, `noteClosed`,
  `notePaused`, `pageAdded`, `highlightAdded`, `noteLinked`, `pdfImported`, `audioRecorded`, `taskCompleted`, `calendarEventStarting`, `dateFound`,
  `todoFound`, `calendarEventEnded`, `captureReceived`, `triggerPressed`, `noteStale`, `shareReceived`), or `null`. What the event says in words (`{pages}`, `{target}`, ...) is in `ctx.data.vars`.
- `ctx.note`: `{ id, title }` of the note the event is about; `id` is empty and `title` is `''` for `appStarted`.
- The **result**: a string (shown as the automation's last result, up to 300 characters), an object with `message`, or nothing (`Done`).
- An action runs in the background: it has no editor, so it cannot change the note (see [the note](#the-note-noteread-notewrite)); it can read it, add tasks, use the clipboard, the network and `storage`.

## The `notation` API

`notation` is the only object of the app the script can reach (`globalThis.uninotes` is kept as a non-enumerable alias for backwards compatibility). Every call returns a **promise** (use `await`). `notation.version` is `1` (while `manifest.json` `apiVersion` is `2`).
Arguments of the wrong kind fail with a message such as `"text" has to be text.`

### Registering

| call | |
|---|---|
| `notation.tool(id, fn)` | `fn(ctx)` for the tool `id` of the manifest |
| `notation.action(id, fn)` | `fn(ctx)` for the action `id` of the manifest |
| `notation.transcriptSource(id, fn)` | `fn(ctx)` for the transcript source `id` of the manifest (see [Transcript sources](#transcript-sources)) |
| `notation.importer(id, fn)` | `fn(ctx)` for the importer `id` ([Importers](#importers-notesimport)) |
| `notation.exporter(id, fn)` | `fn(ctx)` for the exporter `id` ([Exports](#exports)) |
| `notation.command(id, fn)` | `fn(ctx)` for the command `id` ([Commands](#commands)) |
| `notation.block(id, fn)` | `fn(ctx)` for the block `id` ([Code blocks](#code-blocks)) |
| `notation.agentTool(id, fn)` | `fn(ctx)` for the tool `id` of the assistant ([Tools for the assistant](#tools-for-the-assistant)) |
| `notation.capture(id, fn)` | `fn(ctx)` for the capture handler `id` ([Reacting](#reacting-to-events-and-kept-pages)) |
| `notation.drawTool(id, fn)` | `fn(ctx)` for the drawing tool `id` of the manifest (see [Drawing tools](#drawing-tools-drawadd)) |

### The note (`note.read`, `note.write`)

| call | returns / does | permission |
|---|---|---|
| `await notation.note.get()` | `{ id, title, text }`: the note the tool or action is used on; `text` is the note's text, cut after about 20 000 characters | `note.read` |
| `await notation.note.insertText(text, { after, before, at })` | puts `text` into the note **right after the selection** (up to 100 000 characters); only in a tool, where there is an editor. With `after` or `before` (text copied from the note) it goes on a line of its own after or before the line that has it; `at: "start"` puts it at the start of the note | `note.write` |
| `await notation.pdf.read({ from, to, id })` | the text of the pages `from` to `to` (numbers from 1; the first page to as far as fits by default) of the PDF of the note, each under `Page N:`, as a string. It gives about 12 000 characters at a time and ends with a line that says where to go on (`"from": 7`); a page with no text (a scan, or only pictures) says so. With `id` (from `notes.search`) it is the PDF of that other note, as the app has read it (a note whose PDF has not been read yet fails); that needs `notes.readAll` | `note.read` |
| `await notation.pdf.search(query, { id })` | `[{ page, snippet }]`: the pages of the PDF that have **all** the words of `query` (at most 20), with a snippet around the first word; `id` as for `pdf.read` | `note.read` |
| `await notation.note.inspect({ target })` | how the text is formatted, as a string: each line as it is written (Markdown marks and the `{align=.. indent=.. spacing=..}` layout token of a paragraph included) and the *looks* that are kept beside the text and that Markdown cannot say (font, size, colour, highlight, underline). `target` is `"all"` (the default), `"selection"` or text of the note | `note.read` |
| `await notation.note.setTitle(title)` | sets the title (up to 200 characters) | `note.write` |
| `await notation.selection.replace(text)` | replaces the selected text, in a tool | `note.write` |
| `await notation.note.replaceText(find, replacement, { all })` | replaces `find` (as it is written, or as it reads: without the Markdown marks, whatever the capitals) in the text of the note, the first one or with `all: true` every one; returns how many; fails when `find` is not there | `note.write` |
| `await notation.note.format(options)` | formats text of the note and returns what came of it; see below | `note.write` |
| `await notation.note.resolveChanges({ accept })` | settles every tracked change of the note (`{++put in++}` and `{--taken out--}`, as *Track changes* writes them): `accept: true` (the default) keeps the insertions and drops the deletions, `false` does the opposite. Returns `{ settled }`, how many; fails when there are none | `note.write` |

`note.format` takes an object. `like` is other text of the note whose formatting is copied first (font, size, colour, highlight, underline, bold and the rest, the kind of line and the layout of its paragraph), and what else is given then changes that. `target` says where: `"selection"` (the default), `"all"`, or text quoted from the note (the first place it is found). The rest says how it
is to look, and asking twice does what asking once does: `bold`, `italic`, `strikethrough`, `code`, `underline`, `superscript`, `subscript` (`true` puts it on, `false` takes it
off), `block` (`"paragraph"`, `"heading1"` to `"heading6"`, `"bullet"`, `"numbered"`, `"task"`, `"quote"`: for each line it touches), `align` (`"left"`, `"center"`, `"right"`,
`"justify"`), `indent` (0-8), `spacing` (0.5-4), `color` and `highlight` (`"#RRGGBB"`, a name such as `"red"`, or `"none"`), `font` (`"Sans"`, `"Serif"`, `"Mono"`, `"DejaVu Sans"`),
`size` (points, 6-96) and `clear: true` (takes the formatting off first). It is written the way the formatting bar writes it: Markdown where Markdown can say it (`**bold**`,
`==yellow==`, `^raised^`), the rest as a look of the text. Tables, code blocks, rules and empty lines are left alone. An unknown name or a wrong value fails with a message that
lists what is possible.

In an **action** (an automation, no editor) only `note.get` works: it reads the note from storage. `insertText`, `setTitle` and `selection.replace` fail
(`Text cannot be inserted here.`, `The title cannot be changed here.`, `There is no selection here.`): an action that should write something down adds a
task, puts text on the clipboard or returns a message instead.

### Other notes, and filing (`notes.readAll`, `notes.manage`)

| call | returns / does | permission |
|---|---|---|
| `await notation.notes.search(query, { limit })` | `[{ id, title, snippet }]`: notes with words of `query` (in the title, the text, the text boxes, the PDF or the handwriting that was read), the best first; `limit` 1-20 (10). Small words ("the", "of") do not count and accents do not matter; notes with **all** the other words come first, then those with some of them, where a word that few notes have counts more. A query of small words only finds notes with all of them. The assistant of all notes searches by meaning when its sentence model is there; without one, words of another language are not matched | `notes.readAll` |
| `await notation.notes.read(id, { page })` | `{ id, title, text }` of that note (with optional 1-based `page`; cut after about 20 000 characters); a locked note cannot be read | `notes.readAll` |
| `await notation.notes.create(title, text, { folder })` | makes a note with that title and that text (Markdown, written into its document); `folder` is the name of a folder; returns `{ id }` | `notes.manage` |
| `await notation.note.addTags(tags)` | gives the note the tags (a list of names); the tags it has stay | `notes.manage` |
| `await notation.note.moveToFolder(name)` | moves the note into the folder called `name`; `null` takes it out of all folders | `notes.manage` |
| `await notation.notes.list({ folder, limit })` | `[{ id, title, folder, updated, starred }]`: the notes, the last changed first (`folder` is the name of a folder or `null`, `updated` a day, `starred` whether it has a star); only those in the folder called `folder` if given; `limit` 1-50 (20). A locked note shows as `Locked note` | `notes.readAll` |
| `await notation.folders.list()` | `[{ name, parent, notes }]`: every folder, the name of the folder it is in (or `null`) and how many notes are in it | `notes.readAll` |
| `await notation.folders.create(name, { parent })` | makes a folder, inside the folder called `parent` if given; fails when there is a folder of that name already | `notes.manage` |
| `await notation.folders.rename(name, newName)` | renames the folder called `name` | `notes.manage` |
| `await notation.notes.move(id, folder)` | moves *another* note (by id) into the folder called `folder`; `null` takes it out of all folders | `notes.manage` |
| `await notation.notes.favorite(id, on)` | stars *another* note (by id); `on: false` takes the star away (default `true`) | `notes.manage` |
| `await notation.notes.tag(id, tags)` | gives *another* note (by id) the tags; the ones it has stay | `notes.manage` |
| `await notation.notes.trash(id)` | puts that note in the trash (it can be brought back for 30 days; never the note the tool is used on) | `notes.delete` |
| `await notation.notes.restore(id)` | brings a note back from the trash | `notes.delete` |

They work in a tool, like the rest of the note API that changes things; in an action only `note.get` does. A folder that does not exist fails with a message that lists the folders, and a locked note cannot be moved, tagged or trashed.

### Pages (`note.read`, `pages.edit`)

Page numbers start at **1**, as on the page list in the editor. They work in a tool, on a notebook or on a PDF note (not on an infinite canvas); every change is one step for the editor's undo.

| call | returns / does | permission |
|---|---|---|
| `await notation.pages.list()` | `[{ page, kind, strokes, textBoxes, images, width, height }]`: `kind` is `"written"` for the page with the written document, `"notebook"` or `"pdf"`; the counts say what is on the page; `width` and `height` are in **page units** (a sheet of A4 upright is 800 wide, and positions are measured from the top left of a page). A notebook always ends with one empty page. | `note.read` |
| `await notation.pages.setup({ paper, orientation, background, margins })` | sets up the paper of a notebook (not a PDF or a canvas) and says what it set. `paper`: `"a4"`, `"a5"`, `"a3"`, `"b5"`, `"letter"`, `"legal"` or `"square"`; `orientation`: `"portrait"` or `"landscape"`; `background`: `"blank"`, `"grid"`, `"lines"`, `"dots"`, `"isometric"`, `"staff"` or `"tab"`; `margins`: `{ left, right, top, bottom }` of the written document in millimetres (0-80). Say at least one | `pages.edit` |
| `await notation.pages.add({ at })` | puts a blank page at number `at` (what was there moves down) and returns `{ page }`; without `at` at the end. The page with the written document is page 1: a page cannot be put before it | `pages.edit` |
| `await notation.pages.delete(page)` | deletes that page **with everything on it**; not the page with the written document, and not the last page of a PDF | `pages.edit` |
| `await notation.pages.move(page, to)` | moves page `page` to number `to`; the pages in between move over by one. The page with the written document stays where it is | `pages.edit` |

A number that is not a page fails with `There is no page 9: the note has 4 pages.`

### Text boxes, pictures and drawing (`note.read`, `note.write`, `draw.page`)

Text boxes and pictures are placed on a page with `x` and `y`, measured in page units from the top left corner of the page (see `pages.list` for its size). Every change is one step for the editor's undo. The pictures that are there can be moved, resized and deleted; a script cannot add a picture. Comments (the cards beside the page) are not text boxes here.

| call | returns / does | permission |
|---|---|---|
| `await notation.textBoxes.list()` | `[{ id, page, x, y, width, text }]` (the text is cut after 200 characters) | `note.read` |
| `await notation.textBoxes.add(text, { page, x, y, width })` | places a text box and returns `{ id }`; `page` defaults to the page in view (x, y to its top left), `width` to 260; it fails when the layer in use is hidden or locked | `note.write` |
| `await notation.textBoxes.move(id, { page, x, y, width })` | moves the box and/or gives it another width | `note.write` |
| `await notation.textBoxes.delete(id)` | removes the box with its text | `note.write` |
| `await notation.images.list()` | `[{ id, page, x, y, width, height }]` | `note.read` |
| `await notation.images.move(id, { page, x, y, width })` | moves the picture and/or resizes it (`width`; the height follows) | `note.write` |
| `await notation.images.delete(id)` | removes the picture from the page | `note.write` |
| `await notation.draw.shape({ type, x, y, width, height, x2, y2, page, color, lineWidth, fill, dash })` | draws a shape and returns `{ drawn }`. `type`: `"rectangle"`, `"ellipse"`, `"triangle"`, `"diamond"` (a box at `x`, `y` of `width` by `height`) or `"line"`, `"arrow"` (from `x`, `y` to `x2`, `y2`; no `fill`). `color` and `fill` are `"#rrggbb"`, `dash` is `"solid"`, `"dashed"` or `"dotted"`, `lineWidth` 0.1-300. `page` defaults to the page in view | `draw.page` |
| `await notation.draw.strokes(strokes, { page })` | draws lines, `[{ points: [[x, y], ...], color, width, fill, dash, brush }]`, with the same limits as the result of a [drawing tool](#drawing-tools-drawadd); returns `{ drawn }` | `draw.page` |

A drawing is one step to take back, and counts as drawn by the person.

### The calendar (`calendar.manage`)

| call | returns / does |
|---|---|
| `await notation.calendar.events(from, to)` | `[{ title, start, end, allDay, calendar }]`: the events of the days `from` to `to` (days like `2026-12-24`, `to` on or after `from`, at most 62 days; at most 100 events) of every calendar the calendar tab shows (server, phone, subscribed). `start` and `end` are times like `2026-12-24T09:30`, or days for an all-day event; `end` can be `null` |
| `await notation.calendar.addEvent(title, start, { end, allDay, calendar, description })` | adds an event. `start` and `end` are times like `2026-12-24T09:30` (no `end`: one hour later); with `allDay: true` they are days and `end` is the last day. It goes to the calendar called `calendar`, or the first calendar that can take events; with none connected it fails with a message that says so, and a name that is not a calendar fails with a list of the calendars |

They work in a tool.

### Reminders and flashcards (`reminders.manage`, `cards.add`)

| call | returns / does | permission |
|---|---|---|
| `await notation.reminders.add(text, at, { repeat, aboutNote })` | sets a reminder that shows `text` at `at`, a local time like `2026-12-24T09:30`; `repeat` is `"once"` (the default), `"daily"`, `"weekly"`, `"monthly"` or `"yearly"`; with `aboutNote: true` tapping it opens the note the tool is used on. A time in the past is refused unless it repeats. Returns `{ id }` | `reminders.manage` |
| `await notation.reminders.list()` | `[{ id, text, at, repeat }]`: the reminders the person set (not the ones the app makes for tasks) | `reminders.manage` |
| `await notation.reminders.remove(id)` | removes that reminder | `reminders.manage` |
| `await notation.cards.add(cards)` | keeps 1-30 flashcards `[{ front, back }]` of the note for review (the *Review* button); a card with a question that is there already is not added again; returns `{ added }`, how many were new | `cards.add` |

### Tasks (`tasks.add`, `tasks.manage`)

`await notation.tasks.add(title, { due: 'YYYY-MM-DD' })`: adds a task to the calendar. `title` is up to 300 characters; `due` is optional and has to be a
day like `2026-12-24` (else `"due" has to be a day like 2026-12-24.`). Needs `tasks.add`.

With `tasks.manage` a script can also look at and change the tasks that are there (in a tool; an action has no editor but can add tasks):

| call | returns / does |
|---|---|
| `await notation.tasks.list({ done })` | `[{ id, title, due, done }]` (at most 100): open tasks first, then by day; `due` is `"YYYY-MM-DD"` or `null`; `done: false` gives only the open tasks, `done: true` only the finished ones |
| `await notation.tasks.complete(id, done)` | ticks the task off (`done` defaults to `true`; `false` opens it again) |
| `await notation.tasks.update(id, { title, due })` | gives the task a new title and / or day; `due: null` takes the day away. Say at least one of them |
| `await notation.tasks.remove(id)` | deletes the task |

An unknown `id` fails with a message that says to look at `tasks.list` for the ids. Changes go to the calendar and to the CalDAV server like any other change of a task.

### The clipboard (`clipboard.write`)

`await notation.clipboard.write(text)`: puts `text` on the clipboard.

### The network (`network`)

`await notation.network.fetch(url, { method, headers, body })` → `{ status, headers, body }` (`body` is text).

- `url` has to be `https://` and its host has to be listed in the manifest's `hosts` (exactly: `api.example.com` does not allow `example.com`).
- `method` defaults to `GET`; `headers` is an object of strings; `body` a string (`JSON.stringify(...)` for JSON).
- The app looks the host up itself and refuses it if **any** address it has is on this device or in a private network (loopback, 10/8,
  172.16/12, 192.168/16, 100.64/10, link-local, fc00::/7, multicast, unspecified, 0.0.0.0/8, or such an IPv4 address inside an IPv6 one). It then
  connects to the address it checked, not to a second lookup, so the name cannot be changed between the check and the connection (DNS rebinding).
  No proxy is used.
- No redirects are followed; an answer larger than 1 MB fails. Parse JSON yourself: `JSON.parse(res.body)`.
- `responseType: "base64"` returns the body as base64 (for pictures and files); importers may fetch up to 20 MB.
- A status of 4xx/5xx is **not** an error: look at `res.status`.

### Events an extension announces (`events.emit`)

`notation.events.emit(name, data)`: announces the event `name`, one of those in the manifest's `events`, with `data` (a JSON object, at most 8 KB).
The event is called `ext:<extension id>/<name>` (that is what an automation and `ctx.event` show) and appears in the Automations tab as
`<extension name>: <title>` while the extension is on and has the permission. Any action can then be set to run when it happens; the action gets
`data` as `ctx.data`.

- It does not wait for whoever reacts: the call returns at once, and the reacting action runs after this one is done.
- An extension cannot announce an event that is not its own, nor the one its action is reacting to; at most 20 events a minute.

### Keeping data (`storage`, no permission)

What the extension keeps between runs: one JSON object per extension, at most 64 KB in all.

| call | |
|---|---|
| `await notation.storage.get(key)` | the value, or `undefined`/`null` |
| `await notation.storage.set(key, value)` | `value` has to be JSON (strings, numbers, booleans, arrays, plain objects) |
| `await notation.storage.remove(key)` | |

### Showing things

| call | |
|---|---|
| `await notation.ui.message(text)` | shows a short message (a snack bar) in a **tool** (up to 2000 characters); in an action it does nothing, return the text instead |
| `await notation.ui.confirm(text)` | asks yes or no; `true` or `false`. See [Asking the person](#asking-the-person) |
| `await notation.ui.choose(title, items)` | the item chosen from a list of texts, or `null` |
| `await notation.ui.form(title, fields)` | a form of `fields` (`{ id, title, type, default, choices }`): the values by id, or `null` when cancelled |
| `await notation.ui.progress(text, fraction)` | shows how far a long job is (`fraction` 0 to 1, or `null` when not known) |
| `await notation.settings.get()` | the values of the `settings` of the manifest (a `secret` is never in it) |
| `await notation.secrets.get(key)` / `notation.secrets.set(key, value)` / `.remove(key)` | text kept in the secure storage of the device, one place for each extension, never synced and never shown again; a `secret` setting is read here under its id |
| `console.log(...)` | goes to the app's log (at most 50 lines of 500 characters are kept) |

## Brushes (no code)

A brush is a pen with a look of its own. It is a few numbers in the manifest, so it needs **no permission** and runs no script: the app draws it itself, as
fast as the built-in pens. A brush appears in the *Brush* menu of the drawing bar while its extension is on.

```json
"brushes": [
  { "id": "pencil", "title": "Soft pencil", "width": 0.8, "pressure": 0.7, "opacity": 0.85, "jitter": 0.4, "taper": 0.5 },
  { "id": "nib",    "title": "Calligraphy", "nibAngle": 45, "nibFlatness": 0.15, "smoothing": 0.7 }
]
```

| number | range | default | meaning |
|---|---|---|---|
| `width` | 0.2 to 10 | 1 | how thick it draws compared to the width chosen in the bar |
| `pressure` | 0 to 1 | 0 | how much the pressure of the pen matters to the thickness |
| `smoothing` | 0 to 1 | 0.5 | how much the corners between points are rounded off |
| `taper` | 0 to 1 | 0 | how far the ends of a line run out to a point |
| `opacity` | 0.05 to 1 | 1 | how opaque the line is; where it crosses itself it does not get darker |
| `jitter` | 0 to 1 | 0 | how uneven the edges are, like pencil on rough paper |
| `nibAngle` | -180 to 180 | none | the angle of a flat nib in degrees; without it the tip is round |
| `nibFlatness` | 0.02 to 1 | 0.15 | with a nib: how thick it is compared to how wide |

A line keeps the brush it was drawn with as `ext:<extension id>/<brush id>`, and its points, colour and width as ever. Where the extension is
not there (it was switched off or removed, or the note is opened on a device without it) the line is drawn as the pen draws it; nothing is lost.
The lines of a brush are exported to PDF as they look.

## Drawing tools (`draw.add`)

A drawing tool hands the drag of the pen to the script, which answers with the lines to draw in its place: a ruler, a shape recogniser, a stamp,
a grid. The permission `draw.add` has to be given; without it the tool is not offered. Tools are in the *Drawing tools* menu of the drawing bar.

```json
"permissions": ["draw.add"],
"drawTools": [{ "id": "ruler", "title": "Ruler", "preview": "line" }]
```

`preview` is what the person sees while dragging, before the script has answered: `path` (the pen's own line, the default), `line`, `rect` or `ellipse`.

```js
// a ruler: whatever the hand did, a straight horizontal line from where it began
notation.drawTool('ruler', (ctx) => ({
  strokes: [{ points: [ctx.start, [ctx.end[0], ctx.start[1]]] }],
  message: 'Ruled',
}));
```

`notation.drawTool(id, (ctx) => result)`:

- `ctx.points`: the drag as `[x, y]` pairs in the coordinates of the page (at most 2000, spread evenly). For `line`, `rect` and `ellipse` previews these are just the start and the end.
- `ctx.start`, `ctx.end`: the first and the last point. `ctx.pressures`: 0 to 1 for each point, or `null`. `ctx.shift`: whether Shift was held.
- `ctx.color` (`#rrggbb`) and `ctx.width`: what is chosen in the bar. `ctx.page`: `{ width, height }`.
- The **result**: `{ strokes: [...], message }` or just the list. Nothing: the drag is dropped and nothing is drawn.
- Each stroke: `points` (`[x, y]` pairs, 2 to 5000), and optionally `color` (`#rgb`, `#rrggbb`, `#rrggbbaa`), `width` (0.1 to 300), `dash` (`solid`, `dashed`, `dotted`), `fill` (a colour, for a closed line) and `brush` (`pen`, `roller` or the id of a brush that is on; anything else is the pen). Colour and width left out are those of `ctx`.
- At most 200 strokes and 20 000 points in all, and coordinates within 100 000 of the page; an answer that is not right draws nothing and the person is told why.
- What is drawn is one step to take back, and counts as drawn by the person.

## Transcript sources

*New note from a transcript* (the dashboard's New Note menu) makes a note from the captions of a video: the person pastes captions or picks a caption file
(SRT, WebVTT, YouTube's JSON and XML), or, with an extension that has a **transcript source**, types an address and has the extension fetch the
captions. The app makes the note itself (one paragraph for about each minute, each starting with its time, a link to that point in the video when the
source is an address); the extension only answers with the captions. It cannot read or change any note, so it needs no permission of its own; what it
fetches goes through `network` and its `hosts`, as for any extension. Sources are not available in the browser (extensions cannot run there).

```json
"permissions": ["network"],
"hosts": ["www.youtube.com"],
"transcriptSources": [{ "id": "youtube", "title": "YouTube", "hint": "A YouTube link" }]
```

`notation.transcriptSource(id, async (ctx) => result)`:

- `ctx.input`: the text the person typed in the address field (an address, as typed: check it yourself).
- The **result** is an object with either
  - `segments`: `[{ start, end, text }]`, with `start` and `end` in seconds from the start of the video (`end` is optional; `start` is not), or
  - `captions`: `{ text }`, a caption file as text (SRT, WebVTT, YouTube JSON or XML) which the app reads, so a script that is handed a caption file
    does not have to take it apart;

  and optionally `title` (the note's title when the person gave none), `language` (a code such as `en`) and `source` (the address of the video, used for
  the links on the times; only `http` and `https` addresses with no spaces are kept, else what was typed is used).
- To refuse, throw an `Error` with a sentence for the person (`No captions for this video.`): it is shown in the dialog as it is.
- At most 100 000 lines; a line of text is cut at 5000 characters; a caption file may be 8 MB. An answer that is not right is refused with the reason.
- The usual [limits](#limits) hold: 15 seconds for the whole run, an answer of at most 1 MB per request. Use a request that returns the captions only, not a whole web page.

A working source for YouTube is in [`extensions/youtube-transcripts/`](../extensions/youtube-transcripts/) (`manifest.json` and `main.js`): zip the two files
and install the zip in *Settings → Extensions*, switch it on and give it the permission `network`. It asks YouTube's player endpoint for the list of caption
tracks and downloads one (a track written by a person in the video's spoken language first, else the automatic one). YouTube offers this for no outside
use and can change it at any time; when it breaks, this one script is what to fix.

```js
// the shape of a source (not a working one): the words come from an address the person typed
notation.transcriptSource('youtube', async (ctx) => {
  const id = (ctx.input.match(/(?:v=|youtu\.be\/)([\w-]{11})/) || [])[1];
  if (!id) throw new Error('This is not a YouTube link.');
  const res = await notation.network.fetch('https://www.youtube.com/api/timedtext?v=' + id + '&lang=en&fmt=json3');
  if (res.status !== 200 || !res.body) throw new Error('No captions for this video.');
  return { captions: { text: res.body }, source: 'https://www.youtube.com/watch?v=' + id, language: 'en' };
});
```

## Importers (`notes.import`)

An importer brings notes in from another app. It shows in *Import from other apps* as `<extension name>: <title>`. Manifest: `importers`
(`{ id, title, accepts, description }`) and the permission `notes.import`. An importer that fetches from a website (`accepts: ["account"]`)
also needs `network`.

```js
notation.importer('enex', async (ctx) => {
  const notes = [];
  for (const f of ctx.files) {                 // [{ path, name, size, read(), readBytes() }]
    const text = await f.read();               // text; readBytes() gives base64
    notation.ui.progress('Reading ' + f.name, notes.length / ctx.files.length);
    notes.push({ path: 'Notebook/' + f.name, title: f.name, markdown: text, tags: ['imported'],
                 attachments: [{ name: 'a.png', base64: '...' }], sourceId: 'id-in-the-other-app' });
  }
  return { notes, notices: ['2 notes had no title'] };
});
```

- The handler **returns** notes, it does not write them. The app makes folders from `path`, turns `[[Title]]` and `[[Title|text]]` into links to
  the notes made, turns `[text](source:<sourceId>)` into links to the note with that `sourceId`, keeps the pictures, and shows the same report as
  the built-in importers. Nothing is made if the answer is wrong (at most 20000 notes, 2 MB of Markdown each, 60 attachments each, 400 MB in all).
- `sourceId` (up to 200 characters, unique in the answer) makes a second run **update** the notes it made before instead of making them again.
- Files are read when the script asks (`read()`), so a big export is not copied into the engine. A zip is opened by the app and given as files.
- An importer runs with more room than other handlers: up to 5 minutes, 128 MB, 20 seconds for each piece of work. It can use `notation.ui.*` and `notation.ui.progress`.
- `await notation.network.fetch(url, { responseType: "base64" })` answers with the body as base64 (pictures, PDFs); the limit is 20 MB for importers.

## Exports

An exporter saves the open note as a file in a format of its own. Manifest: `exporters` (`{ id, title, extension }`) and the permission `note.read`.
It shows in the note's *Commands and exports of your extensions* menu.

```js
notation.exporter('page', async (ctx) => {
  // ctx.note: { id, title, markdown, tags, pages }
  return { name: ctx.note.title, text: '---\ntitle: ' + ctx.note.title + '\n---\n' + ctx.note.markdown };  // or { name, base64 }
});
```

The name gets the extension of the exporter; the file is at most 50 MB.

## Commands

A command needs no selected text. Manifest: `commands` (`{ id, title, where }`; `where` is any of `noteMenu`, `dashboard`, `palette`). It shows in
the note's extensions menu, on the dashboard (*Commands of your extensions*) and in the command list, and every command is also an action of
*Settings → Keyboard shortcuts* (`ext.<extension id>/<command id>`) that can be bound to a key. The command palette (Ctrl/Cmd+K) lists them too.

```js
notation.command('today', async (ctx) => {   // ctx: { noteId, selection, text } (those that exist)
  const id = await notation.notes.create('Today', '# Today');
  return { message: 'Made it' };
});
```

## Settings, secrets and options of actions

`settings` in the manifest are fields (`text`, `number`, `boolean`, `choice` with `choices`, `date`, `secret`) that the person fills in
under the extension in *Settings → Extensions*. The script reads them with `notation.settings.get()`. A `secret` (an API key) goes to the
secure storage of the device, is never synced, is not in `settings.get()` and is read with `notation.secrets.get(id)`.

`actions[].fields` does the same for one action: the rule of an automation asks for them and the script reads the values as `ctx.params`.

## Asking the person

`notation.ui.confirm`, `notation.ui.choose`, `notation.ui.form` and `notation.ui.progress` work in tools, commands, importers and exporters,
where the person is. In an action that runs in the background (an automation) and in the assistant they fail with a sentence, so a script
cannot put a dialog on the screen unasked. The app draws every dialog: there is no HTML and no free layout. `form` takes fields like the
`settings` and answers with the values by id, or `null` when the person cancels.

## Code blocks

Manifest: `blocks` (`{ id, title, language }`). A fenced code block with that language is drawn by the extension in the editor and the reading
view (exports show the source). The handler gets the text and the room there is and answers with shapes, never HTML:

```js
notation.block('board', (ctx) => {   // ctx: { text, language, width }
  return { width: 320, height: 320,
           strokes: [{ points: [[0, 0], [320, 0]], color: '#000000', width: 1 }],   // as drawing tools return
           texts: [{ x: 10, y: 10, text: 'a', size: 20, color: '#000000' }] };
});
```

The answer is kept for the text and the width (in steps of 100), so the script runs once for each change, not once for each frame. An error
shows as a one-line message in place of the drawing.

## Reacting to events and kept pages

- `on` in the manifest, `{ "noteClosed": "tidy" }`: the action `tidy` runs by itself for the event, with no rule built. The events are
  `noteCreated`, `noteOpened`, `noteClosed`, `notePaused`, `appStarted`, `taskCompleted`, `captureReceived`, `pdfImported` and `noteLinked`; the person
  can switch the reactions off by switching the extension off. At most 30 runs a minute for each extension.
- `capture` (`{ id, title, sites }`): a handler for pages kept from those websites (`captureReceived`). `notation.capture(id, async (ctx) => ...)` gets
  `{ url, site, title, text, note: { id, title } }` and may add to the new note.
- More to read: `notation.notes.links(id?)` and `notation.notes.backlinks(id?)`, `notation.notes.byTag(tag)`, `notation.tags.list()`,
  `notation.cards.list()` and `notation.cards.due()`, `notation.citations.search(query)` and `notation.citations.add(entry)`,
  `notation.ink.read({ page })` (what the handwriting reader has already read, never runs it; `corrected: true` marks what the person said it says) and `notation.ink.strokes({ page, box })` (`box` is `{ left, top, right, bottom }`: only the lines that touch it).
- Read only, for the open note or the note with that `id` (`notes.readAll`); nothing comes from a locked note:
  - `notation.notes.origins(id?)`: the stretches of the written document and text boxes that the assistant or a program wrote,
    `{ in, page, id?, text, from, at, model?, sources }` (`from` is `answer`, `made`, `agent` or `mcp`). Each source is
    `{ n, noteId, title, page?, recording?, ms?, handwriting? }`, or `{ n, named: false }` for a locked, shared or deleted note.
  - `notation.notes.citedPlaces(id?)`: what was made from places of the note, `{ kind, keptWith?, page?, handwriting?, recording?, ms? }`
    (`kind` is `ai`, `card`, `quiz` or `course`); no words of what was made.
- `notation.ai.complete(prompt, { maxTokens })` (`ai.use`) asks the AI the person chose; at most 5 calls for each run (`prompt` <= 12 000 characters, `maxTokens` 1-1500, default 400).

## Tools for the assistant

Manifest: `agentTools` (`{ id, title, description, args }`; `args` is an object of argument name to a short description), up to 10, **not** in
an extension with `network` (a page the assistant read must not be able to make it send a note away). `notation.agentTool(id, async (ctx) => ...)`
gets `ctx.args` and returns text or JSON, which is what the assistant is told. When it may act (see below), the assistant sees it as `ext_<extension id>_<tool id>`
and the person is asked each time (the permission `assistant.tool` is that question; it is not for a manifest). While it only answers, it never calls them.

## Packages: modules, templates, versions

A zip can hold more than `manifest.json` and `main.js`. `modules` lists more `.js` files that run first (one global scope, so they can share
functions); `templates` (`{ id, title, file }`) names `.md` files that become templates for new notes (`{date}` and `{title}` are filled in);
`apiVersion` is the version of this API the extension was written for (now `2`): a newer one is refused with a reason instead of failing
in odd places.

## The gallery

*Settings → Extensions → Gallery* lists the extensions of the index at `extensions/index.json` of the project's repository (a plain file; no
server of ours). Each entry has the name, version, permissions, the download address and the `sha256` of the zip. The app checks the hash and
that the zip is on the same website as the index, then shows the same review as for any install (what it asks for) before it installs. A newer
version that asks for more permissions asks again. `dart run tool/build_extensions.dart` zips every folder of `extensions/` and writes the index.

## The extension store

*Settings → Extensions → Browse the store* lists the extensions of a store: a small web server that holds reviewed packages (the code is in the
separate repository `notation-extension-store`, with its own README and a `/docs` page on how to submit an extension). The default store is
`store.notation.noelaeby.me`; *Settings → Advanced → Extension store* points the app to another one (its address and the public key, `store.pub`,
its catalogue is signed with).

What the app checks, whatever the server says:

- The catalogue is signed (Ed25519) with the key the app trusts, over https, and its `sequence` never goes back, so an old catalogue cannot be replayed.
- The zip has the size and the `sha256` the catalogue lists. The zip is read strictly: a file name that differs between the zip's directory and
  its file headers, the same name twice, or a file that fails its checksum refuses the package.
- The `manifest.json`, script, and every module/template file in the zip match the `manifestSha256`, `mainSha256`, and exact `filesSha256` set the store listed: they are the files the store reviewed.
- If `extensions_state` or `extensions_revoked` cannot be parsed, the runtime fails closed (affected extensions stay disabled and state writes are skipped).
- The extension's id, version and permissions are the ones listed. Then the same review as for any install (what it asks for) is shown, and nothing
  is switched on until the person does so.

- **Revocation.** The signed head may list `revoked`: extensions (and, optionally, versions) that must no longer run. An installed one is switched
  off with a notice and cannot be switched on again until the store takes it off the list (or a version that is not listed is installed).
- **Key rotation.** The head may carry a `nextKey`. The app stores it only if the signature on it is from a key it trusts at that moment (at most `maxExtraKeys = 4`), and
  accepts heads signed by it from then on. The key built into the app stays accepted until a head signed by the next key has been seen; after that,
  a head signed by the built-in key with a newer `sequence` is refused. The `sequence` rule applies across the change.
- **Updates.** Once a day (and when the store screen opens) the app looks in the catalogue for a newer version of each extension that was installed
  from the store ("Update available" on its row in the settings and in the store). One tap updates it through the same checks as an install (zip
  hash, reviewed files, id/version/permissions). An update that asks for no permission and no website the installed version did not goes in place and
  keeps the settings, the permissions given and the data; one that asks for more shows the review with the new asks marked and needs approval, and
  the new permission still has to be given afterwards. Extensions installed from a file or a folder are never replaced from the store.

### The head, as the app reads it

```json
{
  "format": 2, "sequence": 12, "count": 3, "entries": { "<id>": "<sha256 of the entry's signed text>" },
  "revoked": [ "some-id", { "id": "other-id", "versions": ["1.0.0", "1.0.1"] } ],
  "nextKey": { "key": "<base64 of the 32-byte Ed25519 public key>", "sig": "<base64 signature>" }
}
```

`revoked` and `nextKey` are optional. `revoked` is the whole list as of this head (an id that is gone from it is no longer revoked); an entry
without `versions` covers every version; at most 500 entries. `nextKey.sig` is an Ed25519 signature, by the key that signs this head, over
`"notation-extension-store-next-key-v1\n"` followed by the `key` text exactly as written in the head.

The store is a place to find extensions, not what keeps a bad one out: the person's own approval is.


## Developing an extension

- *Settings → Extensions → Load from a folder* (desktop) runs the extension in a folder and loads it again when a file there changes.
  *Stop* ends that.
- Each extension has a console (what `console.log` wrote, at most 50 lines).
- `docs/notation.d.ts` has the types of the whole `notation` object for an editor.
- Tests: a `tests.json` next to the manifest holds cases (`kind`, `id`, `context`, `note`, `notes`, `settings`, `secrets`, `files`, `fetches`,
  `answers`, `expect`; see `tool/ext_runner.dart`). Run them with
  `EXT_DIR=extensions/my-extension LD_LIBRARY_PATH=build/linux/x64/debug/bundle/lib flutter test tool/ext_test.dart`.

## Where tools and actions run

- **Tools** are in the menu of **selected text** (right click, or the toolbar after selecting), each as *Extension name: Tool title*:
  - in the **written document** and in **text boxes** (the result replaces the selection);
  - in **text that can only be read** (a PDF page, a note shown in Select mode): the tool runs on the selected text, and what it would put in place (`replace`
    and `insert`) goes to the clipboard, with its message shown.
  Only tools of extensions that are **on** appear, and only with text selected.
- **Actions** are chosen in the **Automations** tab: *Run an action of an extension*, and run when the rule's event happens.
- Runs go one after the other (a second waits for the first).

## The assistant as an agent

The assistant beside a note is one conversation. Asked to change or make something, it can act on the note that is open, with **the same
calls as an extension** (`lib/ai/note_agent.dart`): `note.get`, `note.inspect`, `pdf.read`, `pdf.search`, `note.insertText` (also after or before a line, or at the start), `note.replaceText`, `note.format` (also `like`: copy the formatting of other text), `note.setTitle`, `pages.list`, `pages.add`, `pages.delete`, `pages.move`, `pages.setup`, `textBoxes.list`, `textBoxes.add`, `textBoxes.move`, `textBoxes.delete`, `images.list`, `images.move`, `images.delete`, `draw.shape`, `draw.strokes`, `notes.search`, `notes.read`, `notes.list`, `notes.create`, `notes.move`, `notes.tag`, `notes.favorite`, `notes.trash`, `notes.restore`, `folders.list`, `folders.create`, `folders.rename`, `note.addTags`, `note.moveToFolder`, `calendar.events`, `calendar.addEvent`, `reminders.add`, `reminders.list`, `reminders.remove`, `cards.add`, `tasks.add`, `tasks.list`, `tasks.complete`, `tasks.update`, `tasks.remove` and `clipboard.write`, each under the
permission an extension would need for it (`note.read`, `note.write`, `pages.edit`, `draw.page`, `notes.readAll`, `notes.manage`, `notes.delete`, `reminders.manage`, `cards.add`, `calendar.manage`, `tasks.add`, `tasks.manage`, `clipboard.write`). Three tools are the assistant's alone: `note.moveText` (moves a line, a sentence or a whole section with its formatting), `note.deleteText` (an extension uses `replaceText` with an empty text) and `note.undo` (with `"all": true` for everything it changed) (takes back what the last request changed). Nothing else is reachable: no network, no storage, no drawing, no events,
so that text in a note (a PDF, a pasted page) cannot make the assistant send the note anywhere.

**When it acts.** A lock button under the question field (*May edit this note* / *Only answers*, kept between notes; open at first) says whether the
conversation may change anything at all. Locked, no tool that changes something is offered or run. Not locked, the app looks at each question itself
(`asksForChange` in `lib/ai/change_request.dart`, English, German, French, Spanish and Italian): only the message the person typed counts, never a quoted
selection, the text of a note or what a tool said. A request for a change is worked on with the tools below; any other question is answered as if locked,
except that a model that takes tools and has a large window may call `note.startEditing` to say that a change was asked for after all. An answer that goes on
with unfinished or acted work ("yes", "go on") keeps what that turn could do.

A conversation beside a note that draws on more than that note still edits it: a turn that may change things has the tools of the open note beside those of
all notes (`ScopedNotesApi.openNoteTools` while the sources are a choice), and the open note's text is given apart from the passages of the others. When the
open note is locked or not one of the sources, its text is not sent and it cannot be changed, and the model is told to say so. The conversation about all notes
has no open note.

**What it asks about.** After the person's own request, what the note's undo takes back in the open note (text, formatting, title, pages, text boxes, pictures,
shapes and drawings), new flashcards and a new note are made at once; a new note can be undone from its step while nobody changed it. Everything else is asked
about: the trash, other notes, folders and tags, tasks, reminders, the calendar, tools of extensions, and reading other notes. In a turn that
`note.startEditing` started, every change is asked about. A step that changed the open note is listed under the answer (*Reworded*, *Added*, *Removed*,
*Formatted*, *Moved*). The table is `agentFreeInNote` in `lib/ai/note_agent.dart`; it is for this assistant only, extensions and MCP keep their own rules.

The difference from an extension is who decides. An extension is given its permissions in the Settings ahead of time; the assistant **asks when it wants to do
something of the kind above**; calls next to each other that need the same leave share one card: a card in the
conversation says what it would do (and shows the text it would write), with *Allow*, *Allow for this chat* (that permission for the rest of the conversation; a new
conversation or *clear* asks again) and *Don't allow* (it is told, and does not try again). Before it asks, the app **tries the change on copies of the text** and shows what would differ in the card, as lines (red: taken out, green: put in, a line of context around them);
nothing of the note is touched by looking. A replacement or format whose quoted text is not in the note fails at once instead of asking. A formatting that only changes looks kept
beside the text (colour, size, underline) has no lines to show, only its description. Reading the note asks nothing: the assistant reads it for every question anyway.
Stopping the assistant answers an open question with *Don't allow*.

How it works, with a **service that takes tools** (the OpenAI-compatible provider: OpenAI, Gemini's endpoint, OpenRouter, ...): the tools go with the request as functions (JSON
schemas; a dot is not allowed in a function name, so `note.format` is `note_format` on the wire) and the model answers with structured calls, which are answered one by one under
their ids. A server whose model says it takes no tools (a model of your own on Ollama) is asked again with the text form below, and stays on it for that conversation. With a model
that has no such API (the one on the device) it is the text form: the model is told the tools and writes a call as `<tool>{"name": ..., "args": {...}}</tool>` (any model that can write text can; a bare or fenced JSON call is
read too). The app checks the call, asks, does it and tells the model what came of it ("Done: ..." or the error), up to eight rounds, until the model answers in plain
text. A call that fails (a quoted text that is not in the note) is reported to the model, which may try again; the same call twice is not done twice. **Versions:** before each change of the note's text, title or pages the app keeps the note as a version (*Before the assistant: ...*), and after it another (*Made by the assistant: ...*), each
named for what the assistant did. The History panel shows them with a sparkle icon and a tinted row, apart from the versions you or the app made, and "where does this come from" (blame) names
them too. They are versions like the others: thinned out as they get older (all of the last day), unless you keep one with a name. A note that keeps no versions (an encrypted one) gets none, and
the assistant is not held up by it. Where nothing changed since the last version, that one is used instead of making another. A change is one step for the note's
**undo button**, so it can be taken back; it works on the written document and on the text boxes (not on comments or a PDF's own text), and not while the note is shown for reading
or its layer is locked.

**Tools of its own, and tools in groups.** Besides the extension calls the assistant has two tools that only read the open note, from the same text it is
given for every question (written document, text boxes, handwriting that was read, the PDF's text): `note.pages {from, to}` (whole pages) and `note.find {query}`
(the passages that fit best, by their words and, with the sentence model, by what they mean). They are not extension calls and need no asking. Not every tool is
explained to the model from the start: the reading and writing tools of the note (`note.*`, `pdf.read`, `pdf.search`, `notes.search`, `notes.read`, `tasks.add`)
are, and the others come in three groups that are only named (`library`: notes and folders; `layout`: pages, paper, text boxes, pictures, drawing, tracked
changes; `planner`: tasks, reminders, calendar, flashcards, clipboard). The model opens a group with `tools.more {group}` and is then told how to use its
tools; a tool of a closed group that it calls by its name is done all the same and opens its group. This keeps the instructions at about 6 000 characters instead of
11 000 (and the tool list a service is sent with each request at about a third), which leaves a small model room for the note.

**Answering with a model that takes tools.** With a service that takes tools and has a large window (the OpenAI-compatible provider), answering is the same loop
with only the tools that read the open note (`note.get`, `note.pages`, `note.find`, `note.inspect`, `pdf.read`, `pdf.search`): the model answers from the
passages and may read more pages when they are not enough. Nothing is asked and nothing changes (but see `note.startEditing` above); a call of any other tool is answered with "only reading is
possible". A service that takes no tools answers from the passages as before.

**What the assistant is given for a question** (`lib/ai/document_index.dart`, `AssistantChat._read`):

- *A question about the whole note* ("summarize", "key points", "worum geht es", ...): all of it when it fits; otherwise every page skimmed, its short first line (a
  heading) and the sentences that are most its own (sentences every page has count for little), in a share of the room that goes with the length of the page.
- *A question that names pages* ("page 12", "pp. 3-5", "Seite 7", or "this page", which is the page in view): those pages whole, then passages for the rest.
- *Anything else*: the passages that fit best, by their words (BM25) and, when the sentence model is installed, by meaning (its vectors kept for the note are used,
  passages that changed are read anew, at most 32 per question), each of the best three with its neighbours on the page.
- Always a few lines first: the title and the number of pages, the page in view, today's date, what part of the note this is (all of it, pages, or passages, so
  that the model does not say the note lacks what it was not given), and what is selected.
- In *Ask your notes*, a question about what is new ("my latest notes", "this week", "gestern") ranks the notes by how recently they changed (within the subject when
  there is one) and gives their dates; the number of passages grows with the room of the model (8 to 40).
- In *Ask your notes*, a broad question ("summarise this course", "an overview of my notes on contract law") is no search for a fact: every note in the sources, or
  every one that fits the subject, gets a share of the room, filled with its telling sentences page by page. When not all of them fit, the best (or the newest) are
  given and the titles of others are named; the model and the person are told how many of how many were covered. "Compare X with Y" looks for each side by itself.
- When no passage fits well enough, none is given, and when the best one fits only so-so a few are given with the word that they may have nothing to do with the question;
  the person is told both. How well a passage has to fit was measured for each sentence model (`_fits` in `lib/ai/note_knowledge.dart`, `tool/retrieval_bench`).
- What is named as a source is what the model was given: a passage there was no room for is no source, and two notes of the same title have a mark each (with the
  folder, else a letter).

Answers may be up to 1 500 tokens with a service and 700 with the model on the device. An answer that reaches the limit says so, with a *continue* button that asks for
the rest in the same message. The last answer can be asked again, and the book icon of an answer shows what the assistant read for it. The model is asked to write the mark of the passage after each statement (`[Page 3]`, or `[Note - Page 3]` for all notes); the answer is then checked against what it was given (`lib/ai/citations.dart`): the passages it names are chips that open their place, a chip carries a warning when the passage lacks words or numbers of the statement (with the page that fits better, if any), a name that was not given is told, and an answer that names no passage says that it may come from the model. Words are not held against a statement written in another language than its passage, and a statement the sentence model finds the same in meaning as the passage is let through without the warning. The conversation carries the newest
answers whole as far as a quarter of the room allows, and up to ten turns. `test/assistant_bench_test.dart` measures what reaches the model for questions of each kind.

## Automations

An automation is a rule: **when** *event* happens (for notes in a folder, or whose title/PDF name contains a word), **do** *action*. It is
made in the Automations tab, or by *Create with AI* (which can make the extension and the rules that use its actions in one go).

### Events

| event (`ctx.event`) | when | has a note | editor open |
|---|---|---|---|
| `appStarted` | the app starts | no | no |
| `noteCreated` | a note is created | yes | no |
| `noteOpened` | a note is opened | yes | yes |
| `noteClosed` | a note is closed (the canvas is left) | yes | yes |
| `notePaused` | a note was changed and then left alone for half a minute (it may still be open) | yes | no |
| `pageAdded` | a page of a note got something on it for the first time, or a PDF was put in (`{pages}`: how many pages the note has now) | yes | no |
| `highlightAdded` | something was highlighted in a note (`{n}`: how many) | yes | no |
| `noteLinked` | a link to another note was written into a note (`{target}`: the title of that note) | yes | no |
| `pdfImported` | a PDF became a note, also one that was shared to the app or clipped (`{pdf}`: its file name) | yes | no |
| `audioRecorded` | a recording or dictation was kept with a note (`{audio}`: its title, `{minutes}`: how long) | yes | no |
| `taskCompleted` | a task was ticked off in the app (`{title}`: the task, `{due}`: the day it was due) | no | no |
| `calendarEventStarting` | a calendar event starts within `minutes` minutes (default 10; looked at every minute, each event once; all-day events are left out). `{title}`, `{start}` (time), `{day}` | no | no |
| `calendarEventEnded` | the event of a `meetingNote` rule is over (up to half an hour ago); the note is the meeting's note, so `summarizeToBox`, `sortIntoFolder`, `setReminder` ("Summarize and file {title}") and the like can work on it. `{title}`, `{start}`, `{day}` | yes | no |
| `captureReceived` | a note was made from something kept from outside: a web page or a selection of one, text or a file shared to the app, a quick note. It is complete: it has its words, so it can be summarized, tagged or filed. `{kind}` (`note`, `clip`, `page`, `pdf`, `picture`), `{url}`, `{site}` | yes | no |
| `triggerPressed` | the person pressed a trigger: a key bound to "Run the automations of trigger 1" (or 2, 3) in the settings of the shortcuts, or the side button of the pen when that is set to "Run automation trigger 1" (Settings, pen; in draw mode the pen does not draw while it is pressed). The rule says which trigger it is for (`trigger`, 1 by default). The note that is open is the note of the event (none when no note is open) and its editor is there, so a PDF or pictures can be made. `{trigger}` | yes | yes |
| `dateFound` | a date (and maybe a time) is found in the text of an imported PDF, once per date | yes | no |
| `todoFound` | a line that asks for something to be done is found in the words or the (read) handwriting of a note when it is closed, once per line: `to do: ...`, `action: ...`, `Aufgabe: ...`, an empty box `☐` / `[ ]` / `- [ ]` (a ticked box is done). `{summary}`: what is to be done, `{line}`: the line, `{found}`: the day it says (a date, today, tomorrow, "by Friday", next week) | yes | no |
| `noteStale` | a note has not been opened for `weeks` weeks (checked when the app starts and every few hours) | yes | no |
| `shareReceived` | a note or folder that someone shared with the person through the cloud service was taken in (`ctx.data`: `name`, `kind` = `note` or `folder`, `owner`) | no | no |
| `ext:<id>/<name>` | an extension [announces](#events-an-extension-announces) it | no | no |

The words in `{braces}` can be used in the text of a task, a text box, a reminder or a note title that a rule makes, next to `{title}` (the note's title, or the task's or event's) and `{date}` (today).

After `noteOpened` and `noteClosed` an automation runs only for a note that was **edited since it last ran for that note**.

### Actions (what a rule does)

| action | needs | parameters |
|---|---|---|
| `extensionAction` (*Run an action of an extension*) | an extension that is on | `extension`: `<extension id>/<action id>` |
| `exportPdf` | any `event.hasNote` (uses open editor when present, else `NoteExportService`) | `dir`: local folder, or `cloud`: connected cloud account |
| `addTask` | any event | `title` (`{title}` is the note's title, `{date}` today; for `dateFound` also `{found}`, `{time}`, `{line}`, `{summary}`), `due`: `none`, `today`, `tomorrow`, `inAWeek` |
| `moveToFolder` | a note | `folder`: the folder's id |
| `sortIntoFolder` | `noteOpened`, `noteClosed`, `notePaused`, `captureReceived`, `noteStale`, `dateFound` | `within`, `unfiledOnly`, `strictness` |
| `saveNoteFile` | a note | `dir`: local folder, or `cloud`: connected cloud account |
| `backupLibrary` | any event (once/day via `fired`) | `dir`, `keep` (default 5), `passphrase` (optional secret stored in OS keystore) |
| `mirrorMarkdown` | any event (also checked on `tick` with `verify: true`) | `dir`: one-way Markdown mirror tracked by `.notation-mirror.json` |
| `convertHandwriting` | `noteOpened`, `noteClosed` | none |
| `prepareInk` | `noteOpened` | `what`: `both`, `text`, `formulas` |
| `indexInk` | `appStarted` | none |
| `makeFlashcards` | `noteClosed`, `noteStale` | `count` (default 6): the assistant writes about that many flashcards from the note's text; they are kept for review with the note as their source, a question that is kept already is not added again |
| `reviewCardsTask` | an event with no note | `title` (`{n}`: how many cards are due; default "Review {n} flashcards"): one task a day, due today, while cards are due |
| `titleNote` | `noteClosed`, `notePaused` | none: a note whose title is empty or "Untitled Note" is named (the language model writes the title if it is installed, else the first line is used when it is short enough); a note with a title is never changed |
| `appendToNote` | any event | `where` (`this` or `daily`), `title` (the daily note's title, default `Daily {date}`; made if there is none), `folder`, `text`: a text box under the rest of the last page. Waits a few seconds for an editor that has the note open to let go, and writes nothing if it stays open |
| `addTag` | a note | `tag` (e.g. `school/maths`; the `{words}` of the event work here too: `reading/{kind}`) |
| `starNote` | a note | none: the note is a favourite |
| `addCitation` | `captureReceived` | none: the page the note was made from (address, title, site, the day it was kept) becomes a source of the citation library, cited as `[@key]`; a page that is a source already is not added again |
| `askAboutNote` | a note | none: the note is listed on the dashboard ("Still relevant?"), and nothing changes until the person answers: keep it (counts as opened), archive it (folder `Archive`), remind me in a week, make flashcards of it, or not now |
| `translateToBox` | a note | `language` (a code like `de`): the assistant's translation as a text box (`auto-translation-<code>`) that a later run replaces; the original stays |
| `summarizeToBox` | a note | none: a summary as a text box (`auto-summary`) that a later run replaces |
| `outlineToBox` | a note | none: the outline (topics and points) as a text box (`auto-outline`) that a later run replaces |
| `createNoteFromTemplate` | any event | `template` (the id of a template of the app, or `saved:<id>`), `title`, `folder` |
| `meetingNote` | `calendarEventStarting` | `template` (optional), `title` (default `{title} {day}`), `folder`, `carry` (`yes`: the lines still to do from the note of the last meeting with that name, found as for `todoFound`, are put in the new note): a note for the meeting, remembered for `calendarEventEnded` |
| `setReminder` | any event | `when` (`inAnHour`, `thisEvening`, `tomorrow`, `inAWeek`), `text`: a reminder for the note (a plain one when there is no note) |
| `exportImages` | any `event.hasNote` (uses open editor when present, else `NoteExportService`) | `dir`, `preset` (`web`, `screen`, `print`, `square`, `slide`, `tall`): a PNG of each page |

A rule can have **steps** (`then`, a list of `{ action, params }`): they run after the first action, one after the other, in the background, each with what
the one before said as `{result}`; one that says it could not do its work ends the chain. Steps cannot be `exportPdf`, `exportImages`, `prepareInk`, `indexInk`, `convertHandwriting`, `extensionAction`, `reviewCardsTask`, `backupLibrary`, or `mirrorMarkdown`.

The last runs of every rule are kept (twenty are shown) with the steps that take back what they did (`task`, `tag`, `star`, `move`, `note`, `reminder`,
`cards`, `title`, `box`); *Describe a rule* turns a request into rules that are off (`lib/automations/rule_writer.dart`).

Other fields of a rule: `folderId` (only notes in that folder, or any), `contains` (words separated by commas: only notes whose title or PDF name
contains one of them), `weeks` (for `noteStale`, a whole number of at least 1), `enabled`.

Extensions can only be reached through `extensionAction`; whatever an action should do (add a task, change the note, call a website) it does
through the API above.

## Limits

- A script is at most **256 KB**.
- Every run gets **a new engine**: nothing stays between runs except what is in `storage`.
- A piece of the script that computes for more than **1.5 seconds** without waiting is stopped; a whole run is over after **15 seconds** (waiting
  for the network counts); the engine may use **32 MB**; the stack is limited (very deep recursion fails).
- **Importers** get higher limits: **128 MB** memory, **20 seconds** CPU slice, **5 minutes** overall timeout, **48 MB** single-file read and **20 MB** binary fetch (4 MB for normal extensions).
- At most 32 timers, 64 callbacks, 64 pending promises.
- One call's text is at most 100 000 characters (a title 200, a task 300, a message 2000); a request's answer at most 1 MB; `storage` 64 KB.
- `network.fetch` requires `https://`, does not follow redirects, and pins DNS to public IP addresses (blocking loopback, link-local and private network addresses).

## Errors

A script's problems come back as text with the extension's name, e.g. `Word count: The permission "note.read" was not given to this extension.`
The usual ones:

| message | cause |
|---|---|
| `This extension did not ask for the permission "…"` | the permission is not in the manifest |
| `The permission "…" was not given to this extension.` | the person has not given it (Settings → Extensions) |
| `There is no note here.` / `There is no selection here.` / `Text cannot be inserted here.` | the place does not offer it (e.g. an action has no selection) |
| `This extension may not talk to …` / `Only https addresses can be used.` | the host is not in `hosts`, or the address is not https |
| `This extension has no tool "…"` | the manifest lists a tool the script does not register |
| `The script ran for too long.` / `used too much memory.` / `calls itself too deeply.` | the limits |
| `Extensions cannot run on this device.` | the script engine's native library is not there (Settings → Extensions says so) |

## Examples

**A tool that needs nothing** (replaces the selection):

```json
{ "id": "shout", "name": "Shout", "version": "1.0.0", "tools": [{ "id": "loud", "title": "Make it loud" }] }
```
```js
notation.tool('loud', (ctx) => ctx.text.toUpperCase() + '!');
```

**A tool that adds to the note** (no permission: it returns `insert`, and the app puts it in):

```json
{ "id": "dated-quote", "name": "Dated quote", "version": "1.0.0", "tools": [{ "id": "quote", "title": "Quote with today's date" }] }
```
```js
notation.tool('quote', (ctx) => ({ insert: '\n> ' + ctx.text.trim() + ' (' + new Date().toISOString().slice(0, 10) + ')' }));
```

**A tool that calls a website** (`network`):

```json
{ "id": "define", "name": "Define", "version": "1.0.0", "permissions": ["network"], "hosts": ["api.dictionaryapi.dev"],
  "tools": [{ "id": "define", "title": "Define the word" }] }
```
```js
notation.tool('define', async (ctx) => {
  const word = ctx.text.trim().split(/\s+/)[0];
  const res = await notation.network.fetch('https://api.dictionaryapi.dev/api/v2/entries/en/' + encodeURIComponent(word));
  if (res.status !== 200) return { message: 'No definition for "' + word + '"' };
  const meaning = JSON.parse(res.body)[0].meanings[0].definitions[0].definition;
  return { insert: '\n**' + word + '**: ' + meaning };
});
```

**An action for an automation** (`tasks.add`, event `noteStale`): *"remind me when a note has not been opened for 6 weeks"*

```json
{ "id": "stale-reminder", "name": "Stale reminder", "version": "1.0.0", "permissions": ["tasks.add"],
  "actions": [{ "id": "remind", "title": "Remind me to look at the note" }] }
```
```js
notation.action('remind', async (ctx) => {
  await notation.tasks.add('Look at "' + ctx.note.title + '" again');
  return 'reminder added for ' + ctx.note.title;
});
```
with the rule *event* `noteStale`, `weeks` 6, *action* `extensionAction`, `extension` = `stale-reminder/remind`.

**Keeping a count between runs** (`storage`, no permission):

```js
notation.action('count-opens', async (ctx) => {
  const n = ((await notation.storage.get('opens')) || 0) + 1;
  await notation.storage.set('opens', n);
  return 'opened ' + n + ' times';
});
```

## Installing, switching on, updating

*Settings → Extensions*:

- **Install from a file (.zip)**: a zip with `manifest.json` and the script (at the top, or in one folder).
- **Write one**: type the manifest and the script in a dialog (with an example in it).
- **Create with AI**: describe what you want in your own words; see below.
- Each extension has a **switch** (off when installed) and the **permissions** it asks for, each with its own switch. A new version that asks for more has to be
  given the new permissions again. **Remove** deletes it with the data it kept.

## Create with AI

*Settings → Extensions → Create with AI* (and *Automations → Create with AI*) lets you describe a tool or an automation in plain language, e.g.
*"a tool that turns the selected lines into a markdown checklist"* or *"when a note has not been opened for a month, add a task to look at it"*.

What happens (`lib/extensions/magic_extension.dart`):

1. The AI provider you chose in Settings (on the device, or in the cloud) is given **this API** (the short reference of `magic_prompt.dart`), the rules
   (ask for the fewest permissions, return what the format says) and **your request**. *Nothing else is sent: no notes, no files.* With a cloud
   provider your request and the reference leave the device; with a model on the device nothing does.
2. It answers with a manifest, a script, the automations that should use the extension's actions, and a short explanation, in a fixed format.
3. The answer is **checked**: the manifest is read by the same rules as an installed one; every tool and action has a handler; the permissions the script uses
   (`notation.note.get`, `tasks.add`, ...) are asked for in the manifest (any that were forgotten are added and shown); the script is read by the engine for
   syntax errors (when it is available); the automations name events and actions that exist. A problem is told back to the model, which tries again (up to
   twice).
4. You see **what it made**: the name, what it adds, the **permissions it asks for** (each in words), the automations, and the script. You can ask for a change
   ("make it keep the first line", "only for PDFs") and it is made again from the first answer.
5. **Install** puts it in the list, **off** and with **no permission**; **Install and allow** also switches it on and gives the permissions you saw. The
   automations it made are added **switched off** unless you used *Install and allow*.

You are always the one who reads and decides: a script the AI wrote is only as trustworthy as any other script, which is why it is shown to you, runs in
the sandbox, and has only the permissions you gave.
