# Does the assistant do what it is asked, end to end?

`e2e_test.dart` puts the real assistant, with a real model, into the real editor. Around it is a made-up library: four notes, a folder,
tags, tasks, a reminder, a calendar, a study plan and cards. Each case asks for one thing and then looks at the data itself (is the task
there, on the right day; is the page gone, and only that one), not at what the answer says. The cases with the web search for real: with
the service's own search where it has one, else in Wikipedia.

`tool/chat_focus` asks many more questions about the text of one note; this asks for everything else the assistant can do.

```
FOCUS_TEST=tool/agent_e2e/e2e_test.dart tool/chat_focus/run.sh                       # asks for the service and the key
FOCUS_TEST=tool/agent_e2e/e2e_test.dart SERVICE=1 ONLY=task-add,quiz tool/chat_focus/run.sh
```

It costs requests at your service (two to ten for a case, more for a job). Nothing of your own notes is read or sent. Permission cards are
allowed and searches approved by the test, as a person would who asked for them. `FOCUS_DRY=1` runs it without a model: every case is
expected to fail then, but none to break.
