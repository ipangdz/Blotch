#import "Native.h"

@interface ANFlip : NSView
@end
@implementation ANFlip
- (BOOL)isFlipped {
    return YES;
}
@end

// Core Animation supplies a single brightness value for the region behind
// this window. These backdrop hooks are private and availability checked.
@protocol ANBackdrop <NSObject>
@property BOOL windowServerAware, tracksLuma, captureOnly;
@property CGFloat scale, lumaUpdateRate;
@end

// A detach starts in one window and ends in another. Track the original
// gesture in screen coordinates until mouse-up, even across display seams.
static void DragPanel(ANPane *pane, NSPoint offset, NSEvent *motion) {
    if (!pane || !pane.window.isVisible)
        return;
    pane.holding = YES;
    BOOL moved = NO;
    while (!A.locked && pane.window.isVisible) {
        if (motion.type == NSEventTypeLeftMouseDragged) {
            NSPoint pt = DragPoint(motion);
            [pane.window setFrameTopLeftPoint:NSMakePoint(round(pt.x - offset.x), round(pt.y + offset.y))];
            moved = YES;
        }
        motion = [NSApp nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp
                                    untilDate:[NSDate dateWithTimeIntervalSinceNow:.25]
                                       inMode:NSEventTrackingRunLoopMode
                                      dequeue:YES];
        if (motion.type == NSEventTypeLeftMouseUp || (!motion && !(NSEvent.pressedMouseButtons & 1)))
            break;
    }
    pane.holding = NO;
    if (moved)
        [pane rememberPlayerOrigin];
    if (pane.dirty)
        [pane render];
}

@interface ANRoot : ANFlip <NSDraggingDestination, CALayerDelegate>
@property(weak) ANPane *pane;
@property NSTrackingArea *area;
@property CALayer<ANBackdrop> *meter;
@property BOOL darkInk, measured;
@property NSInteger tintStep;
@end
@implementation ANRoot
- (void)applyContrast {
    if (@available(macOS 26, *)) {
        NSGlassEffectView *glass = (NSGlassEffectView *)_pane.glass;
        if (![glass isKindOfClass:NSGlassEffectView.class])
            return;
        // Only the content changes appearance. Changing the whole glass fades
        // the controls through gray, including the active field editor.
        NSAppearanceName scheme = _darkInk ? NSAppearanceNameAqua : NSAppearanceNameDarkAqua;
        if (![glass.contentView.appearance.name isEqual:scheme])
            glass.contentView.appearance = [NSAppearance appearanceNamed:scheme];
        CGFloat boost = _measured ? _tintStep / 10. : 1.;
        if (glass.style == NSGlassEffectViewStyleClear) {
            // A dark backing keeps white text readable until the first reading
            // and on systems without the backdrop brightness callback.
            CGFloat white = .04 + (_darkInk ? .92 * boost : 0);
            CGFloat alpha = _measured ? .06 + (_darkInk ? .28 : .62) * boost : .76;
            glass.tintColor = [NSColor colorWithWhite:white alpha:alpha];
        } else {
            glass.tintColor = [NSColor colorWithWhite:_darkInk ? .96 : .04
                                                alpha:_darkInk ? .63 : .23 + .34 * boost];
        }
    }
}
- (void)trackGlass:(BOOL)enabled {
    if (!enabled || _pane.preview || On(@"alwaysDark")) {
        _meter.delegate = nil;
        [_meter removeFromSuperlayer];
        _meter = nil;
        _measured = _darkInk = NO;
        _tintStep = 0;
        if (enabled && _pane.preview && !On(@"alwaysDark")) {
            _measured = YES;
            // The demo desktops have known luminance. Use the same curve as
            // the overlay without sampling the user's screen in Settings.
            uint64_t level = [_pane.state[@"sampleLight"] boolValue] ? 78 : 13;
            _darkInk = an_dark_ink(level, NO);
            _tintStep = an_glass_tint(level, _darkInk);
        }
        if (enabled)
            [self applyContrast];
        return;
    }
    if (!_meter) {
        CALayer<ANBackdrop> *meter = [NSClassFromString(@"CABackdropLayer") layer];
        if ([meter respondsToSelector:@selector(setWindowServerAware:)] &&
            [meter respondsToSelector:@selector(setTracksLuma:)] &&
            [meter respondsToSelector:@selector(setCaptureOnly:)]) {
            meter.windowServerAware = YES;
            meter.captureOnly = YES;
            meter.tracksLuma = YES;
            if ([meter respondsToSelector:@selector(setScale:)])
                meter.scale = .125;
            if ([meter respondsToSelector:@selector(setLumaUpdateRate:)])
                meter.lumaUpdateRate = .06;
            meter.frame = self.bounds;
            meter.autoresizingMask = kCALayerWidthSizable | kCALayerHeightSizable;
            meter.delegate = self;
            _meter = meter;
            [self.layer insertSublayer:meter atIndex:0];
        }
    }
    [self applyContrast];
}
- (void)backdropLayer:(CALayer *)layer didChangeLuma:(double)luma {
    if (layer != _meter || !isfinite(luma) || luma < 0)
        return;
    uint64_t level = lround(MIN(1., luma) * 100);
    BOOL dark = an_dark_ink(level, _darkInk);
    NSInteger tint = an_glass_tint(level, dark);
    BOOL tintChanged = tint != _tintStep && (!dark || [_pane.material isEqual:@"Clear Glass"]);
    _tintStep = tint;
    if (_measured && dark == _darkInk && !tintChanged)
        return;
    _darkInk = dark;
    _measured = YES;
    [self applyContrast];
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_area)
        return;
    _area = [[NSTrackingArea alloc]
        initWithRect:NSZeroRect
             options:NSTrackingActiveAlways | NSTrackingInVisibleRect | NSTrackingMouseEnteredAndExited
               owner:self
            userInfo:nil];
    [self addTrackingArea:_area];
}
- (void)mouseEntered:(NSEvent *)e {
    [_pane hover:YES];
}
- (void)mouseExited:(NSEvent *)e {
    [_pane hover:NO];
}
- (void)mouseDown:(NSEvent *)e {
    if ([_pane.state[@"detachedMusic"] boolValue]) {
        NSPoint start = DragPoint(e);
        DragPanel(_pane, NSMakePoint(start.x - NSMinX(self.window.frame), NSMaxY(self.window.frame) - start.y),
                  nil);
        return;
    }
    if (!_pane.overlay && ![_pane.state[@"kind"] isEqual:@"settings"]) {
        [self.window performWindowDragWithEvent:e];
        return;
    }
    if (_pane.overlay && ![_pane.state[@"expanded"] boolValue])
        [_pane act:@"open"];
    else if (_pane.overlay) {
        [self.window makeFirstResponder:nil];
        if (e.clickCount == 2) {
            [_pane popout];
            return;
        }
        NSPoint start = NSEvent.mouseLocation;
        while (YES) {
            NSEvent *motion =
                [self.window nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp];
            if (!motion || motion.type == NSEventTypeLeftMouseUp)
                break;
            if (hypot(NSEvent.mouseLocation.x - start.x, NSEvent.mouseLocation.y - start.y) < 6)
                continue;
            ANPane *detached = [_pane popout];
            DragPanel(detached, NSMakePoint(NSWidth(detached.window.frame) / 2, 20), motion);
            break;
        }
    } else
        [self.window makeFirstResponder:nil];
}
- (void)rightMouseDown:(NSEvent *)e {
    [_pane act:@"settings"];
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    if (!TrayAccepts(sender.draggingPasteboard) || (_pane.editing &&
        ![sender.draggingPasteboard availableTypeFromArray:@[ NSPasteboardTypeFileURL ]]))
        return NSDragOperationNone;
    _pane.holding = YES;
    if (_pane.overlay && (![_pane.state[@"page"] isEqual:@"tray"] || ![_pane.state[@"expanded"] boolValue])) {
        _pane.holding = NO;
        [_pane act:@"drag"];
        _pane.holding = YES;
    }
    return NSDragOperationCopy;
}
- (void)draggingExited:(id<NSDraggingInfo>)sender {
    _pane.holding = NO;
    [_pane hover:NO];
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    _pane.holding = NO;
    return TrayDrop(sender.draggingPasteboard);
}
@end

static void Rounded(NSRect r, CGFloat radius, NSColor *color) {
    [color setFill];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] fill];
}
// Installed icons and favicons may carry their own transparent border.
// Measure it once per image, ignoring faint shadows. Never trim album art.
static NSRect CompactIconBounds(NSImage *icon) {
    static NSMapTable<NSImage *, NSValue *> *cache;
    if (!cache)
        cache = NSMapTable.weakToStrongObjectsMapTable;
    NSValue *known = [cache objectForKey:icon];
    if (known)
        return known.rectValue;
    enum { side = 64 };
    NSSize size = icon.size;
    NSRect crop = NSMakeRect(0, 0, size.width, size.height);
    NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL pixelsWide:side pixelsHigh:side bitsPerSample:8 samplesPerPixel:4
        hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:4 * side bitsPerPixel:32];
    NSGraphicsContext *context = [NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap];
    if (!context)
        return crop;
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = context;
    NSRect area = NSMakeRect(0, 0, side, side);
    CGContextClearRect(context.CGContext, area);
    [icon drawInRect:area fromRect:NSZeroRect operation:NSCompositingOperationCopy fraction:1];
    [NSGraphicsContext restoreGraphicsState];

    int left = side, top = side, right = 0, bottom = 0;
    const unsigned char *rgba = bitmap.bitmapData;
    for (int y = 0; y < side; y++)
        for (int x = 0; x < side; x++)
            if (rgba[(y * side + x) * 4 + 3] >= 64) {
                left = MIN(left, x);
                top = MIN(top, y);
                right = MAX(right, x + 1);
                bottom = MAX(bottom, y + 1);
            }
    if (right > left && bottom > top)
        crop = NSMakeRect(left * size.width / side, (side - bottom) * size.height / side,
                          (right - left) * size.width / side, (bottom - top) * size.height / side);
    [cache setObject:[NSValue valueWithRect:crop] forKey:icon];
    return crop;
}
// Insets do not change the hit area.
static void ControlFill(NSRect rect, CGFloat soft, NSColor *color) {
    Rounded(rect, ControlRadius(rect, soft), color);
}
static void IconFill(NSRect rect, CGFloat soft, NSColor *color) {
    if (A.roundCorners) {
        CGFloat side = MIN(NSWidth(rect), NSHeight(rect));
        rect = NSMakeRect(NSMidX(rect) - side / 2, NSMidY(rect) - side / 2, side, side);
    }
    ControlFill(rect, soft, color);
}
static void Word(NSString *text, NSRect r, CGFloat size, NSFontWeight weight, NSColor *color,
                 NSTextAlignment align) {
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.alignment = align;
    style.lineBreakMode = NSLineBreakByTruncatingTail;
    NSFont *font = [NSFont systemFontOfSize:size weight:weight];
    [text drawInRect:NSMakeRect(r.origin.x, round(NSMidY(r) - (font.ascender - font.descender) / 2) - .5,
                                r.size.width, size + 6)
        withAttributes:@{
            NSFontAttributeName : font,
            NSForegroundColorAttributeName : color,
            NSParagraphStyleAttributeName : style
        }];
}
static void Symbol(NSString *name, NSRect r, CGFloat size, NSColor *color) {
    if ([name isEqual:@"spotify"] || [name isEqual:@"youtube"]) {
        NSImage *icon = ServiceIcon(name);
        NSSize s = icon.size;
        [icon drawInRect:NSMakeRect(NSMidX(r) - s.width / 2, NSMidY(r) - s.height / 2, s.width, s.height)
                  fromRect:NSZeroRect
                 operation:NSCompositingOperationSourceOver
                  fraction:1
            respectFlipped:YES
                     hints:nil];
        return;
    }
    if ([name hasPrefix:@"checkmark."] && [name hasSuffix:@".fill"]) {
        ControlFill(NSMakeRect(NSMidX(r) - size / 2, NSMidY(r) - size / 2, size, size), 3, color);
        Symbol(@"checkmark", r, size * .58, NSColor.textBackgroundColor);
        return;
    }
    NSImage *im = [NSImage imageWithSystemSymbolName:name accessibilityDescription:nil];
    if (!im)
        return;
    NSImageSymbolConfiguration *cfg =
        [NSImageSymbolConfiguration configurationWithPointSize:size weight:NSFontWeightMedium];
    cfg = [cfg configurationByApplyingConfiguration:
                   [NSImageSymbolConfiguration configurationWithPaletteColors:@[ color ]]];
    // Palette mode paints the two quote marks the same color as the bubble.
    // Apply monochrome last so they cut through to the actual glass behind it.
    if ([name isEqual:@"quote.bubble.fill"])
        cfg = [cfg configurationByApplyingConfiguration:NSImageSymbolConfiguration.configurationPreferringMonochrome];
    im = [im imageWithSymbolConfiguration:cfg];
    CGFloat w = MIN(im.size.width, r.size.width), h = MIN(im.size.height, r.size.height);
    [im drawInRect:NSMakeRect(round(NSMidX(r) - w / 2), NSMidY(r) - h / 2 - .5, w, h)
              fromRect:NSZeroRect
             operation:NSCompositingOperationSourceOver
              fraction:1
        respectFlipped:YES
                 hints:nil];
}
NSImage *PixelMark(void) {
    static NSImage *mark;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        mark = [[NSImage alloc] initWithContentsOfURL:[NSBundle.mainBundle URLForResource:@"Pixel"
                                                                            withExtension:@"svg"]];
    });
    return mark;
}
static void Mark(NSRect r) {
    CGFloat size = MIN(NSWidth(r), NSHeight(r));
    [PixelMark() drawInRect:NSMakeRect(NSMidX(r) - size / 2, NSMidY(r) - size / 2, size, size)
                   fromRect:NSZeroRect
                  operation:NSCompositingOperationSourceOver
                   fraction:1
             respectFlipped:YES
                      hints:@{
                          NSImageHintInterpolation : @(NSImageInterpolationHigh)
                      }];
}
// Draw at the native scale. Keep text and icons on one visual centre line.
static void Rim(NSRect r, CGFloat radius, CGFloat width, NSColor *color) {
    NSBezierPath *outline = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, width / 2, width / 2)
                                                            xRadius:radius - width / 2
                                                            yRadius:radius - width / 2];
    outline.lineWidth = width;
    [color setStroke];
    [outline stroke];
}
// Passive readings do not register hover areas or intercept panel drags.
@implementation ANReading
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)point { return nil; }
- (void)setSample:(NSDictionary *)sample {
    if ([_sample isEqual:sample])
        return;
    _sample = sample.copy;
    self.accessibilityLabel = sample[@"type"] ? Format(@"%@, %d%%", sample[@"type"], [sample[@"level"] intValue])
                                              : Format(@"%@, %@", sample[@"name"], sample[@"value"]);
    self.needsDisplay = YES;
}
- (void)drawRect:(NSRect)dirty {
    NSRect r = self.bounds;
    CGFloat w = NSWidth(r), h = NSHeight(r);
    Rounded(r, SurfaceRadius(r, ANRadiusSurface), Surface());
    if (_sample[@"type"]) {
        int level = [_sample[@"level"] intValue];
        NSColor *tint = level <= 10 ? Critical() : level <= 20 ? Waiting() : Success();
        Symbol(_sample[@"icon"], NSMakeRect(12, 0, 24, h), 17, Ink(.90));
        Word(_sample[@"type"], NSMakeRect(44, 0, w - 122, h), 12, NSFontWeightMedium, Ink(.94), NSTextAlignmentLeft);
        Word(Format(@"%d%%", level), NSMakeRect(w - 78, 0, 38, h), 12, NSFontWeightSemibold,
             level <= 20 ? tint : Ink(.94), NSTextAlignmentRight);
        NSRect cell = NSMakeRect(w - 34, NSMidY(r) - 5.5, 20, 11);
        Rim(cell, 3, 1, Ink(.55));
        Rounded(NSMakeRect(NSMaxX(cell) + 1, NSMidY(r) - 2, 1.5, 4), .75, Ink(.55));
        NSRect charge = NSInsetRect(cell, 2, 2);
        charge.size.width *= level / 100.;
        if (level > 0)
            Rounded(charge, MIN(1.5, NSWidth(charge) / 2), tint);
        return;
    }
    NSColor *tint = _index == 0 ? Critical() : _index == 1 ? NSColor.systemPurpleColor : Active();
    Symbol(_sample[@"icon"], NSMakeRect(11, 10, 18, 20), 13, tint);
    Word(_sample[@"name"], NSMakeRect(34, 10, w - 40, 20), 11.5, NSFontWeightMedium, Ink(.82), NSTextAlignmentLeft);
    NSString *value = _sample[@"value"];
    NSFont *font = [NSFont monospacedDigitSystemFontOfSize:18 weight:NSFontWeightSemibold];
    CGFloat width = [value sizeWithAttributes:@{NSFontAttributeName:font}].width;
    if (width > w - 24)
        font = [NSFont monospacedDigitSystemFontOfSize:18 * (w - 24) / width weight:NSFontWeightSemibold];
    [value drawAtPoint:NSMakePoint(12, round(46 - (font.ascender - font.descender) / 2))
        withAttributes:@{NSFontAttributeName:font, NSForegroundColorAttributeName:Ink(1)}];
    double fraction = [_sample[@"fraction"] doubleValue];
    if (fraction >= 0) {
        NSRect track = NSMakeRect(12, h - 18, w - 24, 4);
        Rounded(track, 2, Ink(.13));
        track.size.width *= fraction;
        if (fraction > 0)
            Rounded(track, MIN(2, NSWidth(track) / 2), tint);
    }
}
@end

