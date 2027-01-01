# 0014: `AppServices` is a service locator, and stays one

**Status:** accepted. Supersedes the first sentence of the decision in [0007](0007-no-state-management-framework.md); the rest of 0007 stands.

## Context
0007 and the architecture pages said the app has no service locator. `AppScope.of(context)` returns one object with every service of the app, from which a screen takes what it needs: that is a service locator.

## Decision
It stays, and is called what it is. No framework for it: services are built by hand in `lib/bootstrap/` and handed down by `AppScope`.

- A service is nullable where a test may leave it out, or the platform lacks it (today only the agent connection, on phones and the web). A feature that is switched off is said by its switch (`FeatureSettings`, `AiSwitch`), not by a missing service.
- What a service depends on is handed to its constructor. An assignment after construction is left only for a real cycle, for what the window answers (`AppServices._connect`), and for process-wide hooks; `test/wiring_ratchet_test.dart` names each one.

## Alternatives
A wrapper type around every service that says why it is not there: every reader and every test would change for one case that happens in a built app. A dependency-injection framework: the order of construction is what the compiler checks already when dependencies are constructor parameters.

## Consequences
- A screen can reach any service, so what it depends on is not in its signature.
- `AppServices` grows with every service.

Sources: [volume 01](../architecture/01-bootstrap-core-di.md), `lib/app/app_services.dart`.
