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

import Foundation
import Observation
@_weakLinked import SwiftUI
import WebKit_Internal
@_weakLinked @_spi(PlaybackModel) import SwiftMedia
@_weakLinked @_spi(PlaybackModel) @_spi(MediaView) @_spi(ForWebKitOnly) import _SwiftMedia_SwiftUI

@Observable @MainActor
final class WebMediaPresentation {
    var experience: ViewingExperience = WebMediaPresentation.headless

    // A request that arrives just after MediaView went somewhere by itself (the user pressed its fullscreen button) sees a stale binding, and writing it would start a transition back out.
    @ObservationIgnored private var reachedExperience: ViewingExperience = WebMediaPresentation.headless
    var renderer: WebKitVideoRenderer?
    var showsPlaybackControls = true

    var keepsControlsVisible = false
    var allowsPictureInPicture = false

    // Released by invalidate(), since the C++ interface this reports to owns the session that owns this object.
    @ObservationIgnored var interface: WebKit.VideoPresentationInterfaceSwiftMedia?

    @ObservationIgnored private var pendingRequest: (experience: ViewingExperience, from: ViewingExperience, requestID: UInt64)?

    // A change to the experience binding before MediaView's first transition completes is never seen, because MediaView isn't observing it yet.
    @ObservationIgnored private var isReady = false

    // A request nothing completes would leave the media element waiting to change its fullscreen mode, and reject later requestFullscreen() calls as an invalid state.
    private static let requestTimeout = Duration.seconds(5)
    @ObservationIgnored private var timeoutTask: Task<Void, Never>?

    // The experience binding is edge-triggered and MediaView writes it back too, so a single write can be overwritten or missed; until MediaView acknowledges the request, nudgeUntilStarted writes it again.
    @ObservationIgnored private var requestStarted = false
    @ObservationIgnored private var nudgeTask: Task<Void, Never>?
    private static let nudgeInterval = Duration.milliseconds(100)
    private static let maximumNudges = 3

    // FIXME: <rdar://172131360> MediaView has no experience that presents nothing, so .embedded with no slot registered stands in for it.
    nonisolated static let headless = ViewingExperience.embedded

    func invalidate() {
        timeoutTask?.cancel()
        nudgeTask?.cancel()
        pendingRequest = nil
        interface = nil
    }

    var allowedExperiences: ViewingExperiences {
        allowsPictureInPicture ? [.embedded, .fullscreen, .pip] : [.embedded, .fullscreen]
    }

    func transition(to experience: ViewingExperience, requestID: UInt64) {
        let current = isReady ? reachedExperience : Self.headless
        if let superseded = pendingRequest {
            timeoutTask?.cancel()
            nudgeTask?.cancel()
            pendingRequest = nil
            interface?.transitionCompleted(superseded.requestID, false)
        }
        guard experience != current else {
            interface?.transitionCompleted(requestID, true)
            return
        }
        pendingRequest = (experience, current, requestID)
        requestStarted = false
        startTimeout()
        if isReady {
            self.experience = experience
            nudgeUntilStarted()
        }
    }

    // After a transition MediaView writes back the experience it is in, which would undo a request made just before; such an echo is ignored while the request waits to start.
    func mediaViewDidWrite(_ newExperience: ViewingExperience) {
        if let request = pendingRequest, !requestStarted, newExperience == request.from, experience == request.experience {
            return
        }
        experience = newExperience
    }

    private func becomeReady() {
        isReady = true
        if let request = pendingRequest, request.experience != experience {
            experience = request.experience
            nudgeUntilStarted()
        }
    }

    // The previous value goes first, on a turn of its own, so the binding really changes and is observed.
    private func nudgeUntilStarted() {
        nudgeTask?.cancel()
        nudgeTask = Task { [weak self] in
            for _ in 1...Self.maximumNudges {
                try? await Task.sleep(for: Self.nudgeInterval)
                guard !Task.isCancelled, let self, let request = pendingRequest, !requestStarted else { return }
                // MediaView is already where the request wants it, so there is no transition to wait for, and writing the previous value would start one out of it.
                if reachedExperience == request.experience {
                    timeoutTask?.cancel()
                    pendingRequest = nil
                    interface?.transitionCompleted(request.requestID, true)
                    return
                }
                experience = request.from
                try? await Task.sleep(for: .milliseconds(20))
                guard !Task.isCancelled, pendingRequest != nil, !requestStarted else { return }
                experience = request.experience
            }
        }
    }

