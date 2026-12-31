# Releasing the Mac app

The Mac app ships only as a notarized Developer ID zip on GitHub Releases (`cacheplane/b4app`) and through the Homebrew cask in `cacheplane/homebrew-tap` (D-062). The owner runs the release from the Mac that holds the Developer ID identity and the notary profile (D-039); there is no release workflow in CI.

## What a release publishes

| Flavour | Tag | Release | Assets |
| --- | --- | --- | --- |
| `prod` | `mac-v<version>` | latest | `Agent-Workspace-<version>.zip`, and the same file as `Agent-Workspace.zip` |
| `beta` | `mac-v<version>-beta` | prerelease | `Agent-Workspace-Beta-<version>.zip` |

`https://github.com/cacheplane/b4app/releases/latest/download/Agent-Workspace.zip` serves the current production build as long as a Mac release holds GitHub’s **Latest** label. The README and b4.run both use this URL. Keep the stable asset name and mark hub releases with `--latest=false`. A beta is a prerelease, so it never becomes "latest". The `local` flavour is never released.

## Releasing

Once, outside the script: the identity and the notary profile from `Scripts/package.sh`'s header (`security find-identity -v -p codesigning`, `xcrun notarytool store-credentials b4app …`), the Developer ID provisioning profiles under `~/.b4app/signing/`, and `gh auth login` as someone who can create releases on `cacheplane/b4app`. For a prod release the tap must exist and you must be able to push to it (WRITE, MAINTAIN, or ADMIN on `cacheplane/homebrew-tap`; see "Creating the tap" below); the script checks this before it builds.

1. Bump the version in `project.yml` (`MARKETING_VERSION`) and `Sources/Coordinator/Version.swift`, merge it, and make sure the commit is pushed. The script refuses a version that is not `X.Y.Z`, that differs from either file, or that disagrees between them.
2. Preview: `./Scripts/release-mac.sh <version> --dry-run` (and with `B4APP_FLAVOR=beta`). Read the commands it prints.
3. Check the [distribution notices](licenses.md#release-review) in a local production package before publishing. Release the beta first if you want a soak: `B4APP_FLAVOR=beta B4APP_SIGN_IDENTITY="Developer ID Application: … (TEAMID)" ./Scripts/release-mac.sh <version>`.
4. Release prod: `B4APP_SIGN_IDENTITY="Developer ID Application: … (TEAMID)" ./Scripts/release-mac.sh <version>`.
5. Merge the pull request the prod run opens on `cacheplane/homebrew-tap`. Until it merges, `brew install --cask cacheplane/tap/agent-workspace` still installs the previous version.
6. Check the install: `brew reinstall --cask cacheplane/tap/agent-workspace`, open the app, and run `agent-workspace doctor --json` from the linked binary.
7. Check the uninstall: `brew uninstall --cask agent-workspace`, then confirm the app is gone, `launchctl print gui/$(id -u)/com.cacheplane.b4app.coordinator` reports no such service, `pgrep -f b4app-coordinator` finds nothing, and `~/Library/LaunchAgents/com.cacheplane.b4app.coordinator.plist` is deleted. `brew uninstall --zap` should also remove `~/Library/Application Support/b4app`. Do this on a Mac where the coordinator is running, since the point is that it stops.

A real run refuses unless the tree is clean, `HEAD` is on a remote branch (it runs `git fetch origin` first; the tag is created on that commit), `B4APP_SIGN_IDENTITY` is set, `B4APP_SKIP_NOTARIZE` is not, `gh` is signed in, and the release does not already exist. For prod it also requires that `cacheplane/homebrew-tap` exists and you have write access to it (`gh repo view`), and that the branch `agent-workspace-<version>` is not already on the tap (`git ls-remote --exit-code --heads`); it clones the tap and cuts that branch at this point. All of that happens before the several-minute build, so nothing goes public unless the cask pull request can follow. Then, in order:

1. `Scripts/package.sh` builds, signs with the identity, notarizes, staples, and zips.
2. It hashes the zip with `shasum -a 256`.
3. `gh release create` publishes the tag and the assets on `cacheplane/b4app`. Production notes start with a version-specific download, setup guide, Mac requirements and SHA-256 digest, followed by GitHub’s generated changelog.
4. Prod only: in the tap clone from the preflight, it sets `version` and `sha256` in `Casks/agent-workspace.rb` (starting from `Packaging/homebrew/agent-workspace.rb` when the tap has no cask), pushes the branch `agent-workspace-<version>`, and opens a pull request.

If a step fails after the release exists, finish by hand: the zip and its hash are under `dist/`. Delete a bad release with `gh release delete mac-v<version> --cleanup-tag --repo cacheplane/b4app`; the script will not recreate a tag that exists.

## What the dry run checks

`--dry-run` runs every check that needs no network and prints each command it would run, with the SHA-256 of the zip. It never builds, never runs `gh`, never runs `git push`, and does not require a clean tree or a pushed commit (it says when a real run would refuse). It does check:

- the flavour is `prod` or `beta` (`local` is refused);
- the version is `X.Y.Z` and equals `MARKETING_VERSION` and `Version.swift`;
- the cask template exists, and that `version` and `sha256` each appear once to be rewritten (it renders the template into a scratch directory and prints the two lines).

The dry run runs no `gh` and no network command (not even a read-only one, so it works without `gh` signed in); it only prints the preflight checks a real run makes on the remote, the existing release, and the tap, so those are verified only by a real run.

If `dist/` already holds the zip for that flavour and version, the dry run hashes it; that file is from an earlier build and a real run rebuilds it, so the hash will differ. Otherwise it prints a placeholder of 64 zeros and says so.

## Creating the tap (once, owner only)

The script clones `cacheplane/homebrew-tap` but does not create it. Creating a public repository is outward-facing, so the owner does it:

1. Create the public repository `cacheplane/homebrew-tap` (the `homebrew-` prefix is what lets `brew tap cacheplane/tap` find it), with a `main` branch and a README.
2. Add `Casks/agent-workspace.rb` from `Packaging/homebrew/agent-workspace.rb` in the first commit, with its `version` and `sha256` set to the first prod release's, or leave it out and let the first prod run add it in its pull request.
3. Follow the [Homebrew installation steps](../README.md#install-on-mac) in an isolated environment. Run `brew audit --cask --online cacheplane/tap/agent-workspace` and `brew style cacheplane/tap`.

The cask requires Apple silicon and macOS 26 (Tahoe) or later. The app executable is universal, but the bundled CLI, coordinator and PostgreSQL require arm64. The app writes and bootstraps the coordinator's LaunchAgent plist in `~/Library/LaunchAgents` (D-042), so the cask's `uninstall` stanza unloads the agent (`launchctl`), quits the app, and deletes the plist; without it a plain `brew uninstall` would leave the coordinator running and launchd retrying a deleted binary at every login. `zap` also removes `~/Library/Application Support/b4app` and the plist.

The draft in this repository is the source of truth for the cask's shape. After the tap exists, change both: edit the tap's copy (the script rewrites only `version` and `sha256` there) and this template.
