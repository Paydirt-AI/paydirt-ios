# Changelog

## 2.3.4

- Every form's answers now carry the person's current App Store subscription, not only cancellation answers: product, price, billing period, free trial or paying, which day of the trial, and whether renewal is on. A feature request shows the same plan details a cancellation does. Someone with no active subscription is reported as such.
- Read on the device from StoreKit 2, so it also covers purchases made through RevenueCat or Superwall. It shows no prompt and needs no code change in the app.
- When the app has RevenueCat configured and gave Paydirt no user ID, the RevenueCat app user ID is attached, so answers can be matched to the customer.
- A cancellation the app reports without a price, billing period or user ID gets them filled in for the same product. Nothing the app sent is replaced.
- `Paydirt.shared.setSubscriptionDetailsEnabled(false)` turns all of this off.
- No new permission and no new privacy-manifest entry: purchase history and user ID were already declared. If your app's App Store privacy answers do not yet list Purchases, add it or turn this off.

## 2.3.3

- The form uses one text size for everyone. Only the question follows the phone's text-size setting, and only up to a limit (three lines at most for a typical question), so the card stays small enough to tap away from. Before, every text in the form grew with that setting, with no limit.
- VoiceOver's dismiss gesture (two-finger scrub) now closes the form when focus is on the text box. In 2.3.2 it worked from every other element.
- VoiceOver no longer reads the hint's arrow as "Right".

## 2.3.2

- Remove the Finish button from the form. The person ends the form by closing it: tapping outside the card, or Dismiss after an error, now completes the feedback with every answer submitted so far, and `onCompletion` reports `true`. Closing before any answer is submitted still abandons, and text typed but not submitted is still dropped.
- VoiceOver's dismiss gesture (two-finger scrub) closes the form, as a tap outside does.
- Hide the "Tell us..." placeholder while a voice answer is being recorded.
- The arrow in the "Tap here" hint nudges toward the mic and back; it stays still when Reduce Motion is on.
- Make the form card about 10% shorter (answer area 158 points, was 200), so there is more room to tap away with the keyboard open. The error message is tightened to fit.

## 2.3.1

- Keep the form working when the Keychain is unavailable, such as in an unsigned Simulator build, or when a queue restored from a backup cannot be decrypted. Feedback is held in memory and still sent, instead of the form showing "Could not save feedback on this device". It is never written to disk unencrypted. No visual changes.

## 2.3.0 — Candidate

- Ask Paydirt before presenting a cancellation form (`POST /api/cancellations/decide`). The server skips promotional grants, cancellations detected more than 14 days ago, cancellations already asked of the same user on any device, and apps without an enabled form, and it records every decision.
- Remember `already_asked`, `promotional` and `stale` skips on the device so the same cancellation is not sent again.
- Report when a decided form actually appears (`POST /api/cancellations/decisions/{id}/presented`), fire-and-forget; a failed report never blocks or dismisses the form. Responses carry `subscription.paydirt_decision_id` to join them to their decision.
- Fall back to the 2.2 form lookup when the server does not support decisions (404). Network errors present nothing, as before.
- Close the form on its own when the interview is done: the closing line shows like a question, then the form finishes after about 1.8 seconds through the same path as Finish. No recording or new answers after the closing line. Dismissing or tapping outside during the closing line completes the response instead of abandoning it. No visual changes.

- Require explicit Finish before completed feedback; outside/error dismissal abandons and relaunch never promotes drafts.
- Preserve recordings for retry and retry accepted voice answers without retranscribing or duplicating them.
- Report local persistence failures and protect newer snapshots from stale retries/acknowledgments.
- Verify any requested form set, resume delivery checks, and retain the three-form convenience API.
- Commit cancellation presentation history only once an enabled form appears; prevent repeated RevenueCat startup from forwarding its delegate to itself.


All notable public SDK changes are documented here. Versions follow semantic
versioning.

## [2.1.0] - 2026-08-12

### Added

- Added a Debug-only three-form setup check for Suggest a Feature, Trial
  Cancellation, and Subscription Cancellation.
