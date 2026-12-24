## 2026-12-23: iPhone production Agent Protocol relay

On main at `3d483f3e` the new identity checks reported three expected failures. The production phone, Mac app and Mac coordinator all refused the matching production pair.

- With D-349 implemented, 69 focused Swift tests passed across eight suites. The phone matrix covers all combinations of resolved flavour, declared flavour and paired Hub, plus a missing pairing, missing flavour and widget identifier. The Mac matrix covers both bundle identities, cross-Hub refusal and resetting a previously configured context.
- The production coordinator fixture exercised relayed start, lost replies, observation and interrupt targeting. The beta fixture retained permission batching. Other cases cover ownership, stale credentials, protocol minimum, notification routing and recovery. These tests use simulated peers.
- Five iPhone 17 Pro Simulator journeys passed on iOS 26.5, including cold and warm notification opens, leading alerts, background tasks and transcript navigation. The accessibility regression opens the approval after a tab change at the largest accessibility size. It checks the short inactive-connection message, composer access and separation of the approval controls from both explanatory captions.

Signed installation, live provider execution, APNs acceptance, visible delivery and opening the correct thread are separate device checks. A Simulator notification cannot establish delivery to the paired iPhone.
