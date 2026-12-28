#import "Native.h"
#import <AVFoundation/AVFoundation.h>
#import <ImageIO/ImageIO.h>

static NSTask *stream;
static ANLocalPlayer *player;
static NSMutableDictionary *sources[4];
static uint64_t scores[4], chosen;
static unsigned manualSource;
static double receivedAt[4];
static NSInteger generation;
static BOOL stopping;

ANLocalPlayer *LocalMeterPlayer(void) {
    return chosen == 3 ? player : nil;
}
static NSImage *Thumbnail(NSData *data) {
    if (!data.length || data.length > 10 * 1024 * 1024)
        return nil;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source)
        return nil;
    CGImageRef img = CGImageSourceCreateThumbnailAtIndex(
        source, 0, (__bridge CFDictionaryRef) @{
            (id)kCGImageSourceCreateThumbnailFromImageAlways : @YES,
            (id)kCGImageSourceThumbnailMaxPixelSize : @896,
            (id)kCGImageSourceCreateThumbnailWithTransform : @YES
        });
    CFRelease(source);
    if (!img)
        return nil;
    NSImage *art = [[NSImage alloc] initWithCGImage:img size:NSZeroSize];
    CGImageRelease(img);
    return art;
}
// The two browser feeds may arrive in either order. Preserve the elected
// transport, and share pictures only for matching media from a browser.
static BOOL Conflicts(id a, id b) {
    return String(a).length && String(b).length && ![String(a) isEqual:String(b)];
}
static BOOL SameTrack(NSDictionary *a, NSDictionary *b) {
    return a && b && [String(a[@"app"]) isEqual:String(b[@"app"])] &&
           [String(a[@"bundle"]) isEqual:String(b[@"bundle"])] &&
           [String(a[@"path"]) isEqual:String(b[@"path"])] &&
           [String(a[@"title"]) isEqual:String(b[@"title"])] && !Conflicts(a[@"artist"], b[@"artist"]) &&
           !Conflicts(a[@"mediaID"], b[@"mediaID"]);
}
static BOOL SameBrowserMedia(NSDictionary *web, NSDictionary *system) {
    if (!web || !system || ![system[@"browser"] boolValue] || ![web[@"title"] isEqual:system[@"title"]] ||
        Conflicts(system[@"pairedID"], web[@"mediaID"]) || Conflicts(web[@"pairedID"], system[@"mediaID"]) ||
        Conflicts(web[@"artist"], system[@"artist"]) ||
        [web[@"playing"] boolValue] != [system[@"playing"] boolValue])
        return NO;
    double a = [web[@"duration"] doubleValue], b = [system[@"duration"] doubleValue];
    return !a || !b || fabs(a - b) <= 2;
}

