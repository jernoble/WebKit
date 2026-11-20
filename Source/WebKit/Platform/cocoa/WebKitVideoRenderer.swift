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

import AVFoundation
import Observation
import QuartzCore

// FIXME: <rdar://193887951> Conform to PlaybackModelRenderer once it is SPI and MediaView accepts a client's renderer.
@Observable @MainActor
final class WebKitVideoRenderer {
    let layer: CALayer

    private(set) var videoRectSize = CGSize.zero
    private(set) var contentSize: CGSize?

    @ObservationIgnored private var boundsObservation: NSKeyValueObservation?
    @ObservationIgnored private let showCaptionStylePreview: @MainActor (String?) -> Void

    init(layer: CALayer, showCaptionStylePreview: @escaping @MainActor (String?) -> Void) {
        self.layer = layer
        self.showCaptionStylePreview = showCaptionStylePreview
        boundsObservation = layer.observe(\.bounds) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.updateVideoRectSize() }
        }
    }

    var videoDimensions = CGSize.zero {
        didSet {
            let size = videoDimensions.width > 0 && videoDimensions.height > 0 ? videoDimensions : nil
            if size != contentSize {
                contentSize = size
            }
            updateVideoRectSize()
        }
    }

    func showSubtitleStylePreview(profileID: String) {
        showCaptionStylePreview(profileID)
    }

    func hideSubtitleStylePreview() {
        showCaptionStylePreview(nil)
    }

    // WebAVPlayerLayer letterboxes the video (resizeAspect) by default, which is the rect computed here. WebKitSwift can't see WebAVPlayerLayer.calculateTargetVideoFrame.
    private func updateVideoRectSize() {
        let size = contentSize.map { AVMakeRect(aspectRatio: $0, insideRect: layer.bounds).size } ?? .zero
        if size != videoRectSize {
            videoRectSize = size
        }
    }
}

#endif // HAVE_SWIFT_MEDIA_FRAMEWORK
