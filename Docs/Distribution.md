# PDFern distribution

## Local installation

Run `./Scripts/build-reader.sh` for the standard ad-hoc ZIP and DMG, then `./Scripts/check-installers.sh --standard`. For redaction checks, also build with `./Scripts/build-reader.sh --evaluate-redaction` and run `./Scripts/check-installers.sh` to verify both variants. The verifier compares the extracted ZIP and mounted DMG to each Xcode product, checks signatures, PDF registration and both architecture slices, then detaches the image. Local builds omit Sparkle and updater exceptions. Never publish an evaluation or rehearsal build.

## Artifact retention and Finder

- Keep historical releases compressed. The first local build writes versioned files in `release/`. If a matching ZIP, DMG or checksum file already exists, the script preserves it and writes rebuilds to `release/local/`. This second location holds the latest rebuild per version and variant. Use the paths printed by the build. Installer checks prefer that local pair.
- Keep incremental products in `.build/Xcode`, `.build/XcodeTests` and `.build/Xcode-evaluation`. Debug, tests and redaction evaluation use a generated plist without document handlers. File > Open and in-app drop still use the same code. Standard Release and distribution apps remain PDF viewers, so the current Release product can appear in Finder. Rebuild existing development products to refresh their metadata.
- Packaging, ZIP inspection, DMG mounts, updater rehearsals and distribution builds use private temporary directories. Normal exits, failures and HUP, INT or TERM trigger cleanup. A power loss or SIGKILL can bypass traps. If detaching fails, the script reports the mount path for manual ejection.
- Use these scripts for one-off release and QA checks. For new scripts, source [temporary-run.sh](../Scripts/temporary-run.sh) from the repository root and keep extractions and throwaway Derived Data under `$run`. Never copy a whole app just to inspect its plist. The probe, working-copy and redaction checks keep final synthetic documents and renderings in `.build/` for inspection. Compiled probes and other intermediates are temporary.

### Preview and remove obsolete bundles

Quit old test builds and finish any packaging runs first. From the project root, preview with Python 3.9 or newer. Omitting the flag also previews.

```sh
./Scripts/cleanup-build-apps.py --dry-run
```

Review the paths, including any old rollback copies. After approval, run `./Scripts/cleanup-build-apps.py --remove`, then preview again. Each removal runs macOS `lsregister -u` for that exact path first. If macOS reports that the path is already unregistered (−10814), cleanup proceeds. Other unregister errors leave the bundle in place. The command recognizes historical installer, distribution, update-test, verification, QA and temporary checkout layouts under this project's `.build/`. It checks bundle identity and payload, skips linked and mounted directories and removes only eligible app directories. It leaves parent folders, source, archives, signing files, other apps, active Xcode products, /Applications and shared caches alone.

Finder can retain cached entries or show copies outside this checkout, including older copies under `~/Library/Caches/Sparkle_generate_appcast/`. New appcast runs redirect that cache to temporary storage. No step resets Launch Services, restarts Finder or requires sudo.

## Offline rehearsal after dependencies are cached

```sh
./Scripts/build-distribution.sh --rehearse
```

The first run downloads pinned dependencies. The script checks Sparkle 2.11.0 against its published SHA-256, builds the universal app with the updater enabled, signs the nested components and app locally, then generates a ZIP and signed appcast in temporary storage for verification. A temporary signing seed stays in process memory and the feed points to the reserved domain `updates.invalid`. The rehearsal does not submit software to Apple, create a permanent key or publish an update. It discards the feed and ZIP after verification.

The [verification script](../Scripts/verify-update.swift) reads the public key from the built app, verifies signatures on the feed and archive, and checks version, destination, archive size and bundle binding. The app requires signed feeds, verification before extraction and a matching bundle identifier. Package updates, release-note JavaScript and key rotation before extraction are disabled. Automatic checks, automatic downloads and system profiling default to off. The PDFern menu controls update checks and downloads separately from AI provider access. Update checks contact the configured host and do not attach document content.

## Distribution prerequisites

1. Obtain a valid **Developer ID Application** identity and set up a Keychain profile for `xcrun notarytool` following [Apple’s notarization guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).
2. Choose a stable HTTPS directory under publisher control for `appcast.xml` and immutable versioned ZIPs. Increment the version and build number before each release. Never reuse a build number.
3. Before the first public build, create and securely back up the publisher’s Sparkle key. On the signing Mac, verify the cached `.build/toolchain/sparkle-2.11.0/Sparkle.tar.xz` against the SHA-256 in [build-distribution.sh](../Scripts/build-distribution.sh), extract only `./bin/generate_keys` into a temporary directory and run `bin/generate_keys --account com.kverde.PDFern` there. Subsequent builds look up the existing key. Loss of that key can require a manual reinstall. Keep keys and credentials outside the repository. See [Sparkle’s setup guide](https://sparkle-project.org/documentation/), [sandbox requirements](https://sparkle-project.org/documentation/sandboxing/) and [signature settings](https://sparkle-project.org/documentation/customization/).
4. Confirm the standard build passes native tests and independent PDF checks. Verify encrypted draft, profile and Keychain continuity when migrating from a locally signed app. Never clear a vault to work around an identity change.

## Explicit Apple submission

Only run this on the release Mac when authorized to submit the app and disk image to Apple. Set `PDFERN_IDENTITY` to the full identity name, `PDFERN_NOTARY_PROFILE` to the Keychain profile name and `PDFERN_UPDATE_BASE` to the HTTPS directory with a trailing slash. The script accepts no credentials on its command line.

```sh
./Scripts/build-distribution.sh --notarize
```

The script waits for acceptance, staples the app, checks Gatekeeper, generates the signed ZIP feed, then signs, notarizes and staples the disk image. On success the ZIP, DMG and appcast go into a new directory under `release/notarized/`. Save terminal diagnostics for failed submissions because temporary files are removed. Nothing is published automatically.

Before rollout, verify an installed earlier signed build updates on a test channel, preserves local data and refuses a tampered feed and ZIP. Confirm the update host serves the original bytes. Publish the immutable ZIP and DMG first and the matching signed feed last. This workflow generates a single-version feed, so keep earlier downloads available for rollback and do not use it to replace a multi-channel feed.