static void GroupLabel(NSString *title, NSString *icon, NSRect r, CGFloat size, NSFontWeight weight,
                       NSColor *color, BOOL leading) {
    if (!icon.length) {
        Word(title, r, size, weight, color, leading ? NSTextAlignmentLeft : NSTextAlignmentCenter);
        return;
    }
    NSFont *font = [NSFont systemFontOfSize:size weight:weight];
    CGFloat text = ceil([title sizeWithAttributes:@{NSFontAttributeName : font}].width);
    CGFloat left = leading ? r.origin.x : MAX(r.origin.x, round(NSMidX(r) - (text + 24) / 2));
    Symbol(icon, NSMakeRect(left, r.origin.y, 16, r.size.height), size, color);
    Word(title, NSMakeRect(left + 24, r.origin.y, MAX(0, NSMaxX(r) - left - 24), r.size.height), size, weight,
         color, NSTextAlignmentLeft);
}

// Consistent mark, size and corner radius across every settings card.
static void SettingCheck(NSPoint center, BOOL selected, BOOL overImage) {
    NSRect box = NSMakeRect(round(center.x - 8), round(center.y - 8), 16, 16);
    CGFloat radius = ControlRadius(box, 4);
    if (selected) {
        Rounded(box, radius, Accent());
        Symbol(@"checkmark", box, 10, NSColor.whiteColor);
    } else {
        if (overImage)
            Rounded(box, radius, [NSColor colorWithWhite:0 alpha:.32]);
        Rim(box, radius, 1.25, overImage ? [NSColor colorWithWhite:1 alpha:.68] : Ink(.37));
    }
}

static void ShapePreview(NSRect r, BOOL light, BOOL selected, BOOL hover, NSString *title) {
    CGFloat w = r.size.width;
    [NSGraphicsContext saveGraphicsState];
    CGFloat radius = SurfaceRadius(r, ANRadiusSurface);
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] addClip];
    [Surface() setFill];
    NSRectFill(r);
    NSRect sky = NSMakeRect(0, 0, w, 84);
    DrawDesktop(sky, light);
    Word(title, NSMakeRect(14, 84, w - 54, 40), 13, NSFontWeightMedium, Ink(.98), NSTextAlignmentLeft);
    SettingCheck(NSMakePoint(w - 22, 104), selected, NO);
    [NSGraphicsContext restoreGraphicsState];
    Rim(r, radius, selected ? 1.5 : 1, selected ? Accent() : Ink(hover ? .28 : .10));
}

@interface ANSeekCell : NSSliderCell
@end
@implementation ANSeekCell
- (void)drawBarInside:(NSRect)rect flipped:(BOOL)flipped {
    NSRect bounds = self.controlView.bounds;
    NSRect bar = NSMakeRect(0, round(NSMidY(bounds)) - 2, NSWidth(bounds), 4);
    Rounded(bar, 2, Ink(.20));
    bar.size.width = round(NSWidth(bar) * self.doubleValue);
    if (bar.size.width > 0)
        Rounded(bar, 2, Ink(.9));
}
- (void)drawKnob:(NSRect)rect {
    if (self.highlighted)
        Rounded(NSMakeRect(NSMidX(rect) - 4, NSMidY(self.controlView.bounds) - 4, 8, 8), 4, Ink(1));
}
@end

@interface ANInputCell : NSTextFieldCell
@end
@implementation ANInputCell
- (NSRect)drawingRectForBounds:(NSRect)rect {
    return NSInsetRect(rect, 10, MAX(0, (rect.size.height - 17) / 2));
}
- (void)selectWithFrame:(NSRect)rect
                 inView:(NSView *)view
                 editor:(NSText *)editor
               delegate:(id)delegate
                  start:(NSInteger)start
                 length:(NSInteger)length {
    [super selectWithFrame:[self drawingRectForBounds:rect]
                    inView:view
                    editor:editor
                  delegate:delegate
                     start:start
                    length:length];
}
- (void)editWithFrame:(NSRect)rect
               inView:(NSView *)view
               editor:(NSText *)editor
             delegate:(id)delegate
                event:(NSEvent *)event {
    [super editWithFrame:[self drawingRectForBounds:rect]
                  inView:view
                  editor:editor
                delegate:delegate
                   event:event];
}
@end
@interface ANInput : NSTextField
@end
@implementation ANInput
+ (Class)cellClass {
    return ANInputCell.class;
}
- (void)drawRect:(NSRect)dirty {
    CGFloat radius = ControlRadius(self.bounds, ANRadiusControl);
    Rounded(self.bounds, radius, Surface());
    Rim(self.bounds, radius, 1,
        self.currentEditor ? [Accent() colorWithAlphaComponent:.65] : Hairline());
    [super drawRect:dirty];
}
@end

static BOOL IsLabel(NSString *style) {
    static NSSet *names;
    if (!names)
        names = [NSSet setWithArray:@[
            @"heading", @"small", @"title", @"body", @"right", @"muted", @"waiting", @"waitingCenter",
            @"center", @"elapsed", @"duration", @"pageTitle", @"clock"
        ]];
    return [names containsObject:style];
}
// Match the secondary source label in Label(), including fractional advances.
uint64_t an_text_width(const void *bytes, size_t length) {
    NSFont *font = [NSFont systemFontOfSize:13 weight:NSFontWeightRegular];
    return (uint64_t)ceil([UTF(bytes, length) sizeWithAttributes:@{NSFontAttributeName:font}].width) + 1;
}
static NSTextField *Label(NSString *style, NSString *text, NSRect box) {
    NSTextField *label = [NSTextField labelWithString:text];
    BOOL time = [style isEqual:@"elapsed"] || [style isEqual:@"duration"];
    BOOL clock = [style isEqual:@"clock"];
    BOOL waiting = [style hasPrefix:@"waiting"];
    BOOL quiet = time || [style isEqual:@"small"] || [style isEqual:@"right"] || [style isEqual:@"muted"];
    CGFloat pt = clock                          ? 48
                 : [style isEqual:@"pageTitle"] ? 15
                 : [style isEqual:@"title"]     ? 17
                 : [style isEqual:@"heading"]   ? 14
                 : time                         ? 11
                 : [style isEqual:@"small"]     ? 12
                                                : 13;
    NSFontWeight weight = pt > 13 ? NSFontWeightSemibold : quiet ? NSFontWeightRegular : NSFontWeightMedium;
    label.font = time || clock
                     ? [NSFont monospacedDigitSystemFontOfSize:pt weight:weight]
                     : [NSFont systemFontOfSize:pt weight:weight];
    label.textColor = waiting ? Waiting() : StoredInk(quiet ? (C.glass ? .73 : .69) : 1);
    if ([style isEqual:@"right"] || [style isEqual:@"duration"] || [style isEqual:@"waiting"])
        label.alignment = NSTextAlignmentRight;
    if ([style isEqual:@"center"] || [style isEqual:@"waitingCenter"] || clock)
        label.alignment = NSTextAlignmentCenter;
    label.maximumNumberOfLines = 1;
    label.lineBreakMode = NSLineBreakByTruncatingTail;
    label.identifier = style;
    label.toolTip = text;
    CGFloat height = MIN(NSHeight(box), ceil(label.cell.cellSize.height));
    CGFloat y = round(NSMidY(box) - height / 2);
    if ([style isEqual:@"heading"] || [style isEqual:@"title"])
        y -= 1;
    label.frame = NSMakeRect(box.origin.x - 2, y, NSWidth(box) + 4, height);
    return label;
}