// Prefer the element over guesses from a title or a service. Some WebKit
// sessions only publish a landscape poster, never a URL or a media type.
static BOOL IsVideo(NSDictionary *s) {
    // The YouTube Music catalog and Topic tracks carry video identifiers even for audio.
    if ([s[@"app"] isEqual:@"YouTube Music"] || [s[@"site"] isEqual:@"music.youtube.com"] ||
        ([MusicService(s) isEqual:@"youtube"] && [String(s[@"artist"]) hasSuffix:@" - Topic"]))
        return NO;
    if ([s[@"embedded"] boolValue])
        return YES;
    if (String(s[@"element"]).length)
        return [s[@"element"] isEqual:@"video"];
    NSString *type = String(s[@"mediaType"]).lowercaseString;
    if ([type containsString:@"video"] || [type containsString:@"movie"])
        return YES;
    if ([s[@"path"] length] || [type containsString:@"audio"] || [type containsString:@"music"] ||
        [s[@"bundle"] isEqual:@"com.apple.Music"] || [MusicService(s) isEqual:@"spotify"] ||
        [s[@"site"] isEqual:@"music.youtube.com"] || [s[@"app"] isEqual:@"YouTube Music"])
        return NO;
    if ([MusicService(s) isEqual:@"youtube"])
        return YES;
    if (![s[@"browser"] boolValue] && ![s[@"site"] length])
        return NO;
    NSSize size = [(NSImage *)s[@"art"] size];
    if (size.width && size.height)
        return size.width > size.height * 1.25 || size.height > size.width * 1.25;
    // Browser-only metadata is ambiguous. Give it a video action until
    // its real element or artwork arrives, without silently capturing it.
    return YES;
}
// The browser and Now Playing can describe one session. Never present
// the same track twice or send a browser control to its system mirror.
static BOOL Mirrored(void) {
    if (SameBrowserMedia(sources[1], sources[2]))
        return YES;
    if (![sources[2][@"browser"] boolValue])
        return NO;
    return ([sources[2][@"pairedID"] length] && sources[1]) ||
           (sources[3][@"embedded"] && [sources[3][@"title"] isEqual:sources[2][@"title"]]);
}
static BOOL Available(unsigned i) {
    return scores[i] && !(i == 2 && Mirrored());
}
// The notch follows Now Playing. A detached player follows our one
// music transport, even when another app gains Now Playing.
ANPane *DetachedPlayer(void) {
    for (ANPane *pane in A.panes)
        if ([pane.state[@"detachedMusic"] boolValue] && [pane.state[@"kind"] isEqual:@"detail"])
            return pane;
    return nil;
}
static unsigned SourceFor(ANPane *pane) {
    return A.songPlayback && [pane.state[@"detachedMusic"] boolValue] ? 3 : (unsigned)chosen;
}
NSMutableDictionary *PlaybackState(ANPane *pane) {
    if (pane.preview)
        return pane.state;
    return A.songPlayback && SourceFor(pane) == 3 ? A.songPlayback : A.data;
}
NSDictionary *PaneMusic(ANPane *pane) {
    return PlaybackState(pane)[@"music"];
}
static double Position(unsigned source) {
    NSDictionary *item = sources[source];
    double time = [item[@"elapsed"] doubleValue], length = [item[@"duration"] doubleValue];
    if ([item[@"playing"] boolValue])
        time = source == 3 && player ? player.currentTime : time + MAX(0, CACurrentMediaTime() - receivedAt[source]);
    return length > 0 ? MIN(length, time) : time;
}
static BOOL ChangedDisplay(NSDictionary *old, NSDictionary *item) {
    if (!old || !item)
        return old != item;
    return !SameTrack(old, item) || ![String(old[@"artist"]) isEqual:String(item[@"artist"])] ||
           ![String(old[@"playbackHint"]) isEqual:String(item[@"playbackHint"])] ||
           [old[@"playing"] boolValue] != [item[@"playing"] boolValue] ||
           [old[@"duration"] doubleValue] != [item[@"duration"] doubleValue] ||
           (![item[@"playing"] boolValue] && ![old[@"elapsed"] isEqual:item[@"elapsed"]]) ||
           old[@"art"] != item[@"art"] || old[@"favicon"] != item[@"favicon"] ||
           ![old[@"controlSet"] ?: @[] isEqual:item[@"controlSet"] ?: @[]];
}
// Keep raw source timestamps separate from the interpolated view model.
// The lyric state survives a change of foreground source or window.
static BOOL UpdateSong(void) {
    NSDictionary *raw = sources[3], *previous = A.songPlayback[@"music"];
    if (!raw || ([raw[@"embedded"] boolValue] && ![raw[@"musicPage"] boolValue])) {
        A.songPlayback = nil;
        return previous != nil;
    }
    if (!A.songPlayback || !SameTrack(previous, raw))
        A.songPlayback = [NSMutableDictionary dictionary];
    NSMutableDictionary *song = [raw mutableCopy];
    song[@"elapsed"] = @(Position(3));
    song[@"liked"] = @(IsFavorite(song));
    song[@"isVideo"] = @NO;
    A.songPlayback[@"music"] = song;
    return ChangedDisplay(previous, song);
}
static void Choose(void) {
    static NSUInteger gap;
    uint64_t was = chosen;
    BOOL canSwitch = [A.data[@"canSwitch"] boolValue];
    A.data[@"browserCount"] = @(BrowserCount());
    NSUInteger n = MAX(BrowserCount(), [sources[1][@"sourceCount"] unsignedIntegerValue]);
    BOOL multiple = n > 1 || (Available(1) + Available(2) + Available(3)) > 1;
    A.data[@"canSwitch"] = @(multiple);
    if (!Available(manualSource))
        manualSource = 0;
    BOOL songChanged = UpdateSong();
    ANPane *separate = A.songPlayback ? DetachedPlayer() : nil;
    chosen = manualSource ?: an_panel_source(scores[1], Available(2) ? scores[2] : 0, scores[3], separate != nil);
    NSMutableDictionary *s = chosen == 3 && A.songPlayback ? A.songPlayback[@"music"] :
                             [sources[chosen] mutableCopy] ?: [NSMutableDictionary dictionary];
    NSDictionary *prev = A.data[@"music"];
    if ((chosen == 1 || chosen == 2) && SameBrowserMedia(sources[1], sources[2])) {
        // Each feed has its own namespace. Never pair the same system item
        // with two different web videos just because their titles match.
        sources[2][@"pairedID"] = sources[1][@"mediaID"];
        sources[1][@"pairedID"] = sources[2][@"mediaID"];
        s[@"site"] = sources[1][@"site"];
        s[@"element"] = sources[1][@"element"];
        s[@"frameID"] = sources[1][@"frameID"];
        s[@"favicon"] = sources[1][@"favicon"];
        s[@"art"] = sources[1][@"art"] ?: sources[2][@"art"];
    }
    if ([s[@"site"] isEqual:@"music.youtube.com"])
        s[@"app"] = @"YouTube Music";
    if (chosen)
        s[@"isVideo"] = @(IsVideo(s));
    BOOL kindChanged = [prev[@"isVideo"] boolValue] != [s[@"isVideo"] boolValue] ||
                       ![String(prev[@"frameID"]) isEqual:String(s[@"frameID"])];
    BOOL changed = was != chosen || !SameTrack(prev, s);
    s[@"liked"] = @(IsFavorite(s));
    A.data[@"music"] = s;
    BOOL identityChanged = changed || kindChanged || ![String(prev[@"artist"]) isEqual:String(s[@"artist"])] ||
                           ![String(prev[@"site"]) isEqual:String(s[@"site"])] ||
                           ![String(prev[@"mediaID"]) isEqual:String(s[@"mediaID"])];
    if (identityChanged || [prev[@"playing"] boolValue] != [s[@"playing"] boolValue] ||
        (![s[@"playing"] boolValue] && [prev[@"elapsed"] doubleValue] != [s[@"elapsed"] doubleValue]))
        VideoMediaChanged();
    if (identityChanged) {
        if (chosen == 3 || ![PlaybackKey() isEqual:A.data[@"lyricKey"]]) {
            [A.data removeObjectsForKeys:@[
                @"lyricKey", @"lyricLines", @"lyricNote", @"lyricRequest", @"lyricStrip", @"lyricLead"
            ]];
            for (ANPane *pane in A.panes) {
                if (pane != separate && ([s[@"isVideo"] boolValue] || !chosen)) {
                    [pane.state removeObjectForKey:@"coverOpen"];
                    pane.state[@"lyricsOpen"] = @NO;
                    [pane.state removeObjectForKey:@"karaokeOpen"];
                }
            }
        }
    }
    if (changed || [prev[@"playing"] boolValue] != [s[@"playing"] boolValue])
        ResetWaveform();
    // Another source's heartbeat may update the chooser, but it cannot
    // reset this track's playhead to an earlier snapshot.
    if (chosen)
        s[@"elapsed"] = @(Position((unsigned)chosen));
    A.art = s[@"art"];
    // Keep only the source icon across a short gap between two videos.
    // Do not show the previous thumbnail or turn an ended item into playback.
    if (chosen || !On(@"media"))
        [A.data removeObjectForKey:@"pendingIcon"];
    else if (was == 1 || was == 2) {
        NSImage *icon = MediaIcon(prev);
        if (icon) {
            NSUInteger token = ++gap;
            A.data[@"pendingIcon"] = icon;
            Later(.6, ^{
                if (gap != token || !A.data[@"pendingIcon"] || chosen)
                    return;
                [A.data removeObjectForKey:@"pendingIcon"];
                for (ANPane *p in A.panes)
                    if (p.overlay && ![p.state[@"expanded"] boolValue])
                        [p render];
            });
        }
    }
    if (multiple == canSwitch && !identityChanged && !ChangedDisplay(prev, s) && !(separate && songChanged))
        return;

    if (changed && [s[@"playing"] boolValue] && On(@"tracks"))
        [A notice:0
              head:String(s[@"app"])
              body:String(s[@"title"])
            symbol:@"music.note"
              page:@"home"
             agent:@""];
    for (ANPane *p in A.panes.copy) {
        if (p == separate && !songChanged)
            continue;
        if (p.editing || p.holding || !p.window.isVisible || [p.state[@"kind"] isEqual:@"settings"])
            continue;
        if (OwnsYouTube(p) || (p.overlay && ![p.state[@"expanded"] boolValue]) || [p.state[@"page"] isEqual:@"home"])
            [p render];
    }
}
static double Number(id v) {
    return [v isKindOfClass:NSNumber.class] && isfinite([v doubleValue]) ? [v doubleValue] : 0;
}
static void Receive(unsigned source, NSDictionary *item) {
    receivedAt[source] = CACurrentMediaTime();
    if (!item.count) {
        scores[source] = 0;
        sources[source] = nil;
        Choose();
        return;
    }
    NSMutableDictionary *m = [item mutableCopy];
    if (!String(m[@"title"]).length)
        m[@"title"] = @"Playing audio";
    BOOL same = SameTrack(sources[source], m);
    if (same)
        m[@"pairedID"] = sources[source][@"pairedID"];
    BOOL active = Number(m[@"playing"]) > 0;
    BOOL began = active && (scores[source] <= 1 || !same);
    if (began || (manualSource == source && !active && scores[source] > 1))
        manualSource = 0;
    if (source == 3 && [m[@"embedded"] boolValue] && !same && !active &&
        (![m[@"musicPage"] boolValue] || !DetachedPlayer()))
        manualSource = 3; // The newly selected embed must be visible before its first play.
    if (source == 1 && [m[@"selectedByUser"] boolValue])
        manualSource = 1;
    if (!active)
        scores[source] = 1;
    else if (began)
        scores[source] = (uint64_t)(receivedAt[source] * 1000000);
    m[@"playing"] = @(active);
    m[@"elapsed"] = @(MAX(0, Number(m[@"elapsed"])));
    m[@"duration"] = @(MAX(0, floor(Number(m[@"duration"]))));
    sources[source] = m;
    Choose();
}
void EmbeddedMedia(NSDictionary *song) {
    if (song || [sources[3][@"embedded"] boolValue])
        Receive(3, song);
}
static NSImage *DecodedImage(NSString *bytes) {
    if (!bytes.length || bytes.length > 14 * 1024 * 1024)
        return nil;
    return Thumbnail([[NSData alloc] initWithBase64EncodedString:bytes options:0]);
}

