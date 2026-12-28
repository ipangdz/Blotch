#import "Native.h"
#import <AVFoundation/AVFoundation.h>
#import <ImageIO/ImageIO.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>

// One visual feed for the selected media. The source remains the only player.
// Expansion can request frames from the connected tab or show artwork.
// Only the explicit window command may ask macOS for screen sharing.
@interface ANVideoView : NSView <SCContentSharingPickerObserver, SCStreamDelegate, SCStreamOutput>
@property(weak) ANPane *pane;
@property NSString *key, *frameID;
@property NSUInteger pending;
@property double sent;
@property NSTimer *clock;
@property BOOL choosing, ready;
@property SCStream *stream;
@property AVSampleBufferDisplayLayer *surface;
@property NSPoint anchor;
@property CAShapeLayer *selection;
- (void)poll;
- (void)requestFrame;
@end
static ANVideoView *preview;
static NSUInteger serial;

void StopVideo(ANPane *pane) {
    ANVideoView *v = preview;
    if (!v || (pane && pane != v.pane))
        return;
    preview = nil;
    [v.clock invalidate];
    v.clock = nil;
    v.pending = 0;
    if (v.choosing && !A.testing) {
        SCContentSharingPicker *picker = SCContentSharingPicker.sharedPicker;
        [picker removeObserver:v];
        picker.active = NO;
    }
    if (v.stream) {
        [v.stream removeStreamOutput:v type:SCStreamOutputTypeScreen error:nil];
        [v.stream stopCaptureWithCompletionHandler:nil];
        v.stream = nil;
        [v.surface.sampleBufferRenderer flush];
    }
    [v removeFromSuperview];
    v.pane.state[@"videoOpen"] = @NO;
    [v.pane.state removeObjectForKey:@"videoStill"];
}
void VideoMediaChanged(void) {
    if (!preview)
        return;
    if (![preview.key isEqual:PlaybackKey()]) {
        StopVideo(nil);
        return;
    }
    // Pausing leaves the final image in place. Seek or resume wakes the
    // extension only when the selected player publishes a new position.
    if (preview.frameID.length && !preview.choosing && !preview.clock) {
        [preview poll];
        [preview requestFrame];
    }
}
NSView *VideoSurface(ANPane *pane, NSRect frame) {
    if (preview.pane != pane || !preview.ready)
        return nil;
    preview.frame = frame;
    return preview;
}