// AppKit artwork at the actual display scale. Colors are fixed on the dark tile.
static NSColor *Ruby(CGFloat r, CGFloat g, CGFloat b) {
    return [NSColor colorWithSRGBRed:r green:g blue:b alpha:1];
}
static void WidgetArt(NSString *icon, NSRect frame) {
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *t = [NSAffineTransform transform];
    [t translateXBy:NSMinX(frame) yBy:NSMinY(frame)];
    [t scaleBy:NSWidth(frame) / 54];
    [t concat];
    NSRect face = NSMakeRect(0, 0, 54, 54);
    CGFloat radius = ControlRadius(face, 14);
    [[NSBezierPath bezierPathWithRoundedRect:face xRadius:radius yRadius:radius] addClip];
    [[[NSGradient alloc] initWithStartingColor:Ruby(.28, .22, .25)
                                   endingColor:Ruby(.065, .055, .073)] drawInRect:face angle:72];
    // Keep rectangular drawings inside the circular badge. Their original
    // optical centers differ from the center of the 54-point artboard.
    [NSGraphicsContext saveGraphicsState];
    if (A.roundCorners && ([icon isEqual:@"doc.on.clipboard"] || [icon isEqual:@"arrow.down.circle"] ||
                           [icon isEqual:@"square.and.pencil"])) {
        BOOL stack = [icon isEqual:@"doc.on.clipboard"];
        NSAffineTransform *inner = [NSAffineTransform transform];
        [inner translateXBy:27 yBy:27];
        [inner scaleBy:stack ? .81 : .89];
        [inner translateXBy:-27 yBy:stack ? -29.5 : -27];
        [inner concat];
    }
    NSColor *cherry = Ruby(.97, .09, .21), *rose = Ruby(1, .48, .54), *paper = Ruby(1, .94, .91);
    if ([icon isEqual:@"chart.bar"] || [icon isEqual:@"timer"]) {
        BOOL clock = [icon isEqual:@"timer"];
        NSPoint center = NSMakePoint(27, clock ? 29 : 27);
        if (clock)
            Rounded(NSMakeRect(23, 7, 8, 3), 1.5, paper);
        for (int i = 0; i < 2; i++) {
            NSBezierPath *arc = [NSBezierPath bezierPath];
            [arc appendBezierPathWithArcWithCenter:center
                                            radius:clock ? 15 : 16
                                        startAngle:-90
                                          endAngle:i ? 192 : 270];
            arc.lineCapStyle = NSLineCapStyleRound;
            arc.lineWidth = clock ? 3 : 6;
            [(i ? cherry : Ruby(.39, .30, .34)) setStroke];
            [arc stroke];
        }
        if (clock) {
            Symbol(@"clock.fill", NSMakeRect(14, 16, 26, 26), 18, paper);
        } else {
            for (int j = 0; j < 3; j++)
                Rounded(NSMakeRect(20 + j * 5, 26 - j * 3, 3, 7 + j * 3), 1.5, j == 2 ? rose : paper);
        }
    } else if ([icon isEqual:@"doc.on.clipboard"] || [icon isEqual:@"square.and.pencil"]) {
        BOOL clips = [icon isEqual:@"doc.on.clipboard"];
        if (clips) {
            Rounded(NSMakeRect(9, 10, 26, 31), 5, cherry);
            Rounded(NSMakeRect(13, 13, 26, 31), 5, rose);
        }
        CGFloat x = clips ? 17 : 12, y = clips ? 16 : 10;
        Rounded(NSMakeRect(x, y, 28, 33), 5, paper);
        Rounded(NSMakeRect(x + 5, y + 6, 16, 3), 1.5, cherry);
        for (int j = 0; j < 3; j++)
            Rounded(NSMakeRect(x + 5, y + 14 + 5 * j, j == 2 ? 10 : 18, 1.6), .8, Ruby(.59, .48, .50));
        if (!clips)
            Symbol(@"pencil", NSMakeRect(24, 21, 25, 25), 20, cherry);
    } else if ([icon isEqual:@"music.note"]) {
        Rounded(NSMakeRect(10, 10, 34, 34), 17, Ruby(.12, .1, .14));
        for (int j = 0; j < 3; j++)
            Rim(NSInsetRect(face, 11 + j * 3, 11 + j * 3), 16 - j * 3, .7, [rose colorWithAlphaComponent:.23]);
        Symbol(@"music.note", NSMakeRect(11, 10, 32, 34), 23, rose);
    } else {
        Rounded(NSMakeRect(9, 27, 36, 16), 5, cherry);
        Rounded(NSMakeRect(9, 32, 36, 11), 4, rose);
        Symbol(@"arrow.down", NSMakeRect(14, 5, 26, 28), 22, paper);
        Rounded(NSMakeRect(33, 36, 7, 2), 1, cherry);
    }
    [NSGraphicsContext restoreGraphicsState];
    Rim(face, radius, 1, [NSColor colorWithWhite:1 alpha:.17]);
    [NSGraphicsContext restoreGraphicsState];
}

static void ActivityArt(NSRect r, NSString *name, NSString *example, BOOL on, BOOL over) {
    NSArray *parts = [example componentsSeparatedByString:@"|"];
    NSString *icon = parts.firstObject, *value = parts.lastObject;
    [NSGraphicsContext saveGraphicsState];
    CGFloat radius = SurfaceRadius(r, 14);
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] addClip];
    DrawDesktop(r, NO);
    if (over) {
        [[NSColor colorWithWhite:1 alpha:.045] setFill];
        NSRectFillUsingOperation(r, NSCompositingOperationSourceOver);
    }
    [[[NSGradient alloc] initWithStartingColor:[NSColor colorWithWhite:0 alpha:.04]
                                   endingColor:[NSColor colorWithWhite:0 alpha:.86]] drawInRect:r angle:90];
    Rounded(NSMakeRect(42, 19, 148, 29), 14.5, NSColor.blackColor);
    BOOL volume = [icon hasPrefix:@"speaker"] || [icon hasPrefix:@"sun."];
    BOOL warn = [value hasPrefix:@"Low"] || [value isEqual:@"Offline"] || [value hasPrefix:@"High"];
    NSColor *tint = [icon hasPrefix:@"battery."] || [value isEqual:@"Connected"] ? Ruby(.24, .88, .46)
                    : warn                                                       ? Ruby(1, .8, .24)
                    : [icon isEqual:@"record.circle"]                            ? Accent()
                                                                                 : NSColor.whiteColor;
    Symbol(icon, NSMakeRect(53, 19, 20, 29), 12, tint);
    if (volume) {
        Rounded(NSMakeRect(82, 31.5, 92, 4), 2, Ruby(.19, .19, .21));
        Rounded(NSMakeRect(82, 31.5, 92 * value.doubleValue / 100, 4), 2, NSColor.whiteColor);
    } else
        Word(value, NSMakeRect(74, 19, 102, 29), 11, NSFontWeightSemibold, tint, NSTextAlignmentRight);
    Word(name, NSMakeRect(14, 61, 205, 26), 13, NSFontWeightSemibold, NSColor.whiteColor, NSTextAlignmentLeft);
    SettingCheck(NSMakePoint(212, 20), on, YES);
    Rim(r, radius, over ? 2 : 1, [NSColor colorWithWhite:1 alpha:over ? .6 : .14]);
    [NSGraphicsContext restoreGraphicsState];
}

// The upper edge is anchored to the display. Drag either side, bottom or a corner.
enum { NoteEdgeWidth = 10, NoteCornerWidth = 20 };
@interface ANNoteEdge : NSView
@property(weak) ANPane *pane;
@property NSCursorFrameResizePosition position;
@property NSCursor *edgeCursor;
@end
@implementation ANNoteEdge
- (void)resetCursorRects {
    [self addCursorRect:self.bounds cursor:_edgeCursor];
}
- (void)cursorUpdate:(NSEvent *)event {
    [_edgeCursor set];
}
- (BOOL)acceptsFirstMouse:(NSEvent *)event {
    return YES;
}
- (BOOL)mouseDownCanMoveWindow {
    return NO;
}
- (void)mouseDown:(NSEvent *)event {
    ANPane *pane = _pane;
    NSRect original = pane.window.frame;
    NSPoint start = DragPoint(event);
    BOOL bottom = (_position & NSCursorFrameResizePositionBottom) != 0;
    NSInteger side = _position & NSCursorFrameResizePositionLeft    ? -1
                     : _position & NSCursorFrameResizePositionRight ? 1
                                                                    : 0;
    [_edgeCursor push];
    pane.holding = YES;
    while (pane.window.isVisible && !A.locked) {
        NSEvent *e = [pane.window nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp];
        if (!e || e.type == NSEventTypeLeftMouseUp)
            break;
        NSPoint now = DragPoint(e);
        NSRect target = original;
        target.size.width = MAX(432, original.size.width + side * (now.x - start.x) * (pane.overlay ? 2 : 1));
        if (side < 0)
            target.origin.x = NSMaxX(original) - target.size.width;
        if (bottom)
            target.size.height += start.y - now.y;
        [pane resizeNote:target];
    }
    pane.holding = NO;
    [NSCursor pop];
}
@end

static void NoteEdge(ANPane *p, NSRect frame, NSCursorFrameResizePosition position,
                     NSAutoresizingMaskOptions mask) {
    ANNoteEdge *edge = [[ANNoteEdge alloc] initWithFrame:frame];
    edge.pane = p;
    edge.position = position;
    edge.edgeCursor = [NSCursor frameResizeCursorFromPosition:position
                                                 inDirections:NSCursorFrameResizeDirectionsAll];
    edge.autoresizingMask = mask;
    [edge addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                       options:NSTrackingActiveAlways | NSTrackingCursorUpdate |
                                                               NSTrackingInVisibleRect
                                                         owner:edge
                                                      userInfo:nil]];
    [p.container addSubview:edge];
}

static void NoteEdges(ANPane *p) {
    CGFloat w = NSWidth(p.container.bounds), h = NSHeight(p.container.bounds);
    CGFloat b = NoteEdgeWidth, c = NoteCornerWidth;
    NoteEdge(p, NSMakeRect(0, 0, b, h - c), NSCursorFrameResizePositionLeft, NSViewHeightSizable);
    NoteEdge(p, NSMakeRect(w - b, 0, b, h - c), NSCursorFrameResizePositionRight,
             NSViewMinXMargin | NSViewHeightSizable);
    NoteEdge(p, NSMakeRect(c, h - b, w - 2 * c, b), NSCursorFrameResizePositionBottom,
             NSViewWidthSizable | NSViewMinYMargin);
    NoteEdge(p, NSMakeRect(0, h - c, c, c), NSCursorFrameResizePositionBottomLeft, NSViewMinYMargin);
    NoteEdge(p, NSMakeRect(w - c, h - c, c, c), NSCursorFrameResizePositionBottomRight,
             NSViewMinXMargin | NSViewMinYMargin);
}

