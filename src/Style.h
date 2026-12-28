#pragma once
#import <AppKit/AppKit.h>

// Soft radii, in points. The panel silhouette and media artwork have their own geometry.
enum {
    ANRadiusSmall = 6,    // thumbnail, selection inside a segmented control
    ANRadiusControl = 8,  // button, text field, sidebar item
    ANRadiusSurface = 12, // artwork, row group, editor, file tile
    ANRadiusPanel = 24
};

static inline NSColor *Ink(double alpha) {
    return [NSColor.labelColor colorWithAlphaComponent:alpha];
}
static inline NSColor *Accent(void) {
    return [NSColor colorWithSRGBRed:1 green:67.0 / 255 blue:89.0 / 255 alpha:1];
}
// Unlike Ink() in drawRect:, colors stored by native controls must resolve
// again if the background changes while the view stays on screen.
static inline NSColor *AdaptiveInk(NSColor *onDark, NSColor *onLight) {
    return [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *appearance) {
        NSAppearanceName name = [appearance bestMatchFromAppearancesWithNames:@[
            NSAppearanceNameAqua, NSAppearanceNameDarkAqua
        ]];
        return [name isEqual:NSAppearanceNameDarkAqua] ? onDark : onLight;
    }];
}
static inline NSColor *StoredInk(CGFloat alpha) {
    return AdaptiveInk([NSColor colorWithWhite:1 alpha:alpha], [NSColor colorWithWhite:0 alpha:alpha]);
}
static inline NSColor *Waiting(void) {
    static NSColor *color;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        color = AdaptiveInk([NSColor colorWithSRGBRed:1 green:.83 blue:.21 alpha:1],
                            [NSColor colorWithSRGBRed:.42 green:.28 blue:0 alpha:1]);
    });
    return color;
}
static inline NSColor *Active(void) {
    static NSColor *color;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        color = AdaptiveInk([NSColor colorWithSRGBRed:.38 green:.74 blue:1 alpha:1],
                            [NSColor colorWithSRGBRed:.01 green:.26 blue:.58 alpha:1]);
    });
    return color;
}
static inline NSColor *Success(void) {
    static NSColor *color;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        color = AdaptiveInk([NSColor colorWithSRGBRed:.22 green:.86 blue:.46 alpha:1],
                            [NSColor colorWithSRGBRed:0 green:.36 blue:.16 alpha:1]);
    });
    return color;
}
static inline NSColor *Critical(void) {
    static NSColor *color;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        color = AdaptiveInk([NSColor colorWithSRGBRed:1 green:.31 blue:.34 alpha:1],
                            [NSColor colorWithSRGBRed:.68 green:.03 blue:.10 alpha:1]);
    });
    return color;
}
static inline NSColor *Secondary(void) {
    return Ink(.69);
}
static inline NSColor *Surface(void) {
    return Ink(.066);
}
static inline NSColor *Hairline(void) {
    return Ink(.12);
}
static inline NSColor *Hover(void) {
    return Ink(.125);
}
static inline void SurfaceCorners(NSView *view, CGFloat radius) {
    view.wantsLayer = YES;
    view.layer.cornerCurve = kCACornerCurveContinuous;
    view.layer.cornerRadius = radius;
    view.layer.masksToBounds = YES;
}
