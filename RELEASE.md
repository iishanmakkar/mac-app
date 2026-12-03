# Pacekiln Mac App Store release

Pacekiln is an offline Mac utility. Apple handles the optional Pro subscription and provides signed transactions. Diagnostic processing and records stay on the device.

## App Store Connect configuration

- Register the production bundle identifier and create the macOS app record.
- Complete the paid-app agreement and banking and tax setup.
- Create a subscription group for Pacekiln Pro and a monthly auto-renewable product with identifier `pacekiln.pro.monthly`. Configure storefronts, localized copy, pricing, and review materials. The app displays the localized price returned by StoreKit.
- Set a support URL and privacy policy URL, and complete App Privacy and review information using the final signed build.
- Create the Apple Distribution certificate, Mac Installer Distribution certificate, and Mac App Store provisioning profile for the registered identifier.

## Packaging and validation

Set `PACEKILN_APP_IDENTITY`, `PACEKILN_INSTALLER_IDENTITY`, `PACEKILN_PROFILE`, `PACEKILN_BUNDLE_ID`, and `PACEKILN_BUILD_NUMBER` and run `Scripts/package-app-store.sh`. It builds the universal app, runs the local regression and stress suites, and produces a signed installer package for App Store submission.

Before submitting, install the signed sandboxed build on clean Apple silicon and Intel machines. Test battery and process metrics, folder selection and exports, mounted-volume and USB events, and login item behavior. An existing development installation stores its diagnostic history outside the App Store sandbox. The installer does not migrate that development history.

Use an App Store sandbox account to exercise purchase, cancellation, declined and pending transactions, renewal, expiration, refund or revocation, restoration, and app relaunch with an existing subscription. Check that Pro export appears only after verified access and that free diagnostics remain usable. Review the signed build with VoiceOver, light and dark appearances, and a connection failure during product loading. Submit the subscription and first build together for review after these checks pass.