@implementation ANVideoView
- (void)fail:(NSString *)message {
    if (self != preview)
        return;
    ANPane *pane = self.pane;
    StopVideo(pane);
    if (message.length)
        [pane warn:message];
    else
        [pane render];
}
- (void)showArtwork {
    if (self != preview)
        return;
    [_clock invalidate];
    _clock = nil;
    _pending = 0;
    _frameID = nil;
    _pane.state[@"videoStill"] = @YES;
    _pane.state[@"videoOpen"] = @YES;
    _pane.state[@"lyricsOpen"] = @NO;
    [_pane render];
}
- (void)showFrame {
    if (_ready)
        return;
    _ready = YES;
    _pane.state[@"videoOpen"] = @YES;
    _pane.state[@"lyricsOpen"] = @NO;
    [_pane render];
}
- (void)startWindow:(SCContentFilter *)filter {
    if (self != preview || A.locked || _stream || filter.style != SCShareableContentStyleWindow) {
        [self fail:@"Choose a single video window."];
        return;
    }
    _surface = [AVSampleBufferDisplayLayer layer];
    _surface.frame = self.bounds;
    _surface.videoGravity = AVLayerVideoGravityResizeAspect;
    [self.layer addSublayer:_surface];
    self.toolTip = @"Drag to crop the video. Double-click to reset.";
    SCStreamConfiguration *cfg = [SCStreamConfiguration new];
    cfg.capturesAudio = NO;
    cfg.captureMicrophone = NO;
    cfg.showsCursor = NO;
    cfg.ignoreShadowsSingleWindow = YES;
    cfg.preservesAspectRatio = YES;
    cfg.scalesToFit = YES;
    cfg.queueDepth = 3;
    cfg.minimumFrameInterval = CMTimeMake(1, 24);
    cfg.width = 960;
    cfg.height = 540;
    _stream = [[SCStream alloc] initWithFilter:filter configuration:cfg delegate:self];
    if (![_stream addStreamOutput:self
                             type:SCStreamOutputTypeScreen
               sampleHandlerQueue:dispatch_get_main_queue()
                            error:nil]) {
        [self fail:@"Video preview unavailable."];
        return;
    }
    SCStream *started = _stream;
    [_stream startCaptureWithCompletionHandler:^(NSError *error) {
        Later(0, ^{
            if (self != preview)
                [started stopCaptureWithCompletionHandler:nil];
            else if (error)
                [self fail:@"Could not show this window."];
        });
    }];
    Later(4, ^{
        if (!self.ready)
            [self fail:@"No video frames received."];
    });
}
- (void)stream:(SCStream *)stream
    didOutputSampleBuffer:(CMSampleBufferRef)sample
                   ofType:(SCStreamOutputType)type {
    if (self != preview || stream != _stream || A.locked || type != SCStreamOutputTypeScreen ||
        !CMSampleBufferIsValid(sample) || !CMSampleBufferGetImageBuffer(sample))
        return;
    AVSampleBufferVideoRenderer *renderer = _surface.sampleBufferRenderer;
    if (renderer.requiresFlushToResumeDecoding)
        [renderer flush];
    if (!renderer.readyForMoreMediaData)
        return;
    [renderer enqueueSampleBuffer:sample];
    [self showFrame];
}
- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error {
    Later(0, ^{
        if (self.stream == stream)
            [self fail:nil];
    });
}
- (void)chooseWindow {
    if (self != preview || _choosing)
        return;
    [_clock invalidate];
    _clock = nil;
    _pending = 0;
    _choosing = YES;
    if (A.testing)
        return; // The probe supplies only a window it owns.
    SCContentSharingPickerConfiguration *cfg = [SCContentSharingPickerConfiguration new];
    cfg.allowedPickerModes = SCContentSharingPickerModeSingleWindow;
    cfg.excludedBundleIDs = @[ NSBundle.mainBundle.bundleIdentifier ];
    cfg.allowsChangingSelectedContent = NO;
    SCContentSharingPicker *picker = SCContentSharingPicker.sharedPicker;
    picker.defaultConfiguration = cfg;
    [picker addObserver:self];
    picker.active = YES;
    [picker presentPickerUsingContentStyle:SCShareableContentStyleWindow];
}
- (void)contentSharingPicker:(SCContentSharingPicker *)picker
         didUpdateWithFilter:(SCContentFilter *)filter
                   forStream:(SCStream *)stream {
    if (!stream)
        Later(0, ^{
            [self startWindow:filter];
        });
}
- (void)contentSharingPicker:(SCContentSharingPicker *)picker didCancelForStream:(SCStream *)stream {
    if (!stream)
        Later(0, ^{
            [self fail:nil];
        });
}
- (void)contentSharingPickerStartDidFailWithError:(NSError *)error {
    Later(0, ^{
        [self fail:@"Window selection unavailable."];
    });
}

// A user-selected browser window can include toolbars. Crop just this
// transient view, without taking a screenshot or writing video to disk.
- (void)setViewport:(NSRect)frame {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _surface.frame = frame;
    [CATransaction commit];
}
- (void)mouseDown:(NSEvent *)event {
    if (!_surface)
        return;
    if (event.clickCount > 1) {
        [self setViewport:self.bounds];
        return;
    }
    _anchor = [self convertPoint:event.locationInWindow fromView:nil];
}
- (NSRect)region:(NSEvent *)event {
    NSPoint end = [self convertPoint:event.locationInWindow fromView:nil];
    return NSIntersectionRect(self.bounds, NSMakeRect(MIN(end.x, _anchor.x), MIN(end.y, _anchor.y),
                                                      fabs(end.x - _anchor.x), fabs(end.y - _anchor.y)));
}
- (void)mouseDragged:(NSEvent *)event {
    if (!_surface)
        return;
    if (!_selection) {
        _selection = [CAShapeLayer layer];
        _selection.strokeColor = NSColor.whiteColor.CGColor;
        _selection.fillColor = [NSColor colorWithWhite:1 alpha:.12].CGColor;
        [self.layer addSublayer:_selection];
    }
    CGPathRef path = CGPathCreateWithRect([self region:event], NULL);
    _selection.path = path;
    CGPathRelease(path);
}
- (void)mouseUp:(NSEvent *)event {
    if (!_selection)
        return;
    [_selection removeFromSuperlayer];
    _selection = nil;
    NSRect r = [self region:event];
    if (r.size.width < 24 || r.size.height < 16)
        return;
    NSRect frame = _surface.frame;
    CGFloat zoom = MIN(NSWidth(self.bounds) / r.size.width, NSHeight(self.bounds) / r.size.height);
    if (frame.size.width * zoom > NSWidth(self.bounds) * 8)
        return;
    [self setViewport:NSMakeRect(NSMidX(self.bounds) + (frame.origin.x - NSMidX(r)) * zoom,
                                 NSMidY(self.bounds) + (frame.origin.y - NSMidY(r)) * zoom,
                                 frame.size.width * zoom, frame.size.height * zoom)];
}

