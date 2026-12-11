# SnapWorkbench releases

SnapWorkbench is a menu bar screenshot and screen recording app for **macOS 14 or later**. The universal build runs on Apple Silicon and Intel Macs. This public repository distributes application binaries; the application source lives in a separate private repository.

## Download and install

Download a DMG or ZIP from [Releases](https://github.com/liuerwa/snap-workbench-releases/releases/latest). Open the DMG and drag SnapWorkbench into Applications, or extract the ZIP and move the app there. Start SnapWorkbench from Applications and grant the screen recording and microphone permissions needed for the features you use.

Current releases are **ad hoc signed**. They have no Developer ID signature and are **not notarized by Apple**. macOS may block the first launch because it cannot verify the developer. If you trust this download, first try opening the app, then use **System Settings → Privacy & Security → Open Anyway**, when macOS offers that option. See [Apple's guidance on opening apps](https://support.apple.com/en-us/102445). If that option is unavailable, or macOS reports malware or a damaged app, stop and investigate the download; these releases do not offer shell commands to disable Gatekeeper or strip quarantine.

Each release includes:

- `SnapWorkbench-X.Y.Z-universal.dmg`
- `SnapWorkbench-X.Y.Z-universal.zip`
- `appcast.xml`, the Sparkle update feed
- `release.json`, the public version/build manifest
- `SHA256SUMS`, covering the DMG, ZIP, appcast, and manifest

`SHA256SUMS` excludes itself. Checksums help detect damaged downloads; the Sparkle update signature uses a separate signing key. GitHub also displays automatically generated source archive links: those archives contain public distribution files, not the private application source.

The stable update feed is `https://github.com/liuerwa/snap-workbench-releases/releases/latest/download/appcast.xml`.

## Release architecture

The private source workflow runs automatically **only on pushed `v*` tags**. Ordinary commits and pull requests never publish a release or create a draft. The tag must be exactly `vX.Y.Z` and match `Resources/Release.json`; prerelease tags are rejected. A manual workflow dispatch reads the current version/build on private `main`, requires its existing matching version tag, and builds that tag's commit. The matching tag must also be an ancestor of private main. It cannot build arbitrary untagged or unrelated branch contents.

On `macos-15`, the workflow selects the highest stable installed Xcode 26.x using the same selection as CI, runs app tests, builds a universal app, runs the bundled executable with `--verify-update-setup` to check Sparkle startup/framework/public feed configuration, packages it, prepares the pinned Sparkle tools, runs the five real signing tests, and signs its Sparkle update. It validates the five allowed distribution files before uploading them to an automatically created **private draft release**. That private draft includes a link to the corresponding public release. After relay, the source workflow polls canonical unauthenticated HTTPS download URLs for up to about ten minutes, downloading all five allowlisted files and verifying their exact sizes and SHA-256 digests against the signed source artifacts. This avoids the shared runner IP's anonymous GitHub API rate limit. It then publishes the **private** source release, making it visible in the private repository's Releases sidebar. A verification timeout fails the workflow and leaves the private draft for diagnosis. The source token is used only against the private repository; it never authenticates public verification.

The relay uses an SSH write deploy key scoped to this public repository. It clones public `main` into a temporary directory and creates `release-inbox/vX.Y.Z-RUNID-ATTEMPT`, based on public main. The branch's entire tracked tree contains only public `README.md`, `.github/workflows/publish.yml` copied from public main, and the five explicitly allowed files in `.release/`. The relay never copies the private checkout or its Git history. SSH uses the documented pinned GitHub Ed25519 host key, strict host verification, and only the supplied identity; it does not use `ssh-keyscan`, an account token, or credentials in Git URLs.

The public publisher validates the manifest, stable version, positive integer build, branch name, exact tracked tree, regular files, explicit asset filenames, and every checksum. Before drafting and again before publishing, it requires both the numeric version and build to be strictly greater than every published stable release, including current latest. It reads prior builds only from their fixed `release.json` assets; missing or inconsistent prior manifests stop publication. Prereleases and drafts are excluded from this comparison. It creates a public draft targeting **the current public main commit**, uploads only the five allowed assets, verifies the upload set, then publishes it with `make-latest`. Only after successful publication does it delete that exact inbox branch. Release tags point to public main, never to an inbox commit, and inbox branches are never merged into main.

Deleting the branch keeps binary commits out of main's history. It does **not** promise immediate deletion of unreachable Git objects or copies retained by GitHub. This transport intentionally puts only public release artifacts into those commits. Each file must be nonempty and **smaller than 100 MiB**, to stay below GitHub's normal Git blob limit; larger assets need a different transport.

Both workflows serialize their release jobs with concurrency groups. GitHub may replace a pending run in a concurrency group if another run arrives; let a version finish before requesting the next one. Publishing marks the successful release latest only after the version/build checks pass; attempts to publish an older version or reuse an older build are rejected.

## Maintainer setup (main performs this separately)

1. Create the public repository `liuerwa/snap-workbench-releases` with a clean `main` containing this README as `README.md` and the publisher template as `.github/workflows/publish.yml`. Enable Actions and permit the publisher's `contents: write` permission. The workflow must exist on **both main and each inbox branch**. Do not initialize this repository from the private application's history.
2. Create a dedicated SSH Ed25519 keypair for this repository. Add its public key under the public repository's **Settings → Deploy keys**, enabling **Allow write access**. Store its private key as `RELEASE_DEPLOY_KEY` in the private source repository's Actions secrets. Do not reuse a personal SSH key. Ensure repository rules allow the deploy key to create `release-inbox/**` branches and the public publisher's token to create release tags and delete inbox branches.
3. Store the Sparkle private signing key as private-source Actions secret `SPARKLE_PRIVATE_KEY`. Configure the matching public key in the application. The workflow writes each private key through an environment variable to its own temporary `chmod 600` file, never prints it, and removes it when that step exits. Only the signing step receives the Sparkle secret; only the relay step receives the deploy-key secret.
4. Finish the source integration contracts below. The source workflow uses only its own short-lived `github.token` for the private draft. The public workflow uses only its own short-lived `github.token` for public release APIs and branch deletion. No PAT, cross-repository account token, or public-repository Actions secret is required. Deploy-key pushes can trigger the public workflow; pushes made using a workflow's `GITHUB_TOKEN` generally cannot trigger another workflow.
5. Main handles the first publish manually after reviewing the packaged files and configuration. Do not push a production version tag until setup and signing are ready: pushing the tag starts the automatic pipeline. Once the first version exists, future releases use new stable version tags after updating the source version/build metadata. Keep tags immutable.

## Bootstrap an empty public repository

Main runs these commands from the private source checkout after review; the implementation task does not execute them. They create only the public README/workflow commit. Secrets and the scoped write deploy key must already be configured as described above.

```sh
source_directory="$PWD"
bootstrap_directory="$(mktemp -d "${TMPDIR:-/tmp}/snap-public-bootstrap.XXXXXX")"
git clone git@github.com:liuerwa/snap-workbench-releases.git "$bootstrap_directory/public"
git -C "$bootstrap_directory/public" checkout -B main
mkdir -p "$bootstrap_directory/public/.github/workflows"
cp "$source_directory/scripts/distribution/README.md" "$bootstrap_directory/public/README.md"
cp "$source_directory/scripts/distribution/publish.yml" "$bootstrap_directory/public/.github/workflows/publish.yml"
git -C "$bootstrap_directory/public" add -- README.md .github/workflows/publish.yml
git -C "$bootstrap_directory/public" commit -m "Set up binary release publisher"
git -C "$bootstrap_directory/public" push -u origin main
```

Set public `main` as the default branch if necessary. After main manually builds, packages, signs, and reviews the first `dist`, it can manually invoke the relay below using the scoped deploy-key file. That starts the public publisher and keeps the first release under the same validation rules. Include `release.json` in that first release so later version/build comparisons have an authoritative baseline. No source version tag is pushed by these bootstrap commands.

## Source integration contracts

The four pipeline/template files do not implement the app packaging or update signing. The private source must also provide these helpers and metadata:

- `Resources/Release.json`, for example `{"version":"0.2.0","build":2,"repository":"liuerwa/snap-workbench-releases"}`. Keep the app's actual version/build consistent with this metadata. Increment both the version and build for future stable releases; the public publisher enforces strict monotonicity against all published stable versions/builds.
- `scripts/build-app.sh --release --universal`, producing `build/SnapWorkbench.app` with both architectures and macOS 14 support.
- `scripts/package-release.sh --app "$PWD/build/SnapWorkbench.app" --output "$PWD/dist"`, producing the versioned universal DMG and ZIP. `dist` must end with exactly the five public files; no debug files, private metadata, or subdirectories.
- `scripts/prepare-sparkle-tools.sh`, taking no arguments and installing pinned official Sparkle tools at `.build-cache/SparkleTools/bin/sign_update`.
- `python3 scripts/test-release.py --sign-tool "$PWD/.build-cache/SparkleTools/bin/sign_update"`, exercising five real Sparkle signing tests immediately after tool preparation.
- `python3 scripts/sign-release.py --directory dist --sign-tool "$PWD/.build-cache/SparkleTools/bin/sign_update" --key-file PATH --repository liuerwa/snap-workbench-releases`, writing `appcast.xml`, `release.json`, and `SHA256SUMS`. The appcast must point to this public repository's release asset URLs and use the matching version/build and Sparkle signature.

The signed manifest has exactly these fields (asset order may vary):

```json
{
  "version": "0.2.0",
  "build": 2,
  "tag": "v0.2.0",
  "repository": "liuerwa/snap-workbench-releases",
  "assets": [
    "SnapWorkbench-0.2.0-universal.dmg",
    "SnapWorkbench-0.2.0-universal.zip",
    "appcast.xml",
    "SHA256SUMS"
  ]
}
```

`release.json` is uploaded implicitly and must not occur in `manifest.assets`. `SHA256SUMS` contains exactly four standard SHA-256 lines (`64 hex digits`, two spaces or a space plus `*`, then the bare filename): the DMG, ZIP, `appcast.xml`, and `release.json`. It has no entry for itself. Generate the manifest before hashing it. The source workflow also requires the signed manifest's version/build to match the verified source metadata.

## Validation and recovery

From the private source checkout, validation is offline and reads no SSH key:

```sh
bash scripts/relay-release.sh --directory dist \
  --repository liuerwa/snap-workbench-releases --validate-only
```

After setup, an authorized relay invocation is:

```sh
bash scripts/relay-release.sh --directory dist \
  --repository liuerwa/snap-workbench-releases --identity /path/to/deploy-key
```

The identity must be a regular, nonsymlink file with private permissions (normally `chmod 600`). The relay validates before using it and revalidates the staged bytes before pushing. Run IDs and attempts give reruns separate inbox branches.

The private workflow succeeds only after public publication is verified and the private source release is published. If public queueing or publication takes longer than about ten minutes, public publication may finish later; the private workflow fails and retains its draft. Check the public repository's Actions run and release before recovering. If public publication already succeeded, use the exact archived signed artifacts when finishing the private draft; rebuilding and re-signing the same version may change bytes and is deliberately rejected by the public publisher. If validation, upload, or publishing fails, the inbox branch remains available for diagnosis. Re-running the failed public job reuses a draft, verifies existing asset bytes, and uploads only missing allowed files. The publisher never uses `--clobber` or deletes release assets. Changed, incomplete, or unexpected existing assets stop publication and need maintainer review; it never replaces published assets. Review an inconsistent draft before manually removing or recreating it. An existing published version is never overwritten: a cleanup rerun checks its exact asset set and downloaded bytes before deleting the inbox branch. An existing public version tag must resolve to current public main; if main has moved, review and clean up a completed release manually rather than moving its tag.

If a successful retry uses a newer inbox branch, an older failed inbox branch can remain; main may delete it after verifying the corresponding release. A branch deletion failure likewise leaves the branch for retry. Protect private source tags and review source workflows, since only trusted release code should receive these signing and relay secrets.

## References

- [GitHub SSH host keys and fingerprints](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/githubs-ssh-key-fingerprints)
- [Triggering workflows from other workflows](https://docs.github.com/en/actions/how-tos/writing-workflows/choosing-when-your-workflow-runs/triggering-a-workflow)
- [GitHub CLI release creation](https://cli.github.com/manual/gh_release_create)
- [GitHub limits for large files](https://docs.github.com/en/repositories/working-with-files/managing-large-files/about-large-files-on-github)
