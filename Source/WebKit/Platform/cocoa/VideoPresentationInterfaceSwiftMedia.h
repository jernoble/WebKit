/*
 * Copyright (C) 2026 Apple Inc. All rights reserved.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions
 * are met:
 * 1. Redistributions of source code must retain the above copyright
 *    notice, this list of conditions and the following disclaimer.
 * 2. Redistributions in binary form must reproduce the above copyright
 *    notice, this list of conditions and the following disclaimer in the
 *    documentation and/or other materials provided with the distribution.
 *
 * THIS SOFTWARE IS PROVIDED BY APPLE INC. AND ITS CONTRIBUTORS ``AS IS''
 * AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
 * THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
 * PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL APPLE INC. OR ITS CONTRIBUTORS
 * BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
 * CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
 * SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
 * INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
 * CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
 * ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
 * THE POSSIBILITY OF SUCH DAMAGE.
 */

#pragma once

#if HAVE(SWIFT_MEDIA_FRAMEWORK)

#include <WebKit/WKDeclarationSpecifiers.h>
#include <WebCore/FloatRect.h>
#include <WebCore/VideoPresentationInterfaceCocoa.h>
#include <wtf/CompletionHandler.h>
#include <wtf/HashMap.h>
#include <wtf/SwiftBridging.h>
#include <wtf/TZoneMalloc.h>
#include <wtf/TypeCasts.h>

OBJC_CLASS NSString;
OBJC_CLASS NSView;
OBJC_CLASS WebAVPlayerLayer;

namespace WebKit {

// Avoid including WebKit-Swift.h in header files to avoid dependency loops.
class WebPlaybackSession;

class PlaybackSessionInterfaceSwiftMedia;

class WK_EXPORT VideoPresentationInterfaceSwiftMedia final : public WebCore::VideoPresentationInterfaceCocoa {
    WTF_MAKE_TZONE_ALLOCATED(VideoPresentationInterfaceSwiftMedia);
    WTF_OVERRIDE_DELETE_FOR_CHECKED_PTR(VideoPresentationInterfaceSwiftMedia);
public:
    static Ref<VideoPresentationInterfaceSwiftMedia> create(PlaybackSessionInterfaceSwiftMedia&);
    ~VideoPresentationInterfaceSwiftMedia();

    // The raw values are those of WebExperience in Swift.
    enum class Experience : uint8_t { None, Fullscreen, PictureInPicture };

    // From the Swift session.
    void didTransition(uint8_t from, uint8_t to, bool userInitiated, bool success);
    void captionInsetsDidChange(double top, double leading, double bottom, double trailing);
    void showCaptionStylePreview(NSString *profileID);
    void transitionCompleted(uint64_t requestID, bool success);

#if !RELEASE_LOG_DISABLED
    ASCIILiteral logClassName() const final { return "VideoPresentationInterfaceSwiftMedia"_s; }
#endif

private:
    VideoPresentationInterfaceSwiftMedia(PlaybackSessionInterfaceSwiftMedia&);

    // VideoPresentationInterfaceCocoa
    void setupFullscreen(const WebCore::IntRect& initialRectInWindow, NSWindow *parentWindow, WebCore::HTMLMediaElementEnums::VideoFullscreenMode, bool allowsPictureInPicturePlayback, bool hasObjectViewBox) final;
    bool exitFullscreen(const WebCore::IntRect& finalRectInWindow, NSWindow *parentWindow) final;
    void preparedToReturnToInline(bool visible, const WebCore::IntRect& inlineRectInWindow, NSWindow *parentWindow) final;
    void enterFullscreen() final;
    void exitFullscreenWithoutAnimationToMode(WebCore::HTMLMediaElementEnums::VideoFullscreenMode) final;
    void cleanupFullscreen() final;
    void invalidate() final;
    bool isPlayingVideoInPictureInPicture() const final;

    // VideoPresentationModelClient
    void videoDimensionsChanged(const WebCore::FloatSize&) final;
    void hasVideoChanged(bool) final;

    void setUp(const WebCore::FloatRect& rectInParentView, NSView *parentView, bool allowsPictureInPicture);
    void exitToNone();

    WebPlaybackSession& session() const;
    void ensurePlayerLayer();
    void transition(Experience, CompletionHandler<void(bool success)>&&);

    HashMap<uint64_t, CompletionHandler<void(bool)>> m_transitionCompletions;
    uint64_t m_nextTransitionRequestID { 0 };
    RetainPtr<WebAVPlayerLayer> m_playerLayer;
    WebCore::FloatSize m_videoDimensions;
} DERIVED_CLASS_SWIFT_SHARED_REFERENCE(refVideoPresentationInterfaceSwiftMedia, derefVideoPresentationInterfaceSwiftMedia);

} // namespace WebKit

#if !ENABLE(SWIFT_BASE_CLASS_ANNOTATIONS)
inline void refVideoPresentationInterfaceSwiftMedia(WebKit::VideoPresentationInterfaceSwiftMedia* object)
{
    object->ref();
}

inline void derefVideoPresentationInterfaceSwiftMedia(WebKit::VideoPresentationInterfaceSwiftMedia* object)
{
    object->deref();
}
#endif

#endif // HAVE(SWIFT_MEDIA_FRAMEWORK)
