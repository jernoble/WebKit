// Copyright (C) 2026 Apple Inc. All rights reserved.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions
// are met:
// 1. Redistributions of source code must retain the above copyright
//    notice, this list of conditions and the following disclaimer.
// 2. Redistributions in binary form must reproduce the above copyright
//    notice, this list of conditions and the following disclaimer in the
//    documentation and/or other materials provided with the distribution.
//
// THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
// AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
// THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
// PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
// BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
// CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
// SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
// INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
// CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
// ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
// THE POSSIBILITY OF SUCH DAMAGE.

#if HAVE_SWIFT_MEDIA_FRAMEWORK

import AppKit
import Foundation
@_weakLinked import SwiftUI
// _SwiftMedia_SwiftUI imports this publicly, and the module that imports _SwiftMedia_SwiftUI fails to load it on demand.
import UnifiedFeatureFlags
import WebKit_Internal
@_weakLinked @_spi(PlaybackModel) import SwiftMedia
@_weakLinked @_spi(PlaybackModel) import _SwiftMedia_SwiftUI

final class WebPassthroughView: NSView {
    var passesEventsThrough = true
    override func hitTest(_ point: NSPoint) -> NSView? { passesEventsThrough ? nil : super.hitTest(point) }

    // The hosting view is added while this view is still zero-sized, and autoresizing a zero-sized frame keeps it zero-sized.
    override func layout() {
        super.layout()
        for subview in subviews where subview.frame != bounds {
            subview.frame = bounds
        }
    }
}

// Not @MainActor, which C++ can't call; the entry points that touch the UI run on the main thread, as the UI process does, and enter the main actor.
@_expose(Cxx)
final class WebPlaybackSession {
    private let engine: WebPlaybackSessionEngine
    private let presentation: WebMediaPresentation
    private let hostingController: NSHostingController<WebMediaView>
    private let container: WebPassthroughView

    private var seekableRanges: [(start: Double, end: Double)] = []
    private var audioOptions: [WebKitMediaOption] = []
    private var legibleOptions: [WebKitMediaOption] = []
    private var videoDimensions = CGSize.zero

    @used
    init(interface: WebKit.PlaybackSessionInterfaceSwiftMedia) {
        let engine = WebPlaybackSessionEngine()
        engine.interface = interface
        self.engine = engine
        nonisolated(unsafe) let sharedEngine = engine
        (presentation, hostingController, container) = MainActor.assumeIsolated {
            let model = PlaybackModel(engine: unsafe sharedEngine)
            let presentation = WebMediaPresentation()
            let hostingController = NSHostingController(rootView: WebMediaView(model: model, presentation: presentation))
            // Transparent and passthrough: the page draws the inline video and its controls, and MediaView's inline content is only the slot that fullscreen returns to.
            let container = WebPassthroughView()
            let hostingView = hostingController.view
            hostingView.frame = container.bounds
            hostingView.autoresizingMask = [.width, .height]
            container.alphaValue = 0
            container.addSubview(hostingView)
            return (presentation, hostingController, container)
        }
    }

    @used
    func invalidate() {
        engine.invalidate()
        let presentation = presentation
        MainActor.assumeIsolated {
            presentation.invalidate()
        }
    }

    // MediaView needs a view hierarchy to run in, so WebKit parks this view over the element.
    @used
    func parkingViewForHosting() -> NSView {
        container
    }

    // For a host with no page drawing controls underneath, such as the test harness.
    @used
    func showInlineControls(_ shows: Bool) {
        let container = container
        let presentation = presentation
        MainActor.assumeIsolated {
            container.alphaValue = shows ? 1 : 0
            container.passesEventsThrough = !shows
            presentation.keepsControlsVisible = shows
        }
    }

    @used
    func attachPresentationInterface(_ interface: WebKit.VideoPresentationInterfaceSwiftMedia) {
        let presentation = presentation
        nonisolated(unsafe) let sharedInterface = interface
        MainActor.assumeIsolated {
            presentation.interface = unsafe sharedInterface
        }
    }

    @used
    func detachPresentationInterface() {
        let presentation = presentation
        MainActor.assumeIsolated {
            presentation.interface = nil
        }
    }

    @used
    func videoLayerChanged(_ layer: CALayer?) {
        let presentation = presentation
        let dimensions = videoDimensions
        nonisolated(unsafe) let layer = layer
        MainActor.assumeIsolated {
            let layer = unsafe layer
            guard layer !== presentation.renderer?.layer else { return }
            presentation.renderer = layer.map { layer in
                let renderer = WebKitVideoRenderer(layer: layer) { [weak presentation] profileID in
                    presentation?.interface?.showCaptionStylePreview(profileID ?? "")
                }
                renderer.videoDimensions = dimensions
                return renderer
            }
        }
    }

