# Decisions

## Past

[The imported experiment](PROVENANCE.md) established two dated tool profiles
and a baseline of bounded models, deliberate faults and installed consumers.
[Review history](REVIEW.md) and [historical acceptance](ACCEPTANCE.md) record
the original reasoning and are retained for audit.

## Present

[Issue 1](https://github.com/black-belt-badger/hekate/issues/1) changes the
public package and namespace deliberately. Start at `hekate-0.1.0.0`.
Keep Triage separate. Use Stack LTS 24.67 and GHC 9.10.3, bundled Hpack,
discovered Hspec tests and public QuickCheck properties. Keep Cabal for
independent installation tests and for the imported white-box peer. The
[verification map](VERIFICATION.md) records the correspondence. Preserve
observable behavior including cleanup and refusal classification.

## Future

Review general HTTP SSE support, interim July server identity, additional
schema shapes and any release policy separately. No current decision
authorizes automatic writes, replay after loss, or publication to Hackage.
