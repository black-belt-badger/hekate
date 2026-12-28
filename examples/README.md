# Run the examples

Start with the [caller](../README.md#try-a-read-only-tool) and the
[red publisher](../packages/hekate-server/examples/Red.hs). The [Python
driver](../packages/hekate-server/examples/red.py) checks repeated calls
and recovery over a real pipe on both dates.

For a reviewed order, [Buyer](../packages/hekate-client/examples/Buyer.hs)
uses the [checkout policy](../packages/hekate-client/examples/Checkout.hs).
[Seller](../packages/hekate-server/examples/Seller.hs) independently declares
its [terms and lease](../packages/hekate-server/examples/SellerPolicy.hs).
Run `./tools/verify-release package` from the root to build the buyer and
seller separately and run all eleven conversations.

[Triage](triage/README.md#try-it) is an independent command-line client
with a Python SQLite service. See the [recovery guide](../docs/user/recovery.md)
before handling uncertain assignments.
