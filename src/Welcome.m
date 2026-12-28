#import "Native.h"
#import "Style.h"
#import <ServiceManagement/ServiceManagement.h>

// Older profiles always persisted brightness during launch. Preserve their
// glass, width and capture settings, including when upgrading through a DMG.
BOOL ShouldWelcome(NSUserDefaults *prefs) {
    if ([prefs boolForKey:@"didWelcome"])
        return NO;
    if (![prefs objectForKey:@"didWelcome"]) {
        if ([prefs objectForKey:@"brightness"]) {
            [prefs setBool:YES forKey:@"didWelcome"];
            return NO;
        }
        [prefs setBool:NO forKey:@"didWelcome"];
        [prefs setBool:NO forKey:@"waveform"];
        [prefs setObject:@"Medium" forKey:@"waveWidth"];
        [prefs setObject:@"Clear Glass" forKey:@"defaultMaterial"];
    }
    return YES;
}

ANPane *ShowWelcome(NSScreen *display) {
    ANPane *p = [A make:@"welcome" screen:display];
    if (!p.window.isVisible) {
        p.state[@"tourStep"] = @0;
        p.state[@"lightDesktop"] = @NO;
    }
    [p show];
    return p;
}

void PrepareWelcome(ANPane *p) {
    if (p.indexingSettings || A.testing)
        return;
    SMAppServiceStatus status = SMAppService.mainAppService.status;
    p.state[@"login"] = @(status == SMAppServiceStatusEnabled || status == SMAppServiceStatusRequiresApproval);
    if (status == SMAppServiceStatusRequiresApproval)
        p.state[@"loginNote"] = @"Allow Blotch in System Settings → General → Login Items.";
    else if (status == SMAppServiceStatusEnabled)
        [p.state removeObjectForKey:@"loginNote"];
}

void ToggleLogin(ANPane *p) {
    if (A.testing)
        return;
    [p.state removeObjectForKey:@"loginNote"];
    NSError *error = nil;
    SMAppService *service = SMAppService.mainAppService;
    BOOL ok = [p.state[@"login"] boolValue] ? [service unregisterAndReturnError:&error]
                                              : [service registerAndReturnError:&error];
    if (!ok)
        p.state[@"loginNote"] = @"Move Blotch to Applications and check Login Items in System Settings.";
    else if (service.status == SMAppServiceStatusRequiresApproval)
        [SMAppService openSystemSettingsLoginItems];
    [p render];
}

// Render sample data through the real Blood forms. No NSWindow, media
// subscription, background audio tap, library lookup or user data.
@interface ANPreviewPane : ANPane
@end
@implementation ANPreviewPane
- (void)sizeTo:(NSSize)size {
    self.target = size;
    self.canvas.frame = (NSRect){ NSZeroPoint, size };
    [self appear];
}
- (id)value:(NSString *)name {
    if ([name hasPrefix:@"pref."])
        return [super value:name];
    if ([name hasPrefix:@"music."])
        return self.state[@"music"][[name substringFromIndex:6]];
    return self.state[name];
}
@end

@interface ANDemo : NSView
@property ANPreviewPane *panel;
@end
@implementation ANDemo
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)point { return nil; }
@end

