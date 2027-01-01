# From GitHub to the first Mac thread

Public repository audit, 31 December 2026

## Where a new visitor got stuck

In [the previous README](https://github.com/cacheplane/b4app/blob/8c32e60e/README.md), the first download followed an explanation of the visual system, a full-window screenshot and an internal milestone report. Of roughly 6,600 words, almost 290 preceded the installer. The next section sent readers straight to Xcode and PostgreSQL. A developer looking for the CLI minimum would find an outdated Codex version. A user looking for sign-in had to pass the signing and TestFlight instructions.

The public repository had a generic description, no homepage or topics, and GitHub's generated social card. It had no root license or contribution guide. The production ZIP worked. Both ZIP names and the Homebrew cask had the same digest. The most important change was to make this working path obvious.

## Comparison

I read the default-branch READMEs as a Mac visitor looking for a supported agent, a shipped build, a first task, an explanation of account and data requirements, and a way to get help. These observations describe the pages on the audit date. They provide design ideas, not evidence of conversion rates.

| Project | What the reader encounters | Decision for Agent Workspace |
| --- | --- | --- |
| [T3 Code](https://github.com/pingdotgg/t3code#readme) | A download and platform links immediately after the title, followed by installation by device, agent sign-in and links to targeted guides. The contributor workflow has a separate home. | Keep the Mac download first. End setup with a real request. Separate the app account from the agent login. |
| [Orca](https://github.com/stablyai/orca#readme) | A download before its feature tour, then direct builds by architecture, Homebrew, privacy, support and licensing. Features link to specific workflows. | Repeat the ZIP link beside its instructions for readers who scroll. Label the one supported Mac architecture. Keep the demo next to the install links. |
| [Paradev, formerly Superset](https://github.com/ParadevAI/Paradev#readme) | OS links and an explicit sequence from choosing a build to working in a repository and reviewing the result. | Give readers a prompt with a checkable result. Avoid implying that every conversation gets an isolated Git worktree. |
| [Goddard](https://github.com/goddard-ai/goddard#readme) | Identifies native desktop support, distinguishes published builds from repository code and explains whose account supplies inference. | Describe the signed app separately from the source checkout. Explain which CLIs must already be installed. |
| [Happy](https://github.com/slopus/happy#readme) | Video first, clear mobile and subscription story, then a map of related repositories and CLI instructions. | Show how an approval reaches the phone, state the Mac must be online and distinguish the app from the B4 framework. Avoid importing another product’s encryption claims. |
| [CodexMonitor](https://github.com/Dimillian/CodexMonitor#readme) | Detailed capability and development reference. Getting started leads into npm and a development build. | Preserve the engineering detail in a [reference guide](../reference.md) where contributors can find it directly. |
| [Zed](https://github.com/zed-industries/zed#readme) | Direct install and package managers precede development links. License checks include third-party dependencies. | Keep release downloads and source builds separate. Include distribution notices and [record the remaining checks](../licenses.md#release-review). |
| [B4.run](https://github.com/cacheplane/b4run#readme) | Family branding, links to guides, a runnable first action, demo and a direct MIT link. | Share the name, artwork and license. Use the installer as the first action because this repository ships a Mac app. |

The common thread across T3, Orca and Paradev is a concrete way to obtain the product before explaining its internals. The most useful example here is **answering one agent without leaving another thread**. The [Mac capture](../screenshots/mac-approval.png) shows the command, directory and two choices in the same view as a separate reply. It is the unmodified [B4.run demo capture](https://github.com/cacheplane/b4run/blob/fe215b7670ea721d35181fab9a14d0d4019f0fc4/apps/web/public/media/app/shots.json), with scripted replies in a real app window.

The README uses the [narrated B4 demo](https://b4.run/app#build-title) in GitHub’s inline player. It shows a support bot asking for permission to issue a refund. When replacing the film, upload the narrated MP4 as a GitHub attachment, keep its URL alone on its own line and check the captioned alternative.

## Publication checks

1. **Search and sharing.** The About panel now points to [b4.run/app](https://b4.run/app) and identifies the Mac, supported agents and iPhone approvals. The [suggested social preview](../screenshots/github-social.png) uses the app icon, bundled font and same demo window. GitHub requires a [separate upload in Settings](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/customizing-your-repository/customizing-your-repositorys-social-media-preview). Committing the PNG alone leaves the generated card in place.
2. **Install.** After Mac or hub releases, test the [stable ZIP](https://github.com/cacheplane/b4app/releases/latest/download/Agent-Workspace.zip) signed out. GitHub’s [latest-asset URL](https://docs.github.com/en/repositories/releasing-projects-on-github/linking-to-releases) follows the repository-wide latest release. A hub release that takes that label can break the README, website and cask update discovery together. Keep the [release checklist](../release.md) current.
3. **Trust.** After merge, confirm GitHub detects MIT and shows the contribution guide and issue choices. On the next package, inspect the license files in the actual ZIP. Private vulnerability reporting was disabled at audit time. Establish a monitored private channel before linking a security policy. [GitHub’s private reporting flow](https://docs.github.com/en/code-security/how-tos/report-and-fix-vulnerabilities/report-privately) depends on that setting.
4. **First use.** With a fresh account and a supported CLI, check each step from first launch to an answer with file references. Repeat with a missing CLI to verify the recovery instructions. Record setup failures separately from download problems.

## Measuring whether it helps

[GitHub traffic](https://docs.github.com/en/repositories/viewing-activity-and-data-for-your-repository/viewing-traffic-to-a-repository) provides a rolling 14-day view. Save dated snapshots of unique visitors, referring sites and per-asset download counts before and after publication. Keep the stable ZIP and versioned ZIP separate. Sum **changes** across every production tag that was current during the window. Record releases, automated checks and launch posts alongside each window.

The website and README share the stable link. Homebrew uses the versioned asset, which people can also download directly. Caches, retries and automated fetches further limit attribution. Downloads per 100 visitors can describe activity across channels but cannot measure successful installs or identify the README’s effect.

For a direct check, observe five first-time Mac users with consent. Give them just the repository URL. Count who installs and gets a first answer unaided, time each step and note the first point of confusion. Ask what they think syncs. Test one revision at a time, starting with the install label or the sign-in step where people hesitate. No in-app tracking is needed.