@interface ANControl : NSButton <NSDraggingSource>
@property NSString *type, *key, *label, *icon, *boundStamp, *boundSession;
@property(weak) ANPane *pane;
@property NSDictionary *trayItem;
@property NSString *rowURL, *rowGroup;
@property NSImage *fileIcon;
@property BOOL hover;
@property(weak) ANControl *fileTile, *removeButton;
@property NSTrackingArea *tracking;
@end
@implementation ANControl
- (void)setCoverMode:(NSMenuItem *)item {
    if (On(@"fullArtwork") != (item.tag == 1))
        [_pane act:@"toggle:fullArtwork"];
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
    if (![_type isEqual:@"art"] || !_key.length || [PaneMusic(_pane)[@"isVideo"] boolValue])
        return nil;
    NSMenu *menu = [NSMenu new];
    for (NSString *title in @[ @"Inset Artwork", @"Full Artwork" ]) {
        NSMenuItem *item = [menu addItemWithTitle:title action:@selector(setCoverMode:) keyEquivalent:@""];
        item.target = self;
        item.tag = menu.numberOfItems - 1;
        item.state = (On(@"fullArtwork") == (item.tag == 1)) ? NSControlStateValueOn : NSControlStateValueOff;
    }
    return menu;
}
- (void)rightMouseDown:(NSEvent *)event {
    NSMenu *menu = [self menuForEvent:event];
    if (!menu) {
        [super rightMouseDown:event];
        return;
    }
    ANPane *p = _pane;
    p.holding = YES;
    [NSMenu popUpContextMenu:menu withEvent:event forView:self];
    p.holding = NO;
    if (p.dirty)
        [p render];
}
- (BOOL)isFlipped {
    return YES;
}
- (BOOL)acceptsFirstMouse:(NSEvent *)e {
    return YES;
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_key.length && !_tracking) {
        _tracking = [[NSTrackingArea alloc]
            initWithRect:NSZeroRect
                 options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect
                   owner:self
                userInfo:nil];
        [self addTrackingArea:_tracking];
    }
}
- (void)mouseEntered:(NSEvent *)e {
    _hover = YES;
    _removeButton.needsDisplay = YES;
    self.needsDisplay = YES;
}
- (void)mouseExited:(NSEvent *)e {
    _hover = NO;
    _removeButton.needsDisplay = YES;
    self.needsDisplay = YES;
}
- (NSView *)hitTest:(NSPoint)point {
    return _key.length ? [super hitTest:point] : nil;
}
- (void)pressed:(id)sender {
    ANPane *p = _pane;
    if ([_type isEqual:@"settingMatch"]) {
        RevealSetting(p, self.tag);
        return;
    }
    if ([_key hasPrefix:@"answer:"] || [_key isEqual:@"send"]) {
        if (![String(p.state[@"question"][@"stamp"]) isEqual:_boundStamp] ||
            ![String(p.state[@"agent"]) isEqual:_boundSession]) {
            [p warn:@"The request changed. Check the new question."];
            return;
        }
    }
    if ([_key isEqual:@"openSource"] && ![p.state[@"expanded"] boolValue]) {
        [p act:@"open"];
        return;
    }
    [p act:_key input:p.fields[_key] ?: @""];
}
- (void)mouseDown:(NSEvent *)event {
    if ([_key isEqual:@"pullSong"] || [_key isEqual:@"cover"]) {
        DragSong(_pane, _key, event);
        return;
    }
    if ([_type isEqual:@"art"] && [_key isEqual:@"openSource"] && [_pane.state[@"expanded"] boolValue]) {
        NSPoint start = NSEvent.mouseLocation;
        while (YES) {
            NSEvent *motion =
                [self.window nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp];
            if (!motion)
                break;
            if (motion.type == NSEventTypeLeftMouseUp) {
                if (NSPointInRect([self convertPoint:motion.locationInWindow fromView:nil], self.bounds))
                    [self pressed:self];
                break;
            }
            if (hypot(NSEvent.mouseLocation.x - start.x, NSEvent.mouseLocation.y - start.y) < 6)
                continue;
            if (_pane.overlay)
                DragPanel([_pane popout], NSMakePoint(43, 41), motion);
            else
                DragPanel(_pane,
                          NSMakePoint(start.x - NSMinX(self.window.frame), NSMaxY(self.window.frame) - start.y),
                          motion);
            break;
        }
        return;
    }
    if ([_type isEqual:@"grip"]) {
        CGFloat start = NSEvent.mouseLocation.y;
        BOOL open = [_pane.state[[_key isEqual:@"video"] ? @"videoOpen" : @"lyricsOpen"] boolValue];
        while (YES) {
            NSEvent *next =
                [self.window nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp];
            if (!next)
                break;
            CGFloat delta = NSEvent.mouseLocation.y - start;
            if ((delta > 18 && !open) || (delta < -18 && open) ||
                (next.type == NSEventTypeLeftMouseUp && fabs(delta) < 3)) {
                [_pane act:_key];
                break;
            }
            if (next.type == NSEventTypeLeftMouseUp)
                break;
        }
        return;
    }
    if (!_trayItem) {
        [super mouseDown:event];
        return;
    }
    if (event.clickCount == 2) {
        if (_trayItem[@"path"])
            [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[ [NSURL fileURLWithPath:_trayItem[@"path"]] ]];
        else {
            NSPasteboard *board = NSPasteboard.generalPasteboard;
            [board clearContents];
            [board writeObjects:@[ TrayContent(_trayItem) ]];
        }
        return;
    }
    NSEvent *next = [self.window nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp];
    if (next.type != NSEventTypeLeftMouseDragged)
        return;
    NSDraggingItem *item = [[NSDraggingItem alloc] initWithPasteboardWriter:TrayContent(_trayItem)];
    [item setDraggingFrame:NSMakeRect(NSMidX(self.bounds) - 24, 8, 48, 48) contents:_fileIcon];
    _pane.holding = YES;
    [self beginDraggingSessionWithItems:@[ item ] event:next source:self];
}
- (NSDragOperation)draggingSession:(NSDraggingSession *)s
    sourceOperationMaskForDraggingContext:(NSDraggingContext)c {
    return NSDragOperationCopy;
}
- (void)draggingSession:(NSDraggingSession *)s endedAtPoint:(NSPoint)point operation:(NSDragOperation)op {
    _pane.holding = NO;
    [_pane hover:NO];
}
- (void)drawRect:(NSRect)dirty {
    NSRect r = self.bounds;
    CGFloat w = NSWidth(r), h = NSHeight(r);
    NSString *s = _type;
    BOOL over = _hover || self.highlighted;
    if ([s isEqual:@"settingMatch"]) {
        if (over || self.state == NSControlStateValueOn)
            ControlFill(NSInsetRect(r, 0, 2), ANRadiusControl, Ink(over ? .10 : .055));
        NSString *detail = self.toolTip;
        Word(_label, NSMakeRect(14, detail.length ? 8 : 17, w - 150, 22), 13, NSFontWeightSemibold, Ink(.98),
             NSTextAlignmentLeft);
        if (detail.length)
            Word(detail, NSMakeRect(14, 28, w - 49, 20), 12, NSFontWeightRegular, Secondary(),
                 NSTextAlignmentLeft);
        Word(_icon, NSMakeRect(w - 126, detail.length ? 8 : 17, 90, 22), 12, NSFontWeightRegular, Secondary(),
             NSTextAlignmentRight);
        Symbol(@"chevron.right", NSMakeRect(w - 26, 0, 16, h), 11, Secondary());
        return;
    }
    if ([s isEqual:@"hudLevel"]) {
        NSString *percent = [_label componentsSeparatedByString:@" "].lastObject;
        CGFloat value = MIN(100, MAX(0, percent.doubleValue));
        Rounded(NSMakeRect(0, h / 2 - 2, w - 44, 4), 2, Ink(.24));
        if (value > 0)
            Rounded(NSMakeRect(0, h / 2 - 2, (w - 44) * value / 100, 4), 2, Ink(.94));
        Word(percent, NSMakeRect(w - 42, 0, 42, h), 12, NSFontWeightSemibold, Ink(1), NSTextAlignmentRight);
        return;
    }
    if ([s isEqual:@"grip"]) {
        Rounded(NSMakeRect((w - 40) / 2, 6, 40, 4), 2, Ink(over ? .55 : .23));
        return;
    }
    if ([s isEqual:@"musicRow"]) {
        if (over)
            ControlFill(NSInsetRect(r, 0, 1), ANRadiusControl, Surface());
        BOOL collection = _rowGroup.length > 0, artist = [_rowGroup isEqual:@"Artists"];
        CGFloat radius = artist ? 20 : ANRadiusControl;
        w -= collection ? 68 : 100;
        NSRect art = NSMakeRect(8, 8, 40, 40);
        NSImage *image = RowImage(_rowURL);
        Rounded(art, radius, Surface());
        if (image) {
            [NSGraphicsContext saveGraphicsState];
            [[NSBezierPath bezierPathWithRoundedRect:art xRadius:radius yRadius:radius] addClip];
            [image drawInRect:art
                      fromRect:NSZeroRect
                     operation:NSCompositingOperationSourceOver
                      fraction:1
                respectFlipped:YES
                         hints:nil];
            [NSGraphicsContext restoreGraphicsState];
            if (over && !collection) {
                Rounded(art, radius, [NSColor colorWithWhite:0 alpha:.46]);
                Symbol(@"play.fill", art, 15, NSColor.whiteColor);
            }
        } else {
            Symbol(artist ? @"person.fill" : collection ? @"square.stack"
                   : over     ? @"play.fill"
                              : @"music.note",
                   art, 16, over ? Ink(1) : Secondary());
        }
        Word(_label, NSMakeRect(60, 7, w - 64, 22), 13.5, NSFontWeightSemibold, Ink(1), NSTextAlignmentLeft);
        Word(_icon, NSMakeRect(60, 28, w - 64, 20), 12, NSFontWeightRegular, Secondary(), NSTextAlignmentLeft);
        return;
    }
    if ([s hasPrefix:@"activity"]) {
        ActivityArt(r, _label, _icon, [s isEqual:@"activityOn"], over);
        return;
    }
    if ([s isEqual:@"tourSky"]) {
        DrawTourSky(r, _label.integerValue, _icon.length > 0);
        return;
    }
    if ([s isEqual:@"desktopSwitch"]) {
        BOOL light = [_icon isEqual:@"moon.fill"];
        NSColor *ink = light ? NSColor.blackColor : NSColor.whiteColor;
        IconFill(r, ANRadiusControl, [ink colorWithAlphaComponent:over ? .20 : .11]);
        Symbol(_icon, r, 14, [ink colorWithAlphaComponent:.88]);
        return;
    }
    if ([s isEqual:@"tourProgress"]) {
        for (NSInteger i = 0; i < 5; ++i) {
            BOOL current = i == _label.integerValue;
            Rounded(NSMakeRect(25 + 15 * i, 7, 10, 6), 3, current ? Accent() : Ink(.35));
        }
        return;
    }
    if ([s isEqual:@"tourPrimary"]) {
        NSColor *red = [NSColor colorWithSRGBRed:over ? .91 : .83 green:.035 blue:.19 alpha:1];
        Rounded(r, ControlRadius(r, ANRadiusSurface), self.highlighted ? [red shadowWithLevel:.22] : red);
        Rim(r, ControlRadius(r, ANRadiusSurface), 1, Ink(.18));
        GroupLabel(_label, _icon, r, 15, NSFontWeightSemibold, NSColor.whiteColor, NO);
        return;
    }
    if ([s isEqual:@"tourOn"] || [s isEqual:@"tourOff"]) {
        if (over)
            Rounded(NSInsetRect(r, 2, 0), SurfaceRadius(r, ANRadiusSurface), Hover());
        WidgetArt(_icon, NSMakeRect((w - 56) / 2, 10, 56, 56));
        Word(_label, NSMakeRect(0, 70, w, 24), 12, NSFontWeightMedium, Ink(1), NSTextAlignmentCenter);
        SettingCheck(NSMakePoint(w / 2, 108), [s isEqual:@"tourOn"], YES);
        return;
    }
    if ([s isEqual:@"mark"]) {
        Mark(r);
        return;
    }
    if ([s isEqual:@"waveChoice"]) {
        BOOL selected = [_icon isEqual:@"selected"];
        CGFloat radius = ControlRadius(r, ANRadiusSmall);
        if (selected || over)
            Rounded(r, radius, selected ? [Accent() colorWithAlphaComponent:.11] : Surface());
        if (selected)
            Rim(r, radius, 1, [Accent() colorWithAlphaComponent:.87]);
        DrawWaveSample(NSMakeRect((w - 66) / 2, 6, 66, 19), _label);
        Word(_label, NSMakeRect(0, 26, w, 21), 12, selected ? NSFontWeightSemibold : NSFontWeightMedium,
             selected ? Ink(1) : Secondary(), NSTextAlignmentCenter);
        return;
    }
    if ([s isEqual:@"wave"]) {
        if (_pane.preview)
            DrawWaveSample(NSInsetRect(r, 0, NSHeight(r) * .16), _label);
        else if (!DrawLiveWave(r, _label) && [_icon isEqual:@"pause.fill"])
            Symbol(_icon, r, 11, Secondary());
        return;
    }
    if ([s isEqual:@"rule"]) {
        [Hairline() setFill];
        NSRectFill(NSMakeRect(0, 0, w, 1 / MAX(1, self.window.backingScaleFactor)));
        return;
    }
    if ([s isEqual:@"sidebar"]) {
        [Ink(.032) setFill];
        NSRectFill(r);
        [Ink(.085) setFill];
        NSRectFill(NSMakeRect(w - 1, 0, 1, h));
        return;
    }
    if ([s isEqual:@"art"] || [s isEqual:@"placeholder"]) {
        BOOL media = [s isEqual:@"art"];
        BOOL video = media && [PaneMusic(_pane)[@"isVideo"] boolValue];
        NSImage *picture = _pane.preview ? PaneMusic(_pane)[@"art"] : media ? PlayerPicture(self) : nil;
        NSImage *source = media && !picture ? (MediaIcon(PaneMusic(_pane)) ?: A.data[@"pendingIcon"]) : nil;
        if (h <= 24 && !picture && !source) {
            Symbol(video ? @"play.rectangle.fill" : @"music.note", r, 18, Ink(.88));
            return;
        }
        BOOL song = [_key isEqual:@"cover"];
        BOOL full = song && [_icon isEqual:@"bleed"];
        CGFloat radius = full ? 0 : song ? MIN(22, round(h * .21)) : h > 50 ? ANRadiusSurface : ANRadiusSmall;
        if (picture && [_icon isEqual:@"circle"])
            radius = MIN(w, h) / 2;
        [NSGraphicsContext saveGraphicsState];
        [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] addClip];
        if (picture) {
            NSSize a = picture.size;
            CGFloat scale = MIN(a.width / MAX(w, 1), a.height / MAX(h, 1));
            NSRect crop = NSMakeRect((a.width - scale * w) / 2, (a.height - scale * h) / 2,
                                     w * scale, h * scale);
            [picture drawInRect:r fromRect:crop operation:NSCompositingOperationSourceOver
                       fraction:1 respectFlipped:YES hints:@{NSImageHintInterpolation : @(NSImageInterpolationHigh)}];
        } else if ([_icon isEqual:@"poster"]) {
            Rounded(r, radius, Surface());
            Symbol(@"photo", NSMakeRect(0, h / 2 - 30, w, 22), 19, Secondary());
            Word(@"Artwork unavailable", NSMakeRect(8, h / 2 + 4, w - 16, 20), 13, NSFontWeightRegular,
                 Secondary(), NSTextAlignmentCenter);
        } else if (source) {
            if (h > 24)
                [[[NSGradient alloc] initWithStartingColor:Ink(.12) endingColor:Ink(.055)] drawInRect:r
                                                                                                angle:65];
            NSRect crop = h <= 24 ? CompactIconBounds(source) : (NSRect){ NSZeroPoint, source.size };
            NSSize size = crop.size;
            CGFloat scale =
                (h > 24 ? .62 : 1) * (song ? MIN(110, w) : w) / MAX(1, MAX(size.width, size.height));
            NSRect box = NSMakeRect((w - size.width * scale) / 2, (h - size.height * scale) / 2,
                                    size.width * scale, size.height * scale);
            [source drawInRect:box
                      fromRect:crop
                     operation:NSCompositingOperationSourceOver
                      fraction:1
                respectFlipped:YES
                         hints:@{NSImageHintInterpolation : @(NSImageInterpolationHigh)}];
        } else {
            [[[NSGradient alloc] initWithStartingColor:Ink(.12) endingColor:Ink(.055)] drawInRect:r angle:65];
            Symbol(video ? @"play.rectangle" : @"music.note", r, w > 40 ? MIN(36, w * .52) : 12, Ink(.62));
        }
        if (full) {
            // Shade bright covers before fading the image into the same
            // sampled backdrop that continues beneath the transport.
            NSColor *base = NSColor.blackColor;
            NSGradient *fade = [[NSGradient alloc] initWithColorsAndLocations:
                [base colorWithAlphaComponent:0], (CGFloat)0,
                [base colorWithAlphaComponent:.14], (CGFloat).32,
                [base colorWithAlphaComponent:.86], (CGFloat).74,
                base, (CGFloat)1, nil];
            CGFloat top = MAX(0, h - 196);
            [fade drawFromPoint:NSMakePoint(0, top) toPoint:NSMakePoint(0, h) options:0];
        }
        [NSGraphicsContext restoreGraphicsState];
        if (full)
            return;
        if (!source || h > 24)
            Rim(r, radius, .5, Ink(over ? .34 : .14));
        return;
    }
    if ([s isEqual:@"preview"]) {
        ShapePreview(r, [_pane.state[@"lightDesktop"] boolValue], _icon.length > 0, over, _label);
        return;
    }
    if ([s isEqual:@"homeMark"]) {
        // Keep the full button hit area and align the small red mark with the text.
        Mark(NSInsetRect(r, 10, 12));
        return;
    }
    if ([s isEqual:@"nav"] || [s isEqual:@"navOn"]) {
        BOOL active = [s isEqual:@"navOn"];
        NSFontWeight weight = active ? NSFontWeightSemibold : NSFontWeightMedium;
        NSColor *color = active || over ? Ink(1) : Secondary();
        CGFloat len =
            ceil([_label sizeWithAttributes:@{NSFontAttributeName : [NSFont systemFontOfSize:13 weight:weight]}]
                     .width);
        Word(_label, NSInsetRect(r, 8, 0), 13, weight, color, NSTextAlignmentLeft);

        if (_icon.length)
            Rounded(NSMakeRect(14 + len, h / 2 - 3, 6, 6), 3,
                    [_icon isEqual:@"waiting"] ? Waiting() : Active());
        return;
    }
    BOOL play = [s isEqual:@"transport"], skip = [s isEqual:@"skip"];
    if ([s isEqual:@"icon"] || [s hasSuffix:@"Symbol"] || [s isEqual:@"symbol"] || play || skip) {
        BOOL mini = [_pane.state[@"kind"] isEqual:@"detail"] && [_pane.state[@"page"] isEqual:@"home"];
        BOOL song = mini && ![PaneMusic(_pane)[@"isVideo"] boolValue] && ![_pane.state[@"videoOpen"] boolValue];
        BOOL hero = song && On(@"fullArtwork") && [_pane.state[@"coverOpen"] boolValue] &&
                    ![_pane.state[@"lyricsOpen"] boolValue] && (![PaneMusic(_pane)[@"embedded"] boolValue] || [PaneMusic(_pane)[@"musicPage"] boolValue]);
        if (hero && [_key isEqual:@"close"])
            IconFill(NSInsetRect(r, 3, 3), ANRadiusControl, [NSColor colorWithWhite:0 alpha:over ? .72 : .42]);
        else if (song && !hero && (play || skip)) {
            if (over)
                IconFill(r, ANRadiusControl, Hover());
        } else if (mini && (play || skip)) {
            CGFloat radius = ControlRadius(r, ANRadiusControl);
            Rounded(r, radius, Ink(over ? .26 : play ? .19 : .12));
            Rim(r, radius, .6, Hairline());
        } else if (over && ![_key hasPrefix:@"library:"])
            IconFill(NSInsetRect(r, 2, 2), ANRadiusControl, Hover());
        BOOL accent =
            [_icon isEqual:@"stop.circle.fill"] || [_icon isEqual:@"heart.fill"] || [_icon isEqual:@"pin.fill"];
        NSColor *color = [s isEqual:@"askSymbol"]        ? Waiting()
                         : [s isEqual:@"activeSymbol"]   ? Active()
                         : [s isEqual:@"successSymbol"]  ? Success()
                         : [s isEqual:@"criticalSymbol"] ? Critical()
                         : accent                        ? Accent()
                                                         : Ink(over || play || skip ? 1 : .80);
        CGFloat size = play                             ? 23
                       : skip                           ? 16
                       : [_icon isEqual:@"xmark"]       ? 12
                       : [_icon isEqual:@"circle.fill"] ? 6
                                                        : 14;
        NSString *name = self.highlighted && [_icon isEqual:@"quote.bubble"] ? @"quote.bubble.fill" : _icon;
        Symbol(name, r, song && skip ? 19 : song && play ? 25 : size, color);
        return;
    }
    if ([s isEqual:@"remove"]) {
        if (_fileTile.hover || over || self.window.firstResponder == self) {
            IconFill(NSInsetRect(r, 2, 2), ANRadiusControl, Ink(over ? .24 : .13));
            Symbol(_icon, r, 9, Ink(.96));
        }
        return;
    }
    if ([s isEqual:@"addTray"]) {
        IconFill(r, ANRadiusControl, over ? Hover() : Surface());
        Symbol(_icon, r, 14, Ink(.96));
        return;
    }
    if ([s isEqual:@"drop"]) {
        CGFloat radius = SurfaceRadius(r, ANRadiusSurface);
        NSBezierPath *edge = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, .75, .75)
                                                            xRadius:radius yRadius:radius];
        CGFloat dots[] = { .5, 3.5 };
        edge.lineCapStyle = NSLineCapStyleRound;
        edge.lineWidth = 1.25;
        [edge setLineDash:dots count:2 phase:0];
        [(over ? Accent() : Ink(.32)) setStroke];
        [edge stroke];
        NSString *hint = @"Drag them out when you need them.";
        NSFont *detail = [NSFont systemFontOfSize:11.5];
        CGFloat text = ceil([hint sizeWithAttributes:@{NSFontAttributeName:detail}].width) + 3;
        CGFloat left = round((w - text - 40) / 2);
        Symbol(_icon, NSMakeRect(left, h / 2 - 15, 28, 30), 22, Ink(.94));
        Word(_label, NSMakeRect(left + 40, h / 2 - 19, text, 20), 13, NSFontWeightSemibold, Ink(.97), NSTextAlignmentLeft);
        Word(hint, NSMakeRect(left + 40, h / 2, text, 18), 11.5, NSFontWeightRegular, Secondary(), NSTextAlignmentLeft);
        return;
    }
    if ([s isEqual:@"empty"]) {
        Symbol(_icon, NSMakeRect(0, h / 2 - 26, w, 26), 20, Secondary());
        Word(_label, NSMakeRect(8, h / 2 + 6, w - 16, 20), 13, NSFontWeightRegular, Secondary(),
             NSTextAlignmentCenter);
        return;
    }
    if ([s isEqual:@"danger"]) {
        ControlFill(r, ANRadiusControl, [Critical() colorWithAlphaComponent:over ? .24 : .14]);
        GroupLabel(_label, _icon, r, 13, NSFontWeightSemibold, Critical(), NO);
        return;
    }
    if ([s isEqual:@"widgetOn"] || [s isEqual:@"widgetOff"]) {
        if (over)
            ControlFill(r, ANRadiusControl, Surface());
        WidgetArt(_icon, NSMakeRect(6, (h - 28) / 2, 28, 28));
        Word(_label, NSMakeRect(44, 0, w - 74, h), 13, NSFontWeightMedium, Ink(.97), NSTextAlignmentLeft);
        SettingCheck(NSMakePoint(w - 15, h / 2), [s isEqual:@"widgetOn"], NO);
        return;
    }
    if ([s isEqual:@"navArrow"]) {
        BOOL left = [_key isEqual:@"settingsBack"];
        NSRect group = NSMakeRect(left ? 0 : -w, 0, w * 2, h);
        if (![_pane.state[@"glassHistory"] boolValue])
            ControlFill(group, ANRadiusControl, Surface());
        if (over && self.enabled)
            IconFill(NSInsetRect(r, 2, 2), ANRadiusSmall, Hover());
        if (left)
            Rounded(NSMakeRect(w - 1, 7, 1, h - 14), 0, Hairline());
        Symbol(_icon, r, 11, Ink(self.enabled ? .95 : .50));
        return;
    }
    if ([s isEqual:@"accessRow"] || [s isEqual:@"shortcutKey"]) {
        BOOL access = [s isEqual:@"accessRow"];
        NSString *key = [_key componentsSeparatedByString:@":"].lastObject;
        NSDictionary *row = nil;
        for (NSDictionary *item in _pane.state[access ? @"access" : @"bindings"])
            if ([key isEqual:item[@"key"]]) {
                row = item;
                break;
            }
        if (access) {
            if (over)
                ControlFill(NSInsetRect(r, 4, 3), ANRadiusControl, Surface());
            if (self.frame.origin.y != 140 && self.frame.origin.y != 374)
                Rounded(NSMakeRect(16, 0, w - 32, .5), 0, Hairline());
            BOOL allowed = [row[@"confirmed"] boolValue];
            Symbol(_icon, NSMakeRect(16, 0, 22, h), 16, allowed ? Success() : Secondary());
            Word(_label, NSMakeRect(50, 10, w - 176, 20), 13, NSFontWeightMedium, Ink(.98),
                 NSTextAlignmentLeft);
            Word(row[@"note"], NSMakeRect(50, 30, w - 160, 20), 12, NSFontWeightRegular, Secondary(),
                 NSTextAlignmentLeft);
            NSRect status = NSMakeRect(w - 104, 16, 88, 28);
            ControlFill(status, ANRadiusControl, over ? Hover() : Surface());
            GroupLabel(allowed ? @"Allowed" : @"Settings", allowed ? @"checkmark" : @"arrow.up.right", status,
                       12, NSFontWeightMedium, allowed ? Success() : Ink(.91), NO);
        } else {
            Symbol(_icon, NSMakeRect(0, 0, 22, h), 14, Secondary());
            Word(_label, NSMakeRect(33, 0, w - 150, h), 13, NSFontWeightMedium, Ink(.98), NSTextAlignmentLeft);
            BOOL active = [_pane.state[@"recordKey"] isEqual:key];
            NSRect box = NSMakeRect(w - 110, 14, 110, 28);
            CGFloat radius = ControlRadius(box, ANRadiusControl);
            Rounded(box, radius, over ? Hover() : Surface());
            [(active ? Accent() : Hairline()) setStroke];
            [[NSBezierPath bezierPathWithRoundedRect:box xRadius:radius yRadius:radius] stroke];
            Word(row[@"display"], box, 13, NSFontWeightMedium,
                 [row[@"display"] isEqual:@"None"] ? Secondary() : Ink(1), NSTextAlignmentCenter);
        }
        return;
    }
    if ([s isEqual:@"widget"]) {
        if (over)
            Rounded(r, SurfaceRadius(r, ANRadiusSurface), Surface());
        // Center the visible icon, gap and line together. Word centers its glyphs
        // inside the line box, whose invisible leading is not part of the padding.
        CGFloat side = 52, gap = 8, line = 12;
        CGFloat top = round((h - side - gap - line) / 2);
        WidgetArt(_icon, NSMakeRect((w - side) / 2, top, side, side));
        Word(_label, NSMakeRect(0, top + side + gap, w, line), 12, NSFontWeightMedium, Ink(.96),
             NSTextAlignmentCenter);
        return;
    }
    if ([s isEqual:@"file"]) {
        Rounded(r, SurfaceRadius(r, ANRadiusSurface), over ? Hover() : Surface());
        BOOL small = h < 70;
        NSRect box = small ? NSMakeRect(w / 2 - 11, 5, 22, 22) : NSMakeRect(w / 2 - 20, 10, 40, 40);
        if (_trayItem[@"path"])
            [_fileIcon drawInRect:box fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
                         fraction:1 respectFlipped:YES hints:nil];
        else
            Symbol([_trayItem[@"link"] boolValue] ? @"link" : @"text.alignleft", box, small ? 15 : 22, Ink(.85));
        Word(_label, NSMakeRect(6, h - (small ? 24 : 30), w - 12, 22), 11.5, NSFontWeightMedium, Ink(.91),
             NSTextAlignmentCenter);
        return;
    }
    if ([s isEqual:@"clipRow"]) {
        if (over)
            ControlFill(NSInsetRect(r, 0, 2), ANRadiusControl, Surface());
        NSDictionary *row = At(_pane.state[@"clips"], (NSUInteger)round(self.frame.origin.y / h));
        NSRect box = NSMakeRect(12, (h - 24) / 2, 24, 24);
        if (row[@"thumbnail"]) {
            NSImage *thumb = row[@"thumbnail"];
            CGFloat scale = MIN(NSWidth(box) / thumb.size.width, NSHeight(box) / thumb.size.height);
            NSSize size = NSMakeSize(thumb.size.width * scale, thumb.size.height * scale);
            [thumb drawInRect:NSMakeRect(NSMidX(box) - size.width / 2, (h - size.height) / 2, size.width, size.height)
                      fromRect:NSZeroRect
                     operation:NSCompositingOperationSourceOver
                      fraction:1
                respectFlipped:YES
                         hints:nil];
        } else if (row[@"swatch"]) {
            CGFloat radius = ControlRadius(box, 6);
            Rounded(box, radius, row[@"swatch"]);
            Rim(box, radius, 1, Hairline());
        } else
            Symbol([_icon isEqual:@"Links"]   ? @"link"
                   : [_icon isEqual:@"Files"] ? @"doc"
                                              : @"text.alignleft",
                   box, 15, Secondary());
        Word([_label stringByReplacingOccurrencesOfString:@"\n" withString:@" "], NSMakeRect(44, 0, w - 84, h),
             13, NSFontWeightMedium, Ink(.98), NSTextAlignmentLeft);
        Symbol(@"chevron.right", NSMakeRect(w - 30, 0, 18, h), 10, Secondary());
        return;
    }
    if ([s hasSuffix:@"Row"]) {
        BOOL ask = [s isEqual:@"askRow"], running = [s isEqual:@"activeRow"], idle = [s isEqual:@"idleRow"];
        BOOL session = ask || running || idle;
        NSColor *state = ask ? Waiting() : running ? Active() : Secondary();
        if (over)
            ControlFill(r, ANRadiusSurface, Surface());
        if (self.frame.origin.y > 0) {
            [Hairline() setFill];
            NSRectFill(NSMakeRect(0, 0, w, .5));
        }
        CGFloat inset = A.roundCorners ? 10 : 0;
        CGFloat left = inset + (session ? 20 : 32);
        if (session) {
            Rounded(NSMakeRect(2 + inset, h / 2 - 4, 8, 8), 4, state);
            Word(ask       ? @"Waiting"
                 : running ? @"Running"
                           : @"Idle",
                 NSMakeRect(w - 88 - inset, 0, 84, h), 12, NSFontWeightMedium, state, NSTextAlignmentRight);
        } else {
            NSString *icon = [s isEqual:@"downloadRow"] ? @"arrow.down.circle" : @"doc.on.doc";
            NSColor *tint = [s isEqual:@"downloadRow"] ? Active() : Secondary();
            Symbol(icon, NSMakeRect(inset, 0, 24, h), 15, tint);
            Symbol(@"chevron.right", NSMakeRect(w - 20 - inset, 0, 20, h), 10, Ink(.46));
        }
        CGFloat width = w - left - inset - (session ? 80 : 26);
        Word(_label, NSMakeRect(left, _icon.length ? 7 : 0, width, _icon.length ? 22 : h), 13.5,
             NSFontWeightMedium, Ink(1), NSTextAlignmentLeft);
        if (_icon.length)
            Word(_icon, NSMakeRect(left, 29, width, 20), 12, NSFontWeightRegular, Secondary(),
                 NSTextAlignmentLeft);
        return;
    }
    if ([s isEqual:@"card"] || [s isEqual:@"well"]) {
        CGFloat radius = [s isEqual:@"card"] ? SurfaceRadius(r, ANRadiusSurface) : ControlRadius(r, ANRadiusControl);
        Rounded(r, radius, Surface());
        return;
    }
    if ([s isEqual:@"picker"] || [s isEqual:@"filter"]) {
        if ([s isEqual:@"picker"] || over)
            ControlFill(r, ANRadiusControl, over ? Hover() : Surface());
        BOOL filter = [s isEqual:@"filter"];
        CGFloat left = filter ? 0 : 12;
        CGFloat size = filter ? 14 : 13;
        NSFontWeight weight = filter ? NSFontWeightSemibold : NSFontWeightMedium;
        CGFloat len = ceil(
            [_label sizeWithAttributes:@{NSFontAttributeName : [NSFont systemFontOfSize:size weight:weight]}]
                .width);
        Word(_label, NSMakeRect(left, 0, w - left - 28, h), size, weight, Ink(1), NSTextAlignmentLeft);
        Symbol(_icon, NSMakeRect(filter ? MIN(w - 18, len + 6) : w - 26, 0, 16, h), 10, Secondary());
        return;
    }
    if ([s isEqual:@"permission"]) {
        BOOL allow = [_key isEqual:@"answer:allow"], deny = [_key isEqual:@"answer:deny"];
        // The label, symbol and fill form one opaque pair, independent of glass luminance.
        NSColor *fill = allow  ? Ruby(.018, .392, .237)
                        : deny ? Ruby(.663, .112, .188)
                        : over ? Hover()
                               : Surface();
        NSColor *text = allow || deny ? NSColor.whiteColor : Ink(.96);
        if (allow || deny) {
            if (self.highlighted)
                fill = [fill blendedColorWithFraction:.16 ofColor:NSColor.blackColor];
            else if (over)
                fill = [fill blendedColorWithFraction:.065 ofColor:NSColor.whiteColor];
        } else if (self.highlighted)
            fill = Ink(.18);
        ControlFill(r, ANRadiusControl, fill);
        GroupLabel(_label, _icon, NSInsetRect(r, 6, 0), 13, NSFontWeightSemibold, text, NO);
        return;
    }
    if ([s isEqual:@"warning"]) {
        ControlFill(r, ANRadiusControl, Hover());
        Word(_label, NSInsetRect(r, 9, 0), 12, NSFontWeightMedium, Ink(.98), NSTextAlignmentCenter);
        return;
    }
    BOOL selected = [s isEqual:@"selected"] || [s isEqual:@"sideOn"];
    BOOL segmented = [s isEqual:@"selected"] || [s isEqual:@"segment"];
    BOOL side = [s hasPrefix:@"side"], check = [s isEqual:@"check"];
    BOOL smallAction = segmented || [s isEqual:@"tourSkip"];
    BOOL quiet = side || check || smallAction || [s isEqual:@"plain"];
    BOOL leading = side || check || [s isEqual:@"choice"];
    CGFloat radius = ControlRadius(r, segmented ? ANRadiusSmall : ANRadiusControl);
    if (!quiet || over || selected)
        Rounded(r, radius, self.highlighted ? Ink(.18) : over || selected ? Hover() : Surface());
    if (side || check) {
        CGFloat left = side ? 10 : 0;
        if (side) {
            NSColor *tint = @{
                @"Appearance" : Accent(),
                @"Pages" : NSColor.systemPinkColor,
                @"Connections" : NSColor.systemTealColor,
                @"Activities" : NSColor.systemPurpleColor,
                @"Agents" : NSColor.systemIndigoColor,
                @"Permissions" : NSColor.systemGreenColor,
                @"Shortcuts" : NSColor.systemBlueColor,
                @"Updates" : NSColor.systemMintColor
            }[_label];
            IconFill(NSMakeRect(left, 6, 20, 20), 5, Ink(.083));
            Symbol(_icon, NSMakeRect(left, 0, 20, h), 11, tint ?: Secondary());
        } else
            Symbol(_icon, NSMakeRect(left, 0, 20, h), 14,
                   [_icon hasPrefix:@"checkmark"] ? Accent() : Secondary());
        Word(_label, NSMakeRect(left + 28, 0, w - left - 34, h), 13,
             selected ? NSFontWeightSemibold : NSFontWeightMedium, Ink(.98), NSTextAlignmentLeft);
        return;
    }
    GroupLabel(_label, _icon, NSInsetRect(r, leading ? 12 : 4, 0), smallAction ? 12 : 13,
               selected ? NSFontWeightSemibold : NSFontWeightMedium,
               quiet && !selected && !over ? Secondary() : Ink(.98), leading);
}
@end

