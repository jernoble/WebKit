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

#import "config.h"
#import "VideoPresentationInterfaceSwiftMedia.h"

#if HAVE(SWIFT_MEDIA_FRAMEWORK)

#import "PlaybackSessionInterfaceSwiftMedia.h"
#import "WebKit-Swift.h"
#import <WebCore/VideoPresentationModel.h>
#import <WebCore/WebAVPlayerLayer.h>
#import <wtf/BlockPtr.h>
#import <wtf/RunLoop.h>
#import <wtf/TZoneMallocInlines.h>

#import <AppKit/AppKit.h>

using Experience = WebKit::VideoPresentationInterfaceSwiftMedia::Experience;
using WebCore::HTMLMediaElementEnums;

static Experience experienceForMode(HTMLMediaElementEnums::VideoFullscreenMode mode)
{
    // Picture in Picture wins when both bits are set, as it does for the existing interfaces.
    if (mode & HTMLMediaElementEnums::VideoFullscreenModePictureInPicture)
        return Experience::PictureInPicture;
    if (mode & HTMLMediaElementEnums::VideoFullscreenModeStandard)
        return Experience::Fullscreen;
    return Experience::None;
}

namespace WebKit {

WTF_MAKE_TZONE_ALLOCATED_IMPL(VideoPresentationInterfaceSwiftMedia);

Ref<VideoPresentationInterfaceSwiftMedia> VideoPresentationInterfaceSwiftMedia::create(PlaybackSessionInterfaceSwiftMedia& playbackSessionInterface)
{
    Ref interface = adoptRef(*new VideoPresentationInterfaceSwiftMedia(playbackSessionInterface));
    // The session retains the interface it reports to, which can't happen before the interface is adopted.
    interface->session().attachPresentationInterface(interface.ptr());
    return interface;
}

VideoPresentationInterfaceSwiftMedia::VideoPresentationInterfaceSwiftMedia(PlaybackSessionInterfaceSwiftMedia& playbackSessionInterface)
    : VideoPresentationInterfaceCocoa { playbackSessionInterface }
{
}

VideoPresentationInterfaceSwiftMedia::~VideoPresentationInterfaceSwiftMedia() = default;

WebPlaybackSession& VideoPresentationInterfaceSwiftMedia::session() const
{
    // The managers pick both interfaces from the same preference, so the playback interface is always the SwiftMedia one.
    return downcast<PlaybackSessionInterfaceSwiftMedia>(playbackSessionInterface()).playbackSession();
}

void VideoPresentationInterfaceSwiftMedia::setupFullscreen(const WebCore::IntRect& initialRectInWindow, NSWindow *parentWindow, HTMLMediaElementEnums::VideoFullscreenMode mode, bool allowsPictureInPicturePlayback, bool)
{
    ALWAYS_LOG_IF_POSSIBLE(LOGIDENTIFIER, "mode: ", static_cast<unsigned>(mode), ", allowsPictureInPicture: ", allowsPictureInPicturePlayback);
    NSView *contentView = parentWindow.contentView;
    setMode(mode, WebCore::VideoPresentationModel::ShouldNotifyMediaElement::No);
    setUp(WebCore::FloatRect { [contentView convertRect:(NSRect)initialRectInWindow fromView:nil] }, contentView, allowsPictureInPicturePlayback);
}

void VideoPresentationInterfaceSwiftMedia::setUp(const WebCore::FloatRect& rectInParentView, NSView *parentView, bool allowsPictureInPicture)
{
    ensurePlayerLayer();

    auto& session = this->session();
    session.videoDimensionsChanged(m_videoDimensions.width(), m_videoDimensions.height());
    session.allowsPictureInPictureChanged(allowsPictureInPicture);
    // FIXME: <rdar://193887951> MediaView can't take a client's renderer yet, so this layer isn't shown.
    session.videoLayerChanged(m_playerLayer.get());

    // MediaView only runs, and can open its fullscreen and Picture in Picture windows, from inside a view hierarchy, so park it over the element, transparent and ignoring clicks.
    NSView *parkingView = session.parkingViewForHosting();
    if (parkingView.superview != parentView)
        [parentView addSubview:parkingView];
    parkingView.frame = rectInParentView;

    RunLoop::mainSingleton().dispatch([protectedThis = Ref { *this }] {
        if (RefPtr model = protectedThis->videoPresentationModel()) {
            model->setRequiresTextTrackRepresentation(true);
            // The web process moves the video layer into the hosting context when it hears this, and then the manager calls enterFullscreen().
            model->didSetupFullscreen();
        }
    });
}

void VideoPresentationInterfaceSwiftMedia::ensurePlayerLayer()
{
    if (m_playerLayer)
        return;

    RetainPtr<NSView> layerHostView = this->layerHostView();
    m_playerLayer = playerLayer();
    if (!m_playerLayer) {
        m_playerLayer = adoptNS([[WebAVPlayerLayer alloc] init]);
        [m_playerLayer setVideoSublayer:[layerHostView layer]];
        if (![[layerHostView layer] superlayer])
            [m_playerLayer addSublayer:[layerHostView layer]];
        setPlayerLayer(RetainPtr { m_playerLayer });
    }
    [m_playerLayer setPresentationModel:videoPresentationModel().get()];
    [m_playerLayer setCaptionsLayer:captionsLayer()];
}

void VideoPresentationInterfaceSwiftMedia::transition(Experience experience, CompletionHandler<void(bool)>&& completionHandler)
{
    auto requestID = ++m_nextTransitionRequestID;
    m_transitionCompletions.add(requestID, WTF::move(completionHandler));
    session().transition(static_cast<uint8_t>(experience), requestID);
}

void VideoPresentationInterfaceSwiftMedia::transitionCompleted(uint64_t requestID, bool success)
{
    if (auto completionHandler = m_transitionCompletions.take(requestID))
        completionHandler(success);
}

void VideoPresentationInterfaceSwiftMedia::enterFullscreen()
{
    RefPtr model = videoPresentationModel();
    auto experience = experienceForMode(mode());
    ALWAYS_LOG_IF_POSSIBLE(LOGIDENTIFIER, "mode: ", static_cast<unsigned>(mode()), ", experience: ", static_cast<int>(experience));
    playbackSessionInterface().startObservingNowPlayingMetadata();

    if (experience == Experience::PictureInPicture) {
        if (model)
            model->willEnterPictureInPicture();
        transition(experience, [model](bool success) {
            if (!model)
                return;
            if (success)
                model->didEnterPictureInPicture();
            else
                model->failedToEnterPictureInPicture();
        });
        return;
    }

    transition(experience, [model, weakThis = ThreadSafeWeakPtr { *this }](bool success) {
        if (!model)
            return;
        if (!success) {
            model->failedToEnterFullscreen();
            return;
        }
        RefPtr protectedThis = weakThis.get();
        model->didEnterFullscreen(WebCore::FloatSize { [protectedThis ? protectedThis->m_playerLayer.get() : nil bounds].size });
    });
}

bool VideoPresentationInterfaceSwiftMedia::exitFullscreen(const WebCore::IntRect&, NSWindow *)
{
    exitToNone();
    return true;
}

void VideoPresentationInterfaceSwiftMedia::preparedToReturnToInline(bool, const WebCore::IntRect&, NSWindow *)
{
}

void VideoPresentationInterfaceSwiftMedia::exitToNone()
{
    RefPtr model = videoPresentationModel();
    // From the mode rather than MediaView's experience: when the user closed Picture in Picture in MediaView, MediaView is already at None by the time the web process asks to exit.
    bool wasInPictureInPicture = hasMode(HTMLMediaElementEnums::VideoFullscreenModePictureInPicture);
    ALWAYS_LOG_IF_POSSIBLE(LOGIDENTIFIER, "mode: ", static_cast<unsigned>(mode()), ", wasInPictureInPicture: ", wasInPictureInPicture);
    playbackSessionInterface().stopObservingNowPlayingMetadata();

    if (model) {
        if (wasInPictureInPicture)
            model->willExitPictureInPicture();
        else
            model->willExitFullscreen();
    }

    // FIXME: <rdar://193888282> MediaView ignores the final rect and returns to its own slot.
    transition(Experience::None, [model, wasInPictureInPicture](bool success) {
        if (!model)
            return;
        if (wasInPictureInPicture)
            model->didExitPictureInPicture();
        model->didExitFullscreen();
    });
}

void VideoPresentationInterfaceSwiftMedia::exitFullscreenWithoutAnimationToMode(HTMLMediaElementEnums::VideoFullscreenMode toMode)
{
    // FIXME: <rdar://193888282> MediaView can't change experience without animating, which this call needs for a video that lost its track or a page that is going away.
    transition(experienceForMode(toMode), [](bool) { });
}

void VideoPresentationInterfaceSwiftMedia::didTransition(uint8_t, uint8_t toExperience, bool userInitiated, bool success)
{
    auto to = static_cast<Experience>(toExperience);
    ALWAYS_LOG_IF_POSSIBLE(LOGIDENTIFIER, "to: ", static_cast<int>(to), ", userInitiated: ", userInitiated, ", success: ", success);
    if (!userInitiated || !success)
        return;

    RefPtr model = videoPresentationModel();
    if (!model)
        return;

    // The user changed experience in MediaView, so ask the web process for the matching mode, as VideoPresentationInterfaceMac::requestHideAndExitPiP does. It comes back as enterFullscreen or exitFullscreen, which find MediaView already there.
    auto newMode = mode() & ~(HTMLMediaElementEnums::VideoFullscreenModeStandard | HTMLMediaElementEnums::VideoFullscreenModePictureInPicture);
    if (to == Experience::Fullscreen)
        newMode |= HTMLMediaElementEnums::VideoFullscreenModeStandard;
    else if (to == Experience::PictureInPicture)
        newMode |= HTMLMediaElementEnums::VideoFullscreenModePictureInPicture;
    model->requestFullscreenMode(newMode);
}

void VideoPresentationInterfaceSwiftMedia::cleanupFullscreen()
{
    session().videoLayerChanged(nil);
    // The parking view stays where it is until invalidate(): taking MediaView out of the window and putting it back between presentations risks losing its state.

    if (RefPtr model = videoPresentationModel())
        model->setRequiresTextTrackRepresentation(false);

    [m_playerLayer setPresentationModel:nullptr];
    m_playerLayer = nil;
    clearMode(mode(), WebCore::VideoPresentationModel::ShouldNotifyMediaElement::No);
    if (RefPtr model = videoPresentationModel())
        model->didCleanupFullscreen();
}

void VideoPresentationInterfaceSwiftMedia::invalidate()
{
    cleanupFullscreen();
    [session().parkingViewForHosting() removeFromSuperview];
    setVideoPresentationModel(nullptr);

    // The session retains this interface, so it has to let go.
    session().detachPresentationInterface();
    for (auto& completionHandler : std::exchange(m_transitionCompletions, { }).values())
        completionHandler(false);
}

void VideoPresentationInterfaceSwiftMedia::videoDimensionsChanged(const WebCore::FloatSize& videoDimensions)
{
    // Zero while switching from one video to another.
    if (videoDimensions.isZero())
        return;
    m_videoDimensions = videoDimensions;
    session().videoDimensionsChanged(videoDimensions.width(), videoDimensions.height());
}

void VideoPresentationInterfaceSwiftMedia::hasVideoChanged(bool hasVideo)
{
    if (!hasVideo && mode() != HTMLMediaElementEnums::VideoFullscreenModeNone)
        exitFullscreenWithoutAnimationToMode(HTMLMediaElementEnums::VideoFullscreenModeNone);
}

bool VideoPresentationInterfaceSwiftMedia::isPlayingVideoInPictureInPicture() const
{
    CheckedPtr model = playbackSessionModel();
    return session().reachedExperienceRawValue() == static_cast<uint8_t>(Experience::PictureInPicture) && model && model->isPlaying();
}

void VideoPresentationInterfaceSwiftMedia::captionInsetsDidChange(double top, double leading, double bottom, double trailing)
{
    [m_playerLayer setLegibleContentInsets:NSEdgeInsetsMake(top, leading, bottom, trailing)];
}

void VideoPresentationInterfaceSwiftMedia::showCaptionStylePreview(NSString *profileIDString)
{
    String profileID { profileIDString };
#if ENABLE(MEDIA_CONTROLS_CONTEXT_MENUS)
    RefPtr model = videoPresentationModel();
    if (!model)
        return;

    if (profileID.isEmpty())
        model->requestHideCaptionDisplaySettingsPreview();
    else
        model->requestShowCaptionDisplaySettingsPreview(profileID);
#else
    UNUSED_PARAM(profileID);
#endif
}

} // namespace WebKit

#endif // HAVE(SWIFT_MEDIA_FRAMEWORK)
