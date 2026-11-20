# WebKit fullscreen controls on SwiftMedia-UI

**Status:** builds and runs on macOS 28 against a real SwiftMedia (§Building), and is exercised by a standalone harness (§Test harness) as well as in MiniBrowser. Not built for the iOS family, where `HAVE(SWIFT_MEDIA_FRAMEWORK)` is off. The WebKit side is real: the preference, the WebCore routing that replaces video-in-element-fullscreen, the shared `VideoPresentationInterfaceCocoa` base, the re-based Mac interfaces, and the SwiftMedia playback and video presentation interfaces, all on macOS only for now. The SwiftMedia side is written against SwiftMedia at `19c9e541` (2026-11-20): the `PlaybackModel` SPI (`docs/design/PlaybackModel.md` v2, SwiftMedia-0039), the `@PlaybackEngine` and `@ModelProperty` macros (`docs/design/PlaybackEngineMacros.md`, SwiftMedia-0054), and `MediaView(model:)` (rdar://190541183), all behind the `SwiftMedia` / `playbackModel` feature flag.

**What works with SwiftMedia today, and what doesn't.** WebKit can build its engine with the macros and pass a `PlaybackModel` to `MediaView`, but **`MediaView` draws nothing for a client's model**: `MediaViewContents` renders its controls, and observes the experience binding, only for a session that has a legacy `PlayerViewModel`, which a client model never gets (gap 17, rdar://193888064). With that worked around locally (§What running it showed) the controls render and drive the element over the existing IPC, and fullscreen starts and holds, whether WebKit or the user asks for it. **The video doesn't show**, because for a client's model `MediaSession` always creates a `MediaTargetRenderer`, whose `PlayerLayer` can't show video decoded in the GPU process (gap 11, rdar://193887951; gap 1 would also fix it). Picture in Picture isn't offered (gap 16).

## What it shows

How WebKit would present an `HTMLMediaElement` fullscreen and in Picture in Picture with SwiftMedia-UI's `MediaView`, with **one pair of interfaces on iOS, visionOS and macOS**. It uses the playback-session and video-presentation plumbing that already exists, and needs no new IPC:
- **Playback:** `PlaybackSessionModelContext` already mirrors the element in the UI process. `PlaybackSessionInterfaceSwiftMedia` is a `PlaybackSessionInterfaceCocoa`, built like `PlaybackSessionInterfaceLMK`. The SwiftMedia protocol WebKit implements is `PlaybackEngine`; `PlaybackModel` is a concrete SwiftMedia class that WebKit creates around its engine.
- **Video and presentation:** the video already reaches the UI process as a hosted layer. `VideoPresentationInterfaceSwiftMedia` wraps that layer in a `WebAVPlayerLayer` and gives it to `MediaView` as the video, then lets `MediaView` own the transitions and windows. It derives from a new shared base, `VideoPresentationInterfaceCocoa`, rather than from either platform's existing interface.

Running the same classes on macOS and iOS needs both platforms to share one interface type. That is the refactor in §Unifying macOS and iOS, and it is a goal in its own right: it moves the two ports' video presentation onto the same shape.

```
 Web / GPU process                    UI process (iOS family and macOS)
 ─────────────────                    ─────────────────────────────────
 HTMLMediaElement                     PlaybackSessionModelContext ─▶ PlaybackSessionInterfaceSwiftMedia : PlaybackSessionInterfaceCocoa ──┐
   PlaybackSessionManager  ◀─ IPC ─▶    (WebCore::PlaybackSessionModel)   state ▼  ▲ actions                                              │
   VideoPresentationManager ◀─ IPC ─▶ VideoPresentationModelContext ─▶ VideoPresentationInterfaceSwiftMedia : VideoPresentationInterfaceCocoa ┤
 GPU-process video layer ═ hosted ═▶    layer host view                   layer ▼  ▲ transitions                                           │
                                          └ WebAVPlayerLayer (video + WebKit captions)                                                     │
                                                                                                                                          ▼
                                      WebPlaybackSession  (Swift, in WebKit.framework; C++ and Swift call each other directly)
                                        ├─ WebPlaybackSessionEngine : PlaybackEngine
                                        ├─ PlaybackModel(engine:)
                                        ├─ WebMediaPresentation (experience binding, WebKitVideoRenderer over the WebAVPlayerLayer)
                                        └─ NSHostingController(WebMediaView → MediaView(model:viewingExperience:))
```

**Playback.** A user action goes `MediaView` → `PlaybackModel` command → the model's optimistic update (PlaybackModel req 3) → the engine's handler → a C++ call on `PlaybackSessionInterfaceSwiftMedia` (`play()` and so on) → `PlaybackSessionModel` → IPC. The element's response comes back as a `PlaybackSessionModelClient` callback → a Swift call on `WebPlaybackSession` → the engine's report, which wins over the optimistic value (req 4).

**Video.** At setup, the interface builds a `WebAVPlayerLayer` around the layer host view's layer, exactly as `VideoPresentationManagerProxy::createLayerWithID` already does on both platforms, and hands it to `WebPlaybackSession.videoLayerChanged(_:)`. The session wraps it in a `WebKitVideoRenderer` for `MediaView`. That layer already hosts the GPU process's video and WebKit's captions layer and lays them out itself, so `MediaView` only needs it as a layer with a geometry. That is exactly what `PlaybackModelRenderer` is:

| `PlaybackModelRenderer` | `WebKitVideoRenderer`, from WebKit |
|---|---|
| `layer` | The `WebAVPlayerLayer` |
| `contentSize` | `videoDimensionsChanged` |
| `videoRectSize` | Aspect-fit of `contentSize` in the layer's bounds (what `WebAVPlayerLayer.calculateTargetVideoFrame` computes for the default gravity) |
| `showSubtitleStylePreview` / `hide…` | `VideoPresentationModel::requestShow/HideCaptionDisplaySettingsPreview`. The web process draws the preview, as it does for AVKit. |

No `MediaTarget` is involved on this path. Until gap 11 is closed, though, `MediaView` uses its own `MediaTargetRenderer` instead and calls the engine's `attach(_:)`, which WebKit can't act on (gap 1).

The one platform difference left in the interface is **who moves the video's layer into the hosting context**. On iOS the UI process asks (`requestVideoContentLayer`, answered by `setHasVideoContentLayer(true)`, and returned at cleanup). On macOS the web process does it on its own when it hears `didSetupFullscreen`, then sends `EnterFullscreen`. Either way the interface sees setup, then `enterFullscreen()`, so it has one `#if` in setup and one in cleanup. Moving macOS onto the request is step 6 below.

**Presentation.** `MediaView`'s viewing experiences map onto `AVExperienceController`'s, and `MediaView` presents its own windows, so the interface creates none.

| `VideoPresentationInterfaceCocoa` | `MediaView` |
|---|---|
| `enterFullscreen` in standard mode | `viewingExperience = .fullscreen` |
| `enterFullscreen` in Picture in Picture mode | `viewingExperience = .pip` |
| `exitFullscreen` | `viewingExperience = .embedded` with no slot registered, which `MediaView` treats as headless (gap 12) |
| `exitFullscreenWithoutAnimationToMode` | The experience for the mode, animated (gap 15) |
| `setAllowsPictureInPicture…` (setup) | `.mediaAllowedViewingExperiences` with or without `.pip` |
| Caption insets | `.onMediaCaptionInsetsChange` (SwiftMedia-0044) → `WebAVPlayerLayer.legibleContentInsets`, so cues stay clear of the controls |

It reports to `VideoPresentationModel` one way on both platforms, so each notification is sent once:
- **When WebKit asked for the transition,** the request's completion reports it: `didEnterFullscreen` / `failedToEnterFullscreen`, `will/didEnterPictureInPicture` / `failedToEnterPictureInPicture`, `willExit…` / `didExit…`.
- **When the user started it in `MediaView`,** the interface asks the web process for the matching mode with `requestFullscreenMode`, as `VideoPresentationInterfaceMac::requestHideAndExitPiP` does. That comes back as `enterFullscreen` or `exitFullscreen`, which finds `MediaView` already there and reports through the first path.

Because the interface doesn't derive from `VideoPresentationInterfaceIOS`, it doesn't inherit the AVPlayerViewController and `AVPictureInPictureController` state machine. On iOS it previously had to map `MediaView`'s transitions onto that machine's callbacks.

## macOS behavior

Adopting SwiftMedia-UI on macOS means **giving up video-in-element-fullscreen**. With the preference on, the native media controls' fullscreen button (`webkitEnterFullscreen()`) opens `MediaView`'s fullscreen instead of putting the `<video>` element into element fullscreen with the page's HTML controls (§Building, WebCore routing). Picture in Picture moves from WebKit's `PIPViewController` to `MediaView`'s, which on macOS is also `PIPViewController` showing a hosted layer.

The macOS UI-process flow already carries standard mode: `VideoPresentationManagerProxy` passes it through setup, enter, exit, return-to-inline and cleanup, and the web process's `supportsVideoFullscreen(Standard)` is already true. Only the existing `VideoPresentationInterfaceMac` is Picture-in-Picture-only.

Still to decide:
- **Script-initiated fullscreen.** `video.requestFullscreen()` (the Fullscreen API) still takes element fullscreen; only `webkitEnterFullscreen()` and the native controls go to `MediaView`. That matches the AVExperienceController path on iOS. Routing the Fullscreen API on a `<video>` to `MediaView` too would be a web-visible change to the standard API's behavior.
- **Escape, the fullscreen warning, and keyboard focus** belong to `WKFullScreenWindowController` in element fullscreen. In `MediaView`'s fullscreen window they are `MediaView`'s, and haven't been checked against what WebKit guarantees for element fullscreen.
- **The Touch Bar** is fed by `PlaybackSessionInterfaceMac`. With the SwiftMedia interface selected it has nothing to show until step 3 below.

## Unifying macOS and iOS

Today each platform has its own interface types: `PlatformPlaybackSessionInterface` is `PlaybackSessionInterfaceCocoa` on iOS but the `final` `PlaybackSessionInterfaceMac` on macOS, and `PlatformVideoPresentationInterface` is `VideoPresentationInterfaceIOS` or `VideoPresentationInterfaceMac`. The steps below give both platforms the same two types. Steps 1–3 are what the SwiftMedia interfaces need; 4–6 finish the convergence.

1. **One platform type for each interface.** Done on macOS: `PlatformPlaybackSessionInterface` = `PlaybackSessionInterfaceCocoa` and `PlatformVideoPresentationInterface` = `VideoPresentationInterfaceCocoa`. The iOS family keeps `VideoPresentationInterfaceIOS` as its platform type, because the managers and fullscreen controllers there still call members only that class has (`inPictureInPicture()`, `fullscreenViewController()`, `presentingViewController()`). Also:
   - `PlaybackSessionInterfaceCocoa`'s back-pointer to its video interface takes the shared base;
   - in-window fullscreen, which only forwards to the model, moves onto `PlaybackSessionInterfaceCocoa`, so `WebViewImpl` works with any subclass;
   - `WebViewImpl` downcasts to `PlaybackSessionInterfaceMac` for the Touch Bar until step 3.

2. **The class hierarchy.** Done on macOS: `VideoPresentationInterfaceCocoa` carries the shared mixins, mode, model, player identifier and the manager-facing API. `VideoPresentationInterfaceMac` derives from it, moving from `RefCounted` to the thread-safe ref counting the iOS interface already uses, and `PlaybackSessionInterfaceMac` derives from `PlaybackSessionInterfaceCocoa`, and `VideoPresentationInterfaceIOS` derives from `VideoPresentationInterfaceCocoa`, which `PlaybackSessionInterfaceCocoa`'s back-pointer now takes. **Still to do:** make `PlatformVideoPresentationInterface` the shared base on the iOS family too, by moving the iOS-only calls in the managers and fullscreen controllers onto `VideoPresentationInterfaceIOS`, after which `HAVE(SWIFT_MEDIA_FRAMEWORK)` can be turned on there. Better still: `playerController()` and `linearMediaPlayer()` move off `PlaybackSessionInterfaceCocoa` onto the AVKit and LinearMediaKit subclasses, so the Mac and SwiftMedia interfaces stop returning `nullptr` from them.
3. **Decouple the Touch Bar from the presentation interface.** `WebPlaybackControlsManager` is fed through `PlaybackSessionInterfaceMac`'s callbacks. Make it observe the `PlaybackSessionModel` as its own client, as Now Playing is separate from presentation, so it works whichever interface is selected. `PlaybackSessionInterfaceMac` then no longer has a reason to exist beyond what `PlaybackSessionInterfaceCocoa` does.
4. **Converge the three per-platform signatures.** `setupFullscreen`, `exitFullscreen` and `preparedToReturnToInline` take a window rect and `NSWindow` on macOS, and a parent-view rect and `UIView` on iOS. One `FloatRect` in the coordinates of a `CocoaView *parentView` (the web view) serves both. The macOS interface converts to the window itself, as the SwiftMedia interface already does. This removes the `#if` blocks in the base and in `VideoPresentationManagerProxy`.
5. **Retire single-platform entry points.** The base gives no-op defaults for calls only one manager makes today: `setInlineRect`, `setHasVideoContentLayer`, the standby queries, external playback, `documentVisibilityChanged`, `requestHideAndExitPiP`, `setPlaybackStateEnabled`. Each either becomes meaningful on both platforms or moves to the one subclass that needs it.
6. **One content-layer handshake.** The web process's `requestVideoContentLayer` / `returnVideoContentLayer` are already cross-platform code, and the reply, `SetHasVideoContentLayer`, is already an unconditional message. Having macOS ask for the layer as iOS does, instead of the web process moving it on `didSetupFullscreen` and sending the macOS-only `EnterFullscreen`, removes the last platform branch from the SwiftMedia interface.

### Building

One macro, `HAVE(SWIFT_MEDIA_FRAMEWORK)`, gates all of it. It is defined in Internal's `WebKitAdditions/Additions/AdditionalPlatformHave.h`, for macOS SDKs at 28.0 and later, so it is off in an open source build. It turns on:
- the preference, the routing in `HTMLMediaElement` / `HTMLVideoElement`, the SwiftMedia interfaces and the factory branches that create them, and the Swift session that `PlaybackSessionInterfaceSwiftMedia` holds;
- the Swift files, through the Swift compilation condition `HAVE_SWIFT_MEDIA_FRAMEWORK` that `platform-enabled-swift-args.resp` generates from the macro.

With the macro off nothing here compiles: the Swift files are empty and the C++ interfaces are not built. With it on, `import SwiftMedia` and `import _SwiftMedia_SwiftUI` must resolve, and SwiftMedia's SPI is `@available(macOS 28)`.

**The default build fails until the SDK's macro plug-in loads.** The SDK has the SwiftMedia modules, but the loader rejects the `@PlaybackEngine` macro plug-in that ships in Xcode (`libSwiftMediaMacros.dylib`) with `code signature invalid`, so the WebKit target doesn't compile. This is deliberate for now: the Internal change that defines the macro lands only after SwiftMedia's changes are in the build. Until then, build with the settings in §Building against a real SwiftMedia.

The preference is `SwiftMediaPlaybackControlsEnabled` (internal, off by default). MiniBrowser has it in the Internal Features menu.

**Building against a real SwiftMedia.** `Source/WebKit/Configurations/WebKit.xcconfig` is opt-in:
- `WK_USE_SWIFTMEDIA=YES` and `WK_SWIFTMEDIA_PRODUCTS_DIR=<SwiftMedia build products>` add the framework search path, the `libSwiftMediaMacros.dylib` plug-in from the products directory (which loads, unlike the SDK's), `SDK/usr/local/include`, and weak links to `SwiftMedia` and `_SwiftMedia_SwiftUI`, so `WebKit.framework` loads them when they are present. Pass them to `build-webkit --xcode --debug` (the CMake build doesn't build WebKit's Swift interop sources unless they are added to `WebKit_SWIFT_INTEROP_SOURCES`).
- To run, WebKit has to load the same SwiftMedia it was built with, not the system's. `run-minibrowser` puts `WebKitBuild/Debug` first on `DYLD_FRAMEWORK_PATH`, so symlink the SwiftMedia frameworks into it.
- The system SwiftMedia's `MediaView(model:)` is `fatalError("unimplemented")` until the `playbackModel` implementation ships, and the flag is off by default (§What running it showed).

What changed in shipping files, all on this branch:

| Area | Change |
|---|---|
| `WTF` | The two macros; the preference in `UnifiedWebPreferences.yaml`. |
| WebCore routing | `HTMLMediaElement::videoUsesElementFullscreen()` returns false, and `HTMLVideoElement::supportsFullscreen()` asks the chrome client for video fullscreen, when the preference is on: the same two early returns the AVExperienceController path has. On macOS this turns off video-in-element-fullscreen for the native controls. |
| WebCore interfaces | `VideoPresentationInterfaceCocoa` (new, `platform/cocoa`). On macOS, `PlatformPlaybackSessionInterface` is `PlaybackSessionInterfaceCocoa` and `PlatformVideoPresentationInterface` is `VideoPresentationInterfaceCocoa`. `PlaybackSessionInterfaceMac` derives from `PlaybackSessionInterfaceCocoa`, gains `SPECIALIZE_TYPE_TRAITS` for `downcast`, and loses what the base owns. In-window fullscreen moves onto `PlaybackSessionInterfaceCocoa`. `VideoPresentationInterfaceMac` derives from `VideoPresentationInterfaceCocoa` and loses what the base owns. `VideoPresentationInterfaceIOS` derives from the base, with `mode()` and `playerIdentifier()` virtual so it keeps its own mode helper and the playback interface's identifier; iOS keeps it as its platform type (step 1). |
| WebKit | Both managers create the SwiftMedia interfaces when the preference is on; their macOS fallbacks name the Mac classes, since the platform types are now abstract. `WebViewImpl` downcasts to `PlaybackSessionInterfaceMac` for the Touch Bar. There are soft-link entries for the three WebKitSwift classes, and the new files are in `SourcesCocoa.txt` and `WebKit.xcodeproj` / `WebCore.xcodeproj`. |

## Files

| File | Role |
|------|------|
| `Platform/cocoa/PlaybackSessionInterfaceSwiftMedia.{h,mm}` | The `PlaybackSessionInterfaceCocoa` subclass, and the C++ side of the boundary. It holds the Swift `WebPlaybackSession`, pushes the model's state into it, and has the methods Swift calls for the user's actions (`play()`, `seekToTime(_:)`). It is a Swift shared reference, so Swift holds it directly. |
| `Platform/cocoa/VideoPresentationInterfaceSwiftMedia.{h,mm}` | The `VideoPresentationInterfaceCocoa` subclass. It builds the `WebAVPlayerLayer` and hands it to the session, asks the session for transitions, and has the methods Swift calls to report them (`didTransition`, `transitionCompleted`). Also a Swift shared reference. |
| `../../WebCore/platform/cocoa/VideoPresentationInterfaceCocoa.{h,mm}` | The shared video-presentation base. |
| `Platform/cocoa/WebPlaybackSession.swift` | `@_expose(Cxx)` Swift class that C++ holds: it owns the engine, the model, the presentation state and the hosting controller. It is not `@MainActor`, because C++ can't call an actor-isolated class, so each entry point enters the main actor itself. |
| `Platform/cocoa/WebPlaybackSessionEngine.swift` | The `PlaybackEngine`. It translates WebKit state into `PlaybackModel.State` reports, and SwiftMedia commands into calls on the C++ interface. It holds the media-selection index mapping and declares WebKit's `SkipAd` command. |
| `Platform/cocoa/WebKitVideoRenderer.swift` | The `PlaybackModelRenderer` over WebKit's `WebAVPlayerLayer`. |
| `Platform/cocoa/WebMediaPresentation.swift` | The observable presentation state behind `MediaView`'s viewing-experience binding, the bridge from its transition reports to the C++ video interface, and `WebMediaView`, the `MediaView` with WebKit's modifiers applied. |
| `Tools/SwiftMediaHarness/` | The test harness (§Test harness). |

Wiring also needs:
- the `WebKit_Internal` module map entries for the two C++ headers, so Swift can call them (`Modules/Internal/module.modulemap`);
- the two headers included in `Shared/WebKit-Swift.h`, because the generated header mentions their types in every file that includes it;
- an `import UnifiedFeatureFlags` in `WebPlaybackSession.swift`, because `_SwiftMedia_SwiftUI` imports that module publicly and the WebKit module otherwise fails to load it while binding extensions;
- the WebKit target linking `SwiftMedia` and `_SwiftMedia_SwiftUI` weakly, in `WebKit.xcconfig`;
- the new files added to the WebKit and WebCore projects.

The preference name is a placeholder.

## How the playback models map

### Commands (`makeCommands(_:)`)

| SwiftMedia command | WebKit call | Notes |
|---|---|---|
| `Play`, `Pause` | `play()`, `pause()` | |
| `SetPlaybackSpeed` | `setPlaybackRate` | |
| `Seek(.absolute)` / `Seek(.relative)` | `seekToTime` | For a relative seek the engine adds the offset to its timebase's time. Disabled while `seekableRanges` is empty. |
| `Scrub` began / changed / ended | `beginScrubbing` / `fastSeek` / `seekToTime` + `endScrubbing` | The same choices LMK makes. |
| `ScanForward`, `ScanBackward` | `beginScanningForward/Backward`, `endScanning` | `ScanBackward` is only offered while `canPlayFastReverse`. The speed is dropped (gap 4). |
| `SetVolume`, `SetMuted` | `setVolume`, `setMuted` | |
| `SelectAudibleOption`, `SelectLegibleOption` | `selectAudio/LegibleMediaOption(index)` | Maps option → index (gap 2). |
| `SelectLegibleAutomatically` | `selectLegibleMediaOption(autoIndex)` | WebKit's "Auto" is a pseudo-option in the list. |
| custom `SkipAd` | `skipAd()` | Disabled unless `canSkipAdChanged(true)`. |
| `SeekToDate`, `SkipToNext/PreviousItem` | — | Not offered: no date mapping crosses IPC, and an element has one item. |

### State (reports)

| `PlaybackSessionModelClient` callback | `PlaybackModel.State` |
|---|---|
| `durationChanged` | `timeRange` (0..<duration). When the duration is infinite (live), `timeRange` is the seekable window and `liveState` is set. |
| `currentTimeChanged(time, anchorTime)` | Re-anchors a UI-process `CMTimebase` on the host clock (`anchorTime` is `systemUptime`). `playhead` is `Playhead(timebase:)`, reported once. Also `normalizedPlaybackPosition`, and `liveState.isAtEdge` for live content. |
| `rateChanged(state, rate, _)` | `isPlaying`, `isBuffering` (Stalled), `playbackSpeed`, and the timebase's rate. |
| `seekableRangesChanged` | `seekableRanges`; enables or disables `Seek` and `Scrub`. |
| `audio/legibleMediaSelectionOptionsChanged`, `…IndexChanged` | `audibleGroup` / `legibleGroup`, `audibleSelection` / `legibleSelection`. WebKit's "Off" is the group's `doNotRender`. |
| `mutedChanged`, `volumeChanged` | `isMuted`, `volume` |
| Now Playing metadata observer | `currentItem.metadata` (title, artist, artwork) |

Every reported value is a stored `@ModelProperty` that the engine assigns from these callbacks. That is the form SwiftMedia-0054 prescribes for a player Observation can't see; a computed `@ModelProperty` needs an observable player. `@PlaybackEngine` generates `_reportCurrentState()`, which reports them all when a model connects, so a model created after the callbacks start is correct. It also makes the engine's unmarked stored properties observable (`canPlayFastReverse`, `canSkipAd`, the option mappings), which is what makes `makeCommands(_:)`'s availability follow them.

The engine is not actor-isolated. Its command handlers call the C++ interface directly, which doesn't need the main actor, and `WebPlaybackSession` enters it with `MainActor.assumeIsolated` for the UI. An isolated conformance, as SwiftMedia's AVPlayer engine uses, would need WebKitSwift to build with InferIsolatedConformances (SE-0470), and turning that on for the whole module breaks WritingTools.

## Gaps

The `GAP n` comments in the code point here. **Gaps 17, 11, 16, 12, 13, 15 and 2 are the ones to raise with the SwiftMedia team**; together they decide whether WebKit can adopt `MediaView` at all. Gap 17 decides whether anything draws, and gap 11 (or gap 1) whether video shows. Gaps 17, 11 and 15 are filed as separate radars against SwiftMedia | Foundation (rdar://193888064, rdar://193887951, rdar://193888282). Gap 9 was resolved by SwiftMedia's 2026-11-20 changes and is kept so the numbering in the code still holds.

1. **No cross-process target.** `MediaView` does call the engine's `attach(_: MediaTarget)`: `MediaSession` gives every client model a `MediaTargetRenderer`. But WebKit has nothing to do with the target. Its video is decoded in the GPU process, and WebKit moves it across processes either as a hosted layer (gap 11) or as a `VideoReceiverEndpoint` (`xpc_object_t`) handed to `PlaybackSessionModel::setVideoReceiverEndpoint`, which LMK uses for RealityKit presentation. The target now carries Fig's `FigMediaDestination` (SwiftMedia `25cfaeb8`), which is what an endpoint would be made from. But presenting across a process boundary is still out of scope in the MediaTarget design (rdar://186639313), and `proposals/0053-media-target-remote-presentation.md` is empty. *Ask:* an SPI on `MediaTarget` (or its receiver) that gives out an endpoint WebKit can send to the GPU process. That is also what visionOS needs.
2. **Media-selection options lose their identity, names, and automatic state.**
   - SwiftMedia builds options only from a language and characteristics. It deliberately ignores authored labels (see `LegibleMediaSelectionOption.swift`), so WebKit's `displayName` is dropped, and two tracks that differ only by label become equal options. Selecting the second one selects the first. PlaybackModel.md already lists this as a limitation.
   - WebKit selects by index, so the engine has to keep a mapping table.
   - When "Auto" is selected, WebKit doesn't say which track automatic selection is showing, so there's nothing to show as selected.
   - *Ask:* an identity an engine can attach to an option, and an engine-supplied display name (or an agreement that SwiftMedia's naming matches `CaptionUserPreferences`).
3. **Some state has nowhere to go.**
   - PlaybackModel has no slot for: `defaultPlaybackRate`, `bufferedTime`, external playback / AirPlay (`externalPlaybackChanged`, `wirelessVideoPlaybackDisabled`, and the route-sharing policy and routing context the video interface receives), `soundStageSize`, and immersive/spatial metadata.
   - In the other direction, PlaybackModel wants `hasAudio`, which `PlaybackSessionModel` doesn't provide; the engine reports `true`.
4. **SwiftMedia's scan has a speed, WebKit's doesn't.** `ScanPhase` carries a speed, but WebKit's `beginScanning*` has no rate. The engine drops it. Minor, but it means `MediaView`'s scan rates aren't honored.
5. **There is no way to show a custom command.** PlaybackModel lets WebKit declare `SkipAd` (and could declare call-to-action), but `MediaView` has no way to show a control for a client's command. In-window fullscreen also has no counterpart; `.expanded` is the nearest viewing experience, but it is slot-dependent.
6. **The playhead doesn't notify views.** `Playhead` equality is the timebase's identity, so re-anchoring it after a seek reports no change, and views must sample the timebase themselves. PlaybackModel.md lists "how a view keeps the playhead's time and rate current" as open. The engine is right to keep one timebase; what to watch is whether `MediaView`'s timeline follows rate and anchor changes on it.
7. **MediaTime needs a "do not adopt" SPI.** `MediaTime(seconds:)` and `.seconds` are behind `@_spi(MediaAsset_STILL_EVOLVING_DO_NOT_ADOPT_OUTSIDE_OF_SWIFTMEDIA)` until CM_0037 ships them in CoreMedia. Also, `MediaTime(seconds:)` traps on NaN and infinity, both of which `HTMLMediaElement` uses, so the engine guards every conversion.
8. **Isolation.** `PlaybackModel` has no isolation design. An engine can be `@MainActor` with an isolated conformance, as SwiftMedia's AVPlayer engine is, but that needs InferIsolatedConformances for the whole WebKitSwift module, which breaks WritingTools. WebKit's engine is not isolated and uses `MainActor.assumeIsolated` in its command handlers. A per-file or per-type way to opt in would remove that.
9. **Resolved: `MediaView(model:)`.** Both initializers are implemented (rdar://190541183), behind the `playbackModel` feature flag.
10. **WebKit's own structure.** The SwiftMedia interfaces need §Unifying macOS and iOS steps 1–3. Until step 3, the macOS Touch Bar shows nothing while the SwiftMedia interface is selected.
11. **There is no way to give `MediaView` a client's renderer** (rdar://193887951). This is the key ask for video. `PlaybackModelRenderer` is `internal` to `_SwiftMedia_SwiftUI`. `MediaSession.setUpPlaybackModel` always creates `MediaTargetRenderer(engine: model.engine)` for a client's model, while `setUpPlayer(_: AVPlayer)` picks `AVPlayerRenderer`, so `MediaSession` already chooses a renderer per kind of engine. `WebMediaView` uses a hypothetical `.mediaVideoRenderer(_:)` modifier. *Ask:* `PlaybackModelRenderer` as SPI, plus a way to pass one to `MediaView`: a modifier, `MediaView(model:renderer:)`, or the engine vending it. The protocol already fits `WebAVPlayerLayer` almost exactly (table above). This is a smaller change than gap 1, and it covers iOS and macOS.
12. **There is no "headless" viewing experience.** WebKit's inline presentation is the web page, so outside fullscreen and Picture in Picture `MediaView` should show nothing, like `AVExperienceController`'s background experience. `ViewingExperience` has no such case. The interface relies on `.embedded` degrading to headless when no slot is registered (`ViewingExperienceManager.resolveSlotFallback`), which its own comment calls a stopgap. *Ask:* the headless SPI tracked by rdar://172131360.
13. **`MediaView` needs a place in the view hierarchy.** It is a SwiftUI view, so it only runs, and can only present its windows, from inside a hierarchy. WebKit has no on-screen place for it while inline, so it parks an empty, non-interactive hosting view in the web view. `AVExperienceController` is driven by a content source and needs no host. *Ask:* a way to drive `MediaView`'s experience manager without hosting a view, or confirmation that a parked hosting view is supported.
14. **User-initiated transitions are unverified.** The interface turns a transition the user starts in `MediaView` into `requestFullscreenMode` and expects it back as `enterFullscreen` or `exitFullscreen`. Two things are unverified:
    - whether every user transition comes back that way on both platforms, fullscreen ⇄ Picture in Picture in particular;
    - how WebKit-requested transitions are told apart from user ones. The presentation bridge matches the pending request against the destination.

    Whether `MediaView`'s Picture in Picture can show a client's hosted layer is likely on macOS, where `MediaView`'s PiP (`PIPManager.swift`) is `PIPViewController` showing a layer through `LayerHostingViewController`, as WebKit's is. It is unknown on iOS.
15. **`MediaView` can't transition without animating, or animate to a rect it's given** (rdar://193888282). `exitFullscreenWithoutAnimationToMode` (the video lost its track, the page is going away) needs an immediate change. `exitFullscreen(finalRect, …)` asks to animate back to the element, which element fullscreen does today and `MediaView` can't, because it returns to its own slot. *Ask:* a non-animated experience change, and a way to give the headless experience (gap 12) a source and destination rect.

16. **Picture in Picture needs an `AVPlayer`.** `ViewingExperienceTransitionManager.pipVideoSource()` returns nil unless the session's player is an `AVPlayer`, and it takes the layer as an `AVPlayerLayer`. So a session backed by a client engine offers no Picture in Picture, even though the PiP controls now read playback from the model (`PlaybackModelPiPSource`). *Ask:* PiP from the session's renderer layer and model, for an engine with no `AVPlayer`.

17. **`MediaView` draws nothing, and ignores the experience binding, for a client's `PlaybackModel`** (rdar://193888064). `MediaViewContents.body` is `if let viewModel = session?.viewModel { MediaPlayer(...)….onChange(of: binding) { handleClientExperienceChange } } else { Rectangle() }`. `session.viewModel` is the legacy `PlayerViewModel`, which only an `AVPlayer` or a `Player<Content>` gets. `MediaSession.setUpPlaybackModel` sets it to nil and builds only `PlayerViewModel_v2`, which no view renders without a legacy view model beside it. The result is a placeholder rectangle (the os_log, category `Hosting`, says "there is no view model, hasSession: true, hasPlayer: false"), and a binding write that nothing observes. *Ask:* render the controls and observe the binding from `viewModelV2` when the session was set up with a model.

## What running it showed

Things that only showed up by running the interfaces, and what the code does about them.

- **The flag is read once per process.** `ffctl playbackModel=on --domain=SwiftMedia`, then relaunch. With it off, `MediaView` ignores the model and shows nothing, with no error. The process's value can be checked with `_os_feature_enabled_impl("SwiftMedia", "playbackModel")` in lldb.
- **Controls and fullscreen need a legacy view model today (gap 17).** To check that nothing else was missing, SwiftMedia can be patched locally so `MediaSession.setUpPlaybackModel` also sets `viewModel` to a do-nothing `PlayerViewModel` subclass (it must override the 49 members the base class leaves as `fatalError("base class")`). With that, the controls render from `PlayerViewModel_v2` and drive the engine (play, pause, scrub, mute), and setting the binding starts and completes fullscreen transitions. The patch is a diagnostic, not a proposed fix, and isn't in this tree.
- **The experience binding is edge-triggered, and `MediaView` writes it too.** A write is only seen when the value changes, and `MediaView` writes back the experience it is in after a transition, which can undo a request made just before. `WebMediaPresentation` therefore:
  - holds a request until `MediaView` has finished its first transition (`isReady`), because nothing observes the binding before that, and doesn't report that first transition to WebKit, which would take it for the user leaving fullscreen;
  - ignores `MediaView`'s write of the experience a pending request is leaving (`mediaViewDidWrite`);
  - writes the request again, up to three times, until `MediaView` starts it (`nudgeUntilStarted`), and fails the request after five seconds, so the media element never waits forever and later `requestFullscreen()` calls aren't rejected.
- **Decisions about where `MediaView` is use `reachedExperience`, not the binding.** `reachedExperience` is the destination of the last completed transition, whoever started it. The binding lags it: when the user presses `MediaView`'s own fullscreen button, the transition completes, WebKit is told (`requestFullscreenMode`) and asks for the same experience before `MediaView` has written the binding back. Comparing with the binding would issue a request `MediaView` has already met. Its nudge would then write the previous experience, and the bridge observer treats that as a real request out of fullscreen, which reports as a user exit and starts the cycle again. A request for the experience `MediaView` is already in completes at once, and so does a nudge that finds it there.
- **The hosting view needs a real size.** `WebPlaybackSession` adds the hosting view to its container while the container is still zero-sized, and autoresizing a zero-sized frame stays zero-sized. `WebPassthroughView` sizes its subviews to its bounds in `layout()` / `layoutSubviews()`.
- **`MediaPlayerControlsVisibility.automatic` hides the controls** until interaction. WebKit wants that when the page draws its own controls beneath. A host with no page, like the harness, calls `PlaybackSessionInterfaceSwiftMedia::showInlineControls(true)`, which makes the parking view visible and interactive and keeps the controls `.visible`. WebKit leaves it off.
- **A client must be an allowed client to link SwiftMedia and WebCore.** SwiftMedia's `SM_ALLOWABLE_CLIENTS` (in `configuration/SwiftMediaFramework.xcconfig`) now includes `WebKitSwift`, and `WebKit` is needed now that `WebKit.framework` imports SwiftMedia (rdar://193362469 asks for WebKit and WebCore as well). WebCore's list, `WEBCORE_ALLOWABLE_CLIENTS_YES`, includes `SwiftMediaHarness`.
- **A `PlaybackSessionModel` must not call its client from `addClient`.** `PlaybackSessionInterfaceCocoa`'s constructor registers itself with the model, so the client's vtable is still the base class's. A model brings the client up to date when the client reads it in `initialize()`.

## Test harness

`Tools/SwiftMediaHarness` is a macOS app that drives `PlaybackSessionInterfaceSwiftMedia` and `VideoPresentationInterfaceSwiftMedia` with no web process, no IPC and no WebPage, so a SwiftMedia problem can be told apart from a WebKit one in seconds.

- **Mocks.** `MockPlaybackSessionModel` is a `PlaybackSessionModel` with state, a clock that runs while playing, and a log line for every command it receives. `MockVideoPresentationModel` is a `VideoPresentationModel` that logs every call and calls back into the app for `requestFullscreenMode`, `didSetupFullscreen` and `didExitFullscreen`.
- **The app plays the web process and `VideoPresentationManagerProxy`.** On `didSetupFullscreen` it calls `enterFullscreen()`; on `requestFullscreenMode` it sets up or exits as the web process would. Buttons: Play, Pause, Enter fullscreen, Enter PiP, Exit, Toggle muted, Dump SwiftMedia log, Tear down, Recreate. A pulsing layer stands in for the hosted video. `showsInlineControls` is on, so the controls show over the placeholder.
- **Linking.** Both interfaces are `WK_EXPORT`, so the app links WebKit.framework. It links WebCore, which lists `SwiftMediaHarness` as an allowed client, and it takes WTF from JavaScriptCore. Its `DEBUG_DEFINES` must match WebCore's, because they change the layout of the WebCore and WTF classes the headers describe.
- **Logs.** Every `[Harness]` line goes to stdout. The Dump SwiftMedia log button (and `HARNESS_DUMP_LOG_AT=<seconds>`) reads this process's `com.apple.SwiftMedia` os_log entries through `OSLogStore`, which carry the reasons `MediaView` ignores or clears a model.
- **Driving it without clicking.** `HARNESS_AUTO_FULLSCREEN=1` enters fullscreen three seconds after launch. A headless run doesn't play the fullscreen animation, so it can't show what happens after it.
- **Build and run.** Build WebKit first (§Building), then `xcodebuild -project Tools/SwiftMediaHarness/SwiftMediaHarness.xcodeproj -scheme SwiftMediaHarness SYMROOT=<WebKitBuild>` and run the app with `DYLD_FRAMEWORK_PATH` set to the build products.

Not exercised: Picture in Picture (gap 16), and anything on iOS.

## Not done yet

- Auto-PiP on entering the background (`mayAutomaticallyShowVideoPictureInPicture` is false).
- External playback / AirPlay presentation (`enterExternalPlayback`).
- Swapping fullscreen modes between two elements (`swapFullscreenModesWith`).
- In-window fullscreen, which is unchanged (it moves onto `PlaybackSessionInterfaceCocoa` in step 1).
- Steps 2–6 of §Unifying macOS and iOS, beyond the shared base's declaration.
- Picture in Picture, which the harness hasn't exercised and gap 16 says can't work yet.
- MiniBrowser after the local SwiftMedia patch: fullscreen is verified in the harness only.
- Build integration: `WK_USE_SWIFTMEDIA` and the framework symlinks are manual.