void UpdateGlassContrast(ANPane *p) {
    if (p.glass)
        [(ANRoot *)p.canvas trackGlass:YES];
}
void BuildRoot(ANPane *p) {
    ANRoot *root = [ANRoot new];
    root.pane = p;
    root.wantsLayer = YES;
    root.layer.masksToBounds = YES;
    if (!p.preview && ![p.state[@"kind"] isEqual:@"settings"] && ![p.state[@"kind"] isEqual:@"welcome"])
        [root registerForDraggedTypes:@[ NSPasteboardTypeFileURL, NSPasteboardTypeURL, NSPasteboardTypeString ]];
    p.canvas = root;
    if (p.overlay) {
        // During a spring the window contains the union of the two sizes.
        // Only the visible, clipped shell owns tracking areas and drop targets.
        ANFlip *host = [ANFlip new];
        host.wantsLayer = YES;
        host.autoresizesSubviews = NO;
        p.window.contentView = host;
        [host addSubview:root];
    } else
        p.window.contentView = root;
}
void UpdateOutline(ANPane *p) {
    if ([p.state[@"kind"] isEqual:@"settings"] || [p.state[@"kind"] isEqual:@"welcome"])
        return;
    BOOL notch = p.overlay && ![p.state[@"island"] boolValue];
    CGFloat radius = MIN(ANRadiusPanel, NSHeight(p.canvas.bounds) / 2);
    if (notch)
        radius = MIN(radius, ANRadiusSurface + MAX(0, NSHeight(p.canvas.bounds) - 34) / 4);
    CALayer *layer = p.canvas.layer;
    if (layer.cornerRadius != radius)
        layer.cornerRadius = radius;
    if (![layer.cornerCurve isEqual:kCACornerCurveContinuous])
        layer.cornerCurve = kCACornerCurveContinuous;
    // The root is flipped. Keep the two top corners flush with the menu bar.
    CACornerMask mask = notch ? (kCALayerMaxXMaxYCorner | kCALayerMinXMaxYCorner) : 15;
    if (layer.maskedCorners != mask)
        layer.maskedCorners = mask;
    if (@available(macOS 26, *)) {
        if ([p.glass isKindOfClass:NSGlassEffectView.class]) {
            NSGlassEffectView *effect = (NSGlassEffectView *)p.glass;
            if (effect.cornerRadius != radius)
                effect.cornerRadius = radius;
        }
    }
    if (p.glass) {
        NSRect r = p.canvas.bounds;
        if (notch) {
            r.origin.y -= ANRadiusPanel;
            r.size.height += ANRadiusPanel;
        }
        if (!NSEqualRects(p.glass.frame, r))
            p.glass.frame = r;
    }
    if (p.container) {
        CGFloat extra = p.playerInset + (notch && p.glass ? ANRadiusPanel : 0);
        CGFloat height = p.songMotion && !PreparingSong(p) ? NSHeight(p.canvas.bounds) : p.target.height;
        NSRect frame = NSMakeRect(round((p.canvas.bounds.size.width - p.target.width) / 2), extra,
                                  p.target.width, height - p.playerInset);
        if (!NSEqualRects(p.container.frame, frame))
            p.container.frame = frame;
    }
}
static NSScrollView *Scroll(NSRect r);

