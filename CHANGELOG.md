# Changelog

## [1.0.4] - 2026-12-28

- It takes our Ruby SDK 1.2 from RubyGems (`email-validation-sdk`), which was 1.1 before.

## [1.0.3] - 2026-12-23

- An `EV_REGION` with broken bytes in it counts as another word: nothing is checked, and the log line names `EV_REGION`.

## [1.0.2] - 2026-12-22

- Security fixes. Please update to 1.0.2.

## [1.0.1] - 2026-12-15

- Needs Ruby 3.3 or later (`required_ruby_version >= 3.3`); Ruby 3.2 is no longer supported.

## [1.0.0] - 2026-12-06

- `rule(:email).validate(:deliverable_email)`, a validation rule (a dry-validation macro) for Hanami 2.2 and 3 action
  contracts and any dry-validation contract: checks the address with the API, refuses only a definite `invalid` by
  default, fails open, one request per address. `each(:deliverable_email)` checks every address of a list.
- `EmailValidation::Hanami.check` for an address you already have, returning an `Outcome` (never the address).
