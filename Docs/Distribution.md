# PDFern distribution

## Local installation

Run `./Scripts/build-reader.sh` for the standard ad-hoc app and disk image. Local builds contain no Sparkle framework or updater exceptions. The separate redaction evaluation configuration is for synthetic checks only. Never publish an evaluation or rehearsal artifact. After building both local images, run `./Scripts/check-installers.sh` to check the mounted contents, signatures and both architecture slices.

## Offline rehearsal after dependencies are cached

```sh
./Scripts/build-distribution.sh --rehearse
```

The first run downloads pinned dependencies. The script checks Sparkle 2.11.0 against its published SHA-256, builds the universal app with the updater enabled, signs the nested components and app locally, then generates a ZIP and signed appcast in a fresh directory under `.build`. A temporary signing seed stays in process memory and the feed points to the reserved domain `updates.invalid`. The rehearsal does not submit software to Apple, create a permanent key or publish an update.

The [verification script](../Scripts/verify-update.swift) reads the public key from the built app, verifies signatures on the feed and archive, and checks version, destination, archive size and bundle binding. The app requires signed feeds, verification before extraction and a matching bundle identifier. Package updates, release-note JavaScript and key rotation before extraction are disabled. Automatic checks, automatic downloads and system profiling default to off. The PDFern menu controls update checks and downloads separately from AI provider access. Update checks contact the configured host and do not attach document content.

## Distribution prerequisites

1. Obtain a valid **Developer ID Application** identity and set up a Keychain profile for `xcrun notarytool` following [Apple’s notarization guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).
2. Choose a stable HTTPS directory under publisher control for `appcast.xml` and immutable versioned ZIPs. Increment the version and build number before each release. Never reuse a build number.
3. Before the first public build, create and securely back up the publisher’s Sparkle key. Run `bin/generate_keys --account com.kverde.PDFern` from the rehearsal’s extracted `vendor` directory on the signing Mac. Subsequent builds look up the existing key. Loss of that key can require a manual reinstall. Keep keys and credentials outside the repository. See [Sparkle’s setup guide](https://sparkle-project.org/documentation/), [sandbox requirements](https://sparkle-project.org/documentation/sandboxing/) and [signature settings](https://sparkle-project.org/documentation/customization/).
4. Confirm the standard build passes native tests and independent PDF checks. Verify encrypted draft, profile and Keychain continuity when migrating from a locally signed app. Never clear a vault to work around an identity change.

## Explicit Apple submission

Only run this on the release Mac when authorized to submit the app and disk image to Apple. Set `PDFERN_IDENTITY` to the full identity name, `PDFERN_NOTARY_PROFILE` to the Keychain profile name and `PDFERN_UPDATE_BASE` to the HTTPS directory with a trailing slash. The script accepts no credentials on its command line.

```sh
./Scripts/build-distribution.sh --notarize
```

The script waits for acceptance, staples the app, checks Gatekeeper, generates the signed ZIP feed, then signs, notarizes and staples the disk image. A failed stage leaves diagnostic files in the private staging directory. Nothing is published automatically.

Before rollout, verify an installed earlier signed build updates on a test channel, preserves local data and refuses a tampered feed and ZIP. Confirm the update host serves the original bytes. Publish the immutable ZIP and DMG first and the matching signed feed last. This workflow generates a single-version feed, so keep earlier downloads available for rollback and do not use it to replace a multi-channel feed.
