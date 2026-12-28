# Present decisions

Use three libraries at 0.1.0.0. Both `hekate-client` and `hekate-server`
depend on `hekate-shared`. Keep the roles independent. Triage is a separate
executable with the client and shared libraries only. Keep engine state
private and all caller consent on the client side. The
[migration table](../docs/user/api.md#migrating-imports) describes the
approved breaking change without a compatibility package.

Use Stack LTS 24.67 and GHC 9.10.3, bundled Hpack, Hspec discovery and
public QuickCheck properties in the repository-only test package. Use
Cabal for installation tests and the independent wire peer. Preserve both
dates, cleanup and refusal classification. Keep TLC authoritative until
[issue 8](https://github.com/black-belt-badger/hekate/issues/8) is complete.
The [demo](https://github.com/black-belt-badger/hekate/issues/13) follows
that work. Keep plans outside the checkout.

Follow the [documentation map](../docs/README.md) and
[verification map](../docs/developer/verification.md). The root and packaged
client quick starts must run verbatim. Keep four consumer archives.