void WebMedia(NSDictionary *item) {
    if (!On(@"media"))
        return;
    if (!item.count) {
        Receive(1, nil);
        return;
    }
    NSDictionary *old = sources[1];
    NSMutableDictionary *m = [item mutableCopy];
    if ([m[@"element"] isEqual:@"video"] && [String(m[@"mediaID"]) length])
        m[@"frameID"] = m[@"mediaID"];
    BOOL sameSite = [old[@"app"] isEqual:m[@"app"]];
    // The browser issues a new token for every video. Its title and author
    // may settle later than the image, especially on in-page navigation.
    BOOL same = sameSite && String(m[@"mediaID"]).length && [m[@"mediaID"] isEqual:old[@"mediaID"]];
    if (same && !String(m[@"title"]).length)
        m[@"title"] = old[@"title"];
    if (!String(m[@"mediaID"]).length)
        same = SameTrack(old, m);
    for (NSString *key in @[ @"artworkData", @"faviconData" ]) {
        BOOL cover = [key isEqual:@"artworkData"];
        NSString *field = cover ? @"art" : @"favicon";
        BOOL reuse = cover ? same : sameSite;
        NSString *data = String(m[key]);
        if (reuse && [data isEqual:old[key]] && old[field])
            m[field] = old[field];
        else {
            NSImage *image = data.length <= (cover ? 48000 : 12000) ? DecodedImage(data) : nil;
            if (!image && reuse) {
                image = old[field];
                m[key] = old[key];
            }
            m[field] = image;
        }
    }
    Receive(1, m);
}

