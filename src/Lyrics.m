#import "Native.h"

// Never send the user's library or an audio sample. A lookup sends just
// the track name and artist, only when requested or explicitly enabled.
static NSString *TrackKey(NSDictionary *ctx) {
    NSDictionary *m = ctx[@"music"];
    return Format(@"%@\n%@\n%@\n%@\n%@\n%@\n%d", String(m[@"title"]), String(m[@"artist"]), String(m[@"path"]),
                  String(m[@"video"]), String(m[@"site"] ?: m[@"bundle"]),
                  String(m[@"frameID"] ?: m[@"mediaID"]), [m[@"isVideo"] boolValue]);
}
static BOOL HasWords(NSDictionary *ctx) {
    return [ctx[@"lyricLines"] count] && [TrackKey(ctx) isEqual:ctx[@"lyricKey"]];
}
NSString *PlaybackKey(void) {
    return TrackKey(PlaybackState(nil));
}
BOOL HasPaneLyrics(ANPane *pane) {
    return HasWords(PlaybackState(pane));
}
BOOL HasLyrics(void) {
    return HasPaneLyrics(nil);
}
// Strip common publishing labels, never version qualifiers such as "live"
// or "remix". A channel and a partial title are not by themselves a match.
static NSString *CleanName(NSString *name) {
    NSString *clean = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    for (NSString *suffix in @[
             @" (official music video)", @" (official video)", @" [official video]", @" (official audio)",
             @" (lyrics)", @" - topic", @"vevo"
         ]) {
        if ([clean.lowercaseString hasSuffix:suffix])
            clean = [clean substringToIndex:clean.length - suffix.length];
    }
    return clean;
}
static NSString *SongName(NSString *title, NSString *artist) {
    NSString *name = CleanName(title);
    if (artist.length) {
        for (NSString *dash in @[ @" - ", @" – ", @" — " ]) {
            NSString *prefix = [artist stringByAppendingString:dash];
            if ([name.lowercaseString hasPrefix:prefix.lowercaseString])
                return [name substringFromIndex:prefix.length];
        }
    }
    return name;
}
NSString *MatchLyrics(NSArray *rows, NSDictionary *song) {
    BOOL video = [song[@"isVideo"] boolValue];
    NSString *title = String(song[@"title"]), *artist = String(song[@"artist"]);
    if (!title.length)
        return @"";
    double length = [song[@"duration"] doubleValue];
    NSString *best = @"";
    double score = -1;
    for (id row in rows) {
        if (![row isKindOfClass:NSDictionary.class] || [String(row[@"instrumental"]) boolValue])
            continue;
        NSString *synced = [String(row[@"syncedLyrics"])
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSString *text = synced.length ? synced : String(row[@"plainLyrics"]);
        double seconds = String(row[@"duration"]).doubleValue;
        double gap = length && seconds ? fabs(length - seconds) : 0;
        NSString *name = String(row[@"trackName"]), *by = String(row[@"artistName"]);
        BOOL sameArtist = artist.length && [by localizedCaseInsensitiveContainsString:artist];
        if (!text.length || text.length > 200000 || gap > 15)
            continue;
        if (video) {
            if ([name caseInsensitiveCompare:title] != NSOrderedSame ||
                (artist.length && [by caseInsensitiveCompare:artist] != NSOrderedSame) ||
                (!artist.length && (!length || !seconds || gap > 2)))
                continue;
        } else if (![name localizedCaseInsensitiveContainsString:title])
            continue;
        double rank = (synced.length ? 20 : 0) + (sameArtist ? 20 : 0) + 15 - gap;
        if (rank > score) {
            score = rank;
            best = text;
        }
    }
    return best;
}
static NSArray *ParseLyrics(NSString *text) {
    if (!text.length || text.length > 200000)
        return @[];
    NSRegularExpression *stamp =
        [NSRegularExpression regularExpressionWithPattern:@"\\[(\\d{1,3}):(\\d{1,2}(?:[.:]\\d{1,3})?)\\]"
                                                  options:0
                                                    error:nil];
    NSMutableArray *timed = [NSMutableArray array], *plain = [NSMutableArray array];
    for (NSString *raw in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        if (timed.count >= 600 || plain.count >= 600)
            break;
        NSString *line = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (!line.length || line.length > 1500)
            continue;
        NSArray *times = [stamp matchesInString:line options:0 range:NSMakeRange(0, line.length)];
        if (!times.count) {
            [plain addObject:@{@"text" : line}];
            continue;
        }
        NSString *value = [line substringFromIndex:NSMaxRange([times.lastObject range])];
        value = [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (!value.length)
            continue;
        for (NSTextCheckingResult *t in times) {
            double min = [line substringWithRange:[t rangeAtIndex:1]].doubleValue;
            double sec =
                [[line substringWithRange:[t rangeAtIndex:2]] stringByReplacingOccurrencesOfString:@":"
                                                                                        withString:@"."]
                    .doubleValue;
            if (sec < 60)
                [timed addObject:@{@"time" : @(min * 60 + sec), @"text" : value}];
        }
    }
    return timed.count ? [timed sortedArrayUsingDescriptors:@[ [NSSortDescriptor sortDescriptorWithKey:@"time"
                                                                                             ascending:YES] ]]
                       : plain;
}
// Frame identifiers last only until a tab reloads. Store adjustments only
// for tracks the user corrected, independently of a particular tab or pane.
static NSString *TimingKey(NSDictionary *ctx) {
    NSDictionary *m = ctx[@"music"];
    if ([String(m[@"video"]) length])
        return Format(@"video/%@", m[@"video"]);
    if ([String(m[@"path"]) length])
        return Format(@"local/%@", m[@"path"]);
    return Format(@"track/%@\n%@\n%@\n%@", String(m[@"site"] ?: m[@"bundle"] ?: m[@"app"]),
                  String(m[@"artist"]), String(m[@"title"]), String(m[@"album"]));
}
// Positive lead shows the words earlier. Seek applies the inverse so
// clicking a corrected line always jumps to the same point in the song.
static double LyricLead(NSDictionary *ctx) {
    return [ctx[@"lyricLead"] doubleValue];
}
static double LyricTime(NSDictionary *ctx) {
    return [ctx[@"music"][@"elapsed"] doubleValue] + LyricLead(ctx) + .08;
}
static void SetLyricLead(NSMutableDictionary *ctx, double lead) {
    if (!HasWords(ctx) || !isfinite(lead))
        return;
    NSMutableDictionary *saved = [[A.prefs dictionaryForKey:@"lyricTiming"] mutableCopy] ?: [NSMutableDictionary dictionary];
    NSString *key = TimingKey(ctx);
    lead = round(lead * 100) / 100;
    if (lead)
        saved[key] = @(lead);
    else
        [saved removeObjectForKey:key];
    [A.prefs setObject:saved forKey:@"lyricTiming"];
    ctx[@"lyricLead"] = @(lead);
    UpdateLyrics();
}
static void PutLyrics(NSMutableDictionary *ctx, NSString *key, NSString *text, NSString *empty) {
    if ((ctx != A.data && ctx != A.songPlayback) || ![key isEqual:TrackKey(ctx)])
        return;
    ctx[@"lyricKey"] = key;
    NSArray *lines = ParseLyrics(text);
    ctx[@"lyricLines"] = lines;
    ctx[@"lyricLead"] = [lines.firstObject objectForKey:@"time"] ?
        [A.prefs dictionaryForKey:@"lyricTiming"][TimingKey(ctx)] ?: @0 : @0;
    ctx[@"lyricNote"] = lines.count ? @"" : empty;
    BOOL video = [ctx[@"music"][@"isVideo"] boolValue];
    for (ANPane *pane in A.panes.copy) {
        if (PlaybackState(pane) != ctx)
            continue;
        if (pane.overlay) {
            if (pane.window.isVisible && !pane.holding && !pane.editing &&
                ([pane.state[@"karaokeOpen"] boolValue] || video) &&
                (![pane.state[@"expanded"] boolValue] || [pane.state[@"page"] isEqual:@"home"]))
                [pane render];
            continue;
        }
        if (![pane.state[@"kind"] isEqual:@"detail"])
            continue;
        BOOL showing = [pane.state[@"lyricsOpen"] boolValue];
        if (video && !lines.count)
            pane.state[@"lyricsOpen"] = @NO;
        if ((showing || video) && [pane.state[@"page"] isEqual:@"home"] && pane.window.isVisible)
            [pane render];
    }
}
void ApplyLyrics(NSString *key, NSString *text, NSString *empty) {
    PutLyrics(PlaybackState(nil), key, text, empty);
}
static void Lookup(NSMutableDictionary *ctx, ANPane *requester) {
    BOOL explicit = requester != nil;
    __weak ANPane *target = requester;
    NSDictionary *m = ctx[@"music"];
    NSString *key = TrackKey(ctx), *title = String(m[@"title"]), *artist = String(m[@"artist"]);
    NSString *token = NSUUID.UUID.UUIDString;
    ctx[@"lyricRequest"] = token;
    if (!title.length) {
        PutLyrics(ctx, key, @"", @"Play a song to see lyrics.");
        return;
    }
    BOOL video = [m[@"isVideo"] boolValue];
    if (A.demo && !video) {
        PutLyrics(ctx,
            key,
            @"[00:00.00] Start of the session\n[01:28.00] A quiet introduction\n[01:32.20] The next line "
            @"follows the playhead\n[01:36.40] A new section begins\n[01:42.00] Last line of the preview",
            @"");
        return;
    }
    if (!explicit && [m[@"path"] length]) {
        NSString *file = [[m[@"path"] stringByDeletingPathExtension] stringByAppendingPathExtension:@"lrc"];
        if ([[NSFileManager.defaultManager attributesOfItemAtPath:file error:nil] fileSize] <= 200000) {
            NSString *local = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:nil];
            if (local.length) {
                PutLyrics(ctx, key, local, @"No readable lyrics.");
                return;
            }
        }
    }
    if (!explicit && !On(@"lyricsOnline")) {
        PutLyrics(ctx, key, @"", video ? @"" : @"Open a lyric file or search LRCLIB.");
        return;
    }
    if (video) {
        artist = CleanName(artist);
        title = SongName(title, artist);
        if (!title.length) {
            PutLyrics(ctx, key, @"", @"");
            return;
        }
    }
    if (!HasWords(ctx))
        PutLyrics(ctx, key, @"", @"Looking up lyrics…");
    NSURLComponents *url = [NSURLComponents componentsWithString:@"https://lrclib.net/api/search"];
    NSMutableArray *params = [NSMutableArray arrayWithObject:[NSURLQueryItem queryItemWithName:@"track_name"
                                                                                         value:title]];
    if (artist.length)
        [params addObject:[NSURLQueryItem queryItemWithName:@"artist_name" value:artist]];
    url.queryItems = params;
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url.URL
                                                           cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                       timeoutInterval:12];
    NSString *version = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    [request setValue:Format(@"Blotch/%@ (macOS, dev.blotch.app)", version ?: @"dev")
        forHTTPHeaderField:@"User-Agent"];
    NSDictionary *query =
        @{@"title" : title,
          @"artist" : artist,
          @"isVideo" : @(video),
          @"duration" : m[@"duration"] ?: @0};
    NSURLSession *session =
        [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration];
    [[session dataTaskWithRequest:request
                completionHandler:^(NSData *d, NSURLResponse *r, NSError *error) {
                    id obj = d.length && d.length < 4000000 ? [NSJSONSerialization JSONObjectWithData:d
                                                                                              options:0
                                                                                                error:nil]
                                                            : nil;
                    NSString *best = [obj isKindOfClass:NSArray.class] ? MatchLyrics(obj, query) : @"";
                    Later(0, ^{
                        if (![token isEqual:ctx[@"lyricRequest"]] || ![key isEqual:TrackKey(ctx)])
                            return;
                        if (video && explicit && !best.length)
                            [target warn:error || !obj ? @"Lyrics unavailable." : @"No matching lyrics."];
                        if (!best.length && HasWords(ctx))
                            return;
                        PutLyrics(ctx, key, best,
                                    error || !obj ? @"LRCLIB unavailable. Open a lyric file instead."
                                                  : @"No match found. Open an LRC or text file.");
                    });
                }] resume];
    [session finishTasksAndInvalidate];
}
void PrepareLyricsFor(ANPane *p) {
    NSMutableDictionary *ctx = PlaybackState(p);
    if (![TrackKey(ctx) isEqual:ctx[@"lyricKey"]])
        Lookup(ctx, nil);
}
BOOL LyricAction(ANPane *p, NSString *op) {
    NSMutableDictionary *ctx = PlaybackState(p);
    if ([op isEqual:@"karaoke"]) {
        if (!p.overlay || ![p.state[@"page"] isEqual:@"home"])
            return YES;
        BOOL open = ![p.state[@"karaokeOpen"] boolValue];
        p.state[@"karaokeOpen"] = @(open);
        if (open)
            PrepareLyricsFor(p);
        [p render];
        return YES;
    }
    if (SongAction(p, op))
        return YES;
    if ([op isEqual:@"lyrics"]) {
        BOOL open = ![p.state[@"lyricsOpen"] boolValue];
        if (open && [ctx[@"music"][@"isVideo"] boolValue] && !HasWords(ctx))
            return VideoAction(p, @"video");
        p.state[@"lyricsOpen"] = @(open);
        if (open)
            PrepareLyricsFor(p);
        [p render];
    } else if ([op isEqual:@"lyricSearch"])
        Lookup(ctx, p);
    else if ([op isEqual:@"lyricFile"]) {
        NSString *key = TrackKey(ctx);
        NSOpenPanel *panel = NSOpenPanel.openPanel;
        panel.allowedContentTypes =
            @[ [UTType typeWithFilenameExtension:@"lrc"] ?: UTTypePlainText, UTTypePlainText ];
        p.holding = YES;
        [panel beginWithCompletionHandler:^(NSModalResponse response) {
            p.holding = NO;
            if (response != NSModalResponseOK || ![key isEqual:TrackKey(ctx)])
                return;
            [ctx removeObjectForKey:@"lyricRequest"];
            NSString *text = nil;
            if ([[NSFileManager.defaultManager attributesOfItemAtPath:panel.URL.path
                                                                error:nil] fileSize] <= 200000)
                text = [NSString stringWithContentsOfURL:panel.URL encoding:NSUTF8StringEncoding error:nil];
            if (![ParseLyrics(text) count] && [ctx[@"music"][@"isVideo"] boolValue]) {
                [p warn:@"Choose a UTF-8 lyric file up to 200 KB."];
                return;
            }
            PutLyrics(ctx, key, text, @"Choose a UTF-8 file up to 200 KB.");
        }];
    } else
        return NO;
    return YES;
}
@interface ANWordScroll : NSScrollView
@property BOOL compact;
@end
@implementation ANWordScroll
- (NSView *)hitTest:(NSPoint)point {
    if (_compact && NSApp.currentEvent.type != NSEventTypeRightMouseDown)
        return nil;
    return [super hitTest:point];
}
@end
@interface ANTimedLine : NSTextField
@property(weak) ANPane *pane;
@property double seconds;
@property NSString *track;
@end
@implementation ANTimedLine
- (void)applyTiming:(NSMenuItem *)sender {
    NSMutableDictionary *ctx = PlaybackState(_pane);
    if ([_track isEqual:TrackKey(ctx)] && !A.locked)
        SetLyricLead(ctx, [sender.representedObject doubleValue]);
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
    NSMutableDictionary *ctx = PlaybackState(_pane);
    if (_seconds < 0 || ![_track isEqual:TrackKey(ctx)] || !HasWords(ctx))
        return nil;
    // Use the instant of the click, not the time spent choosing a menu item.
    if (!A.demo)
        MusicProgress();
    double lead = LyricLead(ctx), now = [ctx[@"music"][@"elapsed"] doubleValue];
    NSMenu *menu = [NSMenu new];
    menu.autoenablesItems = NO;
    NSString *status = lead ? Format(@"Lyrics · %.2f s %@", fabs(lead), lead > 0 ? @"earlier" : @"later")
                            : @"Lyrics · Original timing";
    [menu addItemWithTitle:status action:nil keyEquivalent:@""].enabled = NO;
    NSArray *choices = @[ @"Sync this line to now", @"Show 0.5 s earlier", @"Show 0.5 s later", @"Reset timing" ];
    NSArray *values = @[ @(_seconds - now), @(lead + .5), @(lead - .5), @0 ];
    for (NSUInteger i = 0; i < choices.count; i++) {
        if (i == 1 || i == 3)
            [menu addItem:NSMenuItem.separatorItem];
        NSMenuItem *item = [menu addItemWithTitle:choices[i] action:@selector(applyTiming:) keyEquivalent:@""];
        item.target = self;
        item.representedObject = values[i];
        item.enabled = i != 3 || lead != 0;
    }
    return menu;
}
- (void)rightMouseDown:(NSEvent *)event {
    NSMutableDictionary *ctx = PlaybackState(_pane);
    NSMenu *menu = [self menuForEvent:event];
    if (!menu) {
        [super rightMouseDown:event];
        return;
    }
    ANPane *pane = (ANPane *)self.window.delegate;
    pane.holding = YES;
    [NSMenu popUpContextMenu:menu withEvent:event forView:self];
    pane.holding = NO;
    if (pane.dirty || ![_track isEqual:TrackKey(ctx)])
        [pane render];
}
- (void)mouseDown:(NSEvent *)event {
    NSMutableDictionary *ctx = PlaybackState(_pane);
    if (event.modifierFlags & NSEventModifierFlagControl) {
        [self rightMouseDown:event];
        return;
    }
    NSDictionary *m = ctx[@"music"];
    double duration = [m[@"duration"] doubleValue];
    if (duration > 0 && _seconds >= 0 && [_track isEqual:TrackKey(ctx)] &&
        (![m[@"limited"] boolValue] || [m[@"c24"] boolValue]))
        SeekIn(_pane, MAX(0, MIN(1, (_seconds - LyricLead(ctx)) / duration)));
    else
        [super mouseDown:event];
}
@end
@interface LyricPage : NSView
@end
@implementation LyricPage
- (BOOL)isFlipped {
    return YES;
}
@end
static NSInteger CurrentLine(NSDictionary *ctx) {
    NSArray *lines = ctx[@"lyricLines"];
    if (![lines.firstObject objectForKey:@"time"])
        return -1;
    double elapsed = LyricTime(ctx);
    NSInteger lo = 0, hi = lines.count;
    while (lo < hi) {
        NSInteger mid = (hi + lo) / 2;
        if ([lines[mid][@"time"] doubleValue] <= elapsed)
            lo = mid + 1;
        else
            hi = mid;
    }
    return lo - 1;
}
void ShowLyricLine(ANPane *p) {
    NSDictionary *ctx = PlaybackState(p);
    NSScrollView *scroll = p.lyricView;
    if (!scroll || ![[ctx[@"lyricLines"] firstObject] objectForKey:@"time"])
        return;
    // Preview line one during the intro without advancing the playback clock.
    NSInteger current = MAX(0, CurrentLine(ctx));
    if ([scroll.identifier isEqual:@(current).stringValue])
        return;
    BOOL animate = scroll.identifier.length && scroll.window.isVisible && On(@"motion") &&
                   !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
    NSInteger previous = scroll.identifier.integerValue;
    scroll.identifier = @(current).stringValue;
    BOOL compact = [(ANWordScroll *)scroll compact];
    NSView *page = scroll.documentView;
    NSTextField *active = At(page.subviews, current);
    NSTextField *prior = At(page.subviews, previous);
    CGFloat target = active ? MAX(0, MIN(NSHeight(page.frame) - scroll.contentSize.height,
                                   NSMidY(active.frame) - scroll.contentSize.height * (compact ? .50 : .43))) : 0;
    NSPoint offset = NSMakePoint(0, round(target));
    if (animate) {
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
            context.duration = .34;
            context.timingFunction = [CAMediaTimingFunction functionWithControlPoints:.22 :.80 :.18 :1];
            prior.animator.alphaValue = .47;
            active.animator.alphaValue = 1;
            [scroll.contentView.animator setBoundsOrigin:offset];
        } completionHandler:nil];
    } else {
        prior.alphaValue = .47;
        active.alphaValue = 1;
        [scroll.contentView scrollToPoint:offset];
        [scroll reflectScrolledClipView:scroll.contentView];
    }
}
NSView *LyricDocument(ANPane *p, NSRect frame, NSString *hint) {
    NSDictionary *ctx = PlaybackState(p);
    BOOL compact = p.overlay && ![p.state[@"expanded"] boolValue];
    ANWordScroll *scroll = [[ANWordScroll alloc] initWithFrame:frame];
    scroll.compact = compact;
    scroll.drawsBackground = NO;
    scroll.hasVerticalScroller = NO;
    scroll.hasHorizontalScroller = NO;
    NSView *page = [LyricPage new];
    NSArray *lines = ctx[@"lyricLines"];
    if (!lines.count)
        lines = @[ @{@"text" : hint} ];
    BOOL timed = [lines.firstObject objectForKey:@"time"] != nil;
    BOOL song = ![ctx[@"music"][@"isVideo"] boolValue];
    // Clamp both ends in compact mode so all three slots can show words.
    CGFloat tail = compact ? 0 : timed ? ceil(NSHeight(frame) * .42) : 6;
    NSString *track = TrackKey(ctx);
    CGFloat y = compact ? 0 : 6;
    int index = 0;
    for (NSDictionary *line in lines) {
        ANTimedLine *v = [ANTimedLine wrappingLabelWithString:line[@"text"] ?: @""];
        v.track = track;
        v.pane = p;
        v.seconds = timed ? [line[@"time"] doubleValue] : -1;
        if (timed && !compact)
            v.toolTip = @"Click to seek · Right-click to adjust timing";
        CGFloat pt = compact ? 13 : p.overlay ? (timed ? 19 : 14) : timed ? (song ? 26 : 21) : 16;
        v.font = [NSFont systemFontOfSize:pt weight:NSFontWeightSemibold];
        v.textColor = StoredInk(timed ? 1 : .82);
        v.alphaValue = timed ? .47 : 1;
        v.preferredMaxLayoutWidth = frame.size.width - (compact ? 2 : 12);
        if (compact) {
            v.maximumNumberOfLines = 1;
            v.lineBreakMode = NSLineBreakByTruncatingTail;
            v.frame = NSMakeRect(0, y + 3, v.preferredMaxLayoutWidth, 17);
            y += 22;
        } else {
            v.frame = NSMakeRect(0, y, v.preferredMaxLayoutWidth, ceil(v.fittingSize.height));
            y += v.frame.size.height + (song && timed && !p.overlay ? 26 : 14);
        }
        v.tag = index++;
        [page addSubview:v];
    }
    page.frame = NSMakeRect(0, 0, frame.size.width, MAX(y + tail, frame.size.height));
    if (timed && song && !compact) {
        scroll.wantsLayer = YES;
        CAGradientLayer *fade = [CAGradientLayer layer];
        fade.frame = scroll.bounds;
        fade.autoresizingMask = kCALayerWidthSizable | kCALayerHeightSizable;
        fade.colors = @[ (id)NSColor.clearColor.CGColor, (id)NSColor.blackColor.CGColor,
                         (id)NSColor.blackColor.CGColor, (id)NSColor.clearColor.CGColor ];
        fade.locations = @[ @0, @.04, @.84, @1 ];
        scroll.layer.mask = fade;
    }
    scroll.documentView = page;
    p.lyricView = scroll;
    ShowLyricLine(p);
    return scroll;
}
static double NextLyricBoundary(NSMutableDictionary *ctx, BOOL needed) {
    if (!needed)
        return 1;
    if (![TrackKey(ctx) isEqual:ctx[@"lyricKey"]])
        Lookup(ctx, nil);
    if (A.demo || ![ctx[@"music"][@"playing"] boolValue] || !HasWords(ctx))
        return 1;
    NSDictionary *next = At(ctx[@"lyricLines"], CurrentLine(ctx) + 1);
    double delay = [next[@"time"] doubleValue] - LyricTime(ctx);
    return delay > 0 && delay < 1 ? delay : 1;
}
void UpdateLyrics(void) {
    static NSTimer *boundary;
    [boundary invalidate];
    boundary = nil;
    if (A.locked || A.screensAsleep)
        return;
    NSMutableDictionary *front = PlaybackState(nil);
    BOOL strip = On(@"lyricStrip") && [front[@"music"][@"playing"] boolValue];
    BOOL frontNeeded = strip, songNeeded = NO;
    for (ANPane *p in A.panes) {
        if (!p.window.isVisible)
            continue;
        BOOL video = On(@"lyricsOnline") && [PaneMusic(p)[@"isVideo"] boolValue];
        if (p.lyricView || (p.overlay && [p.state[@"karaokeOpen"] boolValue]) ||
            (video && [p.state[@"kind"] isEqual:@"detail"] && [p.state[@"page"] isEqual:@"home"])) {
            if (PlaybackState(p) == front)
                frontNeeded = YES;
            else
                songNeeded = YES;
        }
    }
    // At most one extra wake-up between ticks, for whichever window needs it first.
    double delay = NextLyricBoundary(front, frontNeeded);
    double songDelay = NextLyricBoundary(A.songPlayback, songNeeded);
    delay = MIN(delay, songDelay);
    if (delay < 1)
        boundary = [NSTimer scheduledTimerWithTimeInterval:MAX(.02, delay) repeats:NO block:^(NSTimer *timer) {
            MusicProgress();
            UpdateLyrics();
        }];
    NSInteger index = strip ? CurrentLine(front) : -1;
    NSString *text = index >= 0 ? String(At(front[@"lyricLines"], index)[@"text"]) : @"";
    BOOL changed = ![text isEqual:String(front[@"lyricStrip"])];
    if (changed)
        front[@"lyricStrip"] = text;
    if (!frontNeeded && !songNeeded && !changed)
        return;
    for (ANPane *p in A.panes.copy) {
        if (!p.window.isVisible)
            continue;
        if (changed && p.overlay && ![p.state[@"expanded"] boolValue] && !p.holding)
            [p render];
        if (p.lyricView)
            ShowLyricLine(p);
    }
}
