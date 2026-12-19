## 2026-12-19 (B4 conversations in Mac beta)

- **D-330 Enable Agent Protocol execution for Mac beta accounts on the test hub (amends D-325).** Keep the existing local Mac path. The app and coordinator each require matching process flavour, bundled flavour and Mac app or helper identifier. Beta also requires the account's canonical hub URL to match the beta hub.
  - The composer checks the current account when offering B4 profiles. The coordinator checks the account scope independently. Existing enrollment, verified minimum 2, credential binding, projection and replay checks still apply. Changing accounts invalidates access to the previous account's profiles.
  - Keep production execution, generic peers and phone relay actions disabled. A production bundle with a flavour override cannot opt in. Hub minimum changes require a separate operator action.
