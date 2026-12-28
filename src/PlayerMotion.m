#import "Native.h"

// Keep a very small, soft color sample from the current artwork. The full
// source never goes through a blur filter on the display link.
@interface ANPalette : NSView
@property NSImage *colors;
@end
@implementation ANPalette
- (BOOL)isFlipped {
    return YES;
}
- (NSView *)hitTest:(NSPoint)pt {
    return nil;
}
- (void)drawRect:(NSRect)dirty {
    [[NSColor colorWithWhite:.08 alpha:.92] setFill];
    NSRectFill(self.bounds);
    if (_colors) {
        [_colors drawInRect:NSInsetRect(self.bounds, -32, -32)
                   fromRect:NSZeroRect
                  operation:NSCompositingOperationSourceOver
                   fraction:.46
             respectFlipped:YES
                      hints:@{NSImageHintInterpolation : @(NSImageInterpolationHigh)}];
    }
    [[[NSGradient alloc] initWithStartingColor:[NSColor colorWithWhite:0 alpha:.08]
                                   endingColor:[NSColor colorWithWhite:0 alpha:.46]] drawInRect:self.bounds
                                                                                          angle:90];
}
@end
NSView *SongBackdrop(ANPane *p, NSRect frame) {
    NSImage *art = PaneMusic(p)[@"art"] ?: (PlaybackState(p) == A.data ? A.art : nil);
    ANPalette *background = [[ANPalette alloc] initWithFrame:frame];
    background.identifier = @"palette";
    if (art) {
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                                                                        pixelsWide:4
                                                                        pixelsHigh:4
                                                                     bitsPerSample:8
                                                                   samplesPerPixel:4
                                                                          hasAlpha:YES
                                                                          isPlanar:NO
                                                                    colorSpaceName:NSDeviceRGBColorSpace
                                                                       bytesPerRow:0
                                                                      bitsPerPixel:0];
        [NSGraphicsContext saveGraphicsState];
        NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
        NSGraphicsContext.currentContext.imageInterpolation = NSImageInterpolationHigh;
        [art drawInRect:NSMakeRect(0, 0, 4, 4)];
        [NSGraphicsContext restoreGraphicsState];
        background.colors = [[NSImage alloc] initWithSize:NSMakeSize(4, 4)];
        [background.colors addRepresentation:rep];
    }
    return background;
}

// Both endpoints come from the Blood layout. Keep the destination's real
// controls alive, including the seek slider and the scrollable lyric document.
@interface ANPlayerMotion : NSObject
@property(weak) ANPane *pane;
@property CADisplayLink *link;
@property BOOL preparing, retract;
@property NSRect start, end, oldArt, newArt, oldTrack, newTrack;
@property double fraction, startFraction, began;
@property NSArray<NSView *> *views;
@property NSMutableArray<NSValue *> *from, *to;
@property NSMutableIndexSet *incoming, *outgoing;
@property NSDictionary *previous;
- (void)move:(double)t;
- (void)finish;
@end

static CGFloat Blend(CGFloat a, CGFloat b, CGFloat t) {
    return a + (b - a) * t;
}
static NSRect Between(NSRect a, NSRect b, CGFloat t) {
    return NSMakeRect(round(Blend(a.origin.x, b.origin.x, t)), round(Blend(a.origin.y, b.origin.y, t)),
                      round(Blend(a.size.width, b.size.width, t)),
                      round(Blend(a.size.height, b.size.height, t)));
}
static NSString *Part(NSView *v) {
    return [v isKindOfClass:NSScrollView.class] ? @"words" : v.identifier ?: @"";
}