@implementation ANPane (Views)
- (void)appear {
    BOOL floating = ![self.state[@"kind"] isEqual:@"settings"] && ![self.state[@"kind"] isEqual:@"welcome"];
    BOOL glass = floating && ![self.state[@"style"] isEqual:@"Black"];
    NSView *root = self.canvas;
    NSView *document = self.playerView ?: self.musicDocument;
    self.container = [[ANFlip alloc] initWithFrame:NSMakeRect(0, 0, self.target.width, self.target.height)];
    NSString *style = glass ? self.state[@"style"] : @"solid";
    if ([self.material isEqual:style]) {
        NSView *parent = self.glass ?: root;
        if (@available(macOS 26, *)) {
            if ([parent isKindOfClass:NSGlassEffectView.class])
                parent = ((NSGlassEffectView *)parent).contentView;
        }
        if (document && parent == root)
            parent.subviews = @[ self.container, document ];
        else
            parent.subviews = @[ self.container ];
        if (document && !document.superview)
            [root addSubview:document];
        UpdateOutline(self);
        return;
    }
    self.material = style;
    root.subviews = @[];
    self.glass = nil;
    // Let NSWindow paint Settings with its own effective appearance. A CGColor
    // resolved here would freeze the appearance of the panel that opened it.
    root.layer.backgroundColor = floating && !glass ? NSColor.blackColor.CGColor : nil;
    if (glass) {
        if (@available(macOS 26, *)) {
            NSGlassEffectView *effect = [[NSGlassEffectView alloc] initWithFrame:root.bounds];
            effect.style = [self.state[@"style"] isEqual:@"Clear Glass"] ? NSGlassEffectViewStyleClear
                                                                         : NSGlassEffectViewStyleRegular;
            effect.contentView = [ANFlip new];
            [effect.contentView addSubview:self.container];
            self.glass = effect;
        } else {
            NSVisualEffectView *effect = [[NSVisualEffectView alloc] initWithFrame:root.bounds];
            effect.blendingMode = NSVisualEffectBlendingModeBehindWindow;
            effect.material = NSVisualEffectMaterialHUDWindow;
            effect.state = NSVisualEffectStateActive;
            [effect addSubview:self.container];
            self.glass = effect;
        }
        [root addSubview:self.glass];
    } else
        [root addSubview:self.container];
    if (document)
        [root addSubview:document];
    if (@available(macOS 26, *))
        [(ANRoot *)root trackGlass:glass];
    UpdateOutline(self);
}
- (void)textDidBeginEditing:(NSNotification *)n {
    self.editing = YES;
}
- (void)textDidEndEditing:(NSNotification *)n {
    self.editing = NO;
}
- (void)textDidChange:(NSNotification *)n {
    NSString *value = [n.object string];
    [self act:@"note" input:value];
    for (ANPane *peer in A.panes.copy) {
        if (peer == self || ![peer.state[@"page"] isEqual:@"note"] || ![peer.state[@"expanded"] boolValue])
            continue;
        for (NSView *v in peer.container.subviews) {
            if (![v isKindOfClass:NSScrollView.class])
                continue;
            NSTextView *editor = [(NSScrollView *)v documentView];
            if ([editor isKindOfClass:NSTextView.class] && editor.isEditable && ![editor.string isEqual:value])
                editor.string = value;
        }
    }
}
- (void)controlTextDidBeginEditing:(NSNotification *)n {
    self.editing = YES;
    self.activeField = n.object;
}
- (void)controlTextDidEndEditing:(NSNotification *)n {
    self.editing = NO;
    self.activeField = nil;
    if (self.dirty && [self.state[@"page"] isEqual:@"find"]) {
        Later(0, ^{
            if (self.dirty && !self.editing && self.window.isVisible)
                [self render];
        });
    }
}
- (void)controlTextDidChange:(NSNotification *)n {
    NSTextField *f = n.object;
    self.fields[f.identifier] = f.stringValue;
    if ([f.identifier isEqual:@"settingsSearch"])
        SearchPreferences(self, f.stringValue);
    if ([(NSTextView *)f.currentEditor hasMarkedText])
        return;
    if ([f.identifier isEqual:@"search"])
        ServiceAction(self, @"filter", f.stringValue);
    else if ([f.identifier isEqual:@"musicSearch"] && FilterMusicOnEdit(self))
        [self refreshSearch:f.identifier];
}
- (void)refreshSearch:(NSString *)key {
    // Rebuilding the filtered list recreates the field. Preserve the caret,
    // including a selection in the middle of a multi-word query.
    NSTextView *editor = (NSTextView *)self.activeField.currentEditor;
    if (editor.hasMarkedText)
        return;
    NSUInteger length = [self.fields[key] length];
    NSRange selection = editor ? editor.selectedRange : NSMakeRange(length, 0);
    if (selection.location == NSNotFound || NSMaxRange(selection) > length)
        selection = NSMakeRange(length, 0);
    [self render];
    for (NSView *v in self.container.subviews) {
        if (![v isKindOfClass:NSTextField.class] || ![v.identifier isEqual:key])
            continue;
        if ([self.window makeFirstResponder:v])
            [(NSTextView *)[(NSTextField *)v currentEditor] setSelectedRange:selection];
        break;
    }
}
// Keep the field, its native editor and the original form alive while typing.
- (void)showSettingMatches:(NSArray *)matches {
    self.matchScroll = nil;
    for (NSView *view in self.container.subviews.copy) {
        if ([view.identifier isEqual:@"searchResults"])
            [view removeFromSuperview];
        else if (NSMinX(view.frame) >= 184)
            view.hidden = matches != nil;
    }
    if (!matches)
        return;
    NSView *results = [[ANFlip alloc] initWithFrame:NSMakeRect(216, 0, 480, 560)];
    results.identifier = @"searchResults";
    [self.container addSubview:results];
    [results addSubview:Label(@"pageTitle", @"Search Results", NSMakeRect(0, 12, 480, 32))];
    if (!matches.count) {
        [results addSubview:Label(@"muted", @"Try another setting or keyword.", NSMakeRect(0, 62, 480, 24))];
        return;
    }
    NSScrollView *scroll = Scroll(NSMakeRect(0, 56, 480, 504));
    [results addSubview:scroll];
    self.matchScroll = scroll;
    self.matchIndex = 0;
    NSView *list = [[ANFlip alloc] initWithFrame:NSMakeRect(0, 0, 480, MAX(504, matches.count * 56))];
    scroll.documentView = list;
    NSUInteger index = 0;
    for (NSDictionary *match in matches) {
        ANControl *b = [[ANControl alloc] initWithFrame:NSMakeRect(0, 56 * index, 480, 56)];
        b.pane = self;
        b.type = @"settingMatch";
        b.key = b.identifier = Format(@"match:%lu", (unsigned long)index);
        b.label = match[@"title"];
        b.icon = [match[@"section"] substringFromIndex:8];
        b.bordered = NO;
        b.title = @"";
        b.tag = index++;
        b.state = b.tag == 0 ? NSControlStateValueOn : NSControlStateValueOff;
        b.target = b;
        b.action = @selector(pressed:);
        b.accessibilityLabel = Format(@"%@, %@", b.label, b.icon);
        b.toolTip = match[@"note"];
        [list addSubview:b];
    }
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)editor doCommandBySelector:(SEL)command {
    if (![control.identifier isEqual:@"settingsSearch"] || editor.hasMarkedText ||
        (command != @selector(moveUp:) && command != @selector(moveDown:)))
        return NO;
    NSArray<NSButton *> *rows = [self.matchScroll.documentView subviews];
    if (!rows.count)
        return NO;
    rows[self.matchIndex].state = NSControlStateValueOff;
    NSInteger next = self.matchIndex + (command == @selector(moveUp:) ? -1 : 1);
    self.matchIndex = MAX(0, MIN((NSInteger)rows.count - 1, next));
    NSButton *button = rows[self.matchIndex];
    button.state = NSControlStateValueOn;
    [button scrollRectToVisible:button.bounds];
    return YES;
}
- (void)openMatch:(NSSearchField *)field {
    if (field.stringValue.length)
        RevealSetting(self, self.matchIndex);
    else {
        self.fields[field.identifier] = @"";
        SearchPreferences(self, @"");
    }
}
- (void)submitted:(NSTextField *)field {
    self.fields[field.identifier] = field.stringValue;
    [self act:field.identifier input:field.stringValue];
}
- (void)switched:(NSSwitch *)sender {
    [self act:sender.identifier];
}
- (void)seek:(NSSlider *)slider {
    SeekIn(self, slider.doubleValue);
}
@end