    @used
    func videoDimensionsChanged(_ width: Double, _ height: Double) {
        let dimensions = CGSize(width: width, height: height)
        videoDimensions = dimensions
        let presentation = presentation
        MainActor.assumeIsolated {
            presentation.renderer?.videoDimensions = dimensions
        }
    }

    @used
    func showsPlaybackControlsChanged(_ shows: Bool) {
        let presentation = presentation
        MainActor.assumeIsolated {
            presentation.showsPlaybackControls = shows
        }
    }

    @used
    func allowsPictureInPictureChanged(_ allows: Bool) {
        let presentation = presentation
        MainActor.assumeIsolated {
            presentation.allowsPictureInPicture = allows
        }
    }

    @used
    func reachedExperienceRawValue() -> UInt8 {
        let presentation = presentation
        return MainActor.assumeIsolated {
            WebExperience(presentation.experience).rawValue
        }
    }

    @used
    func transition(toExperienceRawValue rawValue: UInt8, requestID: UInt64) {
        let presentation = presentation
        MainActor.assumeIsolated {
            presentation.transition(to: (WebExperience(rawValue: rawValue) ?? .none).viewingExperience, requestID: requestID)
        }
    }

    // MARK: Playback state

    @used
    func durationChanged(_ duration: Double) {
        engine.setDuration(duration)
    }

    @used
    func currentTimeChanged(_ currentTime: Double, _ anchorTime: Double) {
        engine.setCurrentTime(currentTime, anchorTime: anchorTime)
    }

    @used
    func rateChanged(_ playing: Bool, _ stalled: Bool, _ playbackRate: Double) {
        engine.setPlaying(playing, stalled: stalled, playbackRate: playbackRate)
    }

    @used
    func beginSeekableRanges() {
        seekableRanges.removeAll()
    }

    @used
    func addSeekableRange(_ start: Double, _ end: Double) {
        seekableRanges.append((start: start, end: end))
    }

    @used
    func commitSeekableRanges(_ liveUpdateInterval: Double) {
        engine.setSeekableRanges(seekableRanges, liveUpdateInterval: liveUpdateInterval)
    }

    @used
    func canPlayFastReverseChanged(_ canPlayFastReverse: Bool) {
        engine.setCanPlayFastReverse(canPlayFastReverse)
    }

    @used
    func beginAudioOptions() {
        audioOptions.removeAll()
    }

    @used
    func addAudioOption(_ mediaType: UInt8, _ legibleType: UInt8, _ languageTag: NSString) {
        audioOptions.append(WebKitMediaOption(mediaType: mediaType, legibleType: legibleType, languageTag: languageTag))
    }

    @used
    func commitAudioOptions(_ selectedIndex: UInt64) {
        engine.setAudioOptions(audioOptions, selectedIndex: Int(selectedIndex))
    }

    @used
    func beginLegibleOptions() {
        legibleOptions.removeAll()
    }

    @used
    func addLegibleOption(_ mediaType: UInt8, _ legibleType: UInt8, _ languageTag: NSString) {
        legibleOptions.append(WebKitMediaOption(mediaType: mediaType, legibleType: legibleType, languageTag: languageTag))
    }

    @used
    func commitLegibleOptions(_ selectedIndex: UInt64) {
        engine.setLegibleOptions(legibleOptions, selectedIndex: Int(selectedIndex))
    }

    @used
    func audioSelectionChanged(_ selectedIndex: UInt64) {
        engine.setSelectedAudioIndex(Int(selectedIndex))
    }

    @used
    func legibleSelectionChanged(_ selectedIndex: UInt64) {
        engine.setSelectedLegibleIndex(Int(selectedIndex))
    }

    @used
    func mutedChanged(_ muted: Bool) {
        engine.setMuted(muted)
    }

    @used
    func volumeChanged(_ volume: Double) {
        engine.setVolume(volume)
    }

    @used
    func canSkipAdChanged(_ canSkipAd: Bool) {
        engine.setCanSkipAd(canSkipAd)
    }

    @used
    func metadataChanged(_ title: NSString?, _ artist: NSString?, _ artwork: NSData?) {
        engine.setMetadata(title: title as String?, artist: artist as String?, artwork: artwork as Data?)
    }
}

#endif // HAVE_SWIFT_MEDIA_FRAMEWORK
