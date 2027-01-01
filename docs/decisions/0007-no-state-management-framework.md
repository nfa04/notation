# 0007: No state-management framework

**Status:** accepted; what it says about a service locator is superseded by [0014](0014-app-services-is-a-service-locator.md).

## Context
Services have to reach the screens, and tests have to replace them with fakes.

## Decision
No service locator and no Riverpod or provider. Services are built in `lib/bootstrap/`, grouped in `AppServices`, and handed down by `AppScope`, an `InheritedWidget`. State that changes is held in `ChangeNotifier`s and value notifiers.

Reason not recorded.

## Alternatives
Riverpod, provider and a service locator are named as not used. Why: reason not recorded.

## Consequences
- What a part of the app depends on is what is passed to it or read from `AppScope`; tests construct `AppServices` with fakes.
- A missing optional service hides its feature.
- Wiring is written by hand, and `AppServices` grows with every service.

Sources: [volume 01](../architecture/01-bootstrap-core-di.md), `lib/app/app_services.dart`.