// Let AppKit place the magnifier, text editor and cancel button using the
// complete native bezel metrics. Only replace the painted bezel, which would
// otherwise leave a second capsule inside the glass in Soft mode.
@interface ANSettingsSearchCell : NSSearchFieldCell
@end
@implementation ANSettingsSearchCell
- (void)drawWithFrame:(NSRect)rect inView:(NSView *)view {
    CGFloat radius = ControlRadius(rect, ANRadiusControl);
    Rounded(rect, radius, Ink(.04));
    Rim(rect, radius, 1, [(NSSearchField *)view currentEditor] ? [Accent() colorWithAlphaComponent:.65] : Hairline());
    [self drawInteriorWithFrame:rect inView:view];
}
@end
@interface ANSettingsSearch : NSSearchField
@end
@implementation ANSettingsSearch
+ (Class)cellClass {
    return ANSettingsSearchCell.class;
}
@end

// One layer behind each functional group. The field and history buttons
// remain direct siblings for first responder navigation.
static BOOL SettingsGlass(NSView *host, NSRect frame) {
    if (@available(macOS 26, *)) {
        if (!NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceTransparency) {
            NSGlassEffectView *glass = [[NSGlassEffectView alloc] initWithFrame:frame];
            glass.style = NSGlassEffectViewStyleRegular;
            glass.cornerRadius = ControlRadius(frame, ANRadiusControl);
            [glass setAccessibilityElement:NO];
            [host addSubview:glass];
            return YES;
        }
    }
    return NO;
}
static NSScrollView *Scroll(NSRect r) {
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:r];
    scroll.drawsBackground = NO;
    scroll.hasVerticalScroller = NO;
    scroll.hasHorizontalScroller = NO;
    return scroll;
}
static NSFont *DocumentFont(void) {
    return [NSFont systemFontOfSize:13.5];
}
static const CGFloat DocumentInset = 12;
uint64_t an_paragraph(const void *s, size_t n, uint64_t width) {
    NSRect text =
        [UTF(s, n) boundingRectWithSize:NSMakeSize(width - 2 * DocumentInset, 196)
                                options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingUsesFontLeading
                             attributes:@{NSFontAttributeName : DocumentFont()}];
    return MAX(44, ceil((text.size.height + 2 * DocumentInset) / 4) * 4);
}
static NSView *Document(NSString *text, NSRect r, BOOL edit) {
    NSScrollView *scroll = Scroll(r);
    NSTextView *t = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, r.size.width, MAX(30, r.size.height))];
    t.minSize = NSMakeSize(0, r.size.height);
    t.maxSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
    t.verticallyResizable = YES;
    t.horizontallyResizable = NO;
    t.autoresizingMask = NSViewWidthSizable;
    t.textContainer.containerSize = NSMakeSize(r.size.width, CGFLOAT_MAX);
    t.textContainer.widthTracksTextView = YES;
    t.textContainerInset = edit ? NSMakeSize(20 - NoteEdgeWidth, 14) : NSMakeSize(DocumentInset, DocumentInset);
    t.textContainer.lineFragmentPadding = 0;
    t.richText = NO;
    t.allowsUndo = edit;
    t.editable = edit;
    t.drawsBackground = !edit;
    if (edit) {
        t.insertionPointColor = Accent();
        t.selectedTextAttributes = @{NSBackgroundColorAttributeName : [Accent() colorWithAlphaComponent:.24]};
        t.accessibilityLabel = @"Quick Notes";
    } else {
        t.backgroundColor = StoredInk(.066);
    }
    t.textColor = NSColor.labelColor;
    t.font = DocumentFont();
    t.string = text;
    if (edit)
        t.delegate = C;
    scroll.documentView = t;
    if (!edit)
        SurfaceCorners(scroll, SurfaceRadius(scroll.bounds, ANRadiusSurface));
    return scroll;
}
// One short transition per notice and display. Do not animate subsequent
// layout passes, waveform samples or progress ticks for the same event.
static void AnimateNotice(ANPane *pane, NSView *view, NSString *symbol) {
    id token = A.data[@"noticeID"];
    if (!token || [pane.state[@"animatedNotice"] isEqual:token])
        return;
    pane.state[@"animatedNotice"] = token;
    if (!On(@"motion") || NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion)
        return;
    view.wantsLayer = YES;
    BOOL lift = [symbol isEqual:@"capslock.fill"] || [symbol isEqual:@"lock.open.fill"];
    BOOL drop =
        [symbol isEqual:@"capslock"] || [symbol isEqual:@"lock.fill"] || [symbol hasPrefix:@"arrow.down"];
    BOOL pulse = [symbol hasPrefix:@"speaker"] || [symbol hasPrefix:@"sun."];
    CAKeyframeAnimation *move = [CAKeyframeAnimation
        animationWithKeyPath:lift || drop ? @"transform.translation.y" : @"transform.scale"];
    move.values = lift    ? @[ @3, @(-2), @.5, @0 ]
                  : drop  ? @[ @(-3), @2, @(-.5), @0 ]
                  : pulse ? @[ @.92, @1.04, @1 ]
                          : @[ @.8, @1.12, @.99, @1 ];
    move.duration = pulse ? .16 : .38;
    move.calculationMode = kCAAnimationCubic;
    [view.layer addAnimation:move forKey:@"noticeMotion"];
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @.32;
    fade.toValue = @1;
    fade.duration = pulse ? .09 : .19;
    [view.layer addAnimation:fade forKey:@"noticeFade"];
}
uint8_t an_draw(const void *k, size_t kl, const void *a, size_t al, const void *l, size_t ll, const void *g,
                size_t gl, uint64_t x, uint64_t y, uint64_t w, uint64_t h) {
    NSString *style = UTF(k, kl), *key = UTF(a, al), *label = UTF(l, ll), *icon = UTF(g, gl);
    if (C.indexingSettings) {
        IndexSetting(C, style, key, label, icon);
        return 0;
    }
    NSRect rect = NSMakeRect(x, y, w, h);
    NSView *v = nil, *host = C.list ?: C.container;
    if ([style isEqual:@"list"]) {
        C.scroll = Scroll(rect);
        [host addSubview:C.scroll];
        C.list = [[ANFlip alloc] initWithFrame:NSMakeRect(0, 0, w, h)];
        C.scroll.documentView = C.list;
        return 0;
    }
    if ([style isEqual:@"end"]) {
        [C.list setFrameSize:NSMakeSize(C.list.frame.size.width, MAX(h, C.scroll.contentSize.height))];
        C.list = nil;
        return 0;
    }
    if ([style isEqual:@"demo"]) {
        v = DemoPanel(C, rect, label, icon, [C.state[@"island"] boolValue]);
    } else if ([style isEqual:@"tourTitle"] || [style isEqual:@"tourText"] || [style isEqual:@"tourHint"]) {
        BOOL title = [style isEqual:@"tourTitle"];
        NSTextField *t = [NSTextField labelWithString:label];
        t.identifier = style;
        t.alignment = NSTextAlignmentCenter;
        t.font = [NSFont systemFontOfSize:title ? 31 : [style isEqual:@"tourHint"] ? 12 : 14
                                  weight:title ? NSFontWeightBold : NSFontWeightRegular];
        t.textColor = StoredInk(title ? 1 : .78);
        CGFloat height = ceil(t.cell.cellSize.height);
        t.frame = NSMakeRect(x, round(NSMidY(rect) - height / 2), w, height);
        v = t;
    } else if ([style isEqual:@"palette"]) {
        C.container.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        v = SongBackdrop(C, rect);
    } else if ([style isEqual:@"video"]) {
        v = VideoSurface(C, rect);
        if (!v)
            return 0;
    } else if ([style isEqual:@"lyrics"]) {
        v = LyricDocument(C, rect, label);
    } else if ([style isEqual:@"detail"] || [style isEqual:@"editor"]) {
        BOOL edit = [style isEqual:@"editor"];
        if (edit) {
            // Keep the I-beam out of the resize handles, even while the text view is first responder.
            rect.origin.x += NoteEdgeWidth;
            rect.size.width -= 2 * NoteEdgeWidth;
            rect.size.height -= NoteEdgeWidth;
        }
        if (edit && C.noteScroll) {
            v = C.noteScroll;
            v.frame = rect;
            NSTextView *editor = C.noteScroll.documentView;
            if (![editor.string isEqual:label])
                editor.string = label;
        } else
            v = Document(label, rect, edit);
        if (edit) {
            C.noteScroll = (NSScrollView *)v;
            v.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        }
    } else if ([style isEqual:@"gauge"] || [style isEqual:@"device"]) {
        ANReading *tile = [[ANReading alloc] initWithFrame:rect];
        tile.identifier = style;
        tile.accessibilityElement = YES;
        tile.accessibilityRole = NSAccessibilityStaticTextRole;
        tile.index = icon.integerValue;
        tile.sample = At(A.data[[style isEqual:@"device"] ? @"deviceLevels" : @"stats"], tile.index);
        v = tile;
    } else if ([style isEqual:@"settingsSearch"]) {
        NSSearchField *field = [[ANSettingsSearch alloc] initWithFrame:rect];
        SettingsGlass(host, rect);
        field.controlSize = NSControlSizeRegular;
        // The native cancel cell still handles clearing, keyboard and accessibility.
        NSSearchFieldCell *cell = field.cell;
        cell.cancelButtonCell.image = [NSImage imageWithSystemSymbolName:A.roundCorners ? @"xmark.circle.fill" :
                                                                                         @"xmark.square.fill"
                                                 accessibilityDescription:nil];
        field.focusRingType = NSFocusRingTypeNone;
        field.identifier = key;
        field.placeholderString = label;
        field.accessibilityLabel = label;
        field.stringValue = C.fields[key] ?: @"";
        field.target = C;
        field.action = @selector(openMatch:);
        field.sendsWholeSearchString = YES;
        field.cell.sendsActionOnEndEditing = NO;
        field.delegate = C;
        v = field;
    } else if ([style isEqual:@"field"]) {
        ANInput *f = [ANInput new];
        f.frame = rect;
        f.identifier = key;
        f.stringValue = C.fields[key] ?: @"";
        f.placeholderString = label;
        f.accessibilityLabel = label;
        f.target = C;
        f.action = @selector(submitted:);
        f.delegate = C;
        f.bordered = NO;
        f.bezeled = NO;
        f.drawsBackground = NO;
        f.focusRingType = NSFocusRingTypeNone;
        f.font = [NSFont systemFontOfSize:13];
        f.usesSingleLineMode = YES;
        f.cell.sendsActionOnEndEditing = NO;
        v = f;
    } else if ([style isEqual:@"switch"]) {
        NSSwitch *s = [[NSSwitch alloc] initWithFrame:rect];
        s.target = C;
        s.action = @selector(switched:);
        [s sizeToFit];
        [s setFrameOrigin:NSMakePoint(NSMaxX(rect) - NSWidth(s.frame),
                                      round(NSMidY(rect) - NSHeight(s.frame) / 2))];
        s.identifier = key;
        s.state = label.boolValue ? NSControlStateValueOn : NSControlStateValueOff;
        s.accessibilityLabel = icon;
        v = s;
    } else if ([style isEqual:@"seek"]) {
        double duration = [PaneMusic(C)[@"duration"] doubleValue];
        NSSlider *s = [[NSSlider alloc] initWithFrame:rect];
        s.cell = [ANSeekCell new];
        s.minValue = 0;
        s.maxValue = 1;
        s.doubleValue = duration > 0 ? [PaneMusic(C)[@"elapsed"] doubleValue] / duration : 0;
        s.target = C;
        s.action = @selector(seek:);
        s.continuous = NO;
        s.frame = rect;
        s.controlSize = NSControlSizeSmall;
        s.enabled =
            duration > 0 && (![PaneMusic(C)[@"limited"] boolValue] || [PaneMusic(C)[@"c24"] boolValue]);
        s.identifier = @"progress";
        s.accessibilityLabel = @"Playback position";
        v = s;
    } else if (IsLabel(style)) {
        v = Label(style, label, rect);
        if ([key isEqual:@"activityTime"])
            C.activityTime = (NSTextField *)v;
        if ([style isEqual:@"pageTitle"] && icon.length) {
            // Position the status from the actual heading, including font scaling.
            NSTextField *title = (NSTextField *)v;
            [title sizeToFit];
            NSFont *font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
            CGFloat width = ceil([icon sizeWithAttributes:@{ NSFontAttributeName:font }].width) + 16;
            NSRect box = NSMakeRect(NSMaxX(title.frame) + 8, NSMidY(rect) - 10, width, 20);
            ANFlip *tag = [[ANFlip alloc] initWithFrame:box];
            tag.identifier = @"titleBadge";
            tag.wantsLayer = YES;
            tag.layer.backgroundColor = [NSColor colorWithWhite:.5 alpha:.16].CGColor;
            tag.layer.cornerRadius = ControlRadius(box, 6);
            NSTextField *text = [NSTextField labelWithString:icon];
            text.font = font;
            text.textColor = NSColor.labelColor;
            text.alignment = NSTextAlignmentCenter;
            CGFloat height = ceil(text.cell.cellSize.height);
            text.frame = NSMakeRect(0, round((20 - height) / 2), width, height);
            [tag addSubview:text];
            [host addSubview:tag];
        }
        if (([style isEqual:@"title"] || [style isEqual:@"muted"]) &&
            [C.state[@"coverOpen"] boolValue] && ![C.state[@"lyricsOpen"] boolValue] &&
            On(@"fullArtwork") && [C.state[@"kind"] isEqual:@"detail"] && [C.state[@"page"] isEqual:@"home"])
            [(NSTextField *)v setAlignment:NSTextAlignmentCenter];
        if ([key isEqual:@"noMatches"]) {
            v.identifier = key;
            v.hidden = YES;
        }
    } else {
        ANControl *b = [[ANControl alloc] initWithFrame:rect];
        b.type = style;
        b.key = key;
        b.label = label;
        b.icon = icon;
        b.pane = C;
        if ([key isEqual:@"cover"] && [icon isEqual:@"bleed"]) {
            b.wantsLayer = YES;
            CAGradientLayer *mask = [CAGradientLayer layer];
            mask.frame = b.bounds;
            mask.autoresizingMask = kCALayerWidthSizable | kCALayerHeightSizable;
            mask.colors = @[ (id)NSColor.blackColor.CGColor, (id)NSColor.blackColor.CGColor,
                             (id)[NSColor colorWithWhite:0 alpha:.38].CGColor,
                             (id)NSColor.clearColor.CGColor ];
            mask.locations = @[ @0, @.60, @.86, @1 ];
            b.layer.mask = mask;
        }
        if ([style isEqual:@"musicRow"]) {
            NSDictionary *song =
                At(C.state[@"rows"], [[key componentsSeparatedByString:@":"].lastObject integerValue]);
            b.rowURL = String(song[@"image"]);
            b.rowGroup = String(song[@"group"]);
            LoadRowImage(b, b.rowURL);
        }
        if ([style isEqual:@"preview"]) {
            [b addSubview:DemoPanel(C, NSMakeRect(0, 0, w, 84), @"card", C.state[@"style"],
                                    [key hasSuffix:@"island"])];
        }
        if ([style isEqual:@"tourPrimary"])
            b.keyEquivalent = @"\r";
        if ([style isEqual:@"tourOn"] || [style isEqual:@"tourOff"]) {
            b.accessibilityRole = NSAccessibilityCheckBoxRole;
            b.accessibilityValue = @([style isEqual:@"tourOn"]);
        }
        if ([style isEqual:@"selected"] || [style isEqual:@"segment"] || [style isEqual:@"preview"]) {
            b.accessibilityRole = NSAccessibilityRadioButtonRole;
            b.accessibilityValue = @([style isEqual:@"selected"] || [icon isEqual:@"selected"]);
        }
        if ([style isEqual:@"wave"])
            C.waveView = b;
        b.bordered = NO;
        b.title = @"";
        b.target = b;
        b.action = @selector(pressed:);
        b.accessibilityLabel = label;
        b.identifier = key;
        if ([key isEqual:@"back"] || [key isEqual:@"settingsBack"])
            C.backButton = b;
        if ([key isEqual:@"settingsBack"])
            C.state[@"glassHistory"] = @(SettingsGlass(host, NSMakeRect(x, y, 2 * w, h)));
        if ([style isEqual:@"navArrow"])
            b.enabled = [C.state[[key isEqual:@"settingsBack"] ? @"past" : @"future"] count] > 0;
        if ([style isEqual:@"widgetOn"] || [style isEqual:@"widgetOff"]) {
            b.accessibilityRole = NSAccessibilityCheckBoxRole;
            b.accessibilityValue = @([style isEqual:@"widgetOn"]);
        }
        if ([style hasPrefix:@"activity"]) {
            b.accessibilityRole = NSAccessibilityCheckBoxRole;
            b.accessibilityValue = @([style isEqual:@"activityOn"]);
        }
        if ([style isEqual:@"waveChoice"]) {
            b.accessibilityRole = NSAccessibilityRadioButtonRole;
            b.accessibilityValue = @([icon isEqual:@"selected"]);
        }
        b.boundSession = String(C.state[@"agent"]);
        b.boundStamp = String(C.state[@"question"][@"stamp"]);
        if ([style isEqual:@"tourProgress"]) {
            [b setAccessibilityElement:YES];
            b.accessibilityRole = NSAccessibilityStaticTextRole;
            b.accessibilityLabel = Format(@"Step %ld of 5", label.integerValue + 1);
            b.identifier = @"tourProgress";
        } else if (key.length && ![style hasPrefix:@"side"] && ![style hasPrefix:@"nav"] &&
                   ![style hasPrefix:@"tour"])
            b.toolTip = label;
        else if (!key.length)
            [b setAccessibilityElement:NO];
        if ([style isEqual:@"remove"] && [host.subviews.lastObject isKindOfClass:ANControl.class]) {
            ANControl *tile = (ANControl *)host.subviews.lastObject;
            tile.removeButton = b;
            b.fileTile = tile;
        }
        if ([style isEqual:@"file"]) {
            NSUInteger index = [[key substringFromIndex:5] integerValue];
            b.trayItem = At(A.data[@"files"], index);
            NSString *path = b.trayItem[@"path"];
            if (path) {
                b.fileIcon = [NSWorkspace.sharedWorkspace iconForFile:path];
                b.toolTip = path;
            } else {
                NSString *symbol = [b.trayItem[@"link"] boolValue] ? @"link" : @"text.alignleft";
                b.fileIcon = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil];
                b.toolTip = @"Drag out or double-click to copy";
            }
        }
        v = b;
    }
    if ([C.state[@"page"] isEqual:@"note"]) {
        if ([style isEqual:@"rule"])
            v.autoresizingMask = NSViewWidthSizable;
        if ([style isEqual:@"icon"] && x >= 320)
            v.autoresizingMask = NSViewMinXMargin;
    }
    [host addSubview:v];
    if (C.overlay && ![C.state[@"expanded"] boolValue] && [A.data[@"notice"] length] &&
        ([style isEqual:@"art"] || [style isEqual:@"symbol"] || [style hasSuffix:@"Symbol"]))
        AnimateNotice(C, v, icon);
    if ([style isEqual:@"editor"])
        NoteEdges(C);
    return 0;
}