@implementation ANPlayerMotion
- (void)prepare:(ANPane *)pane {
    _pane = pane;
    _start = pane.window.frame;
    NSMutableDictionary<NSString *, NSView *> *source = [NSMutableDictionary dictionary];
    for (NSView *v in pane.container.subviews)
        if (Part(v).length)
            source[Part(v)] = v;
    pane.songMotion = self;
    _preparing = YES;
    [pane render];
    _preparing = NO;
    _end = _start;
    _end.size = pane.target;
    NSRect safe = (pane.window.screen ?: pane.display).visibleFrame;
    _end.origin.y = MAX(NSMinY(safe), MIN(_start.origin.y, NSMaxY(safe) - _end.size.height));
    _end.origin.x = MAX(NSMinX(safe), MIN(_start.origin.x, NSMaxX(safe) - _end.size.width));
    _from = [NSMutableArray array];
    _to = [NSMutableArray array];
    _incoming = [NSMutableIndexSet indexSet];
    _outgoing = [NSMutableIndexSet indexSet];
    NSMutableArray *parts = [pane.container.subviews mutableCopy];
    for (NSView *v in parts) {
        NSString *key = Part(v);
        NSView *old = source[key];
        NSRect start = old ? old.frame : v.frame;
        if (!old) {
            [_incoming addIndex:_to.count];
            if ([key isEqual:@"words"])
                start.origin.y += 20;
        }
        if ([key isEqual:@"cover"]) {
            _oldArt = start;
            _newArt = v.frame;
        } else if ([key isEqual:@"progress"]) {
            _oldTrack = start;
            _newTrack = v.frame;
        }
        [_from addObject:[NSValue valueWithRect:start]];
        [_to addObject:[NSValue valueWithRect:v.frame]];
        [source removeObjectForKey:key];
    }
    // Retain only the outgoing background and lyric document. Never leave
    // invisible actions from the previous view available for clicks.
    for (NSString *key in @[ @"words", @"palette" ]) {
        NSView *old = source[key];
        if (!old)
            continue;
        [pane.container addSubview:old positioned:NSWindowBelow relativeTo:nil];
        [_outgoing addIndex:parts.count];
        [parts addObject:old];
        [_from addObject:[NSValue valueWithRect:old.frame]];
        [_to addObject:[NSValue valueWithRect:old.frame]];
        if ([key isEqual:@"palette"])
            pane.container.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    }
    _views = parts;
    [self move:0];
}
- (void)move:(double)t {
    ANPane *p = _pane;
    if (!p || p.songMotion != self)
        return;
    _fraction = MAX(0, MIN(1, t));
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    NSRect window = Between(_start, _end, _fraction);
    if (!NSEqualRects(window, p.window.frame)) {
        [p.window setFrame:window display:NO];
        UpdateOutline(p);
    }
    if (!NSEqualSizes(p.container.frame.size, window.size))
        [p.container setFrameSize:window.size];
    NSRect art = Between(_oldArt, _newArt, _fraction);
    NSRect track = Between(_oldTrack, _newTrack, _fraction);
    for (NSUInteger i = 0; i < _views.count; i++) {
        NSView *view = _views[i];
        NSString *key = Part(view);
        NSRect a = _from[i].rectValue, b = _to[i].rectValue;
        CGFloat opacity = 1;
        NSRect r = Between(a, b, _fraction);
        BOOL entering = [_incoming containsIndex:i], leaving = [_outgoing containsIndex:i];
        if (entering || leaving) {
            double visibility = entering ? _fraction : 1 - _fraction;
            opacity = MAX(0, MIN(1, (visibility - .45) / .50));
            if ([key isEqual:@"palette"]) {
                opacity = visibility;
                r.size = window.size;
            } else if ([key isEqual:@"words"]) {
                r.origin.y = MAX(r.origin.y, NSMaxY(art) + 14);
                // A line cannot slide under the seek bar during a slow drag.
                r.size.height = MAX(1, MIN(NSHeight(r), NSMinY(track) - NSMinY(r) - 60));
                opacity *= MAX(0, MIN(1, (NSHeight(r) - 48) / 104));
            } else if ([key isEqual:@"lyricSearch"] || [key isEqual:@"lyricFile"]) {
                r.origin.y = NSMinY(track) - 52;
                opacity *= MAX(0, MIN(1, (NSMinY(r) - NSMaxY(art) - 8) / 28));
            }
        } else if ([key isEqual:@"title"] || [key isEqual:@"muted"] || [key isEqual:@"like"] ||
                   [key isEqual:@"more"] || [key isEqual:@"close"] || [key isEqual:@"find:youtube"]) {
            // Hide the label only while it changes sides of the moving cover.
            BOOL target = _fraction >= .5;
            NSRect anchor = target ? _newArt : _oldArt;
            if (fabs(NSMinY(a) - NSMinY(b)) > 100) {
                r = target ? b : a;
                if (([key isEqual:@"find:youtube"] || [key isEqual:@"more"]) && r.origin.y > 160) {
                    r.origin.y = NSHeight(window) - (NSWidth(anchor) == 432 ? 66 : 48);
                    opacity = MAX(0, (fabs(_fraction - .5) - .25) * 4);
                } else if (NSWidth(anchor) > 120) {
                    r.origin.y += NSMinY(track) - NSMinY(target ? _newTrack : _oldTrack);
                    if (NSWidth(anchor) == 432 && ([key isEqual:@"title"] || [key isEqual:@"muted"]))
                        r.origin.y = NSMaxY(art) + NSMinY(target ? b : a) - NSMaxY(anchor);
                    opacity = NSWidth(anchor) == 432 ? MAX(0, MIN(1, (fabs(_fraction - .5) - .16) * 3))
                                                       : MAX(0, MIN(1, (NSMinY(track) - NSMaxY(art) - 52) / 12));
                } else {
                    CGFloat growth = MAX(0, NSWidth(art) - NSWidth(anchor));
                    opacity = MAX(0, 1 - growth / 46);
                    if ([key isEqual:@"title"] || [key isEqual:@"muted"]) {
                        r.origin.x += growth;
                        r.size.width = MAX(1, r.size.width - growth);
                    }
                }
            }
        }
        if (!NSEqualRects(r, view.frame))
            view.frame = r;
        if (view.alphaValue != opacity)
            view.alphaValue = opacity;
    }
    [CATransaction commit];
}
- (void)finish {
    [_link invalidate];
    _link = nil;
    ANPane *p = _pane;
    if (!p || p.songMotion != self)
        return;
    [self move:_retract ? 0 : 1];
    for (NSUInteger i = _outgoing.firstIndex; i != NSNotFound; i = [_outgoing indexGreaterThanIndex:i])
        [_views[i] removeFromSuperview];
    if (![p.state[@"lyricsOpen"] boolValue] && !(On(@"fullArtwork") && [p.state[@"coverOpen"] boolValue]))
        p.container.appearance = nil;
    NSDictionary *restore = _retract ? _previous : nil;
    p.songMotion = nil;
    if (restore) {
        [p.state addEntriesFromDictionary:restore];
        [p render];
    }
}
- (void)step:(CADisplayLink *)link {
    if (!_pane || !_pane.window.isVisible || A.locked) {
        [self finish];
        return;
    }
    double t = MAX(0, (link.targetTimestamp - _began) / (_retract ? .22 : .40));
    // Critical damping with a normalized endpoint. No second bounce at rest.
    double u = (1 - (1 + 7 * t) * exp(-7 * t)) / (1 - 8 * exp(-7));
    [self move:Blend(_startFraction, _retract ? 0 : 1, MIN(1, u))];
    if (t >= 1)
        [self finish];
}
- (void)settle:(BOOL)retract {
    _retract = retract;
    _startFraction = _fraction;
    _began = CACurrentMediaTime();
    _link = [(_pane.window.screen ?: _pane.display) displayLinkWithTarget:self selector:@selector(step:)];
    [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}
@end

BOOL PreparingSong(ANPane *pane) {
    return pane.songMotion.preparing;
}
void StopPlayerMotion(ANPane *pane) {
    [pane.songMotion finish];
}

static BOOL Expanded(ANPane *p) {
    return [p.state[@"coverOpen"] boolValue] || [p.state[@"lyricsOpen"] boolValue];
}
static BOOL AnimateSong(void) {
    return On(@"motion") && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
}
static ANPlayerMotion *BeginSong(ANPane *p, NSString *key) {
    StopPlayerMotion(p);
    BOOL cover = [p.state[@"coverOpen"] boolValue], words = [p.state[@"lyricsOpen"] boolValue];
    NSDictionary *old = @{@"coverOpen" : @(cover), @"lyricsOpen" : @(words)};
    if ([key isEqual:@"pullSong"]) {
        if (cover || words) {
            cover = words = NO;
        } else {
            PrepareLyricsFor(p);
            words = HasPaneLyrics(p);
            cover = !words;
        }
    } else if ([key isEqual:@"cover"]) {
        cover = words || !cover;
        words = NO;
    } else {
        words = !words;
        if (words)
            PrepareLyricsFor(p);
    }
    p.state[@"coverOpen"] = @(cover);
    p.state[@"lyricsOpen"] = @(words);
    if (!AnimateSong() || !p.window.isVisible) {
        [p render];
        return nil;
    }
    ANPlayerMotion *motion = [ANPlayerMotion new];
    motion.previous = old;
    [motion prepare:p];
    return motion;
}
BOOL SongAction(ANPane *p, NSString *key) {
    if (!([key isEqual:@"pullSong"] || [key isEqual:@"cover"] || [key isEqual:@"lyrics"]) ||
        ![p.state[@"kind"] isEqual:@"detail"] || ![p.state[@"page"] isEqual:@"home"] ||
        [p.state[@"videoOpen"] boolValue] || [PaneMusic(p)[@"isVideo"] boolValue] ||
        ([PaneMusic(p)[@"embedded"] boolValue] && ![PaneMusic(p)[@"musicPage"] boolValue]))
        return NO;
    [BeginSong(p, key) settle:NO];
    return YES;
}
void DragSong(ANPane *p, NSString *key, NSEvent *event) {
    NSWindow *window = p.window;
    NSPoint origin = DragPoint(event);
    ANPlayerMotion *motion = nil;
    NSInteger direction = 0;
    BOOL released = NO;
    NSString *deferred = nil;
    CGFloat distance = 0;
    p.holding = YES;
    while (window.isVisible && !A.locked) {
        NSEvent *next = [window nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp];
        if (!next)
            break;
        released = next.type == NSEventTypeLeftMouseUp;
        NSPoint point = DragPoint(next);
        CGFloat dy = point.y - origin.y;
        if (!direction && !released && fabs(dy) >= 4) {
            direction = dy > 0 ? 1 : -1;
            BOOL tall = Expanded(p);
            NSString *action = tall ? @"pullSong" : key;
            if (tall && direction > 0 && ![p.state[@"lyricsOpen"] boolValue])
                action = @"lyrics";
            if (!AnimateSong()) {
                deferred = action;
                continue;
            }
            motion = BeginSong(p, action);
            if (!motion)
                break;
            // If there is room, dragging down from the thumbnail keeps the top fixed.
            if (!tall && direction < 0) {
                NSRect end = motion.end;
                NSRect safe = (window.screen ?: p.display).visibleFrame;
                end.origin.y = MAX(NSMinY(safe), NSMaxY(motion.start) - NSHeight(end));
                motion.end = end;
            }
        }
        distance = MAX(0, direction * dy);
        if (motion && p.songMotion == motion) {
            [motion move:distance / MAX(160, fabs(NSHeight(motion.end) - NSHeight(motion.start)))];
        }
        if (released)
            break;
    }
    p.holding = NO;
    if (motion && p.songMotion == motion)
        [motion settle:!released || distance < 22];
    else if (released && !A.locked) {
        if (deferred && distance >= 22)
            [p act:deferred];
        else if (!direction)
            [p act:key];
    }
}
