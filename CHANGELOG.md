# Changelog

All notable changes to EffectKit are documented in this file.

## [1.0.1] - 2026-12-12

- The `LICENSE` file is the plain MIT text. It carried a trailing paragraph that did not describe this package.

## [1.0.0] - 2026-12-12

First release.

- `delayedDismissEffect`: a cancellable effect that sleeps on a clock, then sends an action.
- `loadingEffect`: a cancellable async fetch mapped into success and failure actions.
- `pollingEffect`: fixed-interval polling with bounded exponential backoff after failures.