// Original artwork for the demo track. The same sleeve is used at both
// sizes so the preview looks like the same song when the panel collapses.
static NSImage *DemoArtwork(void) {
    static NSImage *art;
    if (!art)
        art = [NSImage imageWithSize:NSMakeSize(224, 224) flipped:YES drawingHandler:^BOOL(NSRect r) {
            [[NSColor colorWithSRGBRed:.80 green:.83 blue:.86 alpha:1] setFill];
            NSRectFill(r);
            [[NSColor colorWithSRGBRed:.96 green:.18 blue:.24 alpha:1] setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(64, 25, 96, 96)] fill];
            // Recurring contours of a mountain pass, like a screen print.
            for (int i = 0; i < 25; ++i) {
                NSBezierPath *ridge = [NSBezierPath bezierPath];
                for (int x = 0; x <= 224; ++x) {
                    double t = x / 224., valley = t - .55 + .19 * sin(i * .21);
                    double y = 78 + i * 6.2 + 38 * exp(-valley * valley * 21) +
                               10 * sin(t * 10 + i * .14) + 4 * sin(t * 22 - i * .18) +
                               1.9 * sin(t * 48 - i * .21) + .8 * cos(t * 92 + i * .58);
                    if (!x)
                        [ridge moveToPoint:NSMakePoint(x, y)];
                    else
                        [ridge lineToPoint:NSMakePoint(x, y)];
                }
                [ridge lineToPoint:NSMakePoint(224, 250)];
                [ridge lineToPoint:NSMakePoint(0, 250)];
                [ridge closePath];
                [[NSColor colorWithWhite:.07 alpha:1] setFill];
                [ridge fill];
                [[NSColor colorWithWhite:.94 alpha:1 - i * .031] setStroke];
                ridge.lineWidth = 1.8;
                [ridge stroke];
            }
            return YES;
        }];
    return art;
}

NSView *DemoPanel(ANPane *owner, NSRect frame, NSString *page, NSString *material, BOOL island) {
    BOOL expanded = [page isEqual:@"home"] || [page isEqual:@"tray"];
    BOOL bright = [page isEqual:@"bright"];
    BOOL card = [page isEqual:@"card"];
    ANDemo *box = [[ANDemo alloc] initWithFrame:frame];
    box.identifier = @"sample";
    [box setAccessibilityElement:NO];
    ANPreviewPane *p = [ANPreviewPane new];
    box.panel = p;
    p.display = owner.display;
    p.preview = YES;
    p.overlay = YES;
    p.state = [@{
        @"kind" : @"panel", @"page" : expanded ? page : @"home", @"expanded" : @(expanded),
        @"island" : @(island || expanded), @"cameraFree" : @YES, @"bar" : @34, @"style" : material,
        @"sampleLight" : @(bright || (card && [owner.state[@"lightDesktop"] boolValue])),
        @"music" : @{ @"playing" : @YES, @"elapsed" : @76, @"duration" : @218,
                      @"title" : expanded ? @"Midnight Drive" : island ? @"Midnight Drive in Tokyo" : @"Midnight Drive in New York City",
                      @"artist" : @"Blotch", @"app" : @"Music", @"art" : DemoArtwork(),
                      @"liked" : @YES, @"c1" : @YES, @"c2" : @YES, @"c4" : @YES, @"c5" : @YES }
    } mutableCopy];
    BuildRoot(p);
    ANPane *previous = C;
    C = p;
    an_render();
    C = previous;
    CGFloat zoom = expanded ? 1 : card ? .76 : 1.6;
    NSSize size = NSMakeSize(p.target.width * zoom, p.target.height * zoom);
    NSView *holder = [[ANDemo alloc] initWithFrame:NSMakeRect(round((NSWidth(frame) - size.width) / 2),
        !expanded && !island ? 0 : round((NSHeight(frame) - size.height) / 2), size.width, size.height)];
    holder.boundsSize = p.target;
    [holder addSubview:p.canvas];
    [box addSubview:holder];
    // This is an illustration. Its controls should never claim a mouse
    // event or appear in the keyboard or VoiceOver navigation order.
    for (NSView *v in p.container.subviews) {
        [v setAccessibilityElement:NO];
        if ([v isKindOfClass:NSControl.class])
            [(NSControl *)v setRefusesFirstResponder:YES];
    }
    return box;
}