- Added delivery-status verification so developers can confirm each test
  reached Paydirt and, when selected, the expected Slack channel.

## [2.0.4] - 2026-08-01

### Fixed

- Removed the contrasting editor-sized panel from the between-question loading
  state so only the progress indicator appears on the form surface.
- Prevented follow-up questions from restoring a text cursor or keyboard focus
  before the user taps the editor.
- Made the network error state use the same seamless form surface.

## [2.0.3] - 2026-08-01

### Fixed

- Removed the unintended framed border around the feedback editor and restored
  the minimal `Tell us...` prompt.
- Kept the form unfocused until the user taps the editor and hid the voice hint
  once the editor receives focus.
- Improved automatic dark-mode contrast with a distinct semantic card surface
  and subtle separator edge.

## [2.0.2] - 2026-07-31

### Changed

- Restored the familiar `Paydirt.enableRevenueCatIntegration(...)` setup call
  for RevenueCat apps while keeping the core SDK dependency-free.
- Removed Paydirt's extra voice-consent dialog. Apple microphone permission is
  requested only when the user taps the microphone button.
- Kept the host app's existing RevenueCat version and made trial and paid form
  identifiers optional.

## [2.0.1] - 2026-07-30

### Changed

- Made trial and paid cancellation form identifiers independently optional in
  the RevenueCat and Superwall host-source bridges.
- Clarified that agents connect Paydirt to the subscription code and provider
  APIs already working in the host app.
- Corrected the full Superwall CustomerInfo bridge requirement to 4.11 or newer.

## [2.0.0] - 2026-07-29

### Added

- Provider-independent subscription cancellation events.
- Native StoreKit 2 cancellation monitoring with trial-versus-paid routing.
- Host-app adapter templates for RevenueCat and Superwall.
- Encrypted per-turn conversation snapshots and stable response identifiers.
- Structured submission callbacks containing raw questions and answers.
- Automatic light/dark appearance and a public custom theme API.
- A bundled Apple privacy manifest.

### Changed

- Removed the RevenueCat dependency from the Paydirt core package. RevenueCat
  and Superwall apps keep their existing purchase package and copy the matching
  adapter into the host target.
- Completed conversations produce one final Slack delivery containing every raw
  question and answer. An AI summary, when available, is additional content.
- Voice recordings are capped at two minutes and removed after transcription.
- Diagnostic logs no longer contain raw transcript text.

### Migration from 1.x

Apps using the former direct RevenueCat integration should copy
[`PaydirtRevenueCatAdapter.swift`](IntegrationTemplates/PaydirtRevenueCatAdapter.swift)
into the host target and call `PaydirtRevenueCatAdapter.shared.start(...)` after
configuring both SDKs. Native StoreKit and Superwall examples are in the
[README](README.md#subscription-cancellation-routing).

## [1.4.0] - 2026-07-29

- Added durable response identifiers, continuous conversation snapshots,
  structured raw-result callbacks, theming, privacy declarations, and hardened
  local audio and retry handling.

## [1.3.2] - 2026-07-28

- Stabilized the agent-installed cancellation feedback pilot.

[2.1.0]: https://github.com/Paydirt-AI/paydirt-ios/releases/tag/2.1.0
[2.0.4]: https://github.com/Paydirt-AI/paydirt-ios/releases/tag/2.0.4
[2.0.3]: https://github.com/Paydirt-AI/paydirt-ios/releases/tag/2.0.3
[2.0.2]: https://github.com/Paydirt-AI/paydirt-ios/releases/tag/2.0.2
[2.0.1]: https://github.com/Paydirt-AI/paydirt-ios/releases/tag/2.0.1
[2.0.0]: https://github.com/Paydirt-AI/paydirt-ios/releases/tag/2.0.0
[1.4.0]: https://github.com/Paydirt-AI/paydirt-ios/releases/tag/1.4.0
[1.3.2]: https://github.com/Paydirt-AI/paydirt-ios/releases/tag/1.3.2
