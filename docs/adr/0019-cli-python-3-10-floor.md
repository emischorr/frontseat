# ADR-0019: The CLI's Python floor is 3.10, the oldest version CI can test

Date: 2026-12-02
Status: accepted. Supersedes in part ADR-0018 (the Python 3.9 floor and its
macOS rationale); everything else in ADR-0018 stands.

## Context

ADR-0018 set the floor for `cli/frontseat-cli` at Python 3.9 because that is
the `python3` the macOS command-line developer tools ship, and had CI pin 3.9
so the floor was a tested claim rather than a hope.

CI moved to `ubuntu-26.04` together with the Erlang/Elixir update. Python 3.9
reached end-of-life in October 2025, and `actions/setup-python` publishes no
3.9 build for that runner image; the oldest it offers there is 3.10. The 3.9
job can no longer run on the runner the rest of CI uses.

## Decision

- **The floor is Python 3.10.** CI's `cli` job tests 3.10 and 3.12 on
  `ubuntu-26.04`.
- **The floor is whatever CI tests.** A documented minimum that no job
  verifies is not a floor; when the oldest tested version has to move, the
  documented one moves with it.
- **Nothing enforces the floor at runtime.** The script carries no version
  check; on an older interpreter it runs until it meets syntax or a library
  call that interpreter lacks.

## Rejected alternatives

- **Keep the `cli` job on `ubuntu-24.04` to go on testing 3.9.** It holds one
  job on an older runner image for the sole purpose of testing an interpreter
  that no longer gets security fixes, and only postpones the same decision to
  the day that image is retired.
- **Document 3.9 but test only 3.10 and newer.** The first unnoticed `match`
  statement would break the promise silently — exactly what ADR-0018's pinned
  job existed to prevent.

## Consequences

- **The stock macOS `python3` (3.9) is no longer a supported interpreter.**
  This gives up the zero-prerequisite install on macOS that motivated the
  original floor: a macOS user now needs a newer Python (Homebrew, python.org)
  on the `PATH`. Copying the file is still the whole installation of the CLI
  itself.
- The script as it stands today still happens to run on 3.9, but nothing
  catches a regression there any more.
- The code may use 3.10 features (`match`, runtime `X | Y` types), lifting the
  constraint ADR-0018 recorded.
- The same squeeze returns when 3.10 drops out of the runner images; this ADR's
  second point already answers it, so that move needs no new record.
