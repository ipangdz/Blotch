#import <AppKit/AppKit.h>

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 2) return 1;
        [NSApplication sharedApplication];
        for (int scale = 1; scale <= 2; scale++) {
            NSBitmapImageRep *b = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                pixelsWide:560*scale pixelsHigh:330*scale bitsPerSample:8 samplesPerPixel:4
                hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
            b.size = NSMakeSize(560,330);
            [NSGraphicsContext saveGraphicsState];
            NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:b];
            NSColor *paper = [NSColor colorWithSRGBRed:.965 green:.95 blue:.957 alpha:1];
            [paper setFill];
            NSRectFill(NSMakeRect(0,0,560,330));
            NSColor *ink = [NSColor colorWithSRGBRed:.13 green:.07 blue:.09 alpha:1];
            NSColor *red = [NSColor colorWithSRGBRed:.83 green:.035 blue:.18 alpha:1];
            for (int line=0; line<2; line++) {
                NSString *text = line ? @"Drag Blotch to Applications." : @"Install Blotch";
                NSDictionary *style = @{NSFontAttributeName:[NSFont systemFontOfSize:line?15:26
                                          weight:line?NSFontWeightRegular:NSFontWeightBold],
                                        NSForegroundColorAttributeName:line?[ink colorWithAlphaComponent:.75]:ink};
                [text drawAtPoint:NSMakePoint(round(280-[text sizeWithAttributes:style].width/2),line?235:260)
                    withAttributes:style];
            }
            NSBezierPath *arrow = [NSBezierPath bezierPath];
            [arrow moveToPoint:NSMakePoint(243,147)];
            [arrow lineToPoint:NSMakePoint(317,147)];
            [arrow moveToPoint:NSMakePoint(302,162)];
            [arrow lineToPoint:NSMakePoint(317,147)];
            [arrow lineToPoint:NSMakePoint(302,132)];
            [red setStroke];
            arrow.lineWidth=4;
            arrow.lineJoinStyle=NSLineJoinStyleRound;
            arrow.lineCapStyle=NSLineCapStyleRound;
            [arrow stroke];
            [NSGraphicsContext restoreGraphicsState];
            NSString *path = [NSString stringWithFormat:@"%s%@.png",argv[1],scale==1?@"":@"@2x"];
            if (![[b representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES])
                return 2;
        }
    }
    return 0;
}