// Draw the preview desktop once. The narrow highlights and grain remain
// stationary when the material or shape changes. No wallpaper access.
static NSImage *DesktopTexture(void) {
    static NSImage *image;
    if (image)
        return image;
    const NSInteger w = 1024, h = 448;
    NSBitmapImageRep *pixels = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:w pixelsHigh:h
        bitsPerSample:8 samplesPerPixel:3 hasAlpha:NO isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace
        bytesPerRow:0 bitsPerPixel:0];
    uint32_t seed = 123;
    for (int y = 0; y < h; ++y) {
        uint8_t *p = pixels.bitmapData + y * pixels.bytesPerRow;
        for (int x = 0; x < w; ++x) {
            double u = x / (double)w - .5, v = y / (double)h - .5;
            double d = (x - y * .92) / 156.0, f = d - floor(d);
            double stripe = f * (.28 + .68 * f) + .36 * exp(-200 * (1 - f));
            double light = .55 + .45 * cos(13 * u + 4 * v + 1.18 * floor(d));
            double mask = exp(-9 * u * u - 5.8 * v * v);
            seed = seed * 1664525 + 1013904223;
            double grain = (seed >> 24) / 255. - .5;
            double glow = mask * stripe * (.16 + light) * (1 + .42 * grain);
            double graphite = 10 + mask * 10 * stripe + grain * 3;
            *p++ = graphite + glow * 140;
            *p++ = graphite + glow * 7;
            *p++ = graphite + glow * 24 + 2;
        }
    }
    image = [[NSImage alloc] initWithSize:NSMakeSize(w, h)];
    [image addRepresentation:pixels];
    return image;
}

void DrawDesktop(NSRect r, BOOL light) {
    if (light) {
        // A cool, bright version of the same folded wallpaper.
        NSColor *pearl = [NSColor colorWithSRGBRed:.96 green:.98 blue:.98 alpha:1];
        NSColor *mist = [NSColor colorWithSRGBRed:.53 green:.63 blue:.71 alpha:1];
        NSGradient *band = [[NSGradient alloc] initWithStartingColor:mist endingColor:pearl];
        CGFloat pitch = NSWidth(r) * .275;
        [NSGraphicsContext saveGraphicsState];
        [NSBezierPath clipRect:r];
        for (CGFloat x = NSMinX(r) - NSHeight(r) - pitch; x < NSMaxX(r); x += pitch) {
            NSBezierPath *facet = [NSBezierPath bezierPath];
            [facet moveToPoint:NSMakePoint(x, NSMinY(r))];
            [facet relativeLineToPoint:NSMakePoint(pitch + 1, 0)];
            [facet relativeLineToPoint:NSMakePoint(NSHeight(r), NSHeight(r))];
            [facet relativeLineToPoint:NSMakePoint(-pitch - 1, 0)];
            [facet closePath];
            [band drawInBezierPath:facet angle:-45];
        }
        [NSGraphicsContext restoreGraphicsState];
    }
    [DesktopTexture() drawInRect:r fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
                        fraction:light ? .035 : 1 respectFlipped:YES hints:nil];
}

void DrawTourSky(NSRect r, NSInteger step, BOOL light) {
    NSColor *base = [NSColor colorWithSRGBRed:.047 green:.047 blue:.055 alpha:1];
    [base setFill];
    NSRectFill(r);
    if (step == 1 || step == 2) {
        NSRect desktop = NSMakeRect(72, 52, NSWidth(r) - 144, step == 1 ? 148 : 124);
        [NSGraphicsContext saveGraphicsState];
        [[NSBezierPath bezierPathWithRoundedRect:desktop xRadius:16 yRadius:16] addClip];
        DrawDesktop(desktop, step == 1 && light);
        [NSGraphicsContext restoreGraphicsState];
        [[NSColor colorWithWhite:1 alpha:.10] setStroke];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(desktop, .5, .5) xRadius:16 yRadius:16] stroke];
        return;
    }
    CGFloat bottom = step == 4 ? 295 : 340;
    DrawDesktop(NSMakeRect(0, 0, NSWidth(r), bottom), NO);
    NSGradient *fade = [[NSGradient alloc] initWithStartingColor:[base colorWithAlphaComponent:0] endingColor:base];
    [fade drawFromPoint:NSMakePoint(0, bottom * .68) toPoint:NSMakePoint(0, bottom)
                options:NSGradientDrawsAfterEndingLocation];
}
