# hekate-server

Use GHC 9.10.3 and Cabal 3.16.1.0. In this directory create a
`cabal.project` with `packages: .` and the path to the unpacked
`hekate-shared` directory on the same line. Add
`index-state: 2026-12-08T00:00:00Z` and `optimization: False` on separate
lines. Run `cabal update` before the first build. Depend on
`hekate-server == 0.1.0.0` and `hekate-shared == 0.1.0.0`.

[Red](examples/Red.hs) uses `Hekate.Shared` and `Hekate.Shape` for its
declaration. It calls `Hekate.Server.publish` and serves requests on stdio.
Exercise both protocol dates with Python 3.11+ on Linux.

```bash
set -euo pipefail
cabal build lib:hekate-server
cabal exec -- ghc -Wall -Werror -threaded -package hekate-server -package hekate-shared examples/Red.hs -o red
python3 examples/red.py ./red
```

[Seller](examples/Seller.hs) uses [SellerPolicy](examples/SellerPolicy.hs)
to check purchase terms and manage a sixty-second lease. Use `publish`
for synchronous handlers. July handlers can ask for more input with
`publishInteractive` or check private agreements with `publishChecked`.
See the [driver](examples/red.py) and [license](LICENSE).
