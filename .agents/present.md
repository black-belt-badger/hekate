# Present decisions

[Issue 1](https://github.com/black-belt-badger/hekate/issues/1) changes the
public package and namespace deliberately. Start at `hekate-0.1.0.0`.
Keep Triage separate. Use Stack LTS 24.67 and GHC 9.10.3, bundled Hpack,
discovered Hspec tests and public QuickCheck properties. Keep Cabal for
independent installation tests and for the imported white-box peer. The
[verification map](../VERIFICATION.md) records the correspondence. Preserve
observable behavior including cleanup and refusal classification.

[Issue 6](https://github.com/black-belt-badger/hekate/issues/6) establishes
the [documentation map](../docs/README.md). Keep the README quick start
executable. The package check extracts its caller and install blocks verbatim.