- (void)requestFrame {
    if (preview != self || _choosing || A.locked)
        return;
    if (!_pane.window.isVisible || ![_pane.state[@"page"] isEqual:@"home"]) {
        [self fail:nil];
        return;
    }
    if (_pending) {
        if (CACurrentMediaTime() - _sent > 2)
            [self showArtwork];
        return;
    }
    _pending = ++serial;
    _sent = CACurrentMediaTime();
    if (!RequestBrowserFrame(_frameID, _pending))
        [self showArtwork];
}
- (void)poll {
    [_clock invalidate];
    _clock = [NSTimer scheduledTimerWithTimeInterval:1. / 24
                                              target:self
                                            selector:@selector(requestFrame)
                                            userInfo:nil
                                             repeats:YES];
}
@end

void AcceptBrowserFrame(NSDictionary *packet) {
    ANVideoView *v = preview;
    if (!v.pending || ![packet[@"preview"] isEqual:@(v.pending)] || ![packet[@"mediaID"] isEqual:v.frameID] ||
        ![v.key isEqual:PlaybackKey()] || A.locked)
        return;
    v.pending = 0;
    NSString *encoded = String(packet[@"jpeg"]);
    NSData *data =
        encoded.length <= 62000 ? [[NSData alloc] initWithBase64EncodedString:encoded options:0] : nil;
    CGImageSourceRef source = data.length ? CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL) : NULL;
    CGImageRef image = NULL;
    if (source) {
        if ([(__bridge NSString *)CGImageSourceGetType(source) isEqual:@"public.jpeg"]) {
            NSDictionary *info = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
            if ([info[(id)kCGImagePropertyPixelWidth] unsignedIntegerValue] <= 704 &&
                [info[(id)kCGImagePropertyPixelHeight] unsignedIntegerValue] <= 440)
                image = CGImageSourceCreateImageAtIndex(source, 0, NULL);
        }
        CFRelease(source);
    }
    if (!image) {
        [v showArtwork];
        return;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    v.layer.contents = (__bridge id)image;
    [CATransaction commit];
    CGImageRelease(image);
    [v showFrame];
    if (![A.data[@"music"][@"playing"] boolValue]) {
        [v.clock invalidate];
        v.clock = nil;
    }
}
BOOL VideoAction(ANPane *p, NSString *action) {
    BOOL picker = [action isEqual:@"videoWindow"];
    if (!picker && ![action isEqual:@"video"])
        return NO;
    if (A.locked || ![p.state[@"kind"] isEqual:@"detail"] || ![p.state[@"page"] isEqual:@"home"])
        return YES;
    if ([PaneMusic(p)[@"embedded"] boolValue]) {
        RevealYouTube();
        return YES;
    }
    ANPane *prior = preview.pane;
    if (prior) {
        StopVideo(prior);
        [prior render];
        if (prior == p && !picker)
            return YES;
    }
    NSDictionary *music = PaneMusic(p);
    if (![music[@"title"] length] || (!picker && ![music[@"isVideo"] boolValue]))
        return YES;
    ANVideoView *v = [[ANVideoView alloc] initWithFrame:NSMakeRect(0, 0, 392, 221)];
    v.pane = p;
    v.identifier = @"videoFrames";
    v.key = PlaybackKey();
    v.frameID = String(music[@"frameID"]);
    SurfaceCorners(v, ANRadiusSurface);
    v.layer.backgroundColor = NSColor.blackColor.CGColor;
    v.layer.contentsGravity = kCAGravityResizeAspect;
    v.accessibilityLabel = @"Video preview";
    preview = v;
    if (picker)
        [v chooseWindow];
    else if (!v.frameID.length)
        [v showArtwork];
    else {
        [v poll];
        [v requestFrame];
    }
    return YES;
}

#ifdef BLOTCH_PROBES
BOOL VideoWindowPending(void) {
    return preview.choosing;
}
// Isolated probe, limited to a window created by this test process.
void TestVideoWindow(NSWindow *window) {
    if (!A.testing || !preview.choosing || ![NSApp.windows containsObject:window])
        return;
    CGWindowID identifier = (CGWindowID)window.windowNumber;
    ANVideoView *target = preview;
    [SCShareableContent
        getCurrentProcessShareableContentWithCompletionHandler:^(SCShareableContent *content, NSError *error) {
            for (SCWindow *w in content.windows) {
                if (w.windowID != identifier || w.owningApplication.processID != getpid())
                    continue;
                SCContentFilter *filter = [[SCContentFilter alloc] initWithDesktopIndependentWindow:w];
                Later(0, ^{
                    [target startWindow:filter];
                });
                return;
            }
            puts("No test window in current process content");
        }];
}
#endif
