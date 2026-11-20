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
#include <WebCore/FloatSize.h>
#include <WebCore/NowPlayingMetadataObserver.h>
#include <WebCore/PlaybackSessionInterfaceCocoa.h>
#include <memory>
#include <wtf/SwiftBridging.h>
#include <wtf/TZoneMalloc.h>
#include <wtf/TypeCasts.h>

OBJC_CLASS CALayer;
OBJC_CLASS NSView;

namespace WebKit {

// Avoid including WebKit-Swift.h in header files to avoid dependency loops.
class WebPlaybackSession;

class WK_EXPORT PlaybackSessionInterfaceSwiftMedia final : public WebCore::PlaybackSessionInterfaceCocoa {
    WTF_MAKE_TZONE_ALLOCATED(PlaybackSessionInterfaceSwiftMedia);
    WTF_OVERRIDE_DELETE_FOR_CHECKED_PTR(PlaybackSessionInterfaceSwiftMedia);
public:
    static Ref<PlaybackSessionInterfaceSwiftMedia> create(WebCore::PlaybackSessionModel&);
    ~PlaybackSessionInterfaceSwiftMedia();

    // FIXME: playerController() and linearMediaPlayer() belong on the AVKit and LinearMediaKit subclasses, not the base class.
    WebAVPlayerController *playerController() const final { return nullptr; }
    WKSLinearMediaPlayer *linearMediaPlayer() const final { return nullptr; }
    bool isPlaybackSessionInterfaceSwiftMedia() const final { return true; }
    void invalidate() final;

    WebPlaybackSession& playbackSession() const;

    // For a host that shows MediaView's controls over its own content, as the test harness does; WebKit's page draws its own.
    NSView *parkingView() const;
    void showInlineControls(bool);
    void showVideo(CALayer *, const WebCore::FloatSize& dimensions);

    // The user's actions in MediaView, from the Swift session.
    void play();
    void pause();
    void setPlaybackRate(double);
    void seekToTime(double);
    void fastSeekToTime(double);
    void beginScrubbing();
    void endScrubbing();
    void beginScanningForward();
    void beginScanningBackward();
    void endScanning();
    void setVolume(double);
    void setMuted(bool);
    void selectAudioMediaOption(uint64_t index);
    void selectLegibleMediaOption(uint64_t index);
    void skipAd();
    void clearVideoReceiverEndpoint();

    // PlaybackSessionModelClient
    void durationChanged(double) final;
    void currentTimeChanged(double currentTime, double anchorTime) final;
    void bufferedTimeChanged(double) final { }
    void rateChanged(OptionSet<WebCore::PlaybackSessionModel::PlaybackState>, double playbackRate, double defaultPlaybackRate) final;
    void seekableRangesChanged(const WebCore::PlatformTimeRanges&, double lastModifiedTime, double liveUpdateInterval) final;
    void canPlayFastReverseChanged(bool) final;
    void audioMediaSelectionOptionsChanged(const Vector<WebCore::MediaSelectionOption>&, uint64_t selectedIndex) final;
    void legibleMediaSelectionOptionsChanged(const Vector<WebCore::MediaSelectionOption>&, uint64_t selectedIndex) final;
    void audioMediaSelectionIndexChanged(uint64_t) final;
    void legibleMediaSelectionIndexChanged(uint64_t) final;
    void externalPlaybackChanged(bool, WebCore::PlaybackSessionModel::ExternalPlaybackTargetType, const String&, const String&) final { }
    void wirelessVideoPlaybackDisabledChanged(bool) final { }
    void mutedChanged(bool) final;
    void volumeChanged(double) final;
#if HAVE(PIP_SKIP_PREROLL)
    void canSkipAdChanged(bool) final;
#endif
    void startObservingNowPlayingMetadata() final;
    void stopObservingNowPlayingMetadata() final;
#if !RELEASE_LOG_DISABLED
    ASCIILiteral logClassName() const final { return "PlaybackSessionInterfaceSwiftMedia"_s; }
#endif

    void nowPlayingMetadataChanged(const WebCore::NowPlayingMetadata&);

private:
    PlaybackSessionInterfaceSwiftMedia(WebCore::PlaybackSessionModel&);

    // Created after the interface is adopted, because the session retains the interface.
    std::unique_ptr<WebPlaybackSession> m_session;
    const Ref<WebCore::NowPlayingMetadataObserver> m_nowPlayingMetadataObserver;
} DERIVED_CLASS_SWIFT_SHARED_REFERENCE(refPlaybackSessionInterfaceSwiftMedia, derefPlaybackSessionInterfaceSwiftMedia);

} // namespace WebKit

#if !ENABLE(SWIFT_BASE_CLASS_ANNOTATIONS)
inline void refPlaybackSessionInterfaceSwiftMedia(WebKit::PlaybackSessionInterfaceSwiftMedia* object)
{
    object->ref();
}

inline void derefPlaybackSessionInterfaceSwiftMedia(WebKit::PlaybackSessionInterfaceSwiftMedia* object)
{
    object->deref();
}
#endif

SPECIALIZE_TYPE_TRAITS_BEGIN(WebKit::PlaybackSessionInterfaceSwiftMedia)
    static bool isType(const WebCore::PlaybackSessionInterfaceCocoa& interface) { return interface.isPlaybackSessionInterfaceSwiftMedia(); }
SPECIALIZE_TYPE_TRAITS_END()

#endif // HAVE(SWIFT_MEDIA_FRAMEWORK)