    private func startTimeout() {
        timeoutTask?.cancel()
        nudgeTask?.cancel()
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: Self.requestTimeout)
            guard !Task.isCancelled, let self, let request = pendingRequest else { return }
            pendingRequest = nil
            experience = request.from
            interface?.transitionCompleted(request.requestID, false)
        }
    }

    // MediaView suspends its transition while this awaits, which lets WebKit move its video layer first.
    func transitionDidUpdate(_ context: ViewingExperienceTransitionContext) async {
        guard let interface else { return }

        // MediaView's first transition has no experience to come from, so it is neither a request nor the user leaving something; reporting it would look like the user leaving fullscreen.
        if context.fromExperience == nil {
            if context.status.result != nil {
                reachedExperience = context.toExperience
                becomeReady()
            }
            return
        }

        let isRequested = pendingRequest?.experience == context.toExperience

        if context.status == .preparing {
            if isRequested {
                requestStarted = true
                nudgeTask?.cancel()
            }
            return
        }

        guard let result = context.status.result else { return }
        let success = result == .completed
        if success {
            reachedExperience = context.toExperience
            // MediaView writes the binding after a transition; setting it here keeps it from lagging while the interface is told.
            if pendingRequest == nil || !isRequested {
                experience = context.toExperience
            }
        } else {
            experience = context.fromExperience ?? Self.headless
        }
        interface.didTransition(WebExperience(context.fromExperience).rawValue, WebExperience(context.toExperience).rawValue, !isRequested, success)
        if isRequested, let request = pendingRequest {
            timeoutTask?.cancel()
            nudgeTask?.cancel()
            pendingRequest = nil
            interface.transitionCompleted(request.requestID, success)
        }
    }
}

struct WebMediaView: View {
    let model: PlaybackModel
    @Bindable var presentation: WebMediaPresentation

    private var experienceBinding: Binding<ViewingExperience> {
        Binding(
            get: { presentation.experience },
            set: { presentation.mediaViewDidWrite($0) }
        )
    }

    var body: some View {
        MediaView(model: model, viewingExperience: experienceBinding)
            // FIXME: <rdar://193887951> No SPI gives MediaView a client's renderer, so MediaSession uses its own, which shows nothing of WebKit's.
            .mediaAllowedViewingExperiences(presentation.allowedExperiences)
            .mediaControlsVisibility(presentation.showsPlaybackControls ? (presentation.keepsControlsVisible ? MediaPlayerControlsVisibility.visible : .automatic) : .hidden)
            // WebKit already publishes Now Playing for the element (NowPlayingManager); MediaView publishing too would fight over it.
            .mediaNowPlayingInfoUpdateMode(.ignore)
            .onViewingExperienceTransition { context in
                await presentation.transitionDidUpdate(context)
            }
            .onMediaCaptionInsetsChange { insets in
                presentation.interface?.captionInsetsDidChange(insets.top, insets.leading, insets.bottom, insets.trailing)
            }
    }
}

// The raw values are those of VideoPresentationInterfaceSwiftMedia::Experience.
enum WebExperience: UInt8 {
    case none, fullscreen, pictureInPicture

    init(_ experience: ViewingExperience?) {
        switch experience {
        case .fullscreen, .expanded:
            self = .fullscreen
        case .pip:
            self = .pictureInPicture
        case .embedded, .detached, nil:
            self = .none
        @unknown default:
            self = .none
        }
    }

    var viewingExperience: ViewingExperience {
        switch self {
        case .fullscreen: .fullscreen
        case .pictureInPicture: .pip
        case .none: WebMediaPresentation.headless
        }
    }
}

#endif // HAVE_SWIFT_MEDIA_FRAMEWORK
