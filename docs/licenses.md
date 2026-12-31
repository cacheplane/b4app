# Licenses and distribution

Agent Workspace’s original code and documentation use the [MIT license](../LICENSE). Keep the copyright and permission notice with copies or substantial portions of the software. Dependencies and third-party artwork retain their respective terms.

## What ships

- **Apple apps.** [XcodeGen](../project.yml) copies the root license into both app targets. The UI resource bundle carries the SIL Open Font License 1.1 notices for [Hanken Grotesk](../Sources/WorkspaceUI/Resources/Fonts/OFL-HankenGrotesk.txt) and [JetBrains Mono](../Sources/WorkspaceUI/Resources/Fonts/OFL-JetBrainsMono.txt).
- **Packaged Mac app.** Before signing, [the packaging helper](../Scripts/package_notices.py) checks the MIT file and adds notices in `Contents/Resources/Notices`. It takes top-level licenses and notices from the [SwiftPM pins](../Package.resolved), including the nested llhttp license in SwiftNIO, and the [PostgreSQL notice](../Packaging/PostgreSQL.txt) from [PostgreSQL 17.11](https://github.com/postgres/postgres/blob/REL_17_11/COPYRIGHT). The resolved set includes packages that may only be used by tests.
- **Hub.** Docker builds from the `Hub/` directory. Its [license copy](../Hub/LICENSE) must match the root file. The image carries it at `/usr/share/doc/b4hub/copyright`. The [Rust dependencies](../Hub/Cargo.lock) have separate terms.
- **Provider marks.** The [bundled artwork](../Sources/WorkspaceUI/Resources/Brand) identifies products and providers. Check the applicable provider terms before reusing the OpenAI or Anthropic marks. The MIT license covers the project’s own work.

## Release review

The notice collection is an inventory aid. In particular, the PostgreSQL notice covers PostgreSQL itself. Its [binary distribution](../Scripts/fetch-postgres.sh) includes additional libraries. Check their versions, attribution, redistribution and any corresponding source requirements separately. The 0.1.6 Mac archive includes ICU, OpenSSL, Kerberos, libedit, libiconv, libintl, libuuid, libxml2, LZ4, zlib and Zstandard.

When updating the dependency pins, check upstream notices, including vendored components. Review the [preview service’s Node](../Preview/package-lock.json) and [Rust](../Preview/hub/Cargo.lock) dependencies separately when distributing it.

Before a [Mac release](release.md), inspect the actual ZIP. Confirm the root notice matches, both font notices are present, and review the list against the components in that build.

```sh
unzip -p "$zip" 'Agent Workspace.app/Contents/Resources/LICENSE' | cmp - LICENSE
unzip -Z1 "$zip" | grep -E '/(Notices/|Fonts/OFL-|SharedSupport/postgres/lib/)'
```

Here `zip` is the path to the production archive. Beta and local builds use different app names.
