# Pacekiln direct release

The direct build uses no App Store purchases, developer membership, app backend, or license server. Evaluation builds omit a verification key. Paid direct builds embed a public key and accept signed offline licenses. The private key is solely for issuing codes.

## Build and package

Keep the issuer key outside the source tree and back it up securely. Generate it once with `umask 077; swift Scripts/license.swift keygen /absolute/private-key-path`. The command writes a raw private-key file and prints the base64 public key. Decode the public key to a 32-byte file and set `PACEKILN_LICENSE_PUBLIC_KEY` to its path when running `Scripts/build-app.sh`. Keep using the same key pair for future releases to honor existing licenses.

Run `Scripts/check.sh`, `Scripts/stress.sh`, and `Scripts/test-tiers.sh`. From a graphical login, `Scripts/test-views.sh` captures Free and Pro screens using a temporary test license. With the same public key set in the environment, run `Scripts/package-direct.sh`. It unpacks and verifies the ZIP, both binary architectures, the release key, the file manifest, and the checksum. Publish the ZIP and its SHA-256 checksum through a hosting service you control. This build is ad-hoc signed. A downloaded build can require the customer to explicitly approve it in macOS Privacy & Security. Test that workflow on a clean Mac before promoting the download.

## Sell access without Apple billing

After payment through a channel you choose, issue a lifetime code with `swift Scripts/license.swift issue /absolute/private-key-path`. An optional final argument gives the number of days the code remains valid. Customers paste the code into Pacekiln Pro and can re-enter it when reinstalling.

The direct build has no checkout, automatic renewal, or server revocation. A third-party payment service may charge its own fees. Keep an issuer-side record of orders and your chosen support policy. A signed code can be reused by anyone who has it and does not identify the buyer.
