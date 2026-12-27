# hekate-shared

Use GHC 9.10.3 and Cabal 3.16.1.0. Run `cabal update` and `cabal build`
here. For a local consumer list this directory and your application in
`packages` in a Cabal project and depend on `hekate-shared == 0.1.0.0`.
Use the same release with either or both role libraries.

[Hekate.Shape](src/Hekate/Shape.hs) describes named product records with
explicit field names. [Hekate.Shared](src/Hekate/Shared.hs) supplies
`Revision`, `Binding`, `Definition`, `VendorKey`, `deadlineAfter`,
`Frame`, `Response` and `Exchange`. Use `display`, `structured` and
`vendorKey` to construct validated values. For example, with
`OverloadedStrings`, `display "red" "Read red" noArguments` produces
a checked definition for a text result. Pass the same definition to a
publisher and to a client request. Supply the decision policy in your application.

[Protocol](src/Hekate/Shared/Protocol.hs) supplies engine adapters with
read-only patterns, typed accessors, mirror and envelope checks and bounded
framing. No operation grants consent or creates an unchecked definition.
See the [license](LICENSE).
