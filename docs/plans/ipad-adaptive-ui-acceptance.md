# iPad adaptive UI: baseline and release acceptance

Status: Slice 1, pending execution and review. No production UI changes.

## Scope and constraints

Preserve iPhone navigation and scanner behavior, existing tab hierarchy, catalog and price sources, collection writes, and shared engines. Use actual available window width/height rather than device idiom for layout. The existing rotation tracker remains the authority for camera geometry.

## Automated baseline

The iPad adaptive UI baseline workflow checks out the exact PR head, creates a disposable iPad simulator from an installed device type/runtime pair (prefers a 13-inch model on the newest available runtime), builds Debug, runs the existing CameraRotationTests, BrowsePresentationTests and DetailDeletionRenderTests, and captures existing debug routes. It does not install on or erase a pre-existing simulator. It retains the commit, Xcode version, simulator identity, logs, xcresult, screenshots and per-route metadata. The existing iPhone release gate remains unchanged.

Review each screenshot: PortfolioToday, CollectionTiles, Browse, CardDetail, WholeCardScanner, Pro, ListingPhotos, and CollectionTilesLongContent with accessibility text. The screenshot script waits a fixed interval for routes without readiness markers; screenshots are evidence for human review, not assertions that a screen has settled. The scanner fixture does not exercise a physical camera. No screenshot is a golden image yet.

The initial workflow covers one installed iPad model in its default orientation, not the complete matrix. Missing iPad provisioning is an explicit failure, not a silent iPhone fallback. Before layout changes are accepted, inspect the baseline artifacts and record the exact device and any baseline failures. Do not mark this slice complete until a successful iPad run and visual review.

## Manual acceptance matrix (record device/OS, build SHA, result and evidence)

| Configuration | What to verify |
| --- | --- |
| iPhone portrait | No changes to existing compact layout, tab navigation, scanner controls or write behavior |
| iPad mini portrait and landscape | Small tablet, short landscape, no clipped controls or unreadable cards |
| 11-inch iPad portrait and landscape | All primary tabs, Collection, Browse, set and card details, Pro tools |
| 13-inch iPad portrait and landscape | Useful use of width; no over-stretched text/controls; readable charts |
| Narrow and medium window; resize while interacting | Search, selected card/finish, filters, scroll and navigation state survive; inspector/sheet dismissal works |
| Accessibility text, VoiceOver, Reduce Motion/Transparency | Reachable controls, understandable reading order, no clipped essential content |
| Keyboard and pointer | Search focus, navigation, Escape/dismissal, target hit testing |
| Physical iPad (all orientations) | Raw and slab recognition, guide/ROI alignment, focus, capture, finish choice, duplicate confirmation, interruptions/resume and session totals |
| Camera multitasking | Verify supported behavior and clear fallback for unsupported camera access; no stale confirmation or duplicate writes |

For each primary feature, check empty/loading/error/populated states, long names, raw/graded/sealed items as applicable, dark/light appearance where supported, and offline behavior. Review scan review, share, correction, settings, filter sheets and popovers at compact and expanded sizes. Test quantity changes and undo on disposable fixture data, not a real collection.

## Subsequent slices (separate draft PRs)

1. Baseline and regression evidence (this PR).
2. Adaptive layout: shared width policy, Browse/set grids, portfolio and detail layout; preserve narrow behavior and single data subscriptions.
3. Expanded collection/Browse navigation: preserve selection, scroll, filters and detail paths on resize; compact navigation remains a push.
4. Landscape scanner chrome: preserve recognition region and all capture/recognition/write behavior; physical iPad acceptance required before merge.
5. Pro tools, keyboard/pointer and modal polish; no changes to centering, export or valuation algorithms.

Do not treat successful build/unit tests as proof of visual quality, multitasking or hardware-camera correctness. Record baseline failures separately from new regressions. No production UI slice should proceed until the baseline is satisfactory.
