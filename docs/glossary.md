# Wording glossary

One form for each of these, everywhere the app talks to a person. Texts are English first (the other languages key on the English text),
so changing a text means changing its key in `lib/l10n/german.dart`, `french.dart`, `spanish.dart` and `italian.dart` too.
`test/wording_test.dart` fails when a text breaks the spelling, ellipsis or capital-letter rules below.

| Topic | Use | Not |
|---|---|---|
| Spelling | British, as in "licence", "Favourites", "maths": colour, summarise, recognise, organise, customise, centre | color, summarize, recognize, ... (the names of blend modes such as "Color dodge" are the standard term and stay) |
| Ellipsis | three dots `...` after a menu item or button that asks for more first ("Move to...", "Publish...") and after a wait ("Checking...") | the single character `…` |
| Capitals | sentence case: only the first word and names ("New note", "Note title...") | "New Note", "Stroke Size" |
| A note | "note" | "document" (the *written document* is a part of a note, the text you type under the pages) |
| Export a note as PDF | "Export as PDF" on buttons and in menus; "Export as one PDF..." for many notes in one file | "Export PDF", "Export the note as a PDF" (a list of automation actions may spell the action out as a sentence) |
| Marking a note | "favourite" ("Add to favourites") | "star" (the icon is a star; the word is not) |
| AI | "provider" for what answers (an app model or an OpenAI-compatible service the person set up); "model" for the files that are downloaded | "service", "back end" |
| Deleting | a note goes to the trash: "Move to trash" on a phone, "Delete" in a wide menu; anything that cannot be brought back asks first with its verb ("Remove {name}", "Stop sharing") | a bare "OK" |
| Buttons | the verb of what they do: Create, Rename, Save, Apply, Delete, Download. "OK" only on a message that just says something | "OK" on a form |
| Errors | a short sentence from `userMessage(error)` (`lib/util/user_message.dart`), never `$e`; the raw text goes to the debug log | "Bad state: ...", "SocketException: ..." |
| A feature that needs a model | the "needs a model" snackbar or card (`lib/widgets/needs_model.dart`): what is missing, and a Download (size) button | "see Settings" |
| A pointer to the settings | `SettingsLink` (`lib/widgets/settings_link.dart`), which opens the tab | "Settings → Sync profile" typed into a hint with no way to go there |

## The one rule for deleting

* What can be brought back is removed at once, with no question, and a snackbar says so with an **Undo** button
  (`deleteWithUndo` in `lib/widgets/delete_rule.dart`): notes (trash), automations, to-dos, reminders, the assistant's conversation,
  saved searches, a cleared page (the editor's own undo).
* What cannot be brought back asks first, in a dialog whose confirming button is the verb (`confirmDelete`): folders, tags, graphs,
  plans, decks, "Stop sharing", "Remove {person}", removing an extension.