// The adapter sends a complete event at each title change, then just the
// changed fields. A poster arriving several seconds later is still usable.
static NSMutableDictionary *snapshot;
static NSDictionary *recentSystemItem;
// WebKit can publish Now Playing before it knows the host application or
// title. Treat that report as a mirror only while we own a matching embed.
// Check the original metadata, before Receive adds the "Playing audio" label.
static BOOL ReportsOwnPlayer(NSDictionary *event, NSString *bundle) {
    if ([bundle isEqual:NSBundle.mainBundle.bundleIdentifier] ||
        Number(event[@"processIdentifier"]) == NSProcessInfo.processInfo.processIdentifier)
        return YES;
    NSDictionary *embed = sources[3];
    if (![embed[@"embedded"] boolValue] || ![bundle isEqual:@"com.apple.WebKit.GPU"] ||
        String(event[@"title"]).length || String(event[@"artist"]).length)
        return NO;
    double ours = Number(embed[@"duration"]), reported = Number(event[@"durationMicros"]) / 1e6;
    return !ours || !reported || fabs(ours - reported) <= 2;
}

void SystemMediaEvent(NSDictionary *values, BOOL delta) {
    if (delta && !snapshot.count)
        return;
    if (!delta || !snapshot)
        snapshot = [NSMutableDictionary dictionary];
    for (NSString *key in values)
        snapshot[key] = values[key] == NSNull.null ? nil : values[key];
    [snapshot removeObjectForKey:@"art"];
    NSDictionary *d = snapshot;
    if (!d.count) {
        // A player may disconnect for one update. Nothing is displayed from
        // this cache until the app, track and nonempty identifier agree.
        if (sources[2][@"art"] && String(sources[2][@"mediaID"]).length) {
            NSDictionary *last = recentSystemItem = sources[2];
            Later(.6, ^{
                if (recentSystemItem == last)
                    recentSystemItem = nil;
            });
        }
        Receive(2, nil);
        return;
    }
    NSString *bundle = String(d[@"parentApplicationBundleIdentifier"]);
    if (!bundle.length)
        bundle = String(d[@"bundleIdentifier"]);
    if (ReportsOwnPlayer(d, bundle)) {
        // Keep the raw snapshot. A later delta may identify another client.
        if (sources[2])
            Receive(2, nil);
        return;
    }
    NSString *app =
        [NSRunningApplication runningApplicationsWithBundleIdentifier:bundle].firstObject.localizedName
            ?: bundle.pathExtension;
    if (!app.length)
        app = @"macOS";
    double pos = Number(d[@"elapsedTimeMicros"]) / 1e6, stamp = Number(d[@"timestampEpochMicros"]) / 1e6;
    if (Number(d[@"playing"]) && stamp > 0)
        pos += MAX(0, NSDate.date.timeIntervalSince1970 - stamp) * Number(d[@"playbackRate"]);
    NSString *identity = String(d[@"contentItemIdentifier"]);
    if (!identity.length)
        identity = String(d[@"uniqueIdentifier"]);
    BOOL browser =
        [d[@"bundleIdentifier"] isEqual:@"com.apple.WebKit.GPU"] || [@[
            @"com.apple.Safari", @"com.google.Chrome", @"org.mozilla.firefox", @"company.thebrowser.Browser",
            @"com.brave.Browser", @"com.microsoft.edgemac", @"org.chromium.Chromium", @"com.vivaldi.Vivaldi"
        ] containsObject:bundle];
    if ([d[@"bundleIdentifier"] isEqual:@"com.apple.WebKit.GPU"] && ![bundle isEqual:@"com.apple.Safari"])
        app = @"WebKit";
    NSMutableDictionary *item = [@{
        @"title" : String(d[@"title"]),
        @"artist" : String(d[@"artist"]),
        @"mediaID" : identity,
        @"app" : app,
        @"bundle" : bundle,
        @"browser" : @(browser),
        @"mediaType" : String(d[@"mediaType"]),
        @"playing" : @(Number(d[@"playing"]) > 0),
        @"duration" : @(Number(d[@"durationMicros"]) / 1e6),
        @"elapsed" : @(pos)
    } mutableCopy];
    NSDictionary *old = sources[2];
    if (!old && identity.length && [identity isEqual:recentSystemItem[@"mediaID"]])
        old = recentSystemItem;
    recentSystemItem = nil;
    if (identity.length && [identity isEqual:old[@"mediaID"]] && [bundle isEqual:old[@"bundle"]]) {
        if (!String(item[@"title"]).length)
            item[@"title"] = old[@"title"];
        if (!String(item[@"artist"]).length && [item[@"title"] isEqual:old[@"title"]])
            item[@"artist"] = old[@"artist"];
    }
    NSArray *commands = [d[@"supportedCommands"] isKindOfClass:NSArray.class] ? d[@"supportedCommands"] : @[];
    item[@"limited"] = @(commands.count > 0);
    item[@"controlSet"] = commands;
    for (NSDictionary *cap in commands)
        if ([cap[@"enabled"] boolValue])
            item[Format(@"c%d", [cap[@"id"] intValue])] = @YES;
    // Keep decoded images on their source, never in a position-only patch.
    BOOL same = SameTrack(old, item);
    if (same && !identity.length)
        item[@"mediaID"] = old[@"mediaID"];
    item[@"art"] = values[@"art"] != NSNull.null ? values[@"art"] : nil;
    if (!item[@"art"] && same)
        item[@"art"] = old[@"art"];
    Receive(2, item);
}

