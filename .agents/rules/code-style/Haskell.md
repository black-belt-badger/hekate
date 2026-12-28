# Haskell

Keep roles independent. Use Hekate.Shared and Hekate.Shape for contracts,
Hekate.Client for the caller and Hekate.Server for the publisher. Inventory
each Hekate.Shared.Protocol helper and preserve validation and nominal roles. Treat
Triage as an external consumer. Add dependencies to the appropriate
`package.yaml` and commit generated metadata and snapshot lock changes.
Keep `-Wall -Werror` in development. Use explicit signatures and total error
handling at public boundaries. Test both protocol dates. Preserve the
difference between local permission, possible issue, peer evidence, domain
settlement and final cleanup. Bound IO, join owned workers, and retain the
first exception and any already observed answer. Give each fix a failing
witness and a green control through the public boundary where practical.