static NSTask *Adapter(NSArray *args) {
    NSString *resources = NSBundle.mainBundle.resourcePath;
    NSString *framework = [NSBundle.mainBundle.privateFrameworksPath
        stringByAppendingPathComponent:@"MediaRemoteAdapter.framework"];
    if (!framework)
        return nil;
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/perl"];
    task.arguments = [@[ [resources stringByAppendingPathComponent:@"mediaremote-adapter.pl"], framework ]
        arrayByAddingObjectsFromArray:args];
    task.standardInput = NSFileHandle.fileHandleWithNullDevice;
    task.standardError = NSFileHandle.fileHandleWithNullDevice;
    task.standardOutput = NSFileHandle.fileHandleWithNullDevice;
    return task;
}
static void Remote(NSArray *args) {
    NSTask *task = Adapter(args);
    task.terminationHandler = ^(NSTask *done) {
        if (done.terminationStatus != 0)
            Later(0, ^{
                [A notice:3
                      head:@"Music"
                      body:@"Player declined this control"
                    symbol:@"music.note"
                      page:@"home"
                     agent:@""];
            });
    };
    [task launchAndReturnError:nil];
}
void StopMedia(void) {
    EndYouTube();
    StopWaveform();
    snapshot = nil;
    generation++;
    stopping = YES;
    if (stream.running)
        [stream terminate];
    stream = nil;
    [player stop];
    player = nil;
}
void MusicConnect(void) {
    snapshot = nil;
    recentSystemItem = nil;
    generation++;
    NSInteger seq = generation;
    if (stream.running)
        [stream terminate];
    stream = nil;
    stopping = NO;
    if (!On(@"media") || A.demo) {
        ClearWebPlayers();
        scores[1] = scores[2] = 0;
        sources[1] = sources[2] = nil;
        Choose();
        return;
    }
    stream = Adapter(@[ @"stream", @"--micros", @"--allow-missing-title", @"--debounce=100" ]);
    NSPipe *pipe = [NSPipe pipe];
    stream.standardOutput = pipe;
    NSFileHandle *reader = pipe.fileHandleForReading;
    NSMutableData *buf = [NSMutableData data];
    reader.readabilityHandler = ^(NSFileHandle *handle) {
        @autoreleasepool {
            NSData *part = handle.availableData;
            if (!part.length) {
                handle.readabilityHandler = nil;
                return;
            }
            [buf appendData:part];
            while (buf.length) {
                const unsigned char *b = buf.bytes, *end = memchr(b, '\n', buf.length);
                if (!end) {
                    if (buf.length > 20 * 1024 * 1024)
                        [buf setLength:0];
                    break;
                }
                NSRange range = NSMakeRange(0, (end - b) + 1);
                id obj = [NSJSONSerialization JSONObjectWithData:[buf subdataWithRange:range]
                                                         options:0
                                                           error:nil];
                [buf replaceBytesInRange:range withBytes:NULL length:0];
                if ([obj isKindOfClass:NSDictionary.class] &&
                    [obj[@"payload"] isKindOfClass:NSDictionary.class]) {
                    NSMutableDictionary *event = [obj[@"payload"] mutableCopy];
                    BOOL delta = [obj[@"diff"] boolValue];
                    // Downsample off the main thread. Keep only the thumbnail.
                    if (event[@"artworkData"]) {
                        event[@"art"] = DecodedImage(String(event[@"artworkData"])) ?: NSNull.null;
                        [event removeObjectForKey:@"artworkData"];
                    }
                    Later(0, ^{
                        if (seq == generation)
                            SystemMediaEvent(event, delta);
                    });
                }
            }
        }
    };
    stream.terminationHandler = ^(NSTask *task) {
        Later(0, ^{
            if (seq != generation || stopping)
                return;
            Receive(2, nil);
            Later(12, ^{
                if (seq == generation && !stopping)
                    MusicConnect();
            });
        });
    };
    if (![stream launchAndReturnError:nil]) {
        reader.readabilityHandler = nil;
        stream = nil;
    }
}
void StopLocalFile(void) {
    if (!player && !sources[3])
        return;
    [player stop];
    player = nil;
    Receive(3, nil);
    SyncWaveform();
}
BOOL StartLocalFile(NSString *path) {
    if (!path.length || A.locked)
        return NO;
    NSURL *url = [NSURL fileURLWithPath:path];
    ANLocalPlayer *candidate = [[ANLocalPlayer alloc] initWithURL:url];
    if (!candidate)
        return NO;
    EndYouTube();
    [player stop];
    player = candidate;
    if (![player play]) {
        Receive(3, nil);
        [A notice:2
              head:@"Music"
              body:@"Could not play this audio file"
            symbol:@"exclamationmark.circle"
              page:@"home"
             agent:@""];
        return NO;
    }
    NSMutableDictionary *m = [@{
        @"title" : url.lastPathComponent.stringByDeletingPathExtension,
        @"path" : url.path,
        @"artist" : @"",
        @"app" : @"Local audio",
        @"playing" : @YES,
        @"duration" : @(player.duration),
        @"elapsed" : @0
    } mutableCopy];
    Receive(3, m);
    // Replaying the same file replaces its node without changing the title
    // or duration. Choose may skip rendering, but the tap must still move.
    SyncWaveform();
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        AVURLAsset *asset = [AVURLAsset URLAssetWithURL:url options:nil];
        NSMutableDictionary *fields = [NSMutableDictionary dictionary];
        for (AVMetadataItem *item in asset.commonMetadata) {
            if ([item.commonKey isEqual:AVMetadataCommonKeyArtwork])
                fields[@"art"] = Thumbnail(item.dataValue);
            if ([item.commonKey isEqual:AVMetadataCommonKeyTitle] && item.stringValue)
                fields[@"title"] = item.stringValue;
            if ([item.commonKey isEqual:AVMetadataCommonKeyAlbumName] && item.stringValue)
                fields[@"album"] = item.stringValue;
            if ([item.commonKey isEqual:AVMetadataCommonKeyArtist] && item.stringValue)
                fields[@"artist"] = item.stringValue;
        }
        Later(0, ^{
            if ([sources[3][@"path"] isEqual:url.path]) {
                [sources[3] addEntriesFromDictionary:fields];
                Choose();
            }
        });
    });
    return YES;
}
void PlayLocalFile(NSString *path) {
    if (path.length)
        PlayAmong(nil, @{
            @"path" : path,
            @"title" : path.lastPathComponent.stringByDeletingPathExtension,
            @"app" : @"Local audio"
        },
                  @[], @"Local files");
}
// Only trust the player attribution or a host boundary. A tab title may name
// another service, and a browser name alone does not identify a website.
NSString *MusicService(NSDictionary *item) {
    if (!String(item[@"title"]).length)
        return nil;
    NSString *name = String(item[@"site"]).lowercaseString;
    if (!name.length)
        name = [String(item[@"app"]).lowercaseString componentsSeparatedByString:@" · "].lastObject;
    if ([item[@"bundle"] isEqual:@"com.spotify.client"] || [name isEqual:@"spotify"] ||
        [name isEqual:@"spotify.com"] || [name hasSuffix:@".spotify.com"])
        return @"spotify";
    if ([name isEqual:@"youtube"] || [name isEqual:@"youtube music"] || [name isEqual:@"youtube.com"] ||
        [name hasSuffix:@".youtube.com"] || [name isEqual:@"youtu.be"] ||
        [name isEqual:@"youtube-nocookie.com"] || [name hasSuffix:@".youtube-nocookie.com"])
        return @"youtube";
    return nil;
}
NSImage *ServiceIcon(NSString *provider) {
    static NSMutableDictionary *images;
    if (!images)
        images = [NSMutableDictionary dictionary];
    NSImage *icon = images[provider];
    if (!icon) {
        NSURL *url = [NSBundle.mainBundle URLForResource:provider withExtension:@"svg"];
        if (!url)
            return nil;
        icon = [[NSImage alloc] initWithContentsOfURL:url];
        if (!icon)
            return nil;
        icon.size = [provider isEqual:@"spotify"] ? NSMakeSize(16, 16) : NSMakeSize(20, 14);
        images[provider] = icon;
    }
    return icon;
}
// Use the site's own favicon when available. The OS sometimes identifies
// only the browser, in which case use its installed icon without guessing.
NSImage *MediaIcon(NSDictionary *item) {
    NSString *provider = MusicService(item);
    if ([provider isEqual:@"spotify"])
        return ServiceIcon(provider);
    NSString *bundle = String(item[@"bundle"]);
    NSString *site = String(item[@"site"]).lowercaseString;
    if (!site.length)
        site = String(item[@"app"]).lowercaseString;
    BOOL music = [bundle isEqual:@"com.apple.Music"] || [site isEqual:@"apple music"] ||
                 [site isEqual:@"music.apple.com"] || [site hasSuffix:@".music.apple.com"];
    if (music)
        bundle = @"com.apple.Music";
    else if (item[@"favicon"])
        return item[@"favicon"];
    else if ([provider isEqual:@"youtube"])
        return ServiceIcon(provider);
    if (!bundle.length || [bundle isEqual:NSBundle.mainBundle.bundleIdentifier])
        return nil;
    static NSCache *icons;
    if (!icons) {
        icons = [NSCache new];
        icons.countLimit = 12;
    }
    NSImage *icon = [icons objectForKey:bundle];
    if (!icon) {
        NSWorkspace *workspace = NSWorkspace.sharedWorkspace;
        NSURL *app = [workspace URLForApplicationWithBundleIdentifier:bundle];
        if (app)
            icon = [workspace iconForFile:app.path];
        if (icon)
            [icons setObject:icon forKey:bundle];
    }
    return icon;
}
static void SwitchSource(void) {
    if (chosen == 1 && CycleBrowser(NO))
        return;
    for (unsigned step = 1; step <= 3; ++step) {
        unsigned candidate = (chosen + step - 1) % 3 + 1;
        if (!Available(candidate))
            continue;
        manualSource = candidate;
        if (candidate != 1 || !CycleBrowser(YES))
            Choose();
        return;
    }
}
BOOL MusicAction(ANPane *p, NSString *op, NSString *data) {
    unsigned source = SourceFor(p);
    if ([op isEqual:@"switchSource"]) {
        SwitchSource();
        return YES;
    }

    if ([op isEqual:@"media"]) {
        if (data.integerValue == 5 &&
            source == 3 && PreviousSong(p))
            return YES;
        if (data.integerValue == 4 && (source == 3 || (!A.songPlayback && !A.data[@"queueCurrent"])) &&
            ([A.data[@"upNext"] count] || A.data[@"mixRequest"])) {
            if (!AdvanceQueue())
                [p warn:@"Check the next track or enable YouTube Music."];
            return YES;
        }
        if (source == 3 && [sources[3][@"embedded"] boolValue]) {
            if (data.integerValue == 5)
                SeekIn(p, 0);
            else if (data.integerValue == 2)
                ControlYouTube([sources[3][@"playing"] boolValue] ? @"pause" : @"play", 0);
        } else if (source == 3) {
            if (data.integerValue == 2) {
                if (player.playing)
                    [player pause];
                else
                    [player play];
                sources[3][@"playing"] = @(player.playing);
                sources[3][@"elapsed"] = @(player.currentTime);
                Receive(3, sources[3]);
            } else if (data.integerValue == 5)
                SeekIn(p, 0);
        } else if (source == 1)
            BrowserSend(data);
        else if (source == 2)
            Remote(@[ @"send", data ]);
        else if (!A.demo)
            return MusicAction(p, @"openAudio", @"");
    } else if ([op isEqual:@"openAudio"]) {
        NSOpenPanel *open = NSOpenPanel.openPanel;
        open.allowedContentTypes = @[ UTTypeAudio ];
        open.allowsMultipleSelection = YES;
        p.holding = YES;
        [open beginWithCompletionHandler:^(NSModalResponse result) {
            p.holding = NO;
            if (result == NSModalResponseOK && open.URLs.count) {
                NSMutableArray *recent = [NSMutableArray array];
                for (NSURL *url in open.URLs) {
                    NSDictionary *item = @{
                        @"path" : url.path,
                        @"app" : @"Local audio",
                        @"title" : url.lastPathComponent.stringByDeletingPathExtension
                    };
                    [recent addObject:item];
                }
                A.data[@"recent"] = recent;
                PlayAmong(p, recent.firstObject, [recent subarrayWithRange:NSMakeRange(1, recent.count - 1)],
                          @"Local files");
                [p act:@"page:home"];
            }
        }];
    } else if ([op isEqual:@"openSource"]) {
        NSString *bundle = PaneMusic(p)[@"bundle"];
        if (bundle.length)
            [[NSRunningApplication runningApplicationsWithBundleIdentifier:bundle].firstObject
                activateWithOptions:0];
        else if (source == 1)
            BrowserSend(@"reveal");
        else if (source == 3 && [sources[3][@"embedded"] boolValue])
            RevealYouTube();
        else if (source == 3)
            [NSWorkspace.sharedWorkspace
                activateFileViewerSelectingURLs:@[ [NSURL fileURLWithPath:sources[3][@"path"]] ]];
    } else if ([op isEqual:@"like"]) {
        ToggleFavorite(PaneMusic(p));
        [A refresh];
    } else if ([op isEqual:@"track"]) {
        NSDictionary *item = At(A.data[@"liked"], data.integerValue);
        if ([item[@"path"] length])
            PlayLocalFile(item[@"path"]);
        else
            [p act:@"library:liked"];
    } else
        return NO;
    return YES;
}
static void DisplayPosition(unsigned source) {
    for (ANPane *pane in A.panes) {
        if (SourceFor(pane) != source || ![pane.state[@"page"] isEqual:@"home"])
            continue;
        NSDictionary *item = PaneMusic(pane);
        double seconds = [item[@"elapsed"] doubleValue], d = [item[@"duration"] doubleValue];
        NSInteger elapsed = (NSInteger)floor(seconds);
        for (NSView *v in pane.container.subviews) {
            if ([v.identifier isEqual:@"progress"] && d > 0)
                [(NSSlider *)v setDoubleValue:seconds / d];
            if ([v.identifier isEqual:@"elapsed"])
                [(NSTextField *)v setStringValue:Format(@"%ld:%02ld", elapsed / 60, elapsed % 60)];
        }
    }
}
void SeekIn(ANPane *pane, double fraction) {
    unsigned source = SourceFor(pane);
    if (!source || !isfinite(fraction))
        return;
    if (source == chosen)
        ResetWaveform();
    double t = MAX(0, MIN(1, fraction)) * [PaneMusic(pane)[@"duration"] doubleValue];
    if (source == 3 && [sources[3][@"embedded"] boolValue])
        ControlYouTube(@"seek", t);
    else if (source == 3)
        player.currentTime = t;
    else if (source == 1)
        BrowserSend(Format(@"seek:%f", t));
    else if (source == 2)
        Remote(@[ @"seek", Format(@"%.0f", 1e6 * t) ]);
    if ([PaneMusic(pane) isKindOfClass:NSMutableDictionary.class])
        PlaybackState(pane)[@"music"][@"elapsed"] = @(t);
    sources[source][@"elapsed"] = @(t);
    receivedAt[source] = CACurrentMediaTime();
    DisplayPosition(source);
    UpdateLyrics();
}
void Seek(double fraction) {
    SeekIn(nil, fraction);
}
void MusicProgress(void) {
    if (player && !player.playing && [sources[3][@"playing"] boolValue]) {
        if (AdvanceQueue())
            return;
        sources[3][@"playing"] = @NO;
        sources[3][@"elapsed"] = @0;
        Receive(3, sources[3]);
    }
    if ([A.data[@"music"][@"playing"] boolValue] && chosen) {
        A.data[@"music"][@"elapsed"] = @(Position((unsigned)chosen));
        DisplayPosition((unsigned)chosen);
    }
    if (chosen != 3 && [A.songPlayback[@"music"][@"playing"] boolValue]) {
        A.songPlayback[@"music"][@"elapsed"] = @(Position(3));
        DisplayPosition(3);
    }
}
