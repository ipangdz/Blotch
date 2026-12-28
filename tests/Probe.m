#import "Native.h"
#import "AgentWire.h"
#import <Carbon/Carbon.h>
#import <WebKit/WebKit.h>
#import <AVFoundation/AVFoundation.h>
#import <crt_externs.h>
#import <spawn.h>
#import <sys/wait.h>
// Use Foundation's typed getters and setters with a per-instance memory
// store. NSArgumentDomain is global across instances in the same process.
@interface ANProbeDefaults : NSUserDefaults
@property NSMutableDictionary *values;
@property NSDictionary *fallbacks;
@end
@implementation ANProbeDefaults
- (void)registerDefaults:(NSDictionary *)defaults {
    self.fallbacks = defaults.copy;
}
- (id)objectForKey:(NSString *)key {
    return _values[key] ?: _fallbacks[key];
}
- (void)setObject:(id)value forKey:(NSString *)key {
    if (!_values)
        _values = [NSMutableDictionary dictionary];
    _values[key] = [value copy];
}
- (void)removeObjectForKey:(NSString *)key {
    [_values removeObjectForKey:key];
}
@end

// Only paired launches and the menu readback check require disk persistence.
// Use a stable domain per checkout and test, never a PID in a persistent name.
static NSString *persistentSuite;
static BOOL saving;
void PrepareProbe(NSArray<NSString *> *args) {
    BOOL waveTest = [args containsObject:@"--wave-check"] || [args containsObject:@"--wave-output-check"];
    A.testing = waveTest || [args containsObject:@"--probe"] || [args containsObject:@"--bench"] ||
               [args containsObject:@"--live-check"] || [args containsObject:@"--host-check"] ||
               [args containsObject:@"--spaces-check"] || [args containsObject:@"--offline-check"];
    A.demo = [args containsObject:@"--probe"] || [args containsObject:@"--spaces-check"] ||
            [args containsObject:@"--host-check"];
    if (!A.testing)
        return;
    BOOL style = [args containsObject:@"--save-style"] || [args containsObject:@"--read-style"];
    BOOL menu = [args containsObject:@"--settings-check"];
    if (style || menu || [args containsObject:@"--placement-check"]) {
        NSString *root = NSFileManager.defaultManager.currentDirectoryPath;
        NSString *kind = menu ? @"menu" : style ? @"style" : @"placement";
        persistentSuite = Format(@"dev.blotch.app.tests.%@.%lx", kind, (unsigned long)root.hash);
        saving = [args containsObject:@"--save-style"] || [args containsObject:@"--save"];
        A.prefs = [[NSUserDefaults alloc] initWithSuiteName:persistentSuite];
        if (saving || menu)
            [A.prefs removePersistentDomainForName:persistentSuite];
    } else {
        A.prefs = [[ANProbeDefaults alloc] initWithSuiteName:@"dev.blotch.app.tests.temporary"];
    }
    A.data[@"benchmark"] = @([args containsObject:@"--bench"]);
    if (waveTest) {
        [A.prefs setBool:NO forKey:@"waveform"];
        [A.prefs setBool:NO forKey:@"hover"];
        [A.prefs setBool:NO forKey:@"tracks"];
        [A.prefs setBool:NO forKey:@"motion"];
        [A.prefs setBool:NO forKey:@"hud"];
    }
    if (waveTest || [args containsObject:@"--offline-check"]) {
        [A.prefs setBool:NO forKey:@"media"];
        [A.prefs setBool:NO forKey:@"agentOptIn"];
    }
}

void FinishProbePreferences(void) {
    if (persistentSuite) {
        [A.prefs synchronize];
        if (!saving) {
            [A.prefs removePersistentDomainForName:persistentSuite];
            [A.prefs synchronize];
        }
    }
}

static int failures = 0;
extern void TestClip(NSPasteboard *);
static void Check(BOOL ok, const char *what) {
    printf("%s  %s\n", ok ? "PASS" : "FAIL", what);
    fflush(stdout);
    if (!ok)
        failures++;
}
static void Finish(void) {
    StopMedia();
    FinishProbePreferences();
    fflush(stdout);
    exit(failures ? 1 : 0);
}
void ProbeFixtures(void) {
    [A.prefs setBool:NO forKey:@"motion"];
    NSArray *args = NSProcessInfo.processInfo.arguments;
    // Sample conversations need an opted-in profile. Default, upgrade and
    // Settings tests start from the actual preferences registered by the app.
    if (![args containsObject:@"--bridge-check"] && ![args containsObject:@"--settings-check"] &&
        ![args containsObject:@"--find-setting-check"])
        [A.prefs setBool:YES forKey:@"agentOptIn"];
    A.data[@"working"] = @2;
    A.data[@"asks"] = @1;
    A.data[@"connected"] = @YES;
    A.data[@"music"] = [@{
        @"title" : @"Late Night Transit",
        @"artist" : @"Studio session",
        @"app" : @"YouTube Music",
        @"duration" : @276,
        @"elapsed" : @94,
        @"playing" : @YES
    } mutableCopy];
    A.art = nil;
    A.data[@"agents"] = @[
        @{
            @"id" : @"sample-a",
            @"processState" : @"alive",
            @"activity" : @"needs_input",
            @"runner" : @"Codex",
            @"project" : @"Blotch",
            @"title" : @"Check the player controls"
        },
        @{
            @"id" : @"sample-b",
            @"processState" : @"alive",
            @"activity" : @"working",
            @"runner" : @"Claude",
            @"project" : @"WebKit",
            @"title" : @"Review tab playback"
        },
        @{
            @"id" : @"sample-c",
            @"processState" : @"alive",
            @"activity" : @"working",
            @"runner" : @"Codex",
            @"project" : @"Agent",
            @"title" : @"Run the desktop tests"
        }
    ];
    A.data[@"fixtureQuestion"] = @{
        @"stamp" : @"sample-1",
        @"question" : @"How should I check the player?",
        @"detail" : @"make test\nOnly the isolated test profile will be used.",
        @"options" :
            @[ @{@"key" : @"1", @"label" : @"Run locally"}, @{@"key" : @"2", @"label" : @"Skip for now"} ]
    };
    A.data[@"files"] = @[];
    [A.prefs setObject:@"Keep the player visible while a build is running." forKey:@"note"];
}
// Wait without running AppKit's event loop. Advancing the meter in the
// middle of a six-view comparison would sample different audio intervals.
// WindowServer preserves the actual layer mask on the notch's top corners.
static BOOL SnapshotWindow(NSWindow *window, NSString *path) {
    NSString *target = Format(@"-l%ld", (long)window.windowNumber);
    char *args[] = {"/usr/sbin/screencapture",
                    "-x",
                    "-o",
                    (char *)target.UTF8String,
                    (char *)path.fileSystemRepresentation,
                    NULL};
    pid_t pid;
    if (posix_spawn(&pid, args[0], NULL, NULL, args, *_NSGetEnviron()) != 0)
        return NO;
    int status;
    pid_t result;
    do {
        result = waitpid(pid, &status, 0);
    } while (result == -1 && errno == EINTR);
    return result == pid && WIFEXITED(status) && WEXITSTATUS(status) == 0;
}
static void CapturePanelImage(ANPane *p, NSString *name, BOOL useWindowServer) {
    [p.window display];
    for (NSView *child in p.container.subviews) {
        if (!NSContainsRect(p.container.bounds, child.frame)) {
            Check(NO, Format(@"%@ %@ exceeds visible bounds %@", name, child.identifier,
                             NSStringFromRect(child.frame))
                          .UTF8String);
        }
    }
    NSView *v = p.canvas;
    NSBitmapImageRep *image = [v bitmapImageRepForCachingDisplayInRect:v.bounds];
    [v cacheDisplayInRect:v.bounds toBitmapImageRep:image];
    NSString *path = Format(@".build/evidence/%@.png", name);
    BOOL presented = useWindowServer && CGPreflightScreenCaptureAccess() && p.window.isVisible;
    for (int attempt = 0; presented && attempt < 3; attempt++) {
        [p.window displayIfNeeded];
        [CATransaction flush];
        // This probe drives several actions synchronously on the main thread.
        // Give WindowServer a presentation before sampling this specific window.
        [NSThread sleepForTimeInterval:.05];
        if (!SnapshotWindow(p.window, path))
            break;
        NSImageRep *capture = [NSBitmapImageRep imageRepWithContentsOfFile:path];
        if (!p.overlay || (capture.pixelsHigh == image.pixelsHigh && capture.pixelsWide == image.pixelsWide))
            return;
        printf("%s capture %ldx%ld, current view %ldx%ld, attempt %d\n", name.UTF8String,
               (long)capture.pixelsWide, (long)capture.pixelsHigh, (long)image.pixelsWide,
               (long)image.pixelsHigh, attempt + 1);
        if (attempt == 2)
            Check(NO, "WindowServer capture matches current layout");
    }
    if (![[image representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path
                                                                                   atomically:YES])
        Check(NO, "snapshot");
}
static void CapturePanel(ANPane *p, NSString *name) {
    CapturePanelImage(p, name, YES);
}
extern void TestDownloads(void);
@interface ANTestDrop : NSObject
@property NSPasteboard *draggingPasteboard;
@end
@implementation ANTestDrop
@end

static void DownloadCheck(ANPane *p) {
    A.testPath = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:A.testPath withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *target = [A.testPath stringByAppendingPathComponent:@"Recording.mov"];
    NSString *part = [target stringByAppendingPathExtension:@"crdownload"];
    [fm createFileAtPath:part contents:[NSMutableData dataWithLength:8900] attributes:nil];
    [A.prefs setBool:YES forKey:@"downloads"];
    TestDownloads();
    Later(.32, ^{
        Check([A.data[@"downloads"] count] == 1, "recognize a partial download");
        [p act:@"page:downloads"];
        CapturePanel(p, @"downloads");
        [fm moveItemAtPath:part toPath:target error:nil];
        Later(.38, ^{
            Check([A.data[@"downloads"] count] == 0 && [A.data[@"noticeHead"] isEqual:@"Downloaded"],
                  "folder watcher recognizes completed download without a manual refresh");
            [fm removeItemAtPath:A.testPath error:nil];
            Finish();
        });
    });
}
static void SampleHUD(ANPane *p) {
    [A.notices removeAllObjects];
    [A notice:3 head:@"Volume" body:@"Volume    75%" symbol:@"speaker.wave.2.fill" page:@"stats" agent:@""];
    CapturePanel(p, @"volume");
    [A notice:3 head:@"Brightness" body:@"Brightness    60%" symbol:@"sun.max.fill" page:@"stats" agent:@""];
    CapturePanel(p, @"brightness");
    ShowBattery(100, YES, NO);
    CapturePanel(p, @"battery-full");
    Check([A.data[@"noticeIcon"] isEqual:@"battery.100"], "full charge uses the full battery symbol");
    ShowBattery(75, NO, NO);
    CapturePanel(p, @"battery-normal");
    Check([A.data[@"noticeIcon"] isEqual:@"battery.75"], "unplugged icon follows the charge level");
    ShowBattery(61, YES, YES);
    CapturePanel(p, @"battery-charging");
    Check([A.data[@"noticeIcon"] isEqual:@"battery.100.bolt"], "charging adds a bolt");
    ShowBattery(10, NO, NO);
    CapturePanel(p, @"battery-critical");
    ShowBattery(20, NO, NO);
    CapturePanel(p, @"battery");
    Check([A.data[@"notice"] containsString:@"20%"], "HUD replacement without a queue of old values");
    [A.notices removeAllObjects];
    [A notice:5 head:@"Downloading" body:@"Design.zip" symbol:@"arrow.down.circle" page:@"downloads" agent:@""];
    CapturePanel(p, @"download-progress");
    [A notice:4
          head:@"Downloaded"
          body:@"Design.zip"
        symbol:@"checkmark.circle.fill"
          page:@"downloads"
         agent:@""];
    CapturePanel(p, @"download-complete");
    [A.notices removeAllObjects];
    [A advanceNotices];
}
static NSTextView *NoteEditor(ANPane *p) {
    for (NSView *v in p.container.subviews)
        if ([v isKindOfClass:NSScrollView.class])
            return [(NSScrollView *)v documentView];
    return nil;
}
static void TestNote(ANPane *p) {
    NSTextView *t = NoteEditor(p);
    [p.window makeFirstResponder:t];
    [t insertText:@" Saved." replacementRange:NSMakeRange(t.string.length, 0)];
    Check([[A.prefs stringForKey:@"note"] hasSuffix:@" Saved."], "note text persisted through native editor");
    [p.window makeFirstResponder:nil];
}

static id Find(ANPane *p, NSString *name, Class type) {
    for (NSView *v in p.container.subviews)
        if ([v.identifier isEqual:name] && [v isKindOfClass:type])
            return v;
    return nil;
}
static void PlayerLayout(ANPane *p) {
    NSView *cover = Find(p, @"openSource", NSButton.class);
    NSTextField *title = Find(p, @"title", NSTextField.class);
    NSView *heart = Find(p, @"like", NSButton.class);
    NSView *seek = Find(p, @"progress", NSSlider.class);
    NSView *prev = Find(p, @"prev", NSButton.class);
    NSView *play = Find(p, @"play", NSButton.class);
    NSView *next = Find(p, @"next", NSButton.class);
    Check(p.target.height == 192 + [p.state[@"inset"] integerValue] && NSMinX(cover.frame) == 20 &&
              NSMinX(seek.frame) == NSMaxX(cover.frame) + 16 && NSMaxX(seek.frame) == p.target.width - 20 &&
              NSMinX(title.frame) + 2 == NSMinX(seek.frame) &&
              fabs(NSMidY(title.frame) - NSMidY(heart.frame)) <= 1 && NSMaxY(cover.frame) == NSMaxY(play.frame),
          "20 pt gutters, cover, title, heart, seek and player aligned");
    Check(NSMidX(play.frame) == NSMidX(seek.frame) &&
              NSMidX(prev.frame) + NSMidX(next.frame) == NSMidX(play.frame) * 2 &&
              NSMidY(prev.frame) == NSMidY(play.frame) && NSMidY(play.frame) == NSMidY(next.frame),
          "symmetric playback controls");
    Check(p.canvas.layer.cornerRadius == ANRadiusPanel &&
              p.canvas.layer.maskedCorners == (kCALayerMaxXMaxYCorner | kCALayerMinXMaxYCorner),
          "expanded notch only rounds bottom corners");
    NSMenu *menu = PanelMenu(p);
    Check([menu indexOfItemWithRepresentedObject:@"library:liked"] >= 0 &&
              [menu indexOfItemWithRepresentedObject:@"openAudio"] >= 0 &&
              [menu indexOfItemWithRepresentedObject:@"page:note"] >= 0,
          "music library, files and quick actions in More");
    Check(!Find(p, @"musicSearch", NSTextField.class) && Find(p, @"find:youtube", NSButton.class) &&
              !Find(p, @"find:spotify", NSButton.class),
          "native music library is available on Home");
    Check(ServiceIcon(@"youtube") && ServiceIcon(@"spotify"), "both service vector assets loaded in AppKit");
    NSMutableDictionary *saved = A.data[@"music"];
    NSMutableDictionary *song = [saved mutableCopy];
    A.data[@"music"] = song;
    song[@"title"] =
        @"A track title so long that it must end before the heart control even on an external display";
    song[@"artist"] = @"The whole orchestra with a very long list of featured artists";
    [p render];
    title = Find(p, @"title", NSTextField.class);
    Check(title.lineBreakMode == NSLineBreakByTruncatingTail && NSMaxX(title.frame) <= NSMinX(heart.frame),
          "long title stays clear of the heart");
    CapturePanel(p, @"long-title");
    A.data[@"music"] = @{};
    [p render];
    CapturePanel(p, @"empty");
    NSButton *detach = Find(p, @"popout", NSButton.class);
    Check([[detach valueForKey:@"icon"] isEqual:@"arrow.up.right"] && NSWidth(detach.frame) == 32,
          "unboxed detach arrow keeps its 32 pt target");
    Check(!Find(p, @"musicSearch", NSTextField.class) && Find(p, @"find:youtube", NSButton.class) &&
              !Find(p, @"find:spotify", NSButton.class) && Find(p, @"openAudio", NSButton.class),
          "idle Home offers music search and local audio");
    song = [saved mutableCopy];
    A.data[@"music"] = song;
    song[@"app"] = @"WebKit";
    [p render];
    CapturePanel(p, @"generic");
    Check(Find(p, @"find:youtube", NSButton.class) && !Find(p, @"find:spotify", NSButton.class) &&
              !MusicService(@{@"title" : @"YouTube", @"app" : @"notyoutube.com"}) &&
              [MusicService(@{@"title" : @"Track", @"app" : @"music.youtube.com"}) isEqual:@"youtube"] &&
              [MusicService(@{@"title" : @"Track", @"app" : @"open.spotify.com"}) isEqual:@"spotify"],
          "recognize service hosts, never guess from browser or title");
    [Find(p, @"find:youtube", NSButton.class) performClick:nil];
    NSTextField *field = Find(p, @"musicSearch", NSTextField.class);
    NSButton *submit = Find(p, @"musicSearch", NSButton.class);
    Check(field.currentEditor && !field.stringValue.length && NSMidY(field.frame) == NSMidY(submit.frame) &&
              NSHeight(field.frame) == 32 && NSMinX(submit.frame) - NSMaxX(field.frame) == 8,
          "native catalog search field focused and aligned");
    CapturePanel(p, @"search-youtube");
    [(NSTextView *)field.currentEditor insertText:@"Studio session" replacementRange:NSMakeRange(0, 0)];
    [field sendAction:field.action to:field.target];
    Check([p.state[@"page"] isEqual:@"find"] && [p.state[@"rows"] count] == 3,
          "search displays native results in the same panel");
    [p act:@"library:save:0"];
    [p act:@"library:add:0"];
    [p act:@"library:add:2"];
    CapturePanel(p, @"catalog");
    [p act:@"library:queue"];
    CapturePanel(p, @"queue");
    Check([p.state[@"rows"] count] == 2 && [A.data[@"liked"] count] == 1, "save song and enqueue results");
    [p act:@"library:remove:0"];
    [p act:@"library:queue"];
    Check([p.state[@"rows"] count] == 1, "remove only the chosen song");
    [p act:@"library:play:0"];
    Check([A.data[@"music"][@"video"] isEqual:@"demo0000003"],
          "activate one specific search result without opening a search page");
    [p act:@"library:mix"];
    WebMedia(nil);
    Check([A.data[@"upNext"] count] == 1, "another tab cannot consume the queue");
    AdvanceQueue();
    Check([A.data[@"music"][@"video"] isEqual:@"demo0000001"] && ![A.data[@"upNext"] count],
          "end of selected YouTube item advances the queue");
    [p act:@"library:mix"];
    Check(![A.data[@"upNext"] count], "shuffle cannot requeue the current song");
    [p act:@"shelf:Songs"];
    [p act:@"library:add:1"];
    [p act:@"library:queue"];
    WebMedia(nil);
    Check([A.data[@"upNext"] count] == 1, "ending another source cannot skip a song");
    [p act:@"library:remove:0"];
    [p act:@"library:liked"];
    [p act:@"library:save:0"];
    Check(![A.data[@"upNext"] count] && ![A.data[@"liked"] count], "remove queue and liked items");
    [A.data removeObjectsForKeys:@[
        @"queueCurrent", @"songHistory", @"mixRequest", @"waitingNext"
    ]];
    EndYouTube();
    A.data[@"music"] = saved;
    [p act:@"page:home"];
}
static void Interactions(void) {
    ANPane *p = A.panes.firstObject;
    [p act:@"choose:notch"];
    CapturePanel(p, @"notch");
    uint64_t unmeasured = 0;
    Check(p.waveView && !WaveReading(&unmeasured) && !unmeasured,
          "playback metadata alone never creates a waveform");
    [p act:@"hover"];
    CapturePanel(p, @"home");
    PlayerLayout(p);
    Check(p.target.width == 432 && [p.state[@"expanded"] boolValue], "hover expands");
    [p act:@"leave"];
    Check(![p.state[@"expanded"] boolValue], "leave collapses");
    Check([[A.prefs stringForKey:[p displayKey:@"mode"]] isEqual:@"notch"] && ![p.state[@"island"] boolValue],
          "notch mode saved for selected screen");
    [p act:@"choose:island"];
    CapturePanel(p, @"island");
    Check(p.canvas.layer.cornerRadius == 18 && p.canvas.layer.maskedCorners == 15 && p.target.height == 36,
          "island is a full capsule");
    Check([[A.prefs stringForKey:[p displayKey:@"mode"]] isEqual:@"island"] && [p.state[@"island"] boolValue],
          "island mode saved for selected screen");
    p.window.animationBehavior = NSWindowAnimationBehaviorNone;
    [p.window orderOut:nil];
    [A notice:1
          head:@"Agent"
          body:@"Blotch needs you"
        symbol:@"hand.raised.fill"
          page:@"work"
         agent:@"sample-a"];
    [A notice:3 head:@"Volume" body:@"Volume  75%" symbol:@"speaker.wave.2.fill" page:@"stats" agent:@""];
    Check([A.data[@"noticeSession"] isEqual:@"sample-a"], "request survives lower-priority notice");
    CapturePanel(p, @"request");
    [p act:@"open"];
    CapturePanel(p, @"conversation");
    NSTextField *answer = Find(p, @"send", NSTextField.class);
    NSButton *send = Find(p, @"send", NSButton.class);
    Check(NSHeight(answer.frame) == 32 && NSHeight(send.frame) == 32 &&
              NSMidY(answer.frame) == NSMidY(send.frame) && NSMinX(send.frame) - NSMaxX(answer.frame) == 8 &&
              NSMinX(answer.frame) == 20 && NSMaxX(send.frame) == p.target.width - 20,
          "reply composer and button on the same grid as search");
    NSButton *firstOption = nil;
    for (NSView *v in p.scroll.documentView.subviews)
        if ([v.identifier isEqual:@"answer:1"])
            firstOption = (NSButton *)v;
    [firstOption performClick:nil];
    Check([A.data[@"testPayload"][@"stamp"] isEqual:@"sample-1"], "session and question stamp");
    [p act:@"answer:42"];
    Check([A.data[@"testPayload"][@"choice"] isEqual:@"1"], "reject stale option");
    p.state[@"question"] = @{@"stamp" : @"secure", @"key" : @{@"name" : @"DEMO"}};
    [p render];
    BOOL hasField = NO;
    for (NSView *v in p.container.subviews)
        if ([v.identifier isEqual:@"send"])
            hasField = YES;
    [A.data removeObjectForKey:@"testPayload"];
    [p act:@"send" input:@"test"];
    Check(!hasField && !A.data[@"testPayload"], "secure cards never accept ordinary text or choices");
    [p act:@"session:sample-b"];
    NSTextField *field = nil;
    for (NSView *v in p.container.subviews)
        if ([v.identifier isEqual:@"send"] && [v isKindOfClass:NSTextField.class])
            field = (NSTextField *)v;
    [p.window makeFirstResponder:field];
    [(NSTextView *)field.currentEditor insertText:@"How is this going?" replacementRange:NSMakeRange(0, 0)];
    CapturePanel(p, @"reply");
    Check(p.target.height <= 216, "short replies fit their content");
    [p act:@"leave"];
    Check([p.state[@"expanded"] boolValue] && [p.fields[@"send"] isEqual:@"How is this going?"],
          "native composer survives pointer exit");
    [field sendAction:field.action to:field.target];
    [p.window makeFirstResponder:nil];
    Check([A.data[@"testPayload"][@"choice"] isEqual:@"How is this going?"] &&
              [A.data[@"testPayload"][@"stamp"] isEqual:@"sample-b"],
          "typed answer goes to selected request");
    p.state[@"question"] = @{
        @"stamp" : @"sample-b",
        @"question" : [@"Long message with multiple lines.\n"
            stringByPaddingToLength:3000
                         withString:@"Details that wrap onto the next line. "
                    startingAtIndex:0]
    };
    [p render];
    Check(p.target.height == 348 && Find(p, @"send", NSTextField.class),
          "long replies scroll above the composer");
    [p act:@"page:work"];
    CapturePanel(p, @"work");
    Check(!p.window.isVisible, "sample conversations stay off screen");
    [p act:@"page:tray"];
    [p.window orderFrontRegardless];

    NSArray *paths = @[ @"assets/Blotch.icns", @"docs/ROADMAP.md", @"extension", @"src" ];
    NSMutableArray *urls = [NSMutableArray array];
    for (NSString *s in paths)
        [urls addObject:[NSURL fileURLWithPath:s]];
    ANTestDrop *drop = [ANTestDrop new];
    drop.draggingPasteboard = NSPasteboard.pasteboardWithUniqueName;
    NSMutableArray *writers = [NSMutableArray array];
    for (NSURL *u in urls)
        [writers addObject:TrayWriter(u)];
    [drop.draggingPasteboard clearContents];
    Check([drop.draggingPasteboard writeObjects:writers] &&
              [drop.draggingPasteboard readObjectsForClasses:@[ NSURL.class ]
                                                     options:@{
                                                         NSPasteboardURLReadingFileURLsOnlyKey : @YES
                                                     }]
                      .count == 4,
          "drag source exports four file URLs");
    NSDragOperation op = [(id)p.canvas draggingEntered:(id)drop];
    BOOL performed = [(id)p.canvas performDragOperation:(id)drop];
    Check(op == NSDragOperationCopy && performed, "AppKit drag destination accepts file URLs");
    [drop.draggingPasteboard releaseGlobally];
    Check([A.data[@"files"] count] == 4, "drop reached shared file list");
    AddFiles(urls);
    Check([A.data[@"files"] count] == 4 && [p.state[@"page"] isEqual:@"tray"],
          "drag and duplicate suppression");
    CapturePanel(p, @"tray");
    CGFloat beforeCompact = p.target.height;
    [p act:@"toggle:dense"];
    Check(beforeCompact - p.target.height == 32, "compact tray reduces height from first row");
    CapturePanel(p, @"tray-compact");
    [p act:@"toggle:dense"];
    [p act:@"basket"];
    ANPane *basket = A.panes.lastObject;
    CapturePanel(basket, @"basket");
    [basket act:@"remove:0"];
    Check([A.data[@"files"] count] == 3 && [NSFileManager.defaultManager fileExistsAtPath:paths[0]],
          "basket shares tray without deleting files");
    [A.notices removeAllObjects]; // end the high-priority agent fixture above
    [A advanceNotices];
    [A.prefs setBool:YES forKey:@"trayReopen"];
    [basket collapse];
    Check([A.data[@"noticePage"] isEqual:@"tray"] && [A.data[@"notice"] isEqual:@"Reopen Tray"],
          "closing the detached tray offers to reopen it");
    [A.prefs setBool:NO forKey:@"trayReopen"];
    [p act:@"page:widgets"];
    CapturePanel(p, @"widgets");
    NSView *first = nil;
    for (NSView *widget in p.container.subviews)
        if ([widget.identifier isEqual:@"page:home"] && NSHeight(widget.frame) == 88)
            first = widget;
    NSView *third = Find(p, @"page:focus", NSButton.class);
    Check(first && third && NSMinX(first.frame) == 20 && NSMaxX(third.frame) == 412 &&
              NSMidY(first.frame) == NSMidY(third.frame) && !Find(p, @"settings", NSButton.class),
          "aligned widget grid without duplicate settings button");
    [p act:@"page:note"];
    CapturePanel(p, @"notes");
    TestNote(p);
    Check(!NoteEditor(p).drawsBackground && [NoteEditor(p).insertionPointColor isEqual:Accent()] &&
              NSWidth(p.noteScroll.frame) - 2 * NoteEditor(p).textContainerInset.width == p.target.width - 40,
          "full-width editor with red caret and 20 pt text margins");
    ANPane *note = [p popout];
    Check(!(note.window.styleMask & NSWindowStyleMaskTitled) && !NoteEditor(note).drawsBackground,
          "detached note is a transparent editor without a title bar");
    [p act:@"page:note"];
    [NoteEditor(p) insertText:@" Synced." replacementRange:NSMakeRange(NoteEditor(p).string.length, 0)];
    Check([NoteEditor(note).string isEqual:NoteEditor(p).string],
          "detached editor follows the same local note");
    [p collapse];
    [note.window makeKeyWindow];
    [note.window makeFirstResponder:NoteEditor(note)];
    CapturePanel(note, @"note-detached");
    NSTextView *composer = NoteEditor(note);
    [composer setMarkedText:@"あ" selectedRange:NSMakeRange(1, 0) replacementRange:NSMakeRange(NSNotFound, 0)];
    Check(composer.hasMarkedText, "Quick Notes is composing text");
    [NSApp sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:note.window.windowNumber context:nil
        characters:@"\e" charactersIgnoringModifiers:@"\e" isARepeat:NO keyCode:kVK_Escape]];
    Check(note.window.visible, "Escape while composing in Quick Notes keeps the editor open");
    [composer unmarkText];
    [note collapse];
    [p act:@"page:focus"];
    CapturePanel(p, @"focus-setup");
    [p act:@"focus"];
    Check([A.data[@"remaining"] intValue] >= 1499, "25 minute focus");
    CapturePanel(p, @"focus");
    NSView *before = p.container;
    [A tick];
    Check(p.container == before, "timer tick reuses all controls");
    [p act:@"stopClock"];
    [p act:@"page:stats"];
    CapturePanel(p, @"stats");
    before = p.container;
    [A tick];
    Check(p.container == before, "system readings update in place");
    [A.prefs setBool:YES forKey:@"clipboard"];
    NSPasteboard *board = NSPasteboard.pasteboardWithUniqueName;
    [board clearContents];
    [board setString:@"Example clip" forType:NSPasteboardTypeString];
    TestClip(board);
    [board clearContents];
    [board setString:@"Excluded" forType:NSPasteboardTypeString];
    [board setData:NSData.data forType:@"org.nspasteboard.ConcealedType"];
    TestClip(board);
    [board releaseGlobally];
    [p act:@"page:clips"];
    p.state[@"query"] = @"absent";
    [p render];
    Check([p.state[@"clips"] count] == 0, "clipboard query filters unrelated text");
    p.state[@"query"] = @"clip";
    p.fields[@"search"] = @"clip";
    [p render];
    CapturePanel(p, @"clipboard");
    Check(A.clips.count == 1 && [p.state[@"clips"] count] == 1, "clip search and concealed item exclusion");
    [p act:@"page:home"];
    [p act:@"like"];
    [p act:@"library:liked"];
    CapturePanel(p, @"liked");
    Check([A.data[@"liked"] count] == 1, "liked songs");
    [p act:@"page:home"];
    [p act:@"choose:Liquid Glass"];
    CapturePanel(p, @"glass");
    if (@available(macOS 26, *))
        Check([p.glass isKindOfClass:NSGlassEffectView.class], "native glass");
    [p act:@"choose:Clear Glass"];
    CapturePanel(p, @"clear");
    if (@available(macOS 26, *))
        Check([(NSGlassEffectView *)p.glass style] == NSGlassEffectViewStyleClear, "native clear glass");
    [p act:@"popout"];
    ANPane *detail = A.panes.lastObject;
    Check([detail.state[@"kind"] isEqual:@"detail"] && detail.window.isVisible &&
              ![p.state[@"expanded"] boolValue],
          "detached window");
    CapturePanel(detail, @"detail");
    CGFloat anchor = NSMinY(detail.window.frame);
    Check(!(detail.window.styleMask & NSWindowStyleMaskTitled) && !Find(detail, @"page:home", NSButton.class) &&
              Find(detail, @"lyrics", NSButton.class),
          "floating player omits title and navigation bars");
    [detail act:@"lyrics"];
    CapturePanel(detail, @"lyrics");
    Check(detail.target.height > 480 && fabs(NSMinY(detail.window.frame) - anchor) < 1 &&
              [detail.lyricView.identifier isEqual:@"2"],
          "lyrics expand upward, highlighting the current line");
    [A.prefs setBool:YES forKey:@"lyricStrip"];
    A.data[@"music"][@"elapsed"] = @99;
    UpdateLyrics();
    Check([detail.lyricView.identifier isEqual:@"3"], "live lyric follows playback");
    Check([A.data[@"lyricStrip"] isEqual:@"A new section begins"],
          "optional lyric line follows the same timestamp");
    [A.prefs setBool:NO forKey:@"lyricStrip"];
    UpdateLyrics();
    Check(![A.data[@"lyricStrip"] length], "turning off lyric line restores the track name");
    [detail act:@"lyrics"];
    Check(detail.target.height == 190, "collapse lyrics to mini player");
    NSRect visible = detail.display.visibleFrame;
    [detail.window setFrameOrigin:NSMakePoint(NSMinX(detail.window.frame), NSMaxY(visible) - 190)];
    [detail act:@"lyrics"];
    Check(NSMaxY(detail.window.frame) <= NSMaxY(visible) + 1 &&
              NSMinY(detail.window.frame) >= NSMinY(visible) - 1,
          "player near the menu bar keeps expanded lyrics inside the screen");
    [detail collapse];
    [p act:@"choose:Black"];
    SampleHUD(p);
    [p act:@"settings"];
    ANPane *settings = A.panes.lastObject;
    CapturePanel(settings, @"settings");
    NSView *display = Find(settings, @"selectDisplay", NSButton.class);
    NSView *notch = Find(settings, @"choose:notch", NSButton.class);
    NSView *island = Find(settings, @"choose:island", NSButton.class);
    Check(NSMinX(notch.frame) == 216 && NSMaxX(island.frame) == NSMaxX(display.frame) &&
              NSMinX(island.frame) - NSMaxX(notch.frame) == 12 &&
              NSEqualSizes(notch.frame.size, island.frame.size) && NSMinY(notch.frame) == NSMinY(island.frame),
          "settings previews share height, gutter and display column");
    Check(NSWidth([Find(settings, @"toggle:hover", NSSwitch.class) frame]) > 0, "settings use native switches");
    [settings act:@"section:Pages"];
    CapturePanel(settings, @"pages");
    [settings act:@"section:Activities"];
    CapturePanel(settings, @"activities");
    NSScrollView *tiles = settings.scroll;
    NSMutableSet *switches = [NSMutableSet set];
    for (NSView *tile in tiles.documentView.subviews)
        if ([tile.identifier hasPrefix:@"toggle:"])
            [switches addObject:tile.identifier];
    Check(switches.count == 26, "all 26 activity previews have a distinct switch");
    for (int offset = 368; offset <= 1472; offset += 368) {
        [tiles.contentView scrollToPoint:NSMakePoint(0, MIN(offset, tiles.documentView.frame.size.height -
                                                                        tiles.contentSize.height))];
        [tiles reflectScrolledClipView:tiles.contentView];
        CapturePanel(settings, Format(@"activities-%d", offset));
    }
    A.data[@"connected"] = @NO; // show the default, disconnected setup screen
    [settings act:@"section:Agents"];
    CapturePanel(settings, @"agents-setup");
    [settings act:@"section:Connections"];
    CapturePanel(settings, @"connections");
    Check((p.window.collectionBehavior & NSWindowCollectionBehaviorCanJoinAllSpaces) &&
              (p.window.collectionBehavior & NSWindowCollectionBehaviorFullScreenAuxiliary),
          "Spaces and full-screen flags");
    printf("screen=%s %.0fx%.0f frame=%.0f,%.0f,%.0f,%.0f\n", p.display.localizedName.UTF8String,
           p.display.frame.size.width, p.display.frame.size.height, p.window.frame.origin.x,
           p.window.frame.origin.y, p.window.frame.size.width, p.window.frame.size.height);
    [settings collapse];
    [A.notices removeAllObjects];
    [A advanceNotices];
    DownloadCheck(p);
}
static void Animate(NSInteger i) {
    if (i == 60) {
        [A.samples writeToFile:@".build/ticks.plist" atomically:YES];
        Finish();
        return;
    }
    ANPane *p = A.panes.firstObject;
    if (i == 0 || i == 30)
        [p act:i == 0 ? @"choose:island" : @"choose:notch"];
    [p act:i % 2 == 0 ? @"page:home" : @"close"];
    Later(.44, ^{
        Animate(i + 1);
    });
}
static BOOL Visible(ANPane *panel) {
    printf("activeSpace=%d visible=%d unobscured=%d current=%d\n", panel.window.isOnActiveSpace,
           panel.window.isVisible, (panel.window.occlusionState & NSWindowOcclusionStateVisible) != 0,
           [A.panes containsObject:panel]);
    return panel.window.isOnActiveSpace && (panel.window.occlusionState & NSWindowOcclusionStateVisible) &&
           panel.window.isVisible;
}
static void CheckSpaces(void) {
    ANPane *p = A.panes.firstObject;
    NSRunningApplication *previous = A.previous;
    [p act:@"choose:island"];
    [p act:@"close"];
    __block int changes = 0;
    [NSWorkspace.sharedWorkspace.notificationCenter
        addObserverForName:NSWorkspaceActiveSpaceDidChangeNotification
                    object:nil
                     queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification *n) {
                    changes++;
                }];
    NSWindow *w = [[NSWindow alloc]
        initWithContentRect:NSMakeRect(0, 0, 680, 400)
                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable
                    backing:NSBackingStoreBuffered
                      defer:NO];
    w.title = @"Blotch · Display check";
    w.releasedWhenClosed = NO;
    w.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary;
    w.backgroundColor = [NSColor colorWithSRGBRed:.15 green:.18 blue:.22 alpha:1];
    NSTextField *label = [NSTextField labelWithString:@"Blotch   ·   Checking full screen"];
    label.font = [NSFont systemFontOfSize:19 weight:NSFontWeightMedium];
    label.textColor = NSColor.whiteColor;
    label.frame = NSMakeRect(140, 185, 400, 30);
    label.autoresizingMask = NSViewMinXMargin | NSViewMaxXMargin | NSViewMinYMargin | NSViewMaxYMargin;
    label.alignment = NSTextAlignmentCenter;
    [w.contentView addSubview:label];
    [w center];
    [NSApp activateIgnoringOtherApps:YES];
    [w makeKeyAndOrderFront:nil];
    Later(.5, ^{
        Check(Visible(p), "visible before transition");
        [w toggleFullScreen:nil];
        Later(1.8, ^{
            BOOL full = (w.styleMask & NSWindowStyleMaskFullScreen) != 0;
            Check(full, "entered native full screen");
            Check(Visible(p), "island visible inside full screen");
            CapturePanel(p, @"fullscreen-island");
            [p act:@"choose:notch"];
            [p act:@"page:home"];
            Later(.4, ^{
                Check(Visible(p), "expanded notch in full screen");
                CapturePanel(p, @"fullscreen-notch");
                if (full)
                    [w toggleFullScreen:nil];
                Later(1.7, ^{
                    Check(!(w.styleMask & NSWindowStyleMaskFullScreen), "exited full screen");
                    Check(Visible(p), "visible on original Space");
                    Check(changes >= 2, "active Space changed twice");
                    printf("space notifications=%d\n", changes);
                    [w close];
                    [previous activateWithOptions:0];
                    Finish();
                });
            });
        });
    });
}

static void StylePreference(BOOL save) {
    ANPane *p = A.panes.firstObject;
    [p act:@"settings"];
    ANPane *settings = A.panes.lastObject;
    NSString *initial = save ? @"Bars" : @"Contour";
    NSButton *selected = Find(settings, Format(@"waveStyle:%@", initial), NSButton.class);
    Check([selected.accessibilityValue boolValue] && [p.waveView.accessibilityLabel isEqual:initial],
          save ? "fresh profile selects Bars" : "new process restores Contour in panel and Settings");
    BOOL audio = On(@"waveform");
    if (save) {
        NSDictionary *legacy = @{@"Rapat" : @"Dense", @"Batang" : @"Bars", @"Kontur" : @"Contour"};
        for (NSString *old in legacy) {
            [A.prefs setObject:old forKey:@"waveStyle"];
            [A refresh];
            NSString *name = legacy[old];
            NSButton *choice = Find(settings, Format(@"waveStyle:%@", name), NSButton.class);
            Check([choice.accessibilityValue boolValue] && [choice.accessibilityLabel isEqual:name] &&
                      [p.waveView.accessibilityLabel isEqual:name] &&
                      [[A.prefs stringForKey:@"waveStyle"] isEqual:old],
                  Format(@"legacy profile displays %@ in the panel and Settings", name).UTF8String);
        }
        for (NSString *name in @[ @"Dense", @"Bars", @"Contour" ]) {
            NSString *key = Format(@"waveStyle:%@", name);
            NSButton *button = Find(settings, key, NSButton.class);
            [button performClick:nil];
            button = Find(settings, key, NSButton.class);
            Check([button.accessibilityValue boolValue] && [p.waveView.accessibilityLabel isEqual:name] &&
                      [name isEqual:[A.prefs stringForKey:@"waveStyle"]] && audio == On(@"waveform"),
                  Format(@"%@ changes the panel immediately and preserves audio permission", name).UTF8String);
            CapturePanel(settings, Format(@"settings-%@", name.lowercaseString));
        }
        [A.prefs synchronize];
    }
    Finish();
}

// Compare all six views against one measured interval. Keep the local PCM
// tap attached while removing just the metadata, as with a nameless browser.
static void CompareStyles(ANPane *p) {
    uint64_t reference;
    Check(WaveReading(&reference) && reference, "measured input for the six-way comparison");
    id music = A.data[@"music"];
    id running = A.data[@"audioRunning"];
    A.data[@"music"] = @{@"title" : @"Studio session — Design and motion", @"playing" : @YES};
    [p render];
    NSView *title = Find(p, @"body", NSTextField.class);
    Check(!Find(p, @"right", NSTextField.class) && title &&
              ([p.state[@"cameraFree"] boolValue]
                   ? NSWidth(title.frame) >= 172 && NSMaxX(title.frame) < NSMinX(p.waveView.frame)
                   : NSMaxX(title.frame) < (p.target.width - [p.state[@"camera"] doubleValue]) / 2),
          "compact notch reclaims clock space for title and leaves waveform clear");
    CapturePanelImage(p, @"music-no-clock", NO);
    [p act:@"choose:island"];
    Check(!Find(p, @"right", NSTextField.class) &&
              NSMaxX([Find(p, @"center", NSTextField.class) frame]) < NSMinX(p.waveView.frame),
          "island title does not overlap live bars");
    CapturePanelImage(p, @"music-island", NO);
    A.data[@"music"] = @{};
    A.data[@"audioRunning"] = @YES;
    [p act:@"settings"];
    ANPane *settings = A.panes.lastObject;
    for (NSString *mode in @[ @"notch", @"island" ]) {
        [settings act:Format(@"choose:%@", mode)];
        for (NSString *name in @[ @"Dense", @"Contour", @"Bars" ]) {
            [settings act:Format(@"waveStyle:%@", name)];
            uint64_t values = 0;
            NSString *key = Format(@"%@-%@", name.lowercaseString, mode);
            Check([p.waveView.accessibilityLabel isEqual:name] && LocalMeterEnabled() && WaveReading(&values) &&
                      values == reference && !On(@"waveform"),
                  Format(@"%@ keeps the same audio stream without system audio access", key).UTF8String);
            // Render all six views of this one frame in memory. Six blocking
            // WindowServer calls can otherwise overflow the audio queue.
            CapturePanelImage(p, key, NO);
        }
    }
    [settings.window close];
    A.data[@"music"] = music;
    A.data[@"audioRunning"] = running;
    [p render];
}

static int LastLevel(NSString *phase) {
    uint64_t values = 0;
    BOOL measured = WaveReading(&values);
    printf("%s %s [", phase.UTF8String, measured ? "measured" : "unavailable");
    for (int i = 4; i >= 0; i--)
        printf("%llu%s", (values >> (i * 8)) & 255, i ? ", " : "]\n");
    return measured ? (int)(values & 255) : -1;
}
// Capture only this synthetic local stream. A movie of a live layout is
// more useful than redrawing a curve from the expected input frequencies.
static void CaptureWaveFrames(ANPane *pane) {
    [A.prefs setBool:NO forKey:@"tracks"];
    [A.prefs setBool:NO forKey:@"waveform"];
    A.data[@"asks"] = @0;
    A.data[@"working"] = @0;
    [pane act:@"choose:notch"];
    [pane collapse];
    NSURL *audio = [NSURL fileURLWithPath:@".build/Studio session — Design.wav"];
    if (!StartLocalFile(audio.path)) {
        Check(NO, "open motion test input");
        Finish();
        return;
    }
    Seek(.492);
    [pane render];
    __block int frame = 0;
    NSMutableSet *levels = [NSMutableSet set];
    [NSTimer scheduledTimerWithTimeInterval:1. / 24
                                    repeats:YES
                                      block:^(NSTimer *timer) {
                                          uint64_t value = 0;
                                          if (WaveReading(&value))
                                              [levels addObject:@(value)];
                                          CapturePanelImage(pane, Format(@"movement/%03d", frame++), NO);
                                          if (frame == 88) {
                                              [timer invalidate];
                                              Check(levels.count > 12 && pane.waveView != nil,
                                                    "motion preview follows changing audio samples");
                                              Finish();
                                          }
                                      }];
}
static void LocalWaveCheck(void) {
    ANPane *p = A.panes.firstObject;
    extern BOOL CheckOutputPower(void);
    Check(CheckOutputPower(), "Core Audio input measures stereo power, silence and missing samples separately");
    [p act:@"choose:island"];
    [p act:@"close"];
    NSString *path = [NSFileManager.defaultManager.currentDirectoryPath
        stringByAppendingPathComponent:@".build/Level check.wav"];
    A.data[@"liked"] = @[ @{@"path" : path} ];
    [p act:@"track:0"];
    Check(p.waveView && LocalMeterEnabled(), "compact local player meters the live PCM stream");
    // Sampling windows are shorter than a second. Use the same native in-memory
    // capture as CompareStyles so WindowServer cannot stall the audio timer.
    Later(.60, ^{
        Check(LastLevel(@"silence") == 0, "playing silence has no amplitude");
    });
    __block int soft = 0;
    Later(1.65, ^{
        soft = LastLevel(@"quiet");
        Check(soft > 0, "quiet signal produces measured movement");
        CapturePanelImage(p, @"wave-quiet", NO);
    });
    Later(2.36, ^{
        CapturePanelImage(p, @"wave-held", NO);
    });
    Later(2.75, ^{
        Check(LastLevel(@"strong") > soft + 10, "higher amplitude raises the bars");
        CapturePanelImage(p, @"wave-strong", NO);
    });
    Later(3.82, ^{
        uint64_t bars = 1;
        LastLevel(@"silent again");
        Check(WaveReading(&bars) && !bars, "the complete history settles back to silence while still playing");
        CapturePanelImage(p, @"wave-silent", NO);
        for (NSString *mode in @[ @"notch", @"island" ]) {
            [p act:Format(@"choose:%@", mode)];
            for (NSString *name in @[ @"Dense", @"Contour", @"Bars" ]) {
                [p act:Format(@"waveStyle:%@", name)];
                CapturePanelImage(p, Format(@"silent-%@-%@", name.lowercaseString, mode), NO);
            }
        }
    });
    Later(4.67, ^{
        CapturePanelImage(p, @"wave-high", NO);
    });
    Later(5.39, ^{
        CapturePanelImage(p, @"wave-low30", NO);
    });
    Later(6.92, ^{
        CapturePanelImage(p, @"wave-low63", NO);
    });
    Later(5.60, ^{
        [p act:@"choose:notch"];
    });
    Later(6.06, ^{
        uint64_t bars = 0;
        LastLevel(@"alternating");
        Check(p.waveView && WaveReading(&bars) && bars && (bars >> 8) != (bars & 0xffffffff),
              "notch shows nonuniform measured history for changing audio");
        CapturePanelImage(p, @"wave-notch", NO);
        CompareStyles(p);
    });
    Later(7.65, ^{
        CapturePanelImage(p, @"wave-bass", NO);
    });
    Later(8.10, ^{
        [p act:@"choose:island"];
        [p act:@"play"];
        Check(!p.waveView && !LocalMeterEnabled() && LastLevel(@"pause") < 0,
              "pause stops sampling immediately");
        CapturePanelImage(p, @"wave-paused", NO);
        [p act:@"choose:notch"];
        CapturePanelImage(p, @"wave-paused-notch", NO);
        [p act:@"choose:island"];
        [p act:@"play"];
    });
    Later(8.70, ^{
        Check(LastLevel(@"resume") >= 0, "resume receives fresh samples");
        [p act:@"page:home"];
        Check(!LocalMeterEnabled() && LastLevel(@"expanded") < 0, "expanded panel stops sampling");
        [p act:@"close"];
        Check(LocalMeterEnabled(), "collapsing reattaches the audio meter");
        Seek(.01);
        Check(LastLevel(@"seek") < 0, "seek discards the previous waveform");
        Later(.54, ^{
            Check(LastLevel(@"after seek") == 0, "seek measures the new position");
            [p act:@"next"];
            Later(1.67, ^{
                Check(LastLevel(@"same track replayed") > 0,
                      "restarting the same title measures the new player");
                Seek(.96);
                Later(.90, ^{
                    Check(!LocalMeterEnabled() && !p.waveView && LastLevel(@"end of file") < 0,
                          "end of file releases the meter");
                    Finish();
                });
            });
        });
    });
}

static void PlayOutputSignal(ANPane *p) {
    // Remove the test title before afplay starts. Only an activity event
    // from Core Audio can bring the meter back when playback has no title.
    A.data[@"music"] = [NSMutableDictionary dictionary];
    [p render];
    NSTask *tone = [NSTask new];
    tone.executableURL = [NSURL fileURLWithPath:@"/usr/bin/afplay"];
    tone.arguments = @[ @"-v", @"0.035", @".build/Level check.wav" ];
    if (![tone launchAndReturnError:nil]) {
        Check(NO, "start output test player");
        Finish();
        return;
    }
    A.data[@"probePID"] = @(tone.processIdentifier);
    __block int baseline = -1, strong = -1;
    Later(.82, ^{
        baseline = LastLevel(@"external silence");
    });
    Later(2.67, ^{
        strong = LastLevel(@"external signal");
        Check([A.data[@"probeDetected"] boolValue] && [A.data[@"audioRunning"] boolValue],
              "Core Audio signalled the independent test player by process ID");
        Check(p.waveView && strong > 0 && !String(A.data[@"music"][@"title"]).length,
              "output without a title starts the waveform");
        CapturePanel(p, @"wave-untitled");
    });
    Later(3.86, ^{
        int quiet = LastLevel(@"external return to silence");
        Check(baseline == 0 && strong > 0 && quiet == 0,
              "system audio follows silence, independent signal and silence again");
        A.data[@"music"] = [@{@"title" : @"Output check", @"playing" : @YES} mutableCopy];
        [p render];
    });
    Later(5.72, ^{
        uint64_t bars = 0;
        LastLevel(@"external pulses");
        Check(p.waveView && WaveReading(&bars) && bars, "a named player uses measured system audio");
        for (NSString *style in @[ @"Dense", @"Contour", @"Bars" ]) {
            [p act:Format(@"waveStyle:%@", style)];
            uint64_t levels = 0;
            Check(WaveReading(&levels) && levels == bars && [p.waveView.accessibilityLabel isEqual:style],
                  Format(@"%@ preserves external audio measurements", style).UTF8String);
            CapturePanel(p, Format(@"output-%@", style.lowercaseString));
        }
        CapturePanel(p, @"wave-output");
        A.data[@"music"][@"playing"] = @NO;
        [p render];
    });
    Later(6.90, ^{
        uint64_t bars = 0;
        Check(p.waveView && WaveReading(&bars) && bars, "another app's audio survives a stale paused title");
        if (tone.running)
            [tone terminate];
        [p act:@"toggle:waveform"];
        Check(!WaveReading(&bars) && !bars && !p.waveView, "switching off system audio clears history");
        Later(.35, ^{
            Finish();
        });
    });
}

static void OutputProbe(void) {
    // LaunchServices starts apps in /, unlike the other CLI checks.
    NSString *root =
        NSBundle.mainBundle.bundlePath.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
    if (![NSFileManager.defaultManager changeCurrentDirectoryPath:root] ||
        ![NSFileManager.defaultManager fileExistsAtPath:@".build/Level check.wav"]) {
        Check(NO, "locate the external test signal");
        Finish();
        return;
    }
    ANPane *p = A.panes.firstObject;
    [p act:@"choose:island"];
    [p act:@"close"];
    A.data[@"music"] = [@{@"title" : @"Output check", @"playing" : @YES} mutableCopy];
    [p render];
    Check(LastLevel(@"before permission") < 0, "no made-up waveform when system audio is disabled");
    A.data[@"checkOutput"] = @YES;
    [p act:@"toggle:waveform"];
    __block int attempts = 0;
    [NSTimer scheduledTimerWithTimeInterval:.25
                                    repeats:YES
                                      block:^(NSTimer *timer) {
                                          NSNumber *status = A.data[@"tapStatus"];
                                          if (!status && attempts++ < 720)
                                              return;
                                          [timer invalidate];
                                          if (!status)
                                              puts("No reply from the macOS audio access request in 180s");
                                          BOOL started = status && !status.intValue;
                                          Check(started, "private Core Audio tap started");
                                          if (!started) {
                                              Finish();
                                              return;
                                          }
                                          PlayOutputSignal(p);
                                      }];
}

// Compare the same glass surface when opened by hover and after entering the
// note editor. An opaque test window immediately behind it supplies all pixels.
static void GlassShot(ANPane *p, NSWindow *back, NSString *name) {
    NSRect panel = p.window.frame;
    if ([name hasPrefix:@"v52-position-"] && NSContainsRect(back.frame, panel))
        panel = back.frame;
    if ([name hasPrefix:@"idle-"])
        panel = NSMakeRect(NSMidX(back.frame) - 148, NSMidY(back.frame) - 46, 296, 92);
    if (!back.visible || !p.window.visible || !NSContainsRect(back.frame, panel) ||
        !CGPreflightScreenCaptureAccess()) {
        Check(NO, "panel and controlled background available for capture");
        return;
    }
    [p.window displayIfNeeded];
    [CATransaction flush];
    NSString *path = Format(@".build/evidence/%@.png", name);
    NSString *area =
        Format(@"-R%.0f,%.0f,%.0f,%.0f", NSMinX(panel),
               NSMaxY(NSScreen.screens.firstObject.frame) - NSMaxY(panel), NSWidth(panel), NSHeight(panel));
    NSTask *shot = [NSTask new];
    shot.executableURL = [NSURL fileURLWithPath:@"/usr/sbin/screencapture"];
    shot.arguments = @[ @"-x", area, path ];
    BOOL ok = [shot launchAndReturnError:nil];
    if (ok)
        [shot waitUntilExit];
    Check(ok && !shot.terminationStatus, name.UTF8String);
}
// Keep screen composites below menu extras and any other live notch panel.
static NSPanel *PanelBackground(ANPane *p) {
    NSRect screen = p.display.frame;
    screen.origin.y -= [p.state[@"probeOffset"] doubleValue];
    NSRect backdrop = NSMakeRect(NSMidX(screen) - 250, NSMaxY(screen) - 346, 500, 346);
    NSPanel *back =
        [[NSPanel alloc] initWithContentRect:backdrop
                                   styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                     backing:NSBackingStoreBuffered
                                       defer:NO];
    back.level = NSStatusWindowLevel + 4;
    back.releasedWhenClosed = NO;
    back.ignoresMouseEvents = YES;
    back.hidesOnDeactivate = NO;
    back.opaque = YES;
    return back;
}
static void CheckReversal(ANPane *p, NSRect compact, NSWindow *back) {
    [p act:@"hover"];
    Later(.10, ^{
        NSSize visible = p.canvas.frame.size;
        [p act:@"close"];
        Check(NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion ||
              NSEqualSizes(p.canvas.frame.size, visible), "reversing starts from the current visible size");
        [A.prefs setBool:NO forKey:@"motion"];
        [p render];
        Check(!p.link && NSEqualRects(p.window.frame, compact) && NSEqualSizes(p.canvas.frame.size, compact.size),
              "disabling motion during collapse immediately settles the window and its content");
        [p act:@"hover"];
        Check(!p.link && NSEqualSizes(p.canvas.frame.size, p.target) && NSEqualSizes(p.target, p.window.frame.size),
              "the motion-disabled path opens without a display link");
        [p.window orderOut:nil];
        [back close];
        Finish();
    });
}

static void CheckPresentation(void) {
    ANPane *p = A.panes.firstObject;
    p.state[@"probeOffset"] = @144;
    NSRect screen = p.display.frame;
    BOOL regular = [NSProcessInfo.processInfo.arguments containsObject:@"--regular"];
    NSString *prefix = regular ? @"regular" : @"notes";
    [p act:regular ? @"choose:notch" : @"choose:island"];
    [p act:regular ? @"choose:Liquid Glass" : @"choose:Clear Glass"];
    [p act:@"close"];
    NSRect compact = p.window.frame;
    [A.prefs setObject:@"" forKey:@"note"];
    NSPanel *back = PanelBackground(p);
    NSImageView *art = [[NSImageView alloc] initWithFrame:NSMakeRect(0, 0, 500, 346)];
    art.image = [[NSImage alloc] initWithContentsOfURL:[NSBundle.mainBundle URLForResource:@"Surface"
                                                                             withExtension:@"svg"]];
    art.imageScaling = NSImageScaleAxesIndependently;
    back.contentView = art;
    [back orderFrontRegardless];
    p.window.level = back.level + 1;
    [p.window orderFrontRegardless];
    [A.prefs setBool:YES forKey:@"motion"];
    [A.prefs setObject:@"note" forKey:@"start"];
    __block int frames = 0, idleChanges = 0, windowResizes = 0;
    __block BOOL closing = NO, settled = NO;
    __block CGFloat centerError = 0, topError = 0, retreat = 0;
    __block NSSize previous = compact.size;
    void (^measure)(NSNotification *) = ^(NSNotification *n) {
        NSRect frame = [p.window convertRectToScreen:[p.canvas convertRect:p.canvas.bounds toView:nil]];
        centerError = MAX(centerError, fabs(NSMidX(frame) - NSMidX(screen)));
        topError = MAX(topError, fabs(NSMaxY(frame) - NSMaxY(compact)));
        CGFloat direction = closing ? -1 : 1;
        retreat = MAX(retreat, direction * (previous.width - NSWidth(frame)));
        retreat = MAX(retreat, direction * (previous.height - NSHeight(frame)));
        if (settled)
            idleChanges++;
        if (!NSEqualSizes(previous, frame.size))
            frames++;
        previous = frame.size;
    };
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    p.canvas.postsFrameChangedNotifications = YES;
    id shape = [center addObserverForName:NSViewFrameDidChangeNotification object:p.canvas queue:nil
                               usingBlock:^(NSNotification *n) {
                                   Later(0, ^{ measure(n); });
                               }];
    id resize = [center addObserverForName:NSWindowDidResizeNotification object:p.window queue:nil
                                usingBlock:^(NSNotification *n) { windowResizes++; }];
    id move = [center addObserverForName:NSWindowDidMoveNotification object:p.window queue:nil
                              usingBlock:^(NSNotification *n) { Later(0, ^{ measure(n); }); }];
    [p act:@"hover"];
    p.state[@"pinned"] = @YES;
    // A media or agent update may refresh the same page mid-animation.
    Later(.18, ^{
        CGFloat alpha = p.container.alphaValue;
        [p render];
        Check(p.container.alphaValue >= alpha, "refresh during expansion never hides visible content");
    });
    Later(.55, ^{
        settled = YES;
        int openingFrames = frames;
        Check(!p.window.keyWindow && [p.state[@"page"] isEqual:@"note"] && !p.link &&
                  NSEqualSizes(p.window.frame.size, p.target),
              "hover opens Notes without taking keyboard focus");
        GlassShot(p, back, Format(@"%@-before", prefix));
        NSTextView *editor = NoteEditor(p);
        [p.window makeKeyWindow];
        [p.window makeFirstResponder:editor];
        Later(.5, ^{
            Check(p.window.keyWindow && p.window.firstResponder == editor,
                  "note accepts keyboard focus after click");
            GlassShot(p, back, Format(@"%@-after", prefix));
            TestNote(p);
            settled = NO;
            closing = YES;
            [p act:@"close"];
            Later(.5, ^{
                [center removeObserver:resize];
                [center removeObserver:move];
                [center removeObserver:shape];
                printf("Window resizes per open and close: %d\n", windowResizes);
                Check(windowResizes <= 2, "at most one backing window resize per transition");
                Check(NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion ||
                      (openingFrames >= 4 && frames - openingFrames >= 4),
                      "the visible shell animates through intermediate sizes");
                printf(
                    "Motion open=%d close=%d center drift=%.2f top drift=%.2f rebound=%.2f idle changes=%d\n",
                    openingFrames, frames - openingFrames, centerError, topError, retreat, idleChanges);
                Check(openingFrames && frames > openingFrames && !p.link &&
                          NSEqualRects(p.window.frame, compact),
                      "panel returns to its starting frame and stops animating");
                Check(centerError <= .01 && topError <= .01 && retreat < .01 && !idleChanges,
                      "stable center and top when opening, editing and closing without rebound");
                CheckReversal(p, compact, back);
            });
        });
    });
}

// Change the window *under* a stationary player. Keep the same controls alive
// during each change so a redraw on hover or a new music event cannot hide a bug.
static void ContrastStep(ANPane *p, NSPanel *back, NSString *name, NSUInteger step) {
    NSArray *states = @[
        @"pale", @"dark", @"dim", @"white", @"gray", @"note", @"edit", @"compact", @"compact-dark",
        @"compact-white", @"compact-fixed", @"compact-auto", @"full", @"low", @"critical", @"black"
    ];
    if (step == states.count) {
        [p.window orderOut:nil];
        [back close];
        Finish();
        return;
    }
    NSString *state = states[step];
    if ([state isEqual:@"note"]) {
        [p act:@"page:note"];
        [p.window makeFirstResponder:NoteEditor(p)];
    } else if ([state isEqual:@"compact"]) {
        [p act:@"close"];
    } else if ([state isEqual:@"compact-fixed"]) {
        [p act:@"contrast:dark"];
    } else if ([state isEqual:@"compact-auto"]) {
        [p act:@"contrast:auto"];
    } else if ([state isEqual:@"full"]) {
        ShowBattery(100, YES, NO);
    } else if ([state isEqual:@"low"]) {
        ShowBattery(20, NO, NO);
    } else if ([state isEqual:@"critical"]) {
        ShowBattery(10, NO, NO);
    } else if ([state isEqual:@"black"]) {
        [A.notices removeAllObjects];
        [A advanceNotices];
        [p act:@"page:home"];
        p.state[@"pinned"] = @YES;
        [p act:@"choose:Black"];
    }
    NSView *content = p.container;
    if ([state isEqual:@"pale"])
        back.backgroundColor = [NSColor colorWithSRGBRed:.82 green:.87 blue:.85 alpha:1];
    else if ([state isEqual:@"dim"] || [state isEqual:@"gray"])
        back.backgroundColor = [NSColor colorWithSRGBRed:.50 green:.50 blue:.50 alpha:1];
    else if ([state isEqual:@"dark"] || [state isEqual:@"compact-dark"] || [state isEqual:@"edit"])
        back.backgroundColor = [NSColor colorWithWhite:.07 alpha:1];
    else
        back.backgroundColor = NSColor.whiteColor;
    [back display];
    // Allow the compositor to settle after the first presentation and
    // the handoff from the active text editor to the small player.
    BOOL transition = !step || [state isEqual:@"compact"] || [state isEqual:@"black"];
    Later(transition ? 1.25 : .65, ^{
        Check(p.container == content, "changing the background preserves content");
        if (step < 5)
            Check(!p.window.keyWindow, "contrast adapts without keyboard focus");
        if ([state isEqual:@"edit"]) {
            Check(p.window.firstResponder == NoteEditor(p), "contrast preserves the active editor");
            TestNote(p);
        }
        GlassShot(p, back, Format(@"contrast-%@-%@", name, state));
        ContrastStep(p, back, name, step + 1);
    });
}
static void CheckContrast(void) {
    ANPane *p = A.panes.firstObject;
    p.state[@"probeOffset"] = @144;
    NSPanel *back = PanelBackground(p);
    back.backgroundColor = NSColor.whiteColor;
    [back orderFrontRegardless];
    p.window.level = back.level + 1;
    [p.window orderFrontRegardless];
    [A.prefs setBool:YES forKey:@"motion"];
    A.art = nil;
    A.data[@"working"] = A.data[@"asks"] = @0;
    A.data[@"music"][@"app"] = @"WebKit";
    NSArray *args = NSProcessInfo.processInfo.arguments;
    BOOL regular = [args containsObject:@"--regular"];
    BOOL notch = [args containsObject:@"--notch"];
    [p act:notch ? @"choose:notch" : @"choose:island"];
    [p act:regular ? @"choose:Liquid Glass" : @"choose:Clear Glass"];
    [p act:@"hover"];
    p.state[@"pinned"] = @YES;
    NSString *name = Format(@"%@-%@", regular ? @"regular" : @"clear", notch ? @"notch" : @"island");
    ContrastStep(p, back, name, 0);
}

static NSString *EncodedFixture(NSImage *image, NSBitmapImageFileType type) {
    NSBitmapImageRep *bitmap = [NSBitmapImageRep imageRepWithData:image.TIFFRepresentation];
    NSData *bytes = [bitmap representationUsingType:type properties:@{NSImageCompressionFactor : @.65}];
    return [bytes base64EncodedStringWithOptions:0];
}
static void CoverCheck(void) {
    ANPane *p = A.panes.firstObject;
    [A.prefs setBool:NO forKey:@"tracks"];
    [A.prefs setBool:NO forKey:@"hover"];
    A.data[@"working"] = A.data[@"asks"] = @0;
    NSImage *cover = [[NSImage alloc] initWithSize:NSMakeSize(96, 96)];
    [cover lockFocus];
    [[NSImage imageNamed:@"Surface"] drawInRect:NSMakeRect(0, 0, 96, 96)];
    [cover unlockFocus];
    NSString *bytes = EncodedFixture(cover, NSBitmapImageFileTypeJPEG);
    A.art = nil;
    A.data[@"music"] = @{};
    [p act:@"choose:island"];
    [p act:@"close"];
    CapturePanel(p, @"media-idle");
    A.data[@"audioRunning"] = @YES;
    [p render];
    CapturePanel(p, @"media-unknown");
    A.data[@"audioRunning"] = @NO;
    NSMutableDictionary *video = [@{
        @"app" : @"www.youtube.com",
        @"site" : @"www.youtube.com",
        @"title" : @"Studio tour",
        @"artist" : @"Studio",
        @"playing" : @YES,
        @"mediaID" : @"one"
    } mutableCopy];
    WebMedia(video);
    Check(!A.art && MediaIcon(A.data[@"music"]) == ServiceIcon(@"youtube"),
          "YouTube icon while cover is pending");
    CapturePanel(p, @"media-youtube");
    video[@"artworkData"] = bytes;
    WebMedia(video);
    NSImage *first = A.art;
    Check(first != nil, "browser poster replaces the service icon");
    CapturePanel(p, @"media-cover");
    video[@"artworkData"] = @"";
    WebMedia(video);
    Check(A.art == first && first, "a heartbeat without artwork keeps the current thumbnail");
    video[@"title"] = @"Studio tour · Live";
    WebMedia(video);
    Check(A.art == first, "a late title correction keeps the same browser video cover");
    video[@"mediaID"] = @"two";
    WebMedia(video);
    Check(!A.art, "different video with the same title drops the previous cover");
    video[@"playing"] = @NO;
    WebMedia(video);
    CapturePanel(p, @"media-paused");
    WebMedia(nil);
    Check(!A.art && A.data[@"pendingIcon"] == ServiceIcon(@"youtube"),
          "navigation gap keeps only the source icon");
    NSImage *favicon = [[NSImage alloc] initWithSize:NSMakeSize(40, 40)];
    [favicon lockFocus];
    [NSColor.systemBlueColor setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(0, 0, 40, 40) xRadius:10 yRadius:10] fill];
    [NSColor.whiteColor setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(10, 10, 20, 20)] fill];
    [favicon unlockFocus];
    WebMedia(@{
        @"app" : @"radio.example.test",
        @"site" : @"radio.example.test",
        @"title" : @"Station 01",
        @"faviconData" : EncodedFixture(favicon, NSBitmapImageFileTypePNG),
        @"playing" : @YES
    });
    Check(!A.art && MediaIcon(A.data[@"music"]) && MediaIcon(A.data[@"music"]) == A.data[@"music"][@"favicon"],
          "browser favicon is separate from the poster");
    CapturePanel(p, @"media-favicon");
    [p act:@"choose:notch"];
    CapturePanel(p, @"media-favicon-notch");
    WebMedia(nil);
    SystemMediaEvent(
        @{
            @"bundleIdentifier" : @"com.spotify.client",
            @"title" : @"Studio tour",
            @"contentItemIdentifier" : @"one",
            @"playing" : @YES
        },
        NO);
    Check(!A.art && MediaIcon(A.data[@"music"]) == ServiceIcon(@"spotify"), "Spotify uses its icon");
    CapturePanel(p, @"media-spotify");
    SystemMediaEvent(@{@"art" : cover}, YES);
    Check(A.art == cover, "late system artwork replaces Spotify icon");
    SystemMediaEvent(@{@"art" : NSNull.null, @"elapsedTimeMicros" : @5000000}, YES);
    Check(A.art == cover && [A.data[@"music"][@"elapsed"] intValue] == 5, "position patch keeps album art");
    SystemMediaEvent(@{@"title" : NSNull.null}, YES);
    Check(A.art == cover && [A.data[@"music"][@"title"] isEqual:@"Studio tour"],
          "temporary title gap on the same system item keeps the cover");
    SystemMediaEvent(@{@"title" : @"Studio tour"}, YES);
    SystemMediaEvent(@{}, NO);
    Check(!A.art, "no stale artwork while the system has no player");
    SystemMediaEvent(
        @{
            @"bundleIdentifier" : @"com.spotify.client",
            @"contentItemIdentifier" : @"one",
            @"title" : @"Studio tour",
            @"playing" : @YES
        },
        NO);
    Check(A.art == cover, "brief reconnect to the very same system item restores its own art");
    SystemMediaEvent(@{@"contentItemIdentifier" : @"two"}, YES);
    Check(!A.art, "new system item invalidates prior image even for same title");
    SystemMediaEvent(
        @{@"bundleIdentifier" : @"com.apple.Music",
          @"title" : @"Night drive",
          @"playing" : @YES},
        NO);
    Check(!A.art && MediaIcon(A.data[@"music"]) && MediaIcon(A.data[@"music"]) != ServiceIcon(@"spotify"),
          "Apple Music uses its installed app icon");
    CapturePanel(p, @"media-apple");
    [p act:@"page:home"];
    CapturePanel(p, @"media-apple-home");
    [p act:@"choose:island"];
    [p act:@"close"];
    SystemMediaEvent(
        @{
            @"bundleIdentifier" : @"com.apple.WebKit.GPU",
            @"parentApplicationBundleIdentifier" : @"org.example.WebKitBrowser",
            @"contentItemIdentifier" : @"system-1",
            @"title" : @"Studio tour",
            @"artist" : @"Studio",
            @"playing" : @YES
        },
        NO);
    Check(!A.art && !MusicService(A.data[@"music"]), "an unknown browser site never guesses YouTube");
    CapturePanel(p, @"media-browser");
    video[@"title"] = @"Studio tour";
    video[@"playing"] = @YES;
    WebMedia(video);
    Check(MediaIcon(A.data[@"music"]) == ServiceIcon(@"youtube"), "identified site replaces generic browser");
    SystemMediaEvent(@{@"art" : cover}, YES);
    Check(A.art == cover, "matching browser and system feeds share the missing cover");
    video[@"mediaID"] = @"another";
    WebMedia(video);
    Check(!A.art, "the previous system poster cannot follow a new video with an identical title");
    SystemMediaEvent(@{@"elapsedTimeMicros" : @7000000}, YES);
    Check(!A.art, "a stale system position does not restore the earlier video");
    SystemMediaEvent(@{@"contentItemIdentifier" : @"system-2"}, YES);
    video[@"artworkData"] = bytes;
    WebMedia(video);
    Check(A.art != nil, "a fresh pair displays its newly arrived browser cover");
    SystemMediaEvent(@{@"contentItemIdentifier" : @"system-3"}, YES);
    Check(!A.art, "system changes first and cannot borrow an old web cover");
    video[@"artworkData"] = @"";
    SystemMediaEvent(
        @{
            @"bundleIdentifier" : @"com.apple.Music",
            @"title" : @"Studio tour",
            @"art" : cover,
            @"playing" : @YES
        },
        NO);
    video[@"mediaID"] = @"three";
    WebMedia(video);
    Check(!A.art, "a matching title in a different app cannot supply the cover");
    [p act:@"page:home"];
    CapturePanel(p, @"media-youtube-home");
    SystemMediaEvent(@{}, NO);
    [p act:@"close"];
    CGFloat playingWidth = p.window.frame.size.width;
    WebMedia(nil);
    Check(p.window.frame.size.width == playingWidth && A.data[@"pendingIcon"] && !A.art,
          "island keeps its width and source icon across a navigation gap");
    Later(.8, ^{
        Check(!A.data[@"pendingIcon"] && !A.art && ![A.data[@"music"][@"title"] length],
              "idle state returns after playback ends");
        Finish();
    });
}

static NSEvent *TrackingEvent(NSView *view, NSEventType type) {
    NSPoint center = NSMakePoint(NSMidX(view.bounds), NSMidY(view.bounds));
    return [NSEvent enterExitEventWithType:type
                                  location:[view convertPoint:center toView:nil]
                             modifierFlags:0
                                 timestamp:NSProcessInfo.processInfo.systemUptime
                              windowNumber:view.window.windowNumber
                                   context:nil
                               eventNumber:0
                            trackingNumber:0
                                  userData:NULL];
}

static void CheckPermissionButtons(ANPane *p, BOOL three) {
    NSButton *allow = Find(p, @"answer:allow", NSButton.class);
    NSButton *deny = Find(p, @"answer:deny", NSButton.class);
    NSButton *pass = Find(p, @"answer:pass", NSButton.class);
    if (!allow || !deny || ((pass != nil) != three)) {
        Check(NO, "expected permission buttons present");
        return;
    }
    BOOL aligned = !p.scroll && !Find(p, @"send", NSTextField.class);
    CGFloat x = 20;
    for (NSButton *button in three ? @[ allow, deny, pass ] : @[ allow, deny ]) {
        NSRect box = button.frame;
        aligned &= NSMinX(box) == x && NSMaxY(box) == p.target.height - 20 && NSHeight(box) == 32 &&
                   fabs(NSWidth(box) - NSWidth(allow.frame)) <= 1 && !button.keyEquivalent.length;
        x = NSMaxX(box) + 8;
    }
    Check(aligned && x == p.target.width - 12,
          three ? "three permission actions share one row" : "two permission actions share one row");
}
// Standalone CLI exercise on a PID-specific socket. A real permission
// challenge can only be declined here, never granted by the test.
static NSView *Child(NSView *parent, NSString *key);
static void ClientPoll(int attempts) {
    ANPane *p = A.panes.firstObject;
    static BOOL seen, busy, answered;
    if (A.data[@"working"] && [A.data[@"working"] intValue] && !busy) {
        busy = YES;
        Check(YES, "client reported a working turn");
    }
    if ([A.data[@"asks"] intValue] && !seen) {
        seen = YES;
        [p act:@"open"];
        NSDictionary *q = p.state[@"question"];
        NSString *runner = p.state[@"selected"][@"runner"];
        BOOL permission = [q[@"permission"] boolValue];
        BOOL known = [q[@"question"] isEqual:@"Choose a test layout?"] &&
                     [[q[@"options"] valueForKey:@"label"] isEqual:@[@"Slate", @"Linen"]];
        BOOL testCommand = permission && [String(q[@"detail"]) containsString:@"blotch-approval-probe"];
        if (![p.state[@"page"] isEqual:@"conversation"] || (!testCommand && !known) ||
            ![@[@"Codex", @"Claude Code", @"Antigravity", @"Grok Build"] containsObject:runner]) {
            Check(NO, "unexpected client prompt on isolated socket");
            Finish();
            return;
        }
        Check(YES, Format(@"%@ delivered %@", runner, permission ? @"a permission" : @"a question").UTF8String);
        [p.window orderOut:nil];
        NSString *name = [runner.lowercaseString stringByReplacingOccurrencesOfString:@" " withString:@"-"];
        CapturePanel(p, Format(@"v55-%@-%@", name, permission ? @"permission" : @"question"));
        NSButton *b = (NSButton *)Child(permission ? p.container : p.scroll.documentView, permission ? @"answer:deny" : @"answer:2");
        [b performClick:nil];
        answered = b && ![A.data[@"asks"] intValue];
        Check(answered, permission ? "Deny clicked in the test panel" : "second option clicked in the test panel");
        [p collapse];
    }
    if ((answered && (!busy || ![A.data[@"working"] intValue])) || !attempts) {
        Check(answered, "client completed a request");
        if (busy)
            Check(![A.data[@"working"] intValue], "Stop cleared the connected turn");
        [A.prefs setBool:NO forKey:@"agentOptIn"];
        WorkConnect();
        Finish();
    } else
        Later(.08, ^{ ClientPoll(attempts - 1); });
}
static BOOL HasEvent(NSString *title, NSString *text);
static BOOL TestSocketExists(void) {
    struct sockaddr_un address;
    return AgentAddress(&address, getpid()) && access(address.sun_path, F_OK) == 0;
}
static void CheckAgentChoice(void) {
    ANPane *p = A.panes.firstObject;
    NSArray *args = NSProcessInfo.processInfo.arguments;
    if ([args containsObject:@"--read-style"]) {
        Check(On(@"agentOptIn") && [A.data[@"connected"] boolValue] && TestSocketExists(),
              "explicit agent choice survives relaunch");
        return;
    }
    Check(!On(@"agentOptIn") && !TestSocketExists(), "new profiles have no agent listener");
    [A.prefs setBool:YES forKey:@"agentBridge"];
    [A.prefs setObject:@"work" forKey:@"start"];
    WorkConnect();
    [p act:@"hover"];
    Check(![A.data[@"connected"] boolValue] && !TestSocketExists() && [p.state[@"page"] isEqual:@"home"] &&
          !Child(p.container, @"page:work"), "legacy settings cannot enable the experiment or its tab");
    [p act:@"swipe" input:@"previous"];
    Check([p.state[@"page"] isEqual:@"widgets"], "reverse swipe skips disabled Agents");
    [p act:@"swipe" input:@"next"];
    Check([p.state[@"page"] isEqual:@"home"], "forward swipe wraps to Home without Agents");
    CapturePanelImage(p, @"v57-no-agents", NO);
    NSUInteger panes = A.panes.count;
    RunShortcut(@"work");
    Check(A.panes.count == panes, "a disabled agent shortcut cannot start a window");
    ANPane *settings = [[ANPane alloc] initWithKind:@"settings" screen:p.display];
    [settings act:@"section:Shortcuts"];
    [settings render];
    Check(!Child(settings.container, @"bind:work") && Child(settings.container, @"bind:record"),
          "disabled Agents leave Record Screen in Shortcuts");
    [settings act:@"section:Agents"];
    [settings render];
    NSSwitch *toggle = Find(settings, @"toggle:agentOptIn", NSSwitch.class);
    NSView *badge = Child(settings.container, @"titleBadge");
    NSTextField *title = Find(settings, @"pageTitle", NSTextField.class);
    Check(toggle && toggle.state == NSControlStateValueOff && !Child(settings.container, @"toggle:decisions") &&
          !Child(settings.container, @"setup:ask:Codex"), "agent setup stays collapsed while off");
    Check([[(NSTextField *)badge.subviews.firstObject stringValue] isEqual:@"Experimental"] &&
          NSMinX(badge.frame) == NSMaxX(title.frame) + 8 && fabs(NSMidY(badge.frame)-NSMidY(title.frame)) <= 1,
          "Experimental badge follows the Agents title");
    [toggle sendAction:toggle.action to:toggle.target];
    [settings render];
    [p render];
    Check(On(@"agentOptIn") && [A.data[@"connected"] boolValue] && TestSocketExists() &&
          Child(p.container, @"page:work") && Child(settings.container, @"setup:ask:Codex"),
          "the switch starts the isolated listener, tab and setup actions");
    if ([args containsObject:@"--save-style"]) {
        [A.prefs synchronize];
        // Close just the test socket while retaining the saved choice.
        A.locked = YES;
        WorkConnect();
        Finish();
    }
}
static void BridgeTest(NSInteger step) {
    if (step == 0)
        CheckAgentChoice();
    if (step == 8) {
        ANPane *p = A.panes.firstObject;
        [p act:@"page:work"];
        [p act:@"toggle:agentOptIn"];
        [p render];
        Check(![A.data[@"asks"] intValue] && ![A.data[@"connected"] boolValue] && !TestSocketExists() &&
              !Child(p.container, @"page:work") && [p.state[@"page"] isEqual:@"home"], "disabled bridge closes");
        Finish();
        return;
    }
    NSTask *t = [NSTask new];
    BOOL mcp = step >= 3 && step < 5;
    t.launchPath = [NSBundle.mainBundle.executablePath.stringByDeletingLastPathComponent
        stringByAppendingPathComponent:@"BlotchAgent"];
    t.arguments = @[
        mcp ? @"mcp" : @"hook", (@[
            @"Codex", @"Claude Code", @"Claude Code", @"Antigravity", @"Grok Build", @"Codex", @"Codex",
            @"Codex"
        ])[step],
        @"--self-test"
    ];
    NSPipe *input = [NSPipe pipe], *output = [NSPipe pipe];
    t.standardInput = input;
    t.standardOutput = output;
    NSDictionary *args = mcp ? @{
        @"jsonrpc" : @"2.0",
        @"id" : @7,
        @"method" : @"tools/call",
        @"params" : @{
            @"name" : @"ask_user",
            @"arguments" :
                @{@"question" : @"Which build should I check?", @"options" : @[ @"Local", @"Release" ]}
        }
    }
                             : @{
                                   @"session_id" : @"demo",
                                   @"hook_event_name" : @"PermissionRequest",
                                   @"tool_name" : @"Bash",
                                   @"cwd" : @"/Example/Project",
                                   @"tool_input" : @{@"command" : step == 5 ? @"read secret" : @"make test"}
                               };
    if (step == 6 || step == 7)
        args = @{
            @"session_id" : @"demo",
            @"hook_event_name" : step == 6 ? @"UserPromptSubmit" : @"Stop",
            @"cwd" : @"/Example/Project"
        };
    if (![t launchAndReturnError:nil]) {
        Check(NO, "start agent helper");
        Finish();
        return;
    }
    NSFileHandle *writer = input.fileHandleForWriting;
    [writer writeData:AgentPacket(args)];
    [writer closeFile];
    Later(.45, ^{
        ANPane *p = A.panes.firstObject;
        if (step < 5) {
            Check([A.data[@"asks"] intValue] == 1, "one pending request");
            if (![A.data[@"asks"] intValue])
                Finish();
            NSString *material = step == 1 ? @"Liquid Glass" : step == 2 ? @"Clear Glass" : @"Black";
            [p act:Format(@"choose:%@", material)];
            [p render];
            NSView *glass = p.glass;
            NSString *surface = p.material;
            [p act:@"open"];
            BOOL solid = [material isEqual:@"Black"];
            CGColorRef background = p.container.layer.backgroundColor;
            Check([surface isEqual:solid ? @"solid" : material] && [p.material isEqual:surface] &&
                      p.glass == glass && (solid ? glass == nil : glass != nil) &&
                      (!background || CGColorGetAlpha(background) == 0),
                  Format(@"requests preserve the %@ panel without a separate fill", material).UTF8String);
            Check([p.state[@"page"] isEqual:@"conversation"], "click routes to requesting connection");
            Check(!p.window.isVisible, "the test request stays off screen");
            if (step == 0) {
                CheckPermissionButtons(p, YES);
                CapturePanel(p, @"agent-permission");
                // Also exercise a client offering only Allow and Deny. Restore
                // the real test hook before dispatching any response.
                NSDictionary *question = p.state[@"question"];
                NSMutableDictionary *pair = [question mutableCopy];
                pair[@"options"] = [question[@"options"] subarrayWithRange:NSMakeRange(0, 2)];
                p.state[@"question"] = pair;
                [p render];
                CheckPermissionButtons(p, NO);
                CapturePanel(p, @"agent-permission-pair");
                p.container.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
                p.container.wantsLayer = YES;
                p.container.layer.backgroundColor = NSColor.whiteColor.CGColor;
                Check(!p.window.isVisible, "white contrast fixture is never presented");
                CapturePanelImage(p, @"agent-permission-light", NO);
                NSArray *buttons =
                    @[ Find(p, @"answer:allow", NSButton.class), Find(p, @"answer:deny", NSButton.class) ];
                for (NSButton *button in buttons)
                    [button mouseEntered:TrackingEvent(button, NSEventTypeMouseEntered)];
                CapturePanelImage(p, @"agent-permission-hover", NO);
                for (NSButton *button in buttons)
                    [button highlight:YES];
                CapturePanelImage(p, @"agent-permission-pressed", NO);
                p.state[@"question"] = question;
                [p render];
            }
            if (step == 3) {
                NSView *one = [p.scroll.documentView.subviews firstObject];
                NSView *two = [p.scroll.documentView.subviews lastObject];
                Check([one.identifier isEqual:@"answer:1"] && [two.identifier isEqual:@"answer:2"] &&
                          NSMinX(one.frame) == NSMinX(two.frame) &&
                          NSMinY(two.frame) - NSMaxY(one.frame) == 8 && Find(p, @"send", NSTextField.class),
                      "questions retain vertical choices and a reply field");
                CapturePanel(p, @"agent-question");
            }
            if (!mcp) {
                [p act:@"send" input:@"yes"];
                Check([A.data[@"asks"] intValue] == 1 && !Find(p, @"send", NSTextField.class),
                      "typed text cannot grant permission");
            }
            if (step == 4)
                [p act:@"send" input:@"Profile"];
            else if (!mcp) {
                NSString *key = (@[ @"answer:deny", @"answer:allow", @"answer:pass" ])[step];
                [Find(p, key, NSButton.class) performClick:nil];
            } else
                [p act:@"answer:2"];
            [p collapse];
        }
        Later(.12, ^{
            if (t.running) {
                [t terminate];
                Check(NO, "helper returned promptly");
                Finish();
                return;
            }
            NSData *data = [output.fileHandleForReading readDataToEndOfFile];
            NSDictionary *reply = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if (mcp)
                Check([reply[@"result"][@"content"][0][@"text"] isEqual:step == 3 ? @"Release" : @"Profile"],
                      "MCP response round trip");
            else if (step >= 6)
                Check(reply && !reply.count && [A.data[@"working"] intValue] == (step == 6),
                      step == 6 ? "UserPromptSubmit counts the running session"
                                : "Stop removes the running session");
            else if (step == 2 || step == 5)
                Check(reply && !reply.count, "defer and sensitive requests have no approval");
            else
                Check([reply[@"hookSpecificOutput"][@"decision"][@"behavior"]
                          isEqual:step == 0 ? @"deny" : @"allow"],
                      "isolated explicit hook response");
            if (step == 6) {
                [p act:@"toggle:decisions"];
                Check(!On(@"decisions") && [A.data[@"working"] intValue] == 1 && [A.data[@"connected"] boolValue],
                      "disabling questions keeps the connected turn alive");
                [p act:@"toggle:decisions"];
            }
            if (step == 7)
                Check(HasEvent(@"Codex", @"finished"), "hook Stop posts the completion notice");
            Check(![A.data[@"asks"] intValue], "request removed after response");
            BridgeTest(step + 1);
        });
    });
}

// A short spoken clip, muted through the public IFrame API before play.
// Never use a search result or personal media in this opt-in network test.
static void CheckPlayerAdvance(ANPane *p, int remaining) {
    if ([A.data[@"music"][@"app"] isEqual:@"YouTube Music"] && [A.data[@"music"][@"playing"] boolValue]) {
        Check([A.data[@"upNext"] count] == 0, "ended advances to exactly one queued item");
        NSView *web = p.playerView;
        Check(p.overlay && web && !p.playerInset && VisibleSongSource() && web.window == p.window &&
                  ![A.data[@"music"][@"isVideo"] boolValue] && [A.data[@"iframeControls"] isEqual:@"0"] &&
                  Find(p, @"next", NSButton.class) && A.panes.count == 1,
              "the queued song stays in the original panel with one transport and no detached window");
        CapturePanel(p, @"v50-panel");
        [p collapse];
        Later(1, ^{
            Check(!VisibleSongSource() && !p.playerView && ![A.data[@"music"][@"playing"] boolValue],
                  "collapse pauses the official player and removes it from the compact layout");
            [p act:@"page:home"];
            Check(web == p.playerView && VisibleSongSource() && ![A.data[@"music"][@"playing"] boolValue],
                  "opening the panel restores the same paused player");
            [p act:@"play"];
            Later(1.5, ^{
                Check([A.data[@"music"][@"playing"] boolValue], "resume after restoring the panel");
                ANPane *detail = [p popout];
                Check(web == detail.playerView && web.window == detail.window && VisibleSongSource() &&
                          !p.playerView && ![p.state[@"expanded"] boolValue] && A.panes.count == 2,
                      "the arrow moves the same web view into a single floating player");
                Later(.5, ^{
                    CapturePanel(detail, @"v50-panel-detached");
                    [p act:@"page:home"];
                    Check([p popout] == detail && A.panes.count == 2, "another detach reuses the player");
                    A.data[@"waitingNext"] = @YES;
                    [detail.window close];
                    Check(!A.data[@"waitingNext"], "closing cancels an advance pending recommendations");
                    Check(!detail.playerView && !VisibleSongSource() && ![A.data[@"music"][@"embedded"] boolValue],
                          "closing releases the player and clears the media source");
                    Finish();
                });
            });
        });
        return;
    }
    if (remaining == 0) {
        Check(NO, "automatic queue advance in the embedded player");
        Finish();
        return;
    }
    Later(.25, ^{
        CheckPlayerAdvance(p, remaining - 1);
    });
}
static NSDictionary *WebKitReport(double seconds);
static void PlayerProbe(ANPane *p, int remaining) {
    if (A.data[@"playerReady"] && [A.data[@"music"][@"playing"] boolValue]) {
        Check(YES, "official YouTube IFrame reports playback in the app");
        NSView *original = p.playerView;
        SystemMediaEvent(WebKitReport(19), NO);
        Check(
            p.playerView && original == p.playerView && VisibleSongSource() &&
                [A.data[@"music"][@"title"] isEqual:@"Me at the zoo"] && ![A.data[@"canSwitch"] boolValue],
            "macOS reporting the active WebKit stream cannot dismiss the player after selecting a search row");
        if (!p.playerView) {
            CapturePanel(p, @"v51-after-report");
            Finish();
            return;
        }
        SystemMediaEvent(nil, NO);
        if ([NSProcessInfo.processInfo.arguments containsObject:@"--rejection-check"]) {
            WKWebView *web = (WKWebView *)p.playerView;
            [web evaluateJavaScript:@"failure(101)"
                  completionHandler:^(id result, NSError *error) {
                      Check(!error, "simulate an unavailable embed using the player error handler");
                      Later(.4, ^{
                          SystemMediaEvent(WebKitReport(19), NO);
                          Check(VisibleSongSource() && p.playerView == web &&
                                    [A.data[@"music"][@"title"] isEqual:@"Me at the zoo"] &&
                                    ![A.data[@"music"][@"playing"] boolValue],
                                "an unavailable song retains its title and error surface");
                          CapturePanel(p, @"v51-unavailable");
                          [web evaluateJavaScript:
                                   @"!document.getElementById('actions').hidden && "
                                   @"document.querySelector('#actions button').click() === undefined"
                                completionHandler:^(id tried, NSError *failed) {
                                    Check(!failed && [tried boolValue], "a blocked embed offers a retry");
                                    Later(.3, ^{
                                        Check(p.playerView && p.playerView != web && A.panes.count == 1 &&
                                                  [A.data[@"music"][@"title"] isEqual:@"Me at the zoo"],
                                              "retry reloads the same selection in place");
                                        Finish();
                                    });
                                }];
                      });
                  }];
            return;
        }
        Check([A.data[@"iframeControls"] isEqual:@"0"] && Find(p, @"play", NSButton.class) &&
                  Find(p, @"progress", NSSlider.class), "inline video uses just the native transport");
        Check(!Find(p, @"lyrics", NSButton.class) && !p.lyricView && !Find(p, @"video", NSButton.class),
              "embedded video needs neither a second player nor an empty lyric grip");
        Check(NSMinY([Find(p, @"progress", NSSlider.class) frame]) >= NSMaxY(p.playerView.frame) &&
                  NSMinY(p.playerView.frame) >= [p.state[@"inset"] doubleValue] + 56 && p.playerView.window == p.window &&
                  NSWidth(p.playerView.frame) >= 200 && NSHeight(p.playerView.frame) >= 200,
              "visible web player has its own space above native controls");
        [p act:@"play"];
        Later(1, ^{
            Check(![A.data[@"music"][@"playing"] boolValue], "native pause reaches embedded player");
            CapturePanel(p, @"player-live");
            NSView *view = p.playerView;
            [p act:@"library:queue"];
            Check(p.playerView == view && view.window == p.window && [p.state[@"page"] isEqual:@"find"],
                  "same player while browsing the queue");
            [p act:@"page:home"];
            Seek(.45);
            Later(1.65, ^{
                Check([A.data[@"music"][@"elapsed"] doubleValue] > 4, "seek is reflected in the player");
                Check([[(NSTextField *)Find(p, @"elapsed", NSTextField.class) stringValue] isEqual:@"0:08"],
                      "paused seek updates the native timestamp for a fractional position");
                [p act:@"play"];
                Later(4.4, ^{
                    Check([A.data[@"music"][@"playing"] boolValue], "native resume reaches embedded player");
                    MusicProgress();
                    CapturePanel(p, @"video-native-controls");
                    CapturePanel(p, @"v51-after-report");
                    [A.data[@"upNext"] addObject:@{
                        @"title" : @"Me at the zoo",
                        @"artist" : @"jawed",
                        @"image" : @"https://i.ytimg.com/vi/jNQXAC9IVRw/hqdefault.jpg",
                        @"app" : @"YouTube Music",
                        @"video" : @"jNQXAC9IVRw"
                    }];
                    Seek(.90);
                    CheckPlayerAdvance(p, 80);
                });
            });
        });
        return;
    }
    if (!remaining || [A.data[@"playerEvent"][@"kind"] isEqual:@"error"]) {
        printf("Last event %s\n", [A.data[@"playerEvent"] description].UTF8String);
        CapturePanel(p, @"player-error");
        Check(NO, "YouTube playback started");
        Finish();
        return;
    }
    Later(.25, ^{
        PlayerProbe(p, remaining - 1);
    });
}
extern void TestVideoWindow(NSWindow *window);
extern BOOL VideoWindowPending(void);
static void WindowVideoProbe(void) {
    NSDictionary *m = @{
        @"bundleIdentifier" : @"com.apple.WebKit.GPU",
        @"parentApplicationBundleIdentifier" : @"test.application",
        @"contentItemIdentifier" : @"example",
        @"title" : @"Window preview",
        @"artist" : @"Blotch Lab",
        @"durationMicros" : @120000000,
        @"elapsedTimeMicros" : @8000000,
        @"playing" : @YES
    };
    NSURL *url = [NSBundle.mainBundle URLForResource:@"Surface" withExtension:@"svg"];
    NSImage *wide = [[NSImage alloc] initWithContentsOfURL:url];
    wide.size = NSMakeSize(336, 188);
    NSImage *square = [[NSImage alloc] initWithSize:NSMakeSize(300, 300)];
    SystemMediaEvent(m, NO);
    SystemMediaEvent(@{@"art" : square}, YES);
    Check(![A.data[@"music"][@"isVideo"] boolValue], "square music art keeps the audio action");
    SystemMediaEvent(@{@"art" : wide}, YES);
    ANPane *p = [A make:@"detail" screen:NSScreen.mainScreen];
    p.state[@"expanded"] = @YES;
    p.state[@"detachedMusic"] = @YES;
    [p show];
    Check([A.data[@"music"][@"isVideo"] boolValue] && Find(p, @"video", NSButton.class) &&
              !Find(p, @"lyrics", NSButton.class),
          "WebKit landscape thumbnail selects video even with no site, URL or media type");
    [(NSButton *)Find(p, @"video", NSButton.class) performClick:nil];
    Check(!p.lyricView && !Find(p, @"videoFrames", NSView.class),
          "a thumbnail is never presented as live video");
    Check(!VideoWindowPending() && [p.state[@"videoStill"] boolValue] && NSHeight(p.window.frame) > 400,
          "expanding a title-only video shows artwork without requesting screen sharing");
    CapturePanel(p, @"v52-poster");
    [p act:@"video"];
    Check(!VideoWindowPending() && ![p.state[@"videoOpen"] boolValue], "the grip closes the artwork");
    A.data[@"music"][@"frameID"] = @"expired-frame";
    [p act:@"video"];
    Check(!VideoWindowPending() && [p.state[@"videoStill"] boolValue],
          "an unavailable browser frame falls back to artwork without a picker");
    [p act:@"video"];
    [A.data[@"music"] removeObjectForKey:@"frameID"];
    [p act:@"videoWindow"];
    Check(VideoWindowPending(), "only the explicit window menu starts macOS window selection");
    NSWindow *source = [[NSWindow alloc] initWithContentRect:NSMakeRect(25, 50, 480, 270)
                                                   styleMask:NSWindowStyleMaskBorderless
                                                     backing:NSBackingStoreBuffered
                                                       defer:NO];
    source.releasedWhenClosed = NO;
    source.backgroundColor = NSColor.darkGrayColor;
    NSImageView *pattern = [NSImageView imageViewWithImage:[[NSImage alloc] initWithContentsOfURL:url]];
    pattern.imageScaling = NSImageScaleAxesIndependently;
    pattern.frame = NSMakeRect(72, 36, 336, 189);
    [source.contentView addSubview:pattern];
    [source orderFrontRegardless];
    [source display];
    Later(.3, ^{
        TestVideoWindow(source);
    });
    Later(2, ^{
        NSView *view = Find(p, @"videoFrames", NSView.class);
        Check(view && NSHeight(p.window.frame) == 431 && !p.lyricView,
              "only the selected local window reaches the player");
        if (view) {
            CapturePanel(p, @"video-window");
            CALayer *layer = view.layer.sublayers.firstObject;
            NSRect original = layer.frame;
            NSEvent * (^mouse)(NSEventType, CGFloat, CGFloat, int) =
                ^NSEvent *(NSEventType type, CGFloat x, CGFloat y, int count) {
                    return [NSEvent mouseEventWithType:type
                                              location:[view convertPoint:NSMakePoint(x, y) toView:nil]
                                         modifierFlags:0
                                             timestamp:0
                                          windowNumber:p.window.windowNumber
                                               context:nil
                                           eventNumber:0
                                            clickCount:count
                                              pressure:0];
                };
            [view mouseDown:mouse(NSEventTypeLeftMouseDown, 59, 30, 1)];
            [view mouseDragged:mouse(NSEventTypeLeftMouseDragged, 333, 185, 1)];
            [view mouseUp:mouse(NSEventTypeLeftMouseUp, 333, 185, 1)];
            Check(NSWidth(layer.frame) > NSWidth(original) * 1.3, "drag crops the selected window");
            CapturePanel(p, @"video-crop");
            [view mouseDown:mouse(NSEventTypeLeftMouseDown, 80, 55, 2)];
            Check(NSEqualRects(layer.frame, original), "double click resets the crop");
        }
        [p act:@"library:queue"];
        Check(!view.window && ![p.state[@"videoOpen"] boolValue], "leaving the player stops window preview");
        [source close];
        [p.window close];
        Finish();
    });
}
static void CheckVideoSource(ANPane *p, int remaining) {
    if (![A.data[@"music"][@"title"] isEqual:@"Fractal Zoom"]) {
        if (remaining > 0) {
            Later(.1, ^{
                CheckVideoSource(p, remaining - 1);
            });
            return;
        }
        Check(NO, "local WebKit video reached Blotch");
        Finish();
        return;
    }
    [p show];
    NSButton *handle = Find(p, @"video", NSButton.class);
    Check(handle && [A.data[@"music"][@"isVideo"] boolValue] && !Find(p, @"lyrics", NSButton.class) &&
              !p.lyricView && !A.data[@"lyricRequest"],
          "video grip replaces empty lyrics with online lookup off");
    CapturePanel(p, @"video-compact");
    CGFloat bottom = NSMinY(p.window.frame);
    [handle performClick:nil];
    Later(1, ^{
        NSView *surface = Find(p, @"videoFrames", NSView.class);
        Check(surface.layer.contents && NSWidth(surface.frame) == 392 && NSHeight(surface.frame) == 221 &&
                  p.target.height == 431 && NSMinY(p.window.frame) == bottom && !p.lyricView && !p.playerView,
              "native video above controls without a second player or empty sheet");
        CapturePanel(p, @"video-preview");
        id frame = surface.layer.contents;
        Later(.55, ^{
            Check(frame && frame != surface.layer.contents && surface.window == p.window,
                  "live video updates in place");
            CapturePanel(p, @"video-next");
            NSDictionary *song = A.data[@"music"];
            NSDictionary *line = @{
                @"trackName" : @"Fractal Zoom",
                @"artistName" : @"Blotch Lab",
                @"duration" : @5,
                @"syncedLyrics" : @"[00:00.00] First timing marker\n[00:03.00] Second timing marker"
            };
            Check(!MatchLyrics(
                       @[
                           @{
                               @"trackName" : @"Fractal Zoom",
                               @"artistName" : @"Another",
                               @"plainLyrics" : @"Invalid"
                           },
                           @{
                               @"trackName" : @"Fractal Zoom Extended",
                               @"artistName" : @"Blotch Lab",
                               @"plainLyrics" : @"Invalid"
                           },
                           @{
                               @"trackName" : @"Fractal Zoom",
                               @"artistName" : @"Blotch Lab",
                               @"duration" : @106,
                               @"plainLyrics" : @"Invalid"
                           }
                       ],
                       song)
                          .length &&
                      [MatchLyrics(@[ line ], song) isEqual:line[@"syncedLyrics"]],
                  "reject another artist, a partial title and mismatched duration");
            NSString *key = PlaybackKey();
            ApplyLyrics(key, @"", @"No match");
            Check(!p.lyricView && !Find(p, @"lyrics", NSButton.class) && surface.window == p.window,
                  "an empty lookup keeps the video visible without a lyric action");
            ApplyLyrics(key, MatchLyrics(@[ line ], song), @"");
            Check(Find(p, @"lyrics", NSButton.class) && !p.lyricView && surface.window == p.window,
                  "matching lyrics become optional without replacing the video");
            [p act:@"lyrics"];
            Check(p.lyricView && surface.window == p.window && !p.playerView,
                  "optional lyrics and the same live frames share one window");
            CapturePanel(p, @"video-matched");
            [p act:@"lyrics"];
            [p act:@"video"];
            Check(p.target.height == 190 && !surface.window && !p.lyricView, "pull down removes the preview");
            [p act:@"video"];
            Later(.45, ^{
                NSView *reopened = Find(p, @"videoFrames", NSView.class);
                Check(reopened != nil, "open the video again");
                [p act:@"play"];
                Later(.35, ^{
                    id paused = reopened.layer.contents;
                    Later(.35, ^{
                        Check(paused && paused == reopened.layer.contents &&
                                  ![A.data[@"music"][@"playing"] boolValue],
                              "pausing the tab stops frame requests and keeps the last frame");
                        [p act:@"play"];
                        Later(.45, ^{
                            Check(paused != reopened.layer.contents && [A.data[@"music"][@"playing"] boolValue],
                                  "resuming the tab resumes preview frames");
                            NSMutableDictionary *other = [song mutableCopy];
                            other[@"mediaID"] = @"new-item";
                            WebMedia(other);
                            ApplyLyrics(key, line[@"syncedLyrics"], @"");
                            Check(!Find(p, @"videoFrames", NSView.class) &&
                                      !Find(p, @"lyrics", NSButton.class) && !HasLyrics(),
                                  "same title, new item clears old frames and lyrics");
                            [p.window close];
                            unlink(Format(@"/tmp/dev.blotch.app.%d.sock", getpid()).fileSystemRepresentation);
                            Finish();
                        });
                    });
                });
            });
        });
    });
}
static void MenuBarProbe(ANPane *settings) {
    ANPane *panel = A.panes.firstObject;
    [settings act:@"section:Appearance"];
    [A updateMenuBar];
    NSSwitch *toggle = Find(settings, @"toggle:menuBarIcon", NSSwitch.class);
    Check(A.item && A.item.isVisible && A.item.menu && toggle.state == NSControlStateValueOn,
          "status item and switch are enabled on a new profile");
    [toggle sendAction:toggle.action to:toggle.target];
    Check(!A.item && !On(@"menuBarIcon") && panel.window.isVisible, "switch hides just the menu bar item");
    CapturePanel(settings, @"settings-hidden");
    NSString *domain = persistentSuite;
    NSUserDefaults *readback = [[NSUserDefaults alloc] initWithSuiteName:domain];
    NSDictionary *stored = [readback persistentDomainForName:domain];
    Check(stored[@"menuBarIcon"] && ![stored[@"menuBarIcon"] boolValue],
          "a fresh reader sees the saved menu preference");
    NSMenu *menu = PanelMenu(panel);
    Check([menu indexOfItemWithRepresentedObject:@"settings"] >= 0 &&
              [menu indexOfItemWithRepresentedObject:@"quit"] >= 0,
          "Settings and Quit remain available in More when the menu bar icon is hidden");
    [settings act:@"toggle:visible"];
    [settings.window close];
    [A applicationShouldHandleReopen:NSApp hasVisibleWindows:NO];
    ANPane *reopened = A.panes.lastObject;
    toggle = Find(reopened, @"toggle:menuBarIcon", NSSwitch.class);
    Check(reopened.window.isVisible && [reopened.state[@"kind"] isEqual:@"settings"] && toggle &&
              toggle.state == NSControlStateValueOff,
          "reopening Blotch restores access to Settings");
    [toggle sendAction:toggle.action to:toggle.target];
    NSStatusItem *restored = A.item;
    [A updateMenuBar];
    Check(restored && restored.isVisible && restored.menu && restored == A.item && On(@"menuBarIcon"),
          "restoring the icon reconnects the menu exactly once");
}
// Force only the isolated test process. The menu is opened in the panel's
// appearance, which may be the opposite of the Settings window's appearance.
static void CaptureSettings(ANPane *settings, NSUInteger index) {
    NSArray *sections =
        @[ @"Appearance", @"Pages", @"Activities", @"Connections", @"Agents", @"Permissions", @"Shortcuts", @"Updates" ];
    if (index == sections.count * 2) {
        MenuBarProbe(settings);
        Finish();
        return;
    }
    NSString *section = sections[index / 2];
    BOOL dark = (index % 4 == 1 || index % 4 == 2);
    NSApp.appearance = [NSAppearance appearanceNamed:dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
    if (index && !(index % 2))
        [settings act:Format(@"section:%@", section)];
    Later(.4, ^{
        CapturePanel(settings, Format(@"settings-%@-%@", section.lowercaseString, dark ? @"dark" : @"light"));
        CaptureSettings(settings, index + 1);
    });
}
static NSView *Child(NSView *parent, NSString *key) {
    for (NSView *view in parent.subviews)
        if ([view.identifier isEqual:key])
            return view;
    return nil;
}
static void VerifyPreferences(ANPane *panel) {
    [panel act:@"page:widgets"];
    ANPane *p = [A make:@"settings" screen:panel.display];
    [p show];
    [p act:@"section:Pages"];
    NSArray *keys = @[ @"Music", @"Note", @"Clock", @"Clipboard", @"Stats", @"Downloads" ];
    NSArray *pages = @[ @"home", @"note", @"focus", @"clips", @"stats", @"downloads" ];
    NSUInteger idx = 0;
    for (NSString *key in keys) {
        NSButton *toggle = Find(p, Format(@"toggle:show%@", key), NSButton.class);
        NSButton *widget = Find(panel, Format(@"page:%@", pages[idx++]), NSButton.class);
        // The Now Playing navigation control has the same action as the tile.
        for (NSView *view in panel.container.subviews)
            if ([view isKindOfClass:NSButton.class] && [view.identifier isEqual:widget.identifier] &&
                [[view valueForKey:@"type"] isEqual:@"widget"])
                widget = (NSButton *)view;
        Check([[toggle valueForKey:@"icon"] isEqual:[widget valueForKey:@"icon"]] &&
                  [toggle.accessibilityLabel isEqual:widget.accessibilityLabel] &&
                  [toggle.accessibilityValue boolValue],
              Format(@"same enabled artwork and name in Pages and Widgets for %@", key).UTF8String);
    }
    [p act:@"toggle:showClock"];
    Check(!Find(panel, @"page:focus", NSButton.class) &&
              ![[Find(p, @"toggle:showClock", NSButton.class) accessibilityValue] boolValue],
          "toggling a widget updates both surfaces");
    CapturePanel(p, @"widget-visibility");
    [p act:@"toggle:showClock"];
    NSSearchField *search = Find(p, @"settingsSearch", NSSearchField.class);
    search.stringValue = @"autoplay";
    [p controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification
                                                          object:search]];
    Check(![Child(p.container, @"section:Connections") isHidden] &&
              [Child(p.container, @"section:Agents") isHidden],
          "settings search includes individual controls");
    CapturePanel(p, @"settings-search");
    [search sendAction:search.action to:search.target];
    Check(Find(p, @"toggle:autoplay", NSSwitch.class) != nil, "Return opens the matching section");
    [p act:@"settingsBack"];
    Check([p.state[@"section"] isEqual:@"Pages"], "settings back");
    [p act:@"settingsForward"];
    Check([p.state[@"section"] isEqual:@"Connections"], "settings forward");
    [p act:@"section:Permissions"];
    NSUInteger count = 0;
    for (NSDictionary *entry in p.state[@"access"]) {
        NSString *key = entry[@"key"];
        [Find(p, Format(@"access:%@", key), NSButton.class) performClick:nil];
        if ([p.state[@"requestedAccess"] isEqual:key])
            count++;
    }
    Check(count == 6 && [p.state[@"accessGranted"] intValue] == 2,
          "six distinct permission actions and preflight count");
    [p act:@"section:Shortcuts"];
    NSEvent * (^keyDown)(int) = ^NSEvent *(int code) {
        return [NSEvent keyEventWithType:NSEventTypeKeyDown
                                location:NSZeroPoint
                           modifierFlags:NSEventModifierFlagOption | NSEventModifierFlagCommand
                               timestamp:0
                            windowNumber:p.window.windowNumber
                                 context:nil
                              characters:@"n"
             charactersIgnoringModifiers:@"n"
                               isARepeat:NO
                                 keyCode:code];
    };
    [p act:@"bind:note"];
    CaptureShortcut(p, keyDown(45));
    Check([[[A.prefs dictionaryForKey:@"bindings"] objectForKey:@"note"][@"display"] isEqual:@"⌥⌘N"],
          "persist a shortcut by physical key");
    CapturePanel(p, @"shortcut-recorded");
    [p act:@"bind:clips"];
    CaptureShortcut(p, keyDown(45));
    Check(p.state[@"keyHint"] && ![A.prefs dictionaryForKey:@"bindings"][@"clips"], "reject conflicting key");
    CaptureShortcut(p, keyDown(53));
    [p act:@"bind:note"];
    CaptureShortcut(p, keyDown(51));
    Check(![A.prefs dictionaryForKey:@"bindings"][@"note"], "clear a saved shortcut");
    [p collapse];
}
// Exercise AppKit hit testing and cursor routing without moving the user's pointer.
static BOOL NoteCursors(ANPane *p) {
    CGFloat w = NSWidth(p.container.bounds), h = NSHeight(p.container.bounds);
    NSPoint points[] = {{5, h / 2}, {w - 5, h / 2}, {w / 2, h - 5}, {16, h - 5}, {w - 16, h - 5}};
    NSCursorFrameResizePosition positions[] = {
        NSCursorFrameResizePositionLeft, NSCursorFrameResizePositionRight, NSCursorFrameResizePositionBottom,
        NSCursorFrameResizePositionBottomLeft, NSCursorFrameResizePositionBottomRight};
    BOOL ok = YES;
    NSCursor *before = NSCursor.currentCursor;
    for (NSUInteger i = 0; i < 5; i++) {
        NSPoint pt = points[i];
        NSView *edge = [p.container hitTest:[p.container convertPoint:pt toView:p.container.superview]];
        NSCursor *expected = [NSCursor frameResizeCursorFromPosition:positions[i]
                                                        inDirections:NSCursorFrameResizeDirectionsAll];
        BOOL tracks = NO;
        for (NSTrackingArea *area in edge.trackingAreas)
            tracks |= !!(area.options & NSTrackingCursorUpdate);
        [NSCursor.IBeamCursor set];
        if (tracks)
            [edge cursorUpdate:TrackingEvent(edge, NSEventTypeCursorUpdate)];
        ok &= tracks && !NSPointInRect(pt, p.noteScroll.frame) &&
              [NSCursor.currentCursor.image.TIFFRepresentation isEqual:expected.image.TIFFRepresentation];
    }
    [before set];
    NSPoint text = [p.container convertPoint:NSMakePoint(40, h - 32) toView:p.container.superview];
    return ok && [p.container hitTest:text] == NoteEditor(p);
}
static void DragFixture(ANPane *pane, NSView *control, CGFloat dx, CGFloat distance) {
    NSPoint start = [control convertPoint:NSMakePoint(NSMidX(control.bounds), NSMidY(control.bounds))
                                   toView:nil];
    NSEvent * (^drag)(NSEventType, CGFloat) = ^NSEvent *(NSEventType type, CGFloat delta) {
        return [NSEvent mouseEventWithType:type
                                  location:NSMakePoint(start.x + (delta ? dx : 0), start.y + delta)
                             modifierFlags:0
                                 timestamp:NSProcessInfo.processInfo.systemUptime
                              windowNumber:pane.window.windowNumber
                                   context:nil
                               eventNumber:0
                                clickCount:1
                                  pressure:1];
    };
    [NSApp postEvent:drag(NSEventTypeLeftMouseUp, distance) atStart:YES];
    [NSApp postEvent:drag(NSEventTypeLeftMouseDragged, distance) atStart:YES];
    [control mouseDown:drag(NSEventTypeLeftMouseDown, 0)];
}
static void VerifyNote(ANPane *p) {
    [A.prefs setBool:YES forKey:@"shortcutInPanel"];
    RunShortcut(@"note");
    [A.prefs setBool:NO forKey:@"shortcutInPanel"];
    NSTextView *editor = NoteEditor(p);
    Check(editor && p.window.firstResponder == editor, "note shortcut opens a focused editor");
    [editor insertText:@" Ready to type." replacementRange:NSMakeRange(NSNotFound, 0)];
    NSRange caret = editor.selectedRange;
    for (int step = 0; step < 2; step++) {
        if (step) {
            p = [p popout];
            editor = NoteEditor(p);
            Check(editor && p.window.firstResponder == editor, "detached note has initial focus");
            [p.window setFrameOrigin:NSMakePoint(NSMinX(p.display.visibleFrame) + 100,
                                                 NSMinY(p.display.visibleFrame) + 280)];
        }
        Check(NoteCursors(p), step ? "floating note has five resize cursors outside the editor"
                                   : "attached note has five resize cursors outside the editor");
        NSRect start = p.window.frame, larger = start;
        larger.size.width += 104;
        larger.size.height += 92;
        NSPoint corner = NSMakePoint(NSWidth(p.container.bounds) - 16, NSHeight(p.container.bounds) - 5);
        NSView *handle = [p.container hitTest:[p.container convertPoint:corner toView:p.container.superview]];
        DragFixture(p, handle, p.overlay ? 52 : 104, -92);
        Check(NSEqualSizes(larger.size, p.window.frame.size) && NSMaxY(start) == NSMaxY(p.window.frame) &&
                  NSWidth(p.noteScroll.frame) - 2 * editor.textContainerInset.width == larger.size.width - 40 &&
                  p.window.firstResponder == editor && NSEqualRanges(caret, editor.selectedRange) &&
                  [editor.string hasSuffix:@" Ready to type."],
              step ? "resize detached note without losing caret or draft"
                   : "resize panel note without losing caret or draft");
        Check(NoteCursors(p), "cursor targets follow the resized editor");
        CapturePanel(p, step ? @"notes-resized-window" : @"notes-resized-panel");
    }
    [p collapse];
}
static void VerifyClips(ANPane *p) {
    [A.prefs setBool:YES forKey:@"clipboard"];
    NSPasteboard *board = NSPasteboard.pasteboardWithUniqueName;
    for (NSString *value in
         @[ @"First note", @"Second note", @"Final note", @"https://example.org/about", @"#ed325e" ]) {
        [board clearContents];
        [board setString:value forType:NSPasteboardTypeString];
        TestClip(board);
    }
    NSData *image = [NSData dataWithContentsOfFile:@".build/evidence/shortcut-recorded.png"];
    [board clearContents];
    [board setData:image forType:NSPasteboardTypePNG];
    TestClip(board);
    NSURL *url = [NSURL fileURLWithPath:@"/tmp/Studio brief.txt"];
    [board clearContents];
    [board writeObjects:@[ url ]];
    TestClip(board);
    [p act:@"page:clips"];
    Check(A.clips.count == 7 && [p.state[@"clipPages"] integerValue] == 2 &&
              !Child(p.container, @"pasteAccess") && !Child(p.container, @"clearClips") &&
              [PanelMenu(p) indexOfItemWithRepresentedObject:@"clearClips"] >= 0,
          "clipboard filter replaces permission and clear controls, clear is in More");
    [p.scroll.documentView.subviews.firstObject
        mouseEntered:[NSEvent enterExitEventWithType:NSEventTypeMouseEntered
                                            location:NSZeroPoint
                                       modifierFlags:0
                                           timestamp:0
                                        windowNumber:p.window.windowNumber
                                             context:nil
                                         eventNumber:1
                                      trackingNumber:0
                                            userData:NULL]];
    CapturePanel(p, @"clipboard-first");
    [p act:@"clipNext"];
    Check([p.state[@"clips"] count] == 3 && Child(p.container, @"clipPrev") &&
              [p.state[@"clips"][0][@"text"] isEqual:@"Final note"],
          "next page has the remaining clipboard items");
    CapturePanel(p, @"clipboard-second");
    [p act:@"clipPrev"];
    for (NSString *kind in @[ @"Links", @"Files", @"Colors", @"Images", @"Text" ]) {
        p.state[@"clipType"] = kind;
        [p render];
        NSDictionary *item = [p.state[@"clips"] firstObject];
        BOOL ok = [item[@"kind"] isEqual:kind] && WriteClip(item, board);
        if ([kind isEqual:@"Files"])
            ok = ok && [[board readObjectsForClasses:@[ NSURL.class ] options:nil].firstObject isEqual:url];
        else if ([kind isEqual:@"Images"])
            ok = ok && [[board dataForType:NSPasteboardTypePNG] isEqual:image];
        else
            ok = ok && [[board stringForType:NSPasteboardTypeString] isEqual:item[@"text"]];
        Check(ok, Format(@"filter and pasteboard round trip for %@", kind).UTF8String);
    }
    p.state[@"query"] = @"second";
    p.fields[@"search"] = @"second";
    [p render];
    Check([p.state[@"clips"] count] == 1 && [p.state[@"clips"][0][@"text"] isEqual:@"Second note"],
          "filter combines with search");
    CapturePanel(p, @"clipboard-filter");
    NSTextField *field = Find(p, @"search", NSTextField.class);
    [p.window makeKeyWindow];
    [p.window makeFirstResponder:field];
    NSTextView *input = (NSTextView *)field.currentEditor;
    input.selectedRange = NSMakeRange(3, 0);
    [p controlTextDidBeginEditing:[NSNotification notificationWithName:NSControlTextDidBeginEditingNotification
                                                                object:field]];
    [p controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification
                                                          object:field]];
    NSTextField *filtered = Find(p, @"search", NSTextField.class);
    Check([filtered.currentEditor selectedRange].location == 3,
          "clipboard retains the caret when editing the middle of a search");
    [p.window makeFirstResponder:nil];
    [board releaseGlobally];
    [p act:@"clearClips"];
    Check(A.clips.count == 7, "cancel keeps history intact");
    A.data[@"confirmClear"] = @YES;
    [p act:@"clearClips"];
    Check(!A.clips.count && ![p.state[@"clips"] count], "confirmation clears only local history");
}
static NSDictionary *ExampleTrack(int i) {
    return @{
        @"title" : @[
            @"Overnight", @"Open Water", @"After Hours", @"Arc Light", @"Midnight Rain", @"Low Tide",
            @"Downstream"
        ][i],
        @"artist" : @"Studio session",
        @"app" : @"YouTube Music",
        @"video" : Format(@"sample%05d", i)
    };
}
static void VerifyQueue(ANPane *p) {
    NSMutableArray *q = A.data[@"upNext"];
    [p act:@"page:home"];
    Check(PlayAmong(p, ExampleTrack(0), @[ ExampleTrack(1), ExampleTrack(2) ], @"Liked Songs"),
          "begin a saved list");
    AddManual(ExampleTrack(3), NO);
    AddManual(ExampleTrack(4), YES);
    AddManual(ExampleTrack(3), NO);
    Check(q.count == 4 && [q[0][@"title"] isEqual:@"Midnight Rain"] && [q[1][@"title"] isEqual:@"Arc Light"] &&
              [q[2][@"title"] isEqual:@"Open Water"],
          "Play next, then added, then remaining source, without duplicates");
    [p act:@"library:queue"];
    NSView *row = Child(p.scroll.documentView, @"library:play:0");
    [row mouseEntered:[NSEvent enterExitEventWithType:NSEventTypeMouseEntered
                                             location:NSZeroPoint
                                        modifierFlags:0
                                            timestamp:0
                                         windowNumber:p.window.windowNumber
                                              context:nil
                                          eventNumber:1
                                       trackingNumber:0
                                             userData:NULL]];
    Check(!p.scroll.hasVerticalScroller && !p.scroll.hasHorizontalScroller &&
              NSMaxX(row.frame) == NSMaxX(Child(p.scroll.documentView, @"library:options:0").frame) &&
              [p.state[@"rows"][2][@"caption"] isEqual:@"Next from Liked Songs"],
          "queue groups show source and share one hover across every action");
    CapturePanel(p, @"queue-priority");
    [p act:@"library:play:0"];
    [p act:@"next"];
    Check([A.data[@"music"][@"video"] isEqual:ExampleTrack(3)[@"video"]] && q.count == 2,
          "manual next consumes one item");
    Check(PreviousSong(p) && [A.data[@"music"][@"video"] isEqual:ExampleTrack(4)[@"video"]] && q.count == 3,
          "previous restores the correct manual queue");
    AdvanceQueue();
    Check(q.count == 2 && [q[0][@"lane"] isEqual:@"Liked Songs"], "on completion resume the original list");
    [p act:@"next"];
    [p act:@"next"];
    NSString *old = A.data[@"mixRequest"];
    Check(old && !q.count, "Autoplay waits until the last context track");
    PlayAmong(p, ExampleTrack(5), @[], nil);
    ApplyRadio(old, @[ ExampleTrack(2) ]);
    Check(!q.count && A.data[@"mixRequest"], "ignore a late recommendation response");
    NSString *request = A.data[@"mixRequest"];
    [p act:@"next"];
    ApplyRadio(request, @[ ExampleTrack(0), ExampleTrack(5), ExampleTrack(6), ExampleTrack(6) ]);
    Check([A.data[@"queueCurrent"][@"title"] isEqual:@"Downstream"] && !q.count,
          "pending Next starts a recommendation once and skips recent tracks");
    ApplyRadio(A.data[@"mixRequest"],
               @[ @{@"title" : @"Night flight", @"video" : @"sample08281", @"app" : @"YouTube Music"} ]);
    AddManual(ExampleTrack(2), NO);
    [p act:@"library:queue"];
    Check(q.count == 2 && [q[0][@"lane"] isEqual:@"Playing Next"] && [q[1][@"lane"] isEqual:@"Autoplay"],
          "manual choices come before recommendations");
    CapturePanel(p, @"queue-autoplay");
    EndYouTube();
    [p act:@"toggle:autoplay"];
    Check(q.count == 1 && !A.data[@"mixRequest"], "turning off Autoplay preserves manual choices");
}
static void RecordingResult(ANPane *p, NSWindow *sample, NSURL *file, int retries) {
    if (retries && A.data[@"recorder"]) {
        Later(.15, ^{
            RecordingResult(p, sample, file, retries - 1);
        });
        return;
    }
    [sample close];
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:file options:nil];
    double duration = CMTimeGetSeconds(asset.duration);
    Check(isfinite(duration) && duration > .3 && [asset tracksWithMediaType:AVMediaTypeVideo].count == 1 &&
              ![asset tracksWithMediaType:AVMediaTypeAudio].count,
          "MP4 of isolated app window has a video track and no audio");
    printf("Recording %.2fs at %s\n", duration, file.path.fileSystemRepresentation);
    Finish();
}
static void BeginRecordingCheck(ANPane *p) {
    NSWindow *sample = [[NSWindow alloc] initWithContentRect:NSMakeRect(60, 120, 640, 360)
                                                   styleMask:NSWindowStyleMaskBorderless
                                                     backing:NSBackingStoreBuffered
                                                       defer:NO];
    sample.releasedWhenClosed = NO;
    sample.backgroundColor = NSColor.windowBackgroundColor;
    NSTextField *label = [NSTextField labelWithString:@"Blotch · Screen Recording"];
    label.frame = NSMakeRect(0, 158, 640, 44);
    label.alignment = NSTextAlignmentCenter;
    label.font = [NSFont systemFontOfSize:25 weight:NSFontWeightMedium];
    [sample.contentView addSubview:label];
    [sample orderFrontRegardless];
    NSURL *url = [NSURL fileURLWithPath:Format(@".build/evidence/recording-%d.mp4", getpid())];
    [A.notices removeAllObjects];
    [A advanceNotices];
    A.data[@"asks"] = @0;
    [p collapse];
    TestRecording(sample, url);
    for (int i = 1; i <= 9; i++)
        Later(i * .2, ^{
            label.stringValue = Format(@"Blotch · Screen Recording  %d", i);
        });
    Later(1.9, ^{
        Check(A.data[@"recordStart"] && [p.state[@"page"] length], "recording actually started");
        CapturePanel(p, @"recording-active");
        [p act:@"record"];
        RecordingResult(p, sample, url, 30);
    });
}
static void CheckIdleIcon(void) {
    ANPane *p = A.panes.firstObject;
    [A.prefs setBool:NO forKey:@"hover"];
    A.data[@"working"] = A.data[@"asks"] = @0;
    A.data[@"music"] = @{};
    [p collapse];
    ANPane *settings = [A make:@"settings" screen:p.display];
    [settings show];
    NSSwitch *hide = Find(settings, @"toggle:hideIdleIcon", NSSwitch.class);
    Check(hide && hide.state == NSControlStateValueOff && p.window.alphaValue == 1 && !p.idleLocal,
          "idle icon is visible by default without mouse monitors");
    [hide performClick:nil];
    Check(On(@"hideIdleIcon") && !On(@"hover") && On(@"menuBarIcon"),
          "hide idle is independent of hover and the menu bar icon");
    CapturePanel(settings, @"settings-idle");
    [settings collapse];
    NSPanel *back = PanelBackground(p);
    NSImageView *art = [[NSImageView alloc] initWithFrame:NSMakeRect(0, 0, 500, 346)];
    art.image = [[NSImage alloc] initWithContentsOfURL:[NSBundle.mainBundle URLForResource:@"Surface"
                                                                             withExtension:@"svg"]];
    art.imageScaling = NSImageScaleAxesIndependently;
    back.contentView = art;
    [back orderFrontRegardless];
    p.window.level = back.level + 1;
    [p.window orderFrontRegardless];
    for (NSString *mode in @[ @"island", @"notch" ]) {
        [p act:Format(@"choose:%@", mode)];
        [p act:[mode isEqual:@"notch"] ? @"choose:Black" : @"choose:Liquid Glass"];
        [A.prefs setBool:NO forKey:@"hover"];
        NSPoint away = NSMakePoint(NSMinX(p.display.frame) + 20, NSMidY(p.display.frame));
        NSPoint over = NSMakePoint(NSMidX(p.window.frame), NSMidY(p.window.frame));
        [p trackIdleAt:away];
        Check(p.window.isVisible && p.window.alphaValue == 0 && p.window.ignoresMouseEvents && p.idleLocal &&
                  p.idleGlobal,
              "empty panel disappears and leaves underlying clicks alone");
        // Move just the test window below the system menu bar for both shots.
        NSPoint origin = p.window.frame.origin;
        [p.window setFrameOrigin:NSMakePoint(origin.x, NSMidY(back.frame) - NSHeight(p.window.frame) / 2)];
        if (CGPreflightScreenCaptureAccess())
            GlassShot(p, back, Format(@"idle-%@-hidden", mode));
        [p trackIdleAt:over];
        [p act:@"hover"];
        Check(p.window.alphaValue == 1 && !p.window.ignoresMouseEvents && ![p.state[@"expanded"] boolValue],
              "hover reveals the icon even when automatic expansion is off");
        if (CGPreflightScreenCaptureAccess())
            GlassShot(p, back, Format(@"idle-%@-peek", mode));
        [p.window setFrameOrigin:origin];
        [p trackIdleAt:away];
        Check(p.window.alphaValue == 0, "leaving hides the idle icon again");
        [p trackIdleAt:over];
        [p act:@"open"];
        Check([p.state[@"expanded"] boolValue] && p.window.alphaValue == 1 && !p.idleLocal && !p.idleGlobal,
              "click opens a revealed idle panel and releases monitors");
        [p collapse];
        [p trackIdleAt:away];
        [A.prefs setBool:YES forKey:@"hover"];
        [p trackIdleAt:over];
        [p act:@"hover"];
        Check([p.state[@"expanded"] boolValue] && !p.idleLocal, "Open on hover expands a revealed panel");
        [p act:@"leave"];
        [p trackIdleAt:away];
        [p act:@"page:note"];
        Check(p.window.alphaValue == 1 && p.window.firstResponder == NoteEditor(p),
              "shortcut can open a hidden panel");
        [p collapse];
        [p trackIdleAt:away];
        [A notice:3 head:@"Caps Lock" body:@"Caps Lock on" symbol:@"capslock.fill" page:@"stats" agent:@""];
        Check(p.window.alphaValue == 1 && !p.idleLocal, "a notification reveals a hidden panel");
        CapturePanel(p, Format(@"idle-%@-notice", mode));
        [A.notices removeAllObjects];
        [A advanceNotices];
        [p trackIdleAt:away];
        Check(p.window.alphaValue == 0, "panel hides after the notice expires");
        for (NSString *key in @[ @"working", @"asks", @"remaining", @"audioRunning" ]) {
            A.data[key] = @1;
            [A refresh];
            Check(p.window.alphaValue == 1 && !p.idleLocal,
                  Format(@"%@ remains visible in %@", key, mode).UTF8String);
            A.data[key] = @0;
            [A refresh];
            [p trackIdleAt:away];
        }
        A.data[@"music"] = @{@"title" : @"Studio session", @"playing" : @YES};
        [A refresh];
        Check(p.window.alphaValue == 1 && !p.idleLocal && p.waveView,
              "playback automatically reveals the meter");
        A.data[@"music"] = @{@"title" : @"Studio session", @"playing" : @NO};
        [A refresh];
        Check(p.window.alphaValue == 1 && !p.idleLocal, "paused media still shows information");
        A.data[@"music"] = @{};
        [A refresh];
        [p trackIdleAt:away];
        Check(p.window.alphaValue == 0 && p.idleLocal, "stopping returns to hidden idle");
    }
    [p act:@"toggle:hideIdleIcon"];
    Check(!On(@"hideIdleIcon") && !p.idleLocal && !p.idleGlobal && p.window.alphaValue == 1 &&
              !p.window.ignoresMouseEvents,
          "turning the option off restores the icon and removes monitors");
    [back close];
    Finish();
}
static void FeatureProbe(void) {
    ANPane *p = nil;
    for (ANPane *v in A.panes)
        if (v.overlay && v.display == NSScreen.mainScreen)
            p = v;
    VerifyPreferences(p);
    VerifyNote(p);
    VerifyClips(p);
    VerifyQueue(p);
    [p collapse];
    [A.notices removeAllObjects];
    [A advanceNotices];
    [A notice:3 head:@"Caps Lock" body:@"Caps Lock off" symbol:@"capslock" page:@"stats" agent:@""];
    CapturePanel(p, @"caps-off");
    [A.prefs setBool:YES forKey:@"motion"];
    [A notice:3 head:@"Caps Lock" body:@"Caps Lock on" symbol:@"capslock.fill" page:@"stats" agent:@""];
    BOOL movement = NO;
    for (NSView *v in p.container.subviews)
        if ([v.layer animationForKey:@"noticeMotion"])
            movement = YES;
    Check(movement != NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion,
          "notice motion honors Reduce Motion");
    [p render];
    movement = NO;
    for (NSView *v in p.container.subviews)
        if ([v.layer animationForKey:@"noticeMotion"])
            movement = YES;
    Check(!movement, "same notice does not pulse again on a refresh");
    [A.prefs setBool:NO forKey:@"motion"];
    CapturePanel(p, @"caps-on");
    BeginRecordingCheck(p);
}
// Exercise the same controls and display link as a real detached song. Only
// cache the test player's own native views, never its screen or another window.
static void SongProbe(void) {
    BOOL full = ![NSProcessInfo.processInfo.arguments containsObject:@"--inset"];
    [A.prefs setBool:full forKey:@"fullArtwork"];
    ANPane *p = [A make:@"detail" screen:NSScreen.mainScreen];
    [A.prefs setObject:@"Black" forKey:[p displayKey:@"style"]];
    p.state[@"expanded"] = @YES;
    // Use raster data like the image returned by native and browser media sources.
    A.art = [[NSImage alloc] initWithSize:NSMakeSize(512, 512)];
    [A.art lockFocus];
    [[NSImage imageNamed:@"Surface"] drawInRect:NSMakeRect(0, 0, 512, 512)];
    [A.art unlockFocus];
    [p show];
    double anchor = NSMinY(p.window.frame);
    [A.prefs setBool:NO forKey:@"motion"];
    [p act:@"cover"];
    Check(!p.songMotion && NSWidth([Find(p, @"cover", NSButton.class) frame]) > 250,
          "motion off opens artwork immediately");
    [p act:@"pullSong"];
    [A.prefs setBool:YES forKey:@"motion"];
    BOOL reduced = NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
    CGFloat expandedHeight = [[p value:@"songHeight"] doubleValue];
    __block int frame = 0, partial = 0, fading = 0;
    __block BOOL aligned = YES;
    __block CGFloat initialLine = 0;
    [NSTimer
        scheduledTimerWithTimeInterval:1. / 30
                               repeats:YES
                                 block:^(NSTimer *timer) {
                                     @autoreleasepool {
                                         switch (frame) {
                                         case 0:
                                             CapturePanel(p, @"song-mini");
                                             if (!reduced)
                                                 DragFixture(p, Find(p, @"cover", NSButton.class), 0, 12);
                                             break;
                                         case 12:
                                             Check(!p.songMotion && NSHeight(p.window.frame) == 190,
                                                   "short pull cancels without changing mode");
                                             DragFixture(p, Find(p, @"cover", NSButton.class), 0, 66);
                                             Check(reduced || (NSHeight(p.window.frame) > 190 &&
                                                               NSHeight(p.window.frame) < expandedHeight),
                                                   "window size follows an AppKit drag before release settles");
                                             break;
                                         case 34:
                                             Check(!p.songMotion &&
                                                       NSWidth([Find(p, @"cover", NSButton.class) frame]) > 250,
                                                   "cover opens from the same square thumbnail");
                                             NSRect box = [Find(p, @"cover", NSButton.class) frame];
                                             Check(full ? NSMinX(box) == 0 && NSMinY(box) == 0
                                                        : NSMinX(box) >= 20 && NSMinY(box) == 20,
                                                   "settled cover uses the saved artwork style");
                                             CapturePanel(p, full ? @"song-cover-full" : @"song-cover");
                                             break;
                                         case 42:
                                             [p act:@"lyrics"];
                                             break;
                                         case 64:
                                             Check(!p.songMotion && [p.lyricView.identifier isEqual:@"2"] &&
                                                       NSWidth([Find(p, @"cover", NSButton.class) frame]) == 56,
                                                   "lyrics put artwork in the top left");
                                             initialLine = p.lyricView.contentView.bounds.origin.y;
                                             CapturePanel(p, @"song-lyrics");
                                             break;
                                         case 73:
                                             A.data[@"music"][@"elapsed"] = @99;
                                             UpdateLyrics();
                                             break;
                                         case 93:
                                             Check([p.lyricView.identifier isEqual:@"3"] &&
                                                       p.lyricView.contentView.bounds.origin.y > initialLine,
                                                   "next timestamp follows the active line");
                                             break;
                                         case 100:
                                             [p act:@"lyrics"];
                                             break;
                                         case 121:
                                             DragFixture(p, Find(p, @"pullSong", NSButton.class), 0, -72);
                                             break;
                                         case 145:
                                             [timer invalidate];
                                             Check(!p.songMotion && NSHeight(p.window.frame) == 190 &&
                                                       !p.lyricView,
                                                   "collapse restores the compact player");
                                             Check(aligned, "controls stay inside the player without moving "
                                                            "its bottom edge");
                                             Check(reduced || (partial > 8 && fading > 3),
                                                   "live motion crosses intermediate cover and window sizes");
                                             printf("Song frames %d, intermediate windows %d, header "
                                                    "transitions %d\n",
                                                    frame, partial, fading);
                                             [A.prefs setBool:NO forKey:@"motion"];
                                             [p act:@"pullSong"];
                                             Check(p.lyricView && !p.songMotion,
                                                   "grip opens matched lyrics directly with motion disabled");
                                             [p act:@"pullSong"];
                                             [p act:@"choose:Liquid Glass"];
                                             [p act:@"cover"];
                                             CapturePanel(p, full ? @"song-glass-full" : @"song-glass");
                                             [p collapse];
                                             Finish();
                                             return;
                                         }
                                         NSView *v = p.canvas;
                                         CGFloat h = NSHeight(v.frame);
                                         NSRect art = [Find(p, @"cover", NSButton.class) frame];
                                         if (h > 190 && h < expandedHeight)
                                             partial++;
                                         if (h > 500 && NSWidth(art) > 75 && NSWidth(art) < 350)
                                             fading++;
                                         NSView *title = Find(p, @"title", NSTextField.class);
                                         NSView *slider = Find(p, @"progress", NSSlider.class);
                                         BOOL wasAligned = aligned;
                                         if (title.alphaValue > .05)
                                             aligned &= (!NSIntersectsRect(art, title.frame) ||
                                                         (full && NSMinY(title.frame) >= NSMaxY(art) - 44)) &&
                                                        NSMaxY(title.frame) < NSMinY(slider.frame);
                                         for (NSView *part in p.container.subviews)
                                             if ([part isKindOfClass:NSScrollView.class] &&
                                                 part.alphaValue > .05)
                                                 aligned &= NSMaxY(part.frame) <= NSMinY(slider.frame) - 50;
                                         NSView *play = Find(p, @"play", NSButton.class);
                                         aligned &= fabs(NSMinY(p.window.frame) - anchor) < 1 &&
                                                    (NSWidth(art) == NSHeight(art) || (full && expandedHeight < 616 && NSWidth(art) >= NSHeight(art))) && play &&
                                                    NSMaxY(play.frame) <= h && NSMinY(play.frame) >= 0;
                                         if (!aligned && wasAligned)
                                             printf("First overlap at frame %d, cover %s, title %s, slider %s\n",
                                                    frame, NSStringFromRect(art).UTF8String,
                                                    NSStringFromRect(title.frame).UTF8String,
                                                    NSStringFromRect(slider.frame).UTF8String);
                                         [p.window displayIfNeeded];
                                         NSBitmapImageRep *buffer = [[NSBitmapImageRep alloc]
                                             initWithBitmapDataPlanes:NULL
                                                           pixelsWide:432
                                                           pixelsHigh:616
                                                        bitsPerSample:8
                                                      samplesPerPixel:4
                                                             hasAlpha:YES
                                                             isPlanar:NO
                                                       colorSpaceName:NSDeviceRGBColorSpace
                                                          bytesPerRow:0
                                                         bitsPerPixel:0];
                                         [NSGraphicsContext saveGraphicsState];
                                         NSGraphicsContext.currentContext =
                                             [NSGraphicsContext graphicsContextWithBitmapImageRep:buffer];
                                         [[NSColor colorWithWhite:.16 alpha:1] setFill];
                                         NSRectFill(NSMakeRect(0, 0, 432, 616));
                                         NSBitmapImageRep *panel =
                                             [v bitmapImageRepForCachingDisplayInRect:v.bounds];
                                         [v cacheDisplayInRect:v.bounds toBitmapImageRep:panel];
                                         [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(0, 0, 432, h)
                                                                          xRadius:24
                                                                          yRadius:24] addClip];
                                         [NSColor.blackColor setFill];
                                         NSRectFill(NSMakeRect(0, 0, 432, h));
                                         [panel drawInRect:NSMakeRect(0, 0, 432, h)];
                                         [NSGraphicsContext restoreGraphicsState];
                                         NSData *data =
                                             [buffer representationUsingType:NSBitmapImageFileTypeJPEG
                                                                  properties:@{
                                                                      NSImageCompressionFactor : @.94
                                                                  }];
                                         [data writeToFile:Format(@".build/evidence/song-motion/%03d.jpg",
                                                                  frame++)
                                                atomically:NO];
                                     }
                                 }];
}
static NSEvent *ClickOn(NSView *view, NSEventType type) {
    NSPoint point = [view convertPoint:NSMakePoint(32, NSMidY(view.bounds)) toView:nil];
    return [NSEvent mouseEventWithType:type location:point modifierFlags:0
                             timestamp:NSProcessInfo.processInfo.systemUptime
                          windowNumber:view.window.windowNumber context:nil eventNumber:1 clickCount:1 pressure:1];
}
static void ChooseTiming(NSMenu *menu, NSString *title) {
    NSInteger index = [menu indexOfItemWithTitle:title];
    if (index < 0 || ![menu itemAtIndex:index].enabled)
        Check(NO, "timing action is available");
    else
        [menu performActionForItemAtIndex:index];
}
static void CaptureTimingMenu(NSMenu *menu, NSView *line) {
    // Only capture this process's menu. Never read the underlying desktop.
    if (!CGPreflightScreenCaptureAccess() || !menu)
        return;
    NSTimer *timer = [NSTimer timerWithTimeInterval:.35 repeats:NO block:^(NSTimer *t) {
        NSWindow *popup = nil, *glass = nil;
        for (NSWindow *window in NSApp.windows) {
            if (!window.isVisible || !NSIntersectsRect(line.window.frame, window.frame))
                continue;
            NSString *type = NSStringFromClass(window.class);
            if ([type containsString:@"PopupMenu"])
                popup = window;
            else if ([type containsString:@"GlassEffectWindow"])
                glass = window;
        }
        if (popup)
            SnapshotWindow(glass && NSContainsRect(glass.frame, popup.frame) ? glass : popup,
                           @".build/evidence/v50-timing-menu.png");
        [menu cancelTracking];
    }];
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(224, 12) inView:line];
    [timer invalidate];
}
static void TimingProbe(void) {
    ANPane *p = A.panes.firstObject;
    [A.prefs setBool:NO forKey:@"tracks"];
    [A.prefs setBool:YES forKey:@"lyricStrip"];
    A.data[@"asks"] = A.data[@"working"] = @0;
    [p act:@"page:home"];
    [p show];
    NSMutableDictionary *web = [@{@"title":@"Late Night Transit", @"artist":@"Studio session",
          @"app":@"music.youtube.com", @"site":@"music.youtube.com", @"mediaID":@"one",
          @"playing":@YES, @"duration":@276, @"elapsed":@96} mutableCopy];
    WebMedia(web);
    A.art = [NSImage imageNamed:@"Surface"];
    [p act:@"karaoke"];
    [p.window display];
    NSView *line = At([p.lyricView.documentView subviews], 3);
    NSEvent *event = ClickOn(line, NSEventTypeRightMouseDown);
    NSView *hit = [p.canvas hitTest:[p.canvas.superview convertPoint:event.locationInWindow fromView:nil]];
    Check(line && hit == line, "right click reaches a timed lyric inside the scroll view");
    NSMenu *menu = [line menuForEvent:event];
    Check([p.lyricView.identifier isEqual:@"2"] && menu && ![menu itemWithTitle:@"Reset timing"].enabled,
          "uncorrected times start with Reset disabled");
    ChooseTiming(menu, @"Show 0.5 s earlier");
    Check([p.lyricView.identifier isEqual:@"3"] && [A.data[@"lyricStrip"] isEqual:@"A new section begins"],
          "earlier updates the sheet and the live lyric at once");
    CaptureTimingMenu([line menuForEvent:event], line);
    ChooseTiming([line menuForEvent:event], @"Show 0.5 s later");
    Check([p.lyricView.identifier isEqual:@"2"] && [A.data[@"lyricLead"] doubleValue] == 0,
          "later returns to the previous line without moving playback");
    A.data[@"music"][@"elapsed"] = @96.7;
    ChooseTiming([line menuForEvent:event], @"Show 0.5 s later");
    Check([p.lyricView.identifier isEqual:@"2"] && [A.data[@"lyricLead"] doubleValue] == -.5,
          "delayed words work with a negative adjustment");
    A.data[@"music"][@"elapsed"] = @93.25;
    menu = [line menuForEvent:event];
    A.data[@"music"][@"elapsed"] = @94.90;
    ChooseTiming(menu, @"Sync this line to now");
    Check(fabs([A.data[@"lyricLead"] doubleValue] - 3.15) < .001 &&
          [A.data[@"music"][@"elapsed"] doubleValue] == 94.90 && [p.lyricView.identifier isEqual:@"3"],
          "sync takes the click time, independent of menu delay and audio position");
    [line mouseDown:ClickOn(line, NSEventTypeLeftMouseDown)];
    Check(fabs([A.data[@"music"][@"elapsed"] doubleValue] - 93.25) < .001,
          "click to seek accounts for the saved correction");
    [p collapse];
    Check([p.lyricView.identifier isEqual:@"3"], "collapsed lyrics honor the adjustment");
    web[@"title"] = @"Waterline";
    web[@"mediaID"] = @"two";
    WebMedia(web);
    UpdateLyrics();
    Check([A.data[@"lyricLead"] doubleValue] == 0, "a different song keeps its own original timing");
    web[@"title"] = @"Late Night Transit";
    web[@"mediaID"] = @"reconnected";
    WebMedia(web);
    UpdateLyrics();
    Check(fabs([A.data[@"lyricLead"] doubleValue] - 3.15) < .001, "timing survives a new tab identifier");
    [p act:@"page:home"];
    ANPane *detail = [p popout];
    NSView *word = At([detail.lyricView.documentView subviews], 3);
    ChooseTiming([word menuForEvent:ClickOn(word, NSEventTypeRightMouseDown)], @"Reset timing");
    Check([detail.lyricView.identifier isEqual:@"2"] && ![A.prefs dictionaryForKey:@"lyricTiming"].count,
          "reset in the detached player clears the saved adjustment");
    ApplyLyrics(PlaybackKey(), @"A plain text note", @"");
    NSView *plain = At([detail.lyricView.documentView subviews], 0);
    Check(plain && ![plain menuForEvent:ClickOn(plain, NSEventTypeRightMouseDown)],
          "plain text without timestamps has no timing menu");
    Finish();
}
// Send events directly to the fixture window, including the tail of one physical gesture.
static void Flick(ANPane *p, int dx) {
    for (NSUInteger phase = NSEventPhaseBegan; phase <= NSEventPhaseEnded; phase *= 2) {
        if (phase == NSEventPhaseStationary)
            continue;
        CGEventRef scroll = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 2, 0, dx);
        CGEventSetIntegerValueField(scroll, kCGScrollWheelEventIsContinuous, 1);
        CGEventSetIntegerValueField(scroll, kCGScrollWheelEventScrollPhase, phase);
        NSEvent *wheel = [NSEvent eventWithCGEvent:scroll];
        CFRelease(scroll);
        [p.window sendEvent:wheel];
    }
}
// Keep the simulated pointer and the AppKit events driving it together.
// A real click in another app must not stand in for a click by this pointer.
@interface ANPane (WidgetProbe)
- (void)transitionEvent:(NSEvent *)event;
@end
@interface ANWidgetPanel : ANPane
@property NSPoint pointerLocation;
@property NSEvent *pointerEvent;
- (void)sendPointerEvent:(NSEventType)type;
@end
@implementation ANWidgetPanel
- (void)transitionEvent:(NSEvent *)event {
    if (event == self.pointerEvent)
        [super transitionEvent:event];
}
- (void)sendPointerEvent:(NSEventType)type {
    self.pointerEvent = ClickOn(self.canvas, type);
    [NSApp sendEvent:self.pointerEvent];
    self.pointerEvent = nil;
}
@end

static NSEvent *WidgetHover(NSView *tile, NSEventType type) {
    NSPoint point = [tile convertPoint:NSMakePoint(NSMidX(tile.bounds), NSMidY(tile.bounds)) toView:nil];
    return [NSEvent enterExitEventWithType:type
                                  location:point
                             modifierFlags:0
                                 timestamp:NSProcessInfo.processInfo.systemUptime
                              windowNumber:tile.window.windowNumber
                                   context:nil
                               eventNumber:1
                            trackingNumber:1
                                  userData:NULL];
}

static void CheckWidgetPadding(NSView *tile) {
    NSBitmapImageRep *image = [tile bitmapImageRepForCachingDisplayInRect:tile.bounds];
    [tile cacheDisplayInRect:tile.bounds toBitmapImageRep:image];
    CGFloat scale = image.pixelsHigh / NSHeight(tile.bounds);
    NSInteger x = image.pixelsWide / 2, top = 0, bottom = 0;
    for (; top < image.pixelsHigh; top++) {
        NSColor *c = [[image colorAtX:x y:top] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
        if (c.redComponent > .16 && c.redComponent - c.greenComponent > .015)
            break;
    }
    for (; bottom < image.pixelsHigh / 2; bottom++) {
        for (NSInteger col = 0; col < image.pixelsWide; col++) {
            NSColor *c = [[image colorAtX:col y:image.pixelsHigh - 1 - bottom]
                colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
            if (c.alphaComponent * c.greenComponent > .6) {
                Check(top >= 7 * scale && bottom >= 7 * scale && labs(top - bottom) <= 2 * scale,
                      Format(@"%@ hover, icon top %.1f pt and label bottom %.1f pt", tile.identifier,
                             top / scale, bottom / scale)
                          .UTF8String);
                return;
            }
        }
    }
    Check(NO, "widget label is visible");
}

// A busy display can present the last animation frame after the timer fires.
// Wait for the actual completion signal, with a bound for a stalled display link.
static void AfterWidgetMotion(ANWidgetPanel *p, double delay, int attempts, void (^check)(void)) {
    Later(delay, ^{
        if (p.link && attempts > 0)
            AfterWidgetMotion(p, .05, attempts - 1, check);
        else
            check();
    });
}

// Test each exit independently. The real AppKit monitor receives synthetic
// motion, while the test panel supplies the matching screen position.
static void WidgetExit(ANWidgetPanel *p, int step) {
    if (step == 4) {
        Finish();
        return;
    }
    BOOL motion = step & 1;
    NSString *mode = motion ? @"notch" : @"island";
    [A.prefs setBool:NO forKey:@"motion"];
    [A.prefs setObject:mode forKey:[p displayKey:@"mode"]];
    [p act:@"page:widgets"];
    NSRect grid = p.window.frame;
    NSString *destination = step == 1 ? @"stats" : @"downloads";
    NSButton *button = Find(p, Format(@"page:%@", destination), NSButton.class);
    NSPoint insideTile = NSMakePoint(NSMidX(button.bounds), NSMaxY(button.bounds) - 12);
    NSPoint start = [p.window convertPointToScreen:[button convertPoint:insideTile toView:nil]];
    p.pointerLocation = start;
    [A.prefs setBool:motion forKey:@"motion"];
    [button performClick:nil];
    [p hover:NO];
    // Reproduce an unrelated click arriving during the stationary-pointer
    // check without moving the pointer or posting a system-wide event.
    if (step == 3)
        [NSApp sendEvent:ClickOn(p.canvas, NSEventTypeOtherMouseDown)];
    AfterWidgetMotion(p, .6, 20, ^{
        NSRect panel = p.window.frame;
        Check(NSPointInRect(start, grid) && !NSPointInRect(start, panel) && [p.state[@"expanded"] boolValue] &&
                  [p.state[@"page"] isEqual:destination] && ![p.state[@"pinned"] boolValue],
              Format(@"%@ keeps %@ open after shrinking under the pointer", mode, destination).UTF8String);
        if (motion)
            CapturePanelImage(p, Format(@"v51-notch-%@", destination), NO);
        if (step == 0) {
            p.pointerLocation = NSMakePoint(NSMidX(panel), NSMidY(panel));
            [p sendPointerEvent:NSEventTypeMouseMoved];
            p.pointerLocation = start;
            [p hover:NO];
        } else if (step == 1) {
            p.pointerLocation = NSMakePoint(start.x, NSMinY(grid) - 20);
            [p sendPointerEvent:NSEventTypeMouseMoved];
        } else if (step == 2) {
            [p sendPointerEvent:NSEventTypeOtherMouseDown];
        } else {
            [p act:@"close"];
        }
        AfterWidgetMotion(p, .75, 20, ^{
            NSArray *reasons = @[
                @"entering then leaving the new panel", @"moving beyond the previous panel",
                @"clicking outside the new panel", @"using Close during the transition"
            ];
            Check(![p.state[@"expanded"] boolValue] && !p.link,
                  Format(@"%@ closes after %@", mode, reasons[step]).UTF8String);
            WidgetExit(p, step + 1);
        });
    });
}

static void WidgetProbe(void) {
    ANPane *original = A.panes.firstObject;
    ANWidgetPanel *p = [[ANWidgetPanel alloc] initWithKind:@"panel" screen:original.display];
    [original.window close];
    [A.panes addObject:p];
    [A.prefs setBool:YES forKey:@"downloads"];
    A.data[@"working"] = A.data[@"asks"] = @0;
    [A.prefs setObject:@"island" forKey:[p displayKey:@"mode"]];
    [A.prefs setObject:@"Black" forKey:[p displayKey:@"style"]];
    [p show];
    [p act:@"page:widgets"];
    NSButton *download = Find(p, @"page:downloads", NSButton.class);
    NSInteger tiles = 0;
    for (NSView *v in p.container.subviews) {
        if (![v isKindOfClass:NSButton.class] || NSHeight(v.frame) != 88)
            continue;
        [v mouseEntered:WidgetHover(v, NSEventTypeMouseEntered)];
        CheckWidgetPadding(v);
        if (v != download)
            [v mouseExited:WidgetHover(v, NSEventTypeMouseExited)];
        tiles++;
    }
    Check(tiles == 6 && download, "both rows include all six widgets");
    CapturePanelImage(p, @"v51-hover", NO);
    NSRect grid = p.window.frame;
    NSPoint center = NSMakePoint(NSMidX(download.bounds), NSMidY(download.bounds));
    p.pointerLocation = [p.window convertPointToScreen:[download convertPoint:center toView:nil]];
    [download performClick:nil];
    Check(NSPointInRect(p.pointerLocation, grid) && !NSPointInRect(p.pointerLocation, p.window.frame),
          "Downloads shrinks away from the pointer at its tile center");
    [p hover:NO];
    Later(.25, ^{
        [p render];
    });
    Later(.9, ^{
        Check([p.state[@"expanded"] boolValue] && [p.state[@"page"] isEqual:@"downloads"] &&
                  ![p.state[@"pinned"] boolValue],
              "a stationary pointer in the previous frame keeps Downloads open without pinning");
        CapturePanelImage(p, @"v51-downloads", NO);
        [p act:@"close"];
        WidgetExit(p, 0);
    });
}

static void NavigationProbe(void) {
    ANPane *p = A.panes.firstObject;
    A.data[@"working"] = A.data[@"asks"] = @0;
    [A.prefs setObject:@"island" forKey:[p displayKey:@"mode"]];
    [A.prefs setObject:@"Black" forKey:[p displayKey:@"style"]];
    [A.prefs setBool:NO forKey:@"tracks"];
    [A.prefs setBool:YES forKey:@"catalog"];
    [p show];
    [p act:@"page:stats"];
    CapturePanel(p, @"v51-system");
    Flick(p, 56);
    Check([p.state[@"page"] isEqual:@"widgets"], "right swipe from System returns to Widgets exactly once");
    CapturePanel(p, @"v51-back");
    for (NSString *name in @[ @"downloads", @"clips", @"note", @"focus", @"conversation", @"find" ]) {
        [p act:Format(@"page:%@", name)];
        if ([name isEqual:@"note"])
            [NoteEditor(p) insertText:@"Saved before going back." replacementRange:NSMakeRange(0, 0)];
        NSString *expected = [name isEqual:@"find"]           ? @"home"
                             : [name isEqual:@"conversation"] ? @"work"
                                                              : @"widgets";
        BOOL button = Find(p, @"back", NSButton.class) != nil;
        Flick(p, -60);
        BOOL stays = [p.state[@"page"] isEqual:name];
        Flick(p, 60);
        Check(button && stays && [p.state[@"page"] isEqual:expected],
              Format(@"%@ uses its visible Back destination with one right swipe", name).UTF8String);
    }
    Check([[A.prefs stringForKey:@"note"] hasPrefix:@"Saved before going back."],
          "Back keeps the text entered in Quick Notes");
    [p act:@"page:downloads"];
    ANPane *detail = [p popout];
    Flick(detail, 60);
    Check([detail.state[@"page"] isEqual:@"widgets"], "detached detail uses the same Back gesture");
    [detail.window close];
    ANPane *settings = [A make:@"settings" screen:p.display];
    [settings show];
    [settings act:@"section:Connections"];
    Flick(settings, 60);
    Check([settings.state[@"section"] isEqual:@"Appearance"], "right swipe in Settings follows its history");
    [settings.window close];

    [p act:@"find:youtube"];
    NSTextField *field = Find(p, @"musicSearch", NSTextField.class);
    [(NSTextView *)field.currentEditor insertText:@"studio" replacementRange:NSMakeRange(0, 0)];
    [field sendAction:field.action to:field.target];
    NSArray *results = p.state[@"rows"];
    Check(results.count == 3, "fixture returns three catalog results");
    if (!results.count) {
        Finish();
        return;
    }
    NSDictionary *different = @{@"title" : @"From the sea", @"artist" : @"Harbour", @"video" : @"absent00001"};
    A.data[@"liked"] = @[ different, results[0] ];
    [A.prefs setObject:@[ @"Harbour", @"Studio session" ] forKey:@"Artists"];
    [A.prefs setObject:@[ @"Ocean", @"Studio recordings" ] forKey:@"Albums"];
    A.data[@"upNext"] = [@[ different, results[0] ] mutableCopy];
    for (NSString *tab in @[ @"Liked", @"Artists", @"Albums", @"Queue" ]) {
        [p act:Format(@"shelf:%@", tab)];
        field = Find(p, @"musicSearch", NSTextField.class);
        Check([field.stringValue isEqual:@"studio"] && [p.state[@"rows"] count] == 1 &&
                  [p.state[@"shelf"] isEqual:tab],
              Format(@"%@ keeps the search and filters only its own items", tab).UTF8String);
        CapturePanel(p, Format(@"v51-%@", tab.lowercaseString));
    }
    Check([A.data[@"upNext"] count] == 2 && [p.state[@"rows"][0][@"index"] intValue] == 1,
          "queue filtering retains the real row index");
    [p act:@"library:remove:0"];
    Check([A.data[@"upNext"] count] == 1 && [A.data[@"upNext"][0][@"video"] isEqual:different[@"video"]],
          "removing a search match leaves hidden queued songs intact");
    [p act:@"shelf:Songs"];
    field = Find(p, @"musicSearch", NSTextField.class);
    Check([field.stringValue isEqual:@"studio"] && [p.state[@"rows"] count] == 3,
          "Songs restores the original search results");
    [p.window makeKeyWindow];
    [p.window makeFirstResponder:field];
    [(NSTextView *)field.currentEditor insertText:@"harbour"
                                 replacementRange:NSMakeRange(0, field.stringValue.length)];
    [p act:@"shelf:Artists"];
    field = Find(p, @"musicSearch", NSTextField.class);
    Check([field.stringValue isEqual:@"harbour"] && [p.state[@"rows"] count] == 1 &&
              [p.state[@"rows"][0][@"title"] isEqual:@"Harbour"],
          "unsubmitted edit carries into the selected collection");
    [p.window makeFirstResponder:field];
    [(NSTextView *)field.currentEditor insertText:@""
                                 replacementRange:NSMakeRange(0, field.stringValue.length)];
    field = Find(p, @"musicSearch", NSTextField.class);
    Check([p.state[@"rows"] count] == 2 && field.currentEditor,
          "clearing the search updates the open collection without losing focus");
    [(NSTextView *)field.currentEditor insertText:@"uDi" replacementRange:NSMakeRange(0, 0)];
    field = Find(p, @"musicSearch", NSTextField.class);
    Check([p.state[@"rows"] count] == 1 && [p.state[@"rows"][0][@"title"] isEqual:@"Studio session"] &&
              field.currentEditor.selectedRange.location == 3 && !p.state[@"catalogTicket"],
          "collection edits filter locally, preserving the caret");
    [(NSTextView *)field.currentEditor insertText:@""
                                 replacementRange:NSMakeRange(0, field.stringValue.length)];
    [p act:@"shelf:Liked"];
    Check([p.state[@"rows"] count] == 2, "a cleared query restores unfiltered collections");
    [p act:@"shelf:Songs"];
    Check(!p.state[@"catalogQuery"] && !p.state[@"results"],
          "clearing the search also drops stale catalog results");
    [p act:@"musicSearch" input:@"studio"];
    [p act:@"shelf:Queue"];
    Check(![p.state[@"rows"] count] && [p.state[@"resultNote"] isEqual:@"No matches in this collection."],
          "a filtered queue distinguishes no matches from an empty queue");
    CapturePanel(p, @"v51-empty");
    Finish();
}

static NSDictionary *WebKitReport(double seconds) {
    return @{
        @"bundleIdentifier" : @"com.apple.WebKit.GPU",
        @"playing" : @YES,
        @"durationMicros" : @(seconds * 1000000),
        @"elapsedTimeMicros" : @0,
        @"contentItemIdentifier" : @"anonymous-session"
    };
}
static void EchoProbe(void) {
    ANPane *p = A.panes.firstObject;
    [A.prefs setBool:NO forKey:@"tracks"];
    [p act:@"page:home"];
    [p show];
    NSMutableDictionary *song = [ExampleTrack(0) mutableCopy];
    [song addEntriesFromDictionary:@{
        @"playing" : @YES,
        @"embedded" : @YES,
        @"mediaID" : song[@"video"],
        @"elapsed" : @0,
        @"duration" : @238
    }];
    NSMutableDictionary *loading = [song mutableCopy];
    loading[@"playing"] = @NO;
    loading[@"duration"] = @0;
    EmbeddedMedia(loading);
    SystemMediaEvent(WebKitReport(238), NO);
    Check([A.data[@"music"][@"embedded"] boolValue], "the first titleless report cannot interrupt loading");
    SystemMediaEvent(nil, NO);
    EmbeddedMedia(song);
    SystemMediaEvent(WebKitReport(238), NO);
    Check([A.data[@"music"][@"title"] isEqual:song[@"title"]] && ![A.data[@"canSwitch"] boolValue],
          "a titleless WebKit report does not replace the selected song or add a source");
    if (![A.data[@"music"][@"embedded"] boolValue])
        printf("Unexpected selection: %s / %s\n", [String(A.data[@"music"][@"title"]) UTF8String],
               [String(A.data[@"music"][@"app"]) UTF8String]);
    SystemMediaEvent(@{@"playing" : @NO}, YES);
    Check([A.data[@"music"][@"embedded"] boolValue],
          "paused system echo never takes over the original transport");
    SystemMediaEvent(@{@"playing" : @YES, @"parentApplicationBundleIdentifier" : @"org.example.Browser"}, YES);
    Check([A.data[@"music"][@"bundle"] isEqual:@"org.example.Browser"] && [A.data[@"canSwitch"] boolValue],
          "a later parent identifies an independent WebKit session");
    SystemMediaEvent(nil, NO);
    SystemMediaEvent(WebKitReport(315), NO);
    Check([A.data[@"music"][@"app"] isEqual:@"WebKit"],
          "a different duration keeps anonymous browser playback distinct");
    SystemMediaEvent(nil, NO);
    SystemMediaEvent(WebKitReport(238), NO);
    SystemMediaEvent(@{@"title" : @"Different video"}, YES);
    Check([A.data[@"music"][@"title"] isEqual:@"Different video"],
          "a different browser title still wins at the same duration");
    SystemMediaEvent(nil, NO);
    EmbeddedMedia(nil);
    SystemMediaEvent(WebKitReport(238), NO);
    Check([A.data[@"music"][@"app"] isEqual:@"WebKit"],
          "unidentified browser audio remains available without an embed");
    Finish();
}
static void ExperienceProbe(void) {
    ANPane *p = A.panes.firstObject;
    [A.prefs setObject:@"island" forKey:[p displayKey:@"mode"]];
    [A.prefs setObject:@"Black" forKey:[p displayKey:@"style"]];
    [A.prefs setBool:NO forKey:@"tracks"];
    [A.prefs setBool:NO forKey:@"lyricsOnline"];
    A.data[@"asks"] = A.data[@"working"] = @0;
    [p act:@"page:home"];
    [p show];
    // Send the event directly to our panel, never to the system event queue.
    CGEventRef scroll = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 2, 0, -58);
    CGEventSetIntegerValueField(scroll, kCGScrollWheelEventIsContinuous, 1);
    CGEventSetIntegerValueField(scroll, kCGScrollWheelEventScrollPhase, NSEventPhaseBegan);
    NSEvent *wheel = [NSEvent eventWithCGEvent:scroll];
    CFRelease(scroll);
    [p.window sendEvent:wheel];
    Check([p.state[@"page"] isEqual:@"tray"], "a precise AppKit scroll reaches the page handler");
    CapturePanel(p, @"v50-swipe-tray");
    [p act:@"page:home"];
    double now = 1;
    BOOL steps = YES;
    for (NSString *expected in @[ @"tray", @"widgets", @"work", @"home", @"work", @"widgets", @"tray", @"home" ]) {
        double dx = now > 4 ? 1 : -1;
        [p pageDelta:NSMakePoint(dx * 18, 1) phase:NSEventPhaseBegan momentum:0 time:now];
        steps &= [p pageDelta:NSMakePoint(dx * 20, 1) phase:NSEventPhaseChanged momentum:0 time:now+.02];
        [p pageDelta:NSMakePoint(dx * 72, 0) phase:NSEventPhaseEnded momentum:0 time:now+.04];
        [p pageDelta:NSMakePoint(dx * 72, 0) phase:0 momentum:NSEventPhaseChanged time:now+.05];
        steps &= [p.state[@"page"] isEqual:expected];
        now++;
    }
    Check(steps, "horizontal swipes loop both ways once per gesture, ignoring inertia");
    BOOL vertical = ![p pageDelta:NSMakePoint(2, 30) phase:NSEventPhaseBegan momentum:0 time:now];
    vertical &= ![p pageDelta:NSMakePoint(110, 1) phase:NSEventPhaseEnded momentum:0 time:now+.1];
    Check(vertical && [p.state[@"page"] isEqual:@"home"], "vertical scrolling stays with the active view");
    [p act:@"page:note"];
    Check(![p pageDelta:NSMakePoint(-110, 1) phase:NSEventPhaseBegan momentum:0 time:++now] &&
          [p.state[@"page"] isEqual:@"note"], "horizontal selection in the editor never changes pages");
    [p act:@"page:home"];
    ANPane *settings = [A make:@"settings" screen:p.display];
    [settings show];
    [settings act:@"section:Connections"];
    if (@available(macOS 26, *)) {
        NSUInteger glass = 0;
        for (NSView *v in settings.container.subviews)
            if ([v isKindOfClass:NSGlassEffectView.class])
                glass++;
        Check(NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceTransparency ? !glass : glass == 2,
              "Settings uses glass for search and navigation, respecting Reduce Transparency");
    }
    [A.prefs setBool:YES forKey:@"inAppPlayer"]; // Previous builds used this default.
    Check(!On(@"showMusicVideo") && Find(settings, @"toggle:showMusicVideo", NSSwitch.class),
          "upgrades default to compact music in Blotch");
    CapturePanel(settings, @"v54-filter");
    [settings act:@"toggle:showMusicVideo"];
    Check(On(@"showMusicVideo"), "showing the video is an explicit opt-in");
    CapturePanel(settings, @"v50-settings-panel");
    [settings act:@"toggle:showMusicVideo"];
    Check(!On(@"showMusicVideo"), "turning off video restores the music route");
    CapturePanel(settings, @"v50-settings-tab");
    [settings.window close];
    NSDictionary *song = @{@"title":@"Late Night Transit", @"artist":@"Studio session",
                            @"app":@"YouTube Music", @"video":@"fixture1234"};
    Check(PlayCatalogSong(p, song) && !p.playerView && A.panes.count == 1 && OwnsYouTube(p) &&
          [A.data[@"music"][@"musicPage"] boolValue] && [A.data[@"music"][@"video"] isEqual:song[@"video"]],
          "a catalog song has one compact player in Blotch, with no extension");
    [p collapse];
    Check(OwnsYouTube(p) && ![p.state[@"warning"] length], "the music session survives collapse");
    [p act:@"page:home"];
    EndYouTube();
    NSImage *cover = [[NSImage alloc] initWithSize:NSMakeSize(800,800)];
    [cover lockFocus];
    [[NSImage imageNamed:@"Surface"] drawInRect:NSMakeRect(0,0,800,800)];
    [cover unlockFocus];
    NSString *encoded = [[[NSBitmapImageRep imageRepWithData:cover.TIFFRepresentation]
        representationUsingType:NSBitmapImageFileTypeJPEG properties:@{NSImageCompressionFactor:@.32}]
        base64EncodedStringWithOptions:0];
    NSDictionary *web = @{@"title":song[@"title"], @"artist":song[@"artist"], @"app":@"music.youtube.com",
        @"site":@"music.youtube.com", @"mediaID":@"tab-one", @"artworkData":encoded,
        @"playing":@YES, @"duration":@276, @"elapsed":@94};
    WebMedia(web);
    Check([A.data[@"music"][@"app"] isEqual:@"YouTube Music"] &&
          ![A.data[@"canSwitch"] boolValue], "single browser source needs no arrow");
    SystemMediaEvent(@{@"bundleIdentifier":@"com.apple.Music", @"title":@"Second source", @"playing":@YES,
                      @"artist":@"Blotch Lab", @"contentItemIdentifier":@"two", @"durationMicros":@217000000,
                      @"art":cover}, NO);
    WebMedia(web);
    Check([A.data[@"music"][@"title"] isEqual:@"Second source"] &&
          Find(p, @"switchSource", NSButton.class), "new playback wins over an older heartbeat");
    [p act:@"switchSource"];
    SystemMediaEvent(@{@"elapsedTimeMicros":@8000000}, YES);
    Check([A.data[@"music"][@"title"] isEqual:song[@"title"]], "manual choice survives other updates");
    A.art = cover;
    [p render];
    CapturePanel(p, @"v50-browser");
    [p act:@"switchSource"];
    Check([A.data[@"music"][@"title"] isEqual:@"Second source"], "source arrow cycles back to macOS");
    A.data[@"queueCurrent"] = song;
    [A.data[@"upNext"] addObject:ExampleTrack(1)];
    Check(![A.data[@"music"][@"app"] isEqual:@"YouTube Music"] && ![A.data[@"music"][@"musicPage"] boolValue],
          "a separate media source cannot inherit the Blotch session");
    [A.data[@"upNext"] removeAllObjects];
    [A.data removeObjectForKey:@"queueCurrent"];
    SystemMediaEvent(nil, NO);
    Check([A.data[@"music"][@"title"] isEqual:song[@"title"]] && !Find(p, @"switchSource", NSButton.class),
          "ending the selected source restores the remaining player");
    A.art = cover;
    [p act:@"karaoke"];
    Check([p.lyricView.identifier isEqual:@"2"] && NSHeight(p.lyricView.frame) == 160,
          "Home lyrics follow the current timestamp");
    CapturePanel(p, @"v50-karaoke");
    [p collapse];
    Check(p.target.height == 78 && NSHeight(p.lyricView.frame) == 66 && [p.lyricView.identifier isEqual:@"2"],
          "collapsed karaoke reserves three lines");
    NSView *thumbnail = Find(p, @"", NSButton.class);
    Check(NSHeight(thumbnail.frame) == 60 && NSWidth(thumbnail.frame) == 60 &&
              NSMidY(thumbnail.frame) == NSMidY(p.lyricView.frame) &&
              NSMinX(p.lyricView.frame) - NSMaxX(thumbnail.frame) == 12,
          "compact cover aligns with three visible lyric lines and keeps a 12 pt gap");
    CapturePanel(p, @"v50-compact");
    A.data[@"music"][@"elapsed"] = @96.45;
    UpdateLyrics();
    Check([p.lyricView.identifier isEqual:@"3"], "compact karaoke moves at a fractional timestamp");
    CapturePanel(p, @"v50-compact-next");
    [p act:@"page:home"];
    [p act:@"karaoke"];
    Check(!p.lyricView && ![p.state[@"karaokeOpen"] boolValue], "lyrics toggle restores the standard panel");
    Check([LargeCoverURL(@"https://lh3.googleusercontent.com/a=w120-h120-l90?x=1")
              isEqual:@"https://lh3.googleusercontent.com/a=w896-h896-l90?x=1"] &&
          [LargeCoverURL(@"https://example.test/a=s120") isEqual:@"https://example.test/a=s120"],
          "artwork requests larger catalog images without changing arbitrary URLs");
    ANPane *floating = [p popout];
    [floating act:@"cover"];
    NSView *art = Find(floating, @"cover", NSButton.class);
    Check(On(@"fullArtwork") && NSMinX(art.frame)==0 && NSMinY(art.frame)==0 &&
          NSWidth(art.frame)==floating.target.width, "expanded art spans the player");
    CapturePanel(floating, @"v50-cover-full");
    NSEvent *click = ClickOn(art, NSEventTypeRightMouseDown);
    NSMenu *menu = [art menuForEvent:click];
    Check(menu.numberOfItems == 2 && [menu itemAtIndex:1].state == NSControlStateValueOn,
          "cover menu reports full artwork");
    [menu performActionForItemAtIndex:0];
    Check(!On(@"fullArtwork") && NSMinX([Find(floating, @"cover", NSButton.class) frame]) > 0,
          "context menu switches to inset artwork");
    CapturePanel(floating, @"v50-cover-inset");
    settings = [A make:@"settings" screen:p.display];
    [settings show];
    [settings act:@"section:Pages"];
    NSSwitch *toggle = Find(settings, @"toggle:fullArtwork", NSSwitch.class);
    Check(toggle && toggle.state == NSControlStateValueOff, "Settings reads the cover menu selection");
    [settings act:@"toggle:fullArtwork"];
    Check(On(@"fullArtwork") && NSMinX([Find(floating, @"cover", NSButton.class) frame]) == 0,
          "Settings and artwork menu share one saved preference");
    CapturePanel(settings, @"v50-settings-pages");
    Finish();
}
// Limit the capture to a known opaque test surface at the visible frame's origin.
static void PlayerPlacementImage(ANPane *p, NSString *name) {
    if (!CGPreflightScreenCaptureAccess())
        return;
    NSPanel *back = PanelBackground(p);
    NSRect rect = p.display.visibleFrame;
    rect.size = NSMakeSize(MIN(780, NSWidth(rect)), MIN(396, NSHeight(rect)));
    [back setFrame:rect display:NO];
    back.backgroundColor = [NSColor colorWithSRGBRed:.15 green:.16 blue:.22 alpha:1];
    [back orderFrontRegardless];
    p.window.level = back.level + 1;
    [p.window orderFrontRegardless];
    [back display];
    [p.window display];
    [CATransaction flush];
    [NSThread sleepForTimeInterval:.12];
    GlassShot(p, back, name);
    [back close];
}
static void PlayerPlacementProbe(BOOL restore) {
    ANPane *panel = A.panes.firstObject;
    [panel act:@"page:home"];
    ANPane *p = [panel popout];
    NSRect safe = p.display.visibleFrame;
    NSPoint custom = NSMakePoint(NSMinX(safe) + 170, NSMinY(safe) + 128);
    if (!restore) {
        Check(NSMinX(p.window.frame) == NSMinX(safe) + 24 && NSMinY(p.window.frame) == NSMinY(safe) + 24,
              "first detached player has a 24 pt lower-left margin");
        PlayerPlacementImage(p, @"v52-position-first");
        DragFixture(p, p.canvas, 146, 104);
        Check(NSEqualPoints(p.window.frame.origin, custom),
              "a background drag moves the player to the release location");
        [p act:@"cover"];
        [p act:@"cover"];
        [p.window close];
        [panel act:@"page:home"];
        p = [panel popout];
    }
    Check(NSEqualPoints(p.window.frame.origin, custom),
          restore ? "detached player remembers its location in a new process"
                  : "reopening the player restores the moved location");
    if (restore)
        PlayerPlacementImage(p, @"v52-position-restored");
    [p.window close];
    if (!restore)
        [A.prefs synchronize];
    else {
        NSMutableDictionary *offscreen = [[A.prefs dictionaryForKey:@"playerPosition"] mutableCopy];
        offscreen[@"x"] = @100000;
        offscreen[@"y"] = @(-7000);
        [A.prefs setObject:offscreen forKey:@"playerPosition"];
        [panel act:@"page:home"];
        ANPane *clamped = [panel popout];
        Check(NSContainsRect(safe, clamped.window.frame), "saved origin stays inside a resized work area");
        [clamped.window close];
        offscreen[@"display"] = @"unplugged";
        [A.prefs setObject:offscreen forKey:@"playerPosition"];
        [panel act:@"page:home"];
        ANPane *moved = [panel popout];
        Check(NSMinX(moved.window.frame) == NSMinX(safe) + 24 &&
                  NSMinY(moved.window.frame) == NSMinY(safe) + 24,
              "an unplugged display falls back to the lower-left corner");
    }
    Finish();
}

static void FindSettingProbe(void) {
    NSArray *zip = BrowserOrigins(0, NO), *chrome = BrowserOrigins(1, NO);
    Check(zip.count == 1 && chrome.count == 1 && ![zip isEqual:chrome] &&
          [BrowserOrigins(0, YES) isEqual:[chrome arrayByAddingObjectsFromArray:zip]] &&
          [BrowserOrigins(1, YES) isEqual:BrowserOrigins(0, YES)],
          "Chrome and WebKit ZIP share access only after both registrations");
    Check([BrowserOrigins(2, YES) isEqual:chrome] && [BrowserOrigins(3, YES) isEqual:chrome] &&
          [BrowserOrigins(4, YES) isEqual:chrome] && [BrowserOrigins(5, YES) isEqual:@[ @"media@blotch.local" ]] &&
          !BrowserOrigins(-1, NO) && !BrowserOrigins(6, YES),
          "other browser registrations are limited to their extension");
    ANPane *p = [A make:@"settings" screen:NSScreen.mainScreen];
    p.window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
    [p show];
    NSSearchField *field = Find(p, @"settingsSearch", NSSearchField.class);
    [p.window makeFirstResponder:field];
    CapturePanel(p, @"v52-search-focus");
    NSTextView *editor = (NSTextView *)field.currentEditor;
    NSRect text = [field convertRect:editor.bounds fromView:editor];
    NSSearchFieldCell *cell = field.cell;
    NSRect icon = [cell searchButtonRectForBounds:field.bounds];
    Check(editor && NSMinX(text) + editor.textContainer.lineFragmentPadding >= NSMaxX(icon) &&
              NSMinY(text) >= 0 && NSMaxY(text) <= NSHeight(field.bounds),
          "the search editor starts after the magnifier");
    [editor insertText:@"all paired devices" replacementRange:NSMakeRange(0, 0)];
    Check([p.state[@"firstMatch"] isEqual:@"section:Activities"],
          "search matches a lower activity by its title");
    CapturePanel(p, @"v52-search-results");
    [field sendAction:field.action to:field.target];
    Check([p.state[@"section"] isEqual:@"Activities"] && p.scroll.contentView.bounds.origin.y > 900,
          "Return reveals the matched item below the fold");
    CapturePanel(p, @"v52-search-target");
    Check(Child(p.scroll.documentView, @"settingHighlight") != nil, "revealed activity is highlighted");
    [p act:@"settingsBack"];
    Check([p.state[@"section"] isEqual:@"Appearance"], "Back returns to the original form");
    p.window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    field = Find(p, @"settingsSearch", NSSearchField.class);
    [p.window makeFirstResponder:field];
    editor = (NSTextView *)field.currentEditor;
    CapturePanel(p, @"v52-search-dark");
    text = [field convertRect:editor.bounds fromView:editor];
    cell = field.cell;
    Check(editor && NSMinX(text) + editor.textContainer.lineFragmentPadding >=
                        NSMaxX([cell searchButtonRectForBounds:field.bounds]),
          "dark mode keeps the editor clear of the icon");
    for (NSArray *pair in @[
             @[ @"shortcut window", @"choose:shortcutTarget" ], @[ @"shortcut panel", @"choose:shortcutTarget" ],
             @[ @"fully rounded", @"choose:corners" ], @[ @"corners", @"choose:corners" ],
             @[ @"hide idle", @"toggle:hideIdleIcon" ], @[ @"clear glass", @"choose:Clear Glass" ],
             @[ @"contour", @"waveStyle:Contour" ], @[ @"compact tray", @"toggle:dense" ],
             @[ @"scrollable row", @"toggle:dense" ], @[ @"quick notes pages", @"toggle:showNote" ],
             @[ @"XCODE BUILDS", @"toggle:builds" ], @[ @"wifi", @"toggle:wifi" ],
             @[ @"antigravity", @"toggle:agentOptIn" ], @[ @"experimental", @"toggle:agentOptIn" ], @[ @"lrclib", @"toggle:lyricsOnline" ],
             @[ @"previous app", @"access:Accessibility" ], @[ @"hotkeys record", @"bind:record" ],
             @[ @"adblock", @"toggle:blockMusicAds" ], @[ @"album art", @"toggle:fullArtwork" ], @[ @"System audio", @"access:AudioCapture" ]
         ]) {
        [editor insertText:pair[0] replacementRange:NSMakeRange(0, editor.string.length)];
        Check([At(p.state[@"matches"], 0)[@"key"] isEqual:pair[1]] && field.currentEditor == editor,
              Format(@"search for %@ retains focus and finds %@", pair[0], pair[1]).UTF8String);
    }
    [editor insertText:@"clipboard" replacementRange:NSMakeRange(0, editor.string.length)];
    Check([p.state[@"matches"] count] >= 5 && !p.state[@"requestedAccess"] && !p.state[@"recordKey"],
          "clipboard matches multiple sections without triggering an action");
    CapturePanel(p, @"v52-search-clipboard");
    NSRect editArea = [field convertRect:editor.enclosingScrollView.bounds fromView:editor.enclosingScrollView];
    Check(NSMaxX(editArea) <=
              NSMinX([cell cancelButtonRectForBounds:field.bounds]) + editor.textContainer.lineFragmentPadding,
          "search text ends before the clear button");
    [editor doCommandBySelector:@selector(moveDown:)];
    Check(p.matchIndex == 1, "arrow keys select a result without moving focus to the list");
    [editor doCommandBySelector:@selector(moveUp:)];
    Check(p.matchIndex == 0 && field.currentEditor == editor,
          "Up restores the first choice and keeps the editor");
    [editor insertText:@"nothing matches this query" replacementRange:NSMakeRange(0, editor.string.length)];
    Check(!p.state[@"firstMatch"] && !Child(p.container, @"noMatches").hidden && !p.matchScroll,
          "unmatched terms clear earlier matches");
    CapturePanel(p, @"v52-search-empty");
    [field sendAction:field.action to:field.target];
    Check([p.state[@"section"] isEqual:@"Appearance"], "Return ignores an empty result set");
    [editor insertText:@"" replacementRange:NSMakeRange(0, editor.string.length)];
    Check(!Child(p.container, @"searchResults") && !Child(p.container, @"section:Agents").hidden &&
              !Child(p.container, @"toggle:hover").hidden,
          "clearing restores the sidebar and form");
    [editor insertText:@"previous app" replacementRange:NSMakeRange(0, editor.string.length)];
    NSButton *result = (NSButton *)Child(p.matchScroll.documentView, @"match:0");
    [result performClick:nil];
    Check([p.state[@"section"] isEqual:@"Permissions"] && !p.state[@"requestedAccess"] &&
              Child(p.container, @"settingHighlight"),
          "clicking an access result reveals it without prompting");
    CapturePanel(p, @"v52-search-permission");
    SearchPreferences(p, @"live lyric line");
    [(NSButton *)Child(p.container, @"section:Activities") performClick:nil];
    Check(Child(p.scroll.documentView, @"settingHighlight") && p.scroll.contentView.bounds.origin.y > 800,
          "a filtered sidebar section reveals its first matching control");

    field = Find(p, @"settingsSearch", NSSearchField.class);
    [p.window makeFirstResponder:field];
    editor = (NSTextView *)field.currentEditor;
    [editor insertText:@"clipboard" replacementRange:NSMakeRange(0, editor.string.length)];
    NSEvent *escape = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
        timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:p.window.windowNumber context:nil
        characters:@"\e" charactersIgnoringModifiers:@"\e" isARepeat:NO keyCode:kVK_Escape];
    [NSApp sendEvent:escape];
    Check(p.window.visible && field.currentEditor == editor && !editor.string.length && !p.matchScroll,
          "Escape clears Settings search without closing the window");
    if (p.window.visible) {
        [NSApp sendEvent:escape];
        Check(!p.window.visible, "Escape with no query closes Settings");
    }
    Finish();
}

// Use only the media element's clock. The display interpolates elapsed
// time, so its label alone cannot prove playback survived a collapse.
static void SongClock(ANPane *p, void (^read)(double)) {
    WKWebView *web = (WKWebView *)p.musicDocument;
    if (!web) {
        Check(NO, "the Music document is still attached");
        Finish();
        return;
    }
    [web evaluateJavaScript:@"document.querySelector('video, audio')?.currentTime"
          completionHandler:^(id value, NSError *error) {
              Check(!error && [value isKindOfClass:NSNumber.class], "the source reports its playhead");
              read([value doubleValue]);
          }];
}
static BOOL SongIsPlaying(void) {
    return [A.data[@"music"][@"musicPage"] boolValue] && [A.data[@"music"][@"playing"] boolValue];
}
static void AwaitSong(NSString *identifier, int remaining, void (^done)(void)) {
    if (SongIsPlaying() && [A.data[@"music"][@"video"] isEqual:identifier]) {
        done();
        return;
    }
    if (remaining <= 0) {
        printf("Last status: %s\n", String(A.data[@"music"][@"playbackHint"]).UTF8String);
        Check(NO, "the expected item reached the WebKit playing event");
        Finish();
        return;
    }
    Later(.15, ^{ AwaitSong(identifier, remaining - 1, done); });
}
static void SongRetryProbe(ANPane *p) {
    WKWebView *original = (WKWebView *)p.musicDocument;
    [original evaluateJavaScript:@"document.querySelector('audio').dispatchEvent(new Event('error'))"
              completionHandler:^(id value, NSError *error) {
        Later(.25, ^{
            Check(!error && !SongIsPlaying() && [A.data[@"music"][@"playbackHint"] containsString:@"retry"] &&
                  !p.playerView && A.panes.count == 1, "unavailable song offers a compact in-app retry");
            CapturePanel(p, @"v53-retry");
            [p act:@"play"];
            Check(original != p.musicDocument && !p.playerView, "retry replaces only the failed document");
            AwaitSong(ExampleTrack(1)[@"video"], 45, ^{
                Check([A.data[@"upNext"] count] == 1 && A.panes.count == 1, "retry keeps the existing queue");
                [p act:@"next"];
                Check([A.data[@"music"][@"video"] isEqual:ExampleTrack(2)[@"video"]], "Next selects the next item");
                [p act:@"prev"];
                Check([A.data[@"music"][@"video"] isEqual:ExampleTrack(1)[@"video"]], "Previous restores the last item");
                [p act:@"toggle:catalog"];
                Check(!OwnsYouTube(p) && !p.musicDocument, "disconnect releases the music page");
                Finish();
            });
        });
    }];
}
static void SongQueueProbe(ANPane *p) {
    NSView *source = p.musicDocument;
    ANPane *floating = [p popout];
    Check(OwnsYouTube(floating) && !floating.playerView && floating.musicDocument == source,
          "only explicit detach moves the music session");
    [floating.window close];
    Check(OwnsYouTube(p) && A.panes.count == 1 && p.musicDocument == source,
          "closing the detached controls hands music back");
    RunShortcut(@"home");
    ANPane *shortcut = DetachedPlayer();
    Check(shortcut && OwnsYouTube(shortcut) && shortcut.musicDocument == source && A.panes.count == 2 &&
              ![p.state[@"expanded"] boolValue], "the shortcut moves the same music document");
    RunShortcut(@"home");
    Check(OwnsYouTube(p) && !DetachedPlayer() && p.musicDocument == source && SongIsPlaying() &&
              ![p.state[@"expanded"] boolValue], "closing by shortcut keeps the song playing in the compact panel");
    AddManual(ExampleTrack(1), NO);
    AddManual(ExampleTrack(2), NO);
    Seek(.92);
    AwaitSong(ExampleTrack(1)[@"video"], 60, ^{
        Check([A.data[@"upNext"] count] == 1 && ![p.state[@"expanded"] boolValue] && !p.playerView,
              "a natural end starts one queued item without reopening the island");
        [p act:@"page:home"];
        CapturePanel(p, @"v53-next");
        SongRetryProbe(p);
    });
}
static void SongCollapseProbe(ANPane *p, BOOL live) {
    [p act:@"page:widgets"];
    [p collapse];
    SongClock(p, ^(double then) {
        Later(2.5, ^{
            SongClock(p, ^(double now) {
                printf("Collapsed media clock %.2f to %.2f s\n", then, now);
                Check(OwnsYouTube(p) && ![p.state[@"expanded"] boolValue] && SongIsPlaying() && now > then + 1,
                      "actual playback advances while the island stays collapsed");
                CapturePanel(p, live ? @"v53-site-mini" : [p.state[@"island"] boolValue] ? @"v53-collapsed" : @"v53-notch");
                [p act:@"page:home"];
                CapturePanel(p, live ? @"v53-site" : @"v53-in-app");
                [p act:@"openSource"];
                Check(VisibleSongSource() && !p.playerView.hidden && A.panes.count == 1,
                      "the full source opens inside the same panel");
                [p act:@"openSource"];
                Check(!p.playerView && OwnsYouTube(p), "return to compact controls keeps the same source");
                if (live) {
                    Finish();
                    return;
                }
                SongQueueProbe(p);
            });
        });
    });
}
// Simulate a browser tab and an independent macOS video while the real
// Music transport plays a generated silent file in WebKit.
static NSString *PlayerTitle(ANPane *p) {
    return [(NSTextField *)Find(p, @"title", NSTextField.class) stringValue];
}
static void SetProgress(ANPane *p, double fraction) {
    NSSlider *slider = Find(p, @"progress", NSSlider.class);
    Check(slider.enabled, "the selected surface has its own seek control");
    slider.doubleValue = fraction;
    [slider sendAction:slider.action to:slider.target];
}
static void AwaitDetached(ANPane *p, NSString *title, int tries, void (^success)(void)) {
    if ([[p value:@"music.playing"] boolValue] && [PlayerTitle(p) isEqual:title]) {
        success();
        return;
    }
    if (tries <= 0) {
        Check(NO, "detached player reached the expected title and playing state");
        Finish();
        return;
    }
    Later(.12, ^{ AwaitDetached(p, title, tries - 1, success); });
}
static void SoloControls(ANPane *panel, ANPane *music) {
    [music act:@"play"];
    Later(.38, ^{
        Check(![[music value:@"music.playing"] boolValue] && [[panel value:@"music.playing"] boolValue],
              "Pause in the floating player affects only the song");
        SetProgress(music, .35);
        [music act:@"like"];
        Check(IsFavorite(A.data[@"queueCurrent"]) && ![A.data[@"music"][@"liked"] boolValue],
              "Like in the detached player saves the song, never the video");
        SetProgress(panel, .70);
        [panel act:@"play"];
        Later(.35, ^{
            SongClock(music, ^(double seconds) {
                Check(fabs(seconds - 3.5) < .12 && fabs([[panel value:@"music.elapsed"] doubleValue] - 210) < 2,
                      "each seek targets its own playback clock and video Play leaves the song paused");
                [music act:@"play"];
                AwaitDetached(music, @"Signal One", 45, ^{
                    Check([PlayerTitle(panel) isEqual:@"Match highlights"], "resuming music leaves the video in the notch");
                    [music act:@"next"];
                    AwaitDetached(music, @"Open Water", 55, ^{
                        Check([PlayerTitle(panel) isEqual:@"Match highlights"] && [A.data[@"upNext"] count] == 1,
                              "Next advances only the detached queue");
                        CapturePanel(music, @"v54-next");
                        [music act:@"prev"];
                        AwaitDetached(music, @"Signal One", 55, ^{
                            Check([PlayerTitle(panel) isEqual:@"Match highlights"],
                                  "Previous leaves the video controls on the panel");
                            SetProgress(music, .93);
                            AwaitDetached(music, @"Open Water", 65, ^{
                                Check([PlayerTitle(panel) isEqual:@"Match highlights"] && [A.data[@"upNext"] count] == 1,
                                      "automatic queue advance does not steal the notch");
                                WebMedia(nil);
                                Check([PlayerTitle(panel) isEqual:@"Open Water"] && [PlayerTitle(music) isEqual:@"Open Water"],
                                      "both surfaces follow the song after the video closes");
                                SystemMediaEvent(@{@"bundleIdentifier":@"org.example.Sports", @"playing":@YES,
                                    @"title":@"Live coverage", @"mediaType":@"video",
                                    @"durationMicros":@3600000000, @"elapsedTimeMicros":@135000000}, NO);
                                Check([PlayerTitle(panel) isEqual:@"Live coverage"] && [PlayerTitle(music) isEqual:@"Open Water"],
                                      "a native video player can take the notch without replacing detached music");
                                NSView *doc = music.musicDocument;
                                [music.window close];
                                Check(A.panes.count == 1 && panel.musicDocument == doc &&
                                      [PlayerTitle(panel) isEqual:@"Live coverage"], "closing the window moves one document back without choosing it");
                                SystemMediaEvent(@{}, NO);
                                Check([PlayerTitle(panel) isEqual:@"Open Water"] && [[panel value:@"music.playing"] boolValue],
                                      "the original music session survives a return from native video");
                                ANPane *again = [panel popout];
                                Check(A.panes.count == 2 && again.musicDocument == doc && [PlayerTitle(again) isEqual:@"Open Water"],
                                      "detaching again moves the same playback document");
                                Finish();
                            });
                        });
                    });
                });
            });
        });
    });
}
static void SoloPlayerProbe(ANPane *panel) {
    AddManual(ExampleTrack(1), NO);
    AddManual(ExampleTrack(2), NO);
    ANPane *music = [panel popout];
    [panel act:@"page:home"];
    [panel act:@"pin"];
    [music act:@"lyrics"];
    NSView *doc = music.musicDocument;
    WebMedia(@{@"title":@"Match highlights", @"artist":@"Sports desk", @"app":@"Browser",
               @"site":@"www.youtube.com", @"mediaID":@"match", @"element":@"video",
               @"playing":@YES, @"duration":@300, @"elapsed":@74});
    Check([PlayerTitle(panel) isEqual:@"Match highlights"] && [[panel value:@"music.isVideo"] boolValue],
          "a new browser video wins the top panel");
    BOOL independent = [PlayerTitle(music) isEqual:@"Signal One"] && ![[music value:@"music.isVideo"] boolValue];
    Check(independent, "detached music keeps its own title and media type");
    Check(music.lyricView && [music.state[@"lyricsOpen"] boolValue], "opening the video preserves the song lyric sheet");
    Check(PlayerPicture(music.canvas) && !PlayerPicture(panel.canvas),
          "the detached player keeps its song artwork when the video has none");
    Check(doc && doc == music.musicDocument && !panel.musicDocument, "only the detached player owns the Music document");
    if (!independent) {
        Finish();
        return;
    }
    [music act:@"lyrics"];
    MusicProgress();
    Check([[(NSTextField *)Find(music, @"duration", NSTextField.class) stringValue] isEqual:@"0:10"] &&
          [[(NSTextField *)Find(panel, @"duration", NSTextField.class) stringValue] isEqual:@"5:00"] &&
          [(NSSlider *)Find(music, @"progress", NSSlider.class) doubleValue] < .22 &&
          [(NSSlider *)Find(panel, @"progress", NSSlider.class) doubleValue] >= .24,
          "duration and slider positions are independent");
    CapturePanel(panel, @"v54-browser");
    CapturePanel(music, @"v54-music");
    [panel act:@"switchSource"];
    Check([PlayerTitle(panel) isEqual:@"Signal One"] && [PlayerTitle(music) isEqual:@"Signal One"],
          "manual source selection can show the song on both surfaces");
    [panel act:@"switchSource"];
    Check([PlayerTitle(panel) isEqual:@"Match highlights"] && [PlayerTitle(music) isEqual:@"Signal One"],
          "switching back changes only the notch");
    SoloControls(panel, music);
}

static void InspectEndedSong(ANPane *pane) {
    [pane act:@"page:home"];
    [pane act:@"openSource"];
    Seek(.92);
    Later(2.8, ^{
        Check(!SongIsPlaying() && VisibleSongSource() && pane.musicDocument,
              "an explicitly opened source stays visible after the song ends");
        [pane act:@"openSource"];
        Check(!VisibleSongSource() && !pane.musicDocument, "closing a finished source releases it");
        [pane act:@"openSource"];
        Later(1, ^{
            Check(VisibleSongSource() && !SongIsPlaying() && pane.musicDocument,
                  "inspecting a finished track does not autoplay it");
            [pane act:@"openSource"];
            Check(!pane.musicDocument, "closing an idle preview also releases it");
            [pane act:@"toggle:catalog"];
            Check(!OwnsYouTube(pane) && !pane.musicDocument, "disconnect tears down the replay");
            Finish();
        });
    });
}

// Keep the process alive after the last track. A successful process exit
// alone cannot demonstrate that the app relinquished the WebKit document.
static void FinishSongProbe(ANPane *pane, NSString *identifier, NSView *original) {
    __weak NSView *document = original;
    Seek(.92);
    Later(2.8, ^{
        Check(!SongIsPlaying() && ![A.data[@"upNext"] count], "lifetime: ended");
        Later(4, ^{
            Check(!pane.musicDocument && !pane.playerView && !document,
                  "an exhausted queue frees the hidden Music document");
            Check(OwnsYouTube(pane) && [A.data[@"music"][@"video"] isEqual:identifier],
                  "replay keeps the track identity after releasing the document");
            [pane act:@"play"];
            AwaitSong(identifier, 35, ^{
                Check(pane.musicDocument && ![pane.state[@"expanded"] boolValue],
                      "replay starts in the collapsed panel");
                InspectEndedSong(pane);
            });
        });
    });
}

static void SongLifetimeProbe(ANPane *pane, NSString *identifier) {
    __weak NSView *document = pane.musicDocument;
    [pane collapse];
    Check(!!document, "lifetime: playing");
    Later(3.5, ^{
        [pane act:@"play"];
        Later(.4, ^{
            Check(!SongIsPlaying() && document && document == pane.musicDocument, "lifetime: paused");
            SongClock(pane, ^(double position) {
                Later(3.5, ^{
                    SongClock(pane, ^(double still) {
                        Check(fabs(position - still) < .1 && position > 1, "pause preserves the real playback position");
                        [pane act:@"play"];
                        AwaitSong(identifier, 35, ^{
                            Check(document && document == pane.musicDocument, "resume reuses the paused document");
                            FinishSongProbe(pane, identifier, document);
                        });
                    });
                });
            });
        });
    });
}
static void SongRouteProbe(BOOL live) {
    ANPane *p = A.panes.firstObject;
    [A.prefs setBool:NO forKey:@"tracks"];
    [A.prefs setBool:NO forKey:@"lyricsOnline"];
    [A.prefs setBool:NO forKey:@"autoplay"];
    [A.prefs setBool:NO forKey:@"showMusicVideo"];
    BOOL early = [NSProcessInfo.processInfo.arguments containsObject:@"--early-collapse"];
    BOOL solo = [NSProcessInfo.processInfo.arguments containsObject:@"--independent-player"];
    BOOL notch = early || [NSProcessInfo.processInfo.arguments containsObject:@"--notch"];
    [A.prefs setObject:notch ? @"notch" : @"island" forKey:[p displayKey:@"mode"]];
    A.data[@"asks"] = A.data[@"working"] = @0;
    // Network opt-in only. A single muted, nonmusical calibration sweep.
    NSString *identifier = live ? @"rIhOLQxeuNY" : @"fixture1234";
    [p act:@"find:youtube"];
    p.fields[@"musicSearch"] = live ? @"Mono Test" : @"Studio session";
    p.state[@"results"] = @[ @{
        @"title" : live ? @"Audio Tone Test" : @"Signal One",
        @"artist" : live ? @"Mono Test" : @"Studio session",
        @"app" : @"YouTube Music", @"video" : identifier
    } ];
    [p render];
    [p show];
    [p act:@"library:play:0"];
    Check([A.data[@"queueCurrent"][@"video"] isEqual:identifier], "Play is handled for the clicked result");
    Check(A.panes.count == 1 && p.musicDocument.window == p.window && !p.playerView,
          "Play creates the Music document inside the original Blotch window");
    Check(OwnsYouTube(p) && [A.data[@"music"][@"video"] isEqual:identifier] &&
          [p.state[@"page"] isEqual:@"home"], "the selected song is owned and controlled by the compact in-app player");
    if (early)
        [p collapse];
    AwaitSong(identifier, live ? 175 : 45, ^{
        if (early) {
            Check(![p.state[@"expanded"] boolValue] && ![p.state[@"island"] boolValue] &&
                  !p.playerView && p.musicDocument.window == p.window,
                  "music can start after the notch closes during loading");
            [p act:@"page:home"];
        }
        Check(YES, "WebKit reports a real playing event in the music session");
        Check([A.data[@"musicFiltered"] boolValue], "WebKit installed local ad rules before playback");
        if (!live && [NSProcessInfo.processInfo.arguments containsObject:@"--lifetime-check"]) {
            SongLifetimeProbe(p, identifier);
            return;
        }
        if (solo && !live) {
            SoloPlayerProbe(p);
            return;
        }
        Later(.65, ^{
            [p act:@"play"];
            Later(.55, ^{
                Check(!SongIsPlaying(), "native Pause reaches the music document");
                Seek(.25);
                Later(.65, ^{
                    SongClock(p, ^(double seconds) {
                        Check(fabs(seconds - (live ? 7.5 : 2.5)) < .4, "native seek reaches the music document");
                        [p act:@"play"];
                        AwaitSong(identifier, 35, ^{
                            Check(YES, "native Play resumes the document");
                            SongCollapseProbe(p, live);
                        });
                    });
                });
            });
        });
    });
}

// Capture the real control with alpha intact. A filled two-layer symbol
// can look like a blank bubble when both layers use the same palette color.
static void LyricButton(ANPane *pane, NSString *key, NSString *name, BOOL pressed) {
    NSButton *button = Find(pane, key, NSButton.class);
    Check(button && NSWidth(button.frame) == 32 &&
              [[button valueForKey:@"icon"] isEqual:pressed ? @"quote.bubble" : @"quote.bubble.fill"],
          pressed ? "press starts on the outline lyric control" : "opening lyrics selects the filled quote");
    if (!button)
        return;
    if (pressed)
        [button highlight:YES];
    else
        [button mouseEntered:WidgetHover(button, NSEventTypeMouseEntered)];
    CapturePanel(pane, name);
    NSAppearance *appearance = button.appearance;
    for (NSString *mode in @[ @"light", @"dark" ]) {
        button.appearance = [NSAppearance appearanceNamed:[mode isEqual:@"light"] ? NSAppearanceNameAqua :
                                                                                   NSAppearanceNameDarkAqua];
        NSBitmapImageRep *rep = [button bitmapImageRepForCachingDisplayInRect:button.bounds];
        [button cacheDisplayInRect:button.bounds toBitmapImageRep:rep];
        NSString *path = Format(@".build/evidence/%@-%@.png", name, mode);
        if (![[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES])
            Check(NO, "lyric button snapshot");
    }
    button.appearance = appearance;
    if (pressed)
        [button highlight:NO];
    else
        [button mouseExited:WidgetHover(button, NSEventTypeMouseExited)];
}

static void CornerSettings(ANPane *settings, NSString *name) {
    NSSearchField *field = Find(settings, @"settingsSearch", NSSearchField.class);
    NSButton *nav = Find(settings, @"settingsBack", NSButton.class);
    CGFloat expected = A.roundCorners ? 14 : 8;
    Check(ControlRadius(field.bounds, ANRadiusControl) == expected &&
              ControlRadius(nav.bounds, ANRadiusControl) == expected &&
              ControlRadius(NSMakeRect(0, 0, 16, 16), ANRadiusControl) == (A.roundCorners ? 8 : 5),
          "Back, search and small icon backgrounds follow Corners");
    if (@available(macOS 26, *)) {
        NSInteger groups = 0;
        for (NSView *v in settings.container.subviews) {
            if ([v isKindOfClass:NSGlassEffectView.class]) {
                Check(((NSGlassEffectView *)v).cornerRadius == expected, "native glass uses the selected corners");
                groups++;
            }
        }
        Check(groups == (NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceTransparency ? 0 : 2),
              "one glass surface per group when transparency is enabled");
    }
    [settings.window makeFirstResponder:field];
    NSTextView *editor = (NSTextView *)field.currentEditor;
    [editor insertText:@"corners" replacementRange:NSMakeRange(0, 0)];
    NSRect text = [field convertRect:editor.bounds fromView:editor];
    NSSearchFieldCell *cell = field.cell;
    Check(editor && NSMinX(text) + editor.textContainer.lineFragmentPadding >=
                       NSMaxX([cell searchButtonRectForBounds:field.bounds]) &&
              [At(settings.state[@"matches"], 0)[@"key"] isEqual:@"choose:corners"],
          "Settings search preserves the magnifier and finds Corners while typing");
    CapturePanel(settings, name);
    [editor insertText:@"" replacementRange:NSMakeRange(0, editor.string.length)];
    [settings.window makeFirstResponder:nil];
}

// The same menu actions are used in the native pop-up and these isolated
// profiles. Two processes verify the default and saved selections separately.
static void CornersProbe(BOOL save) {
    ANPane *p = A.panes.firstObject;
    [A.prefs setBool:NO forKey:@"fileAlerts"];
    [A.prefs setBool:YES forKey:@"clipboard"];
    [p act:save ? @"choose:island" : @"choose:notch"];
    [p act:@"choose:Black"];
    [p act:@"page:tray"];
    [p show];
    ANPane *settings = [A make:@"settings" screen:p.display];
    // Snapshot the settled geometry even on the first frame after orderOut.
    settings.window.animationBehavior = NSWindowAnimationBehaviorNone;
    settings.window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    [settings show];
    NSMenu *menu = ChoiceMenu(settings, @"corners");
    NSButton *picker = Find(settings, @"choose:corners", NSButton.class);
    Check(A.roundCorners == !save && [picker.accessibilityLabel isEqual:(save ? @"Soft" : @"Fully Round")],
          save ? "Soft is the default corner style" : "Fully Round restored on relaunch");
    Check(menu.numberOfItems == 2 && [menu itemWithTitle:@"Soft"].state == save &&
              [menu itemWithTitle:@"Fully Round"].state == !save, "corner menu reflects the current style");
    if (save) {
        CapturePanel(settings, @"v56-soft-settings");
        CornerSettings(settings, @"v56-soft-lookup");
        [menu performActionForItemAtIndex:0];
        Check(!On(@"roundCorners"), "reselecting Soft preserves the current style");
        [menu performActionForItemAtIndex:1];
        Check(A.roundCorners && On(@"roundCorners"), "menu enables Fully Round");
    }
    Check([[Find(settings, @"choose:corners", NSButton.class) accessibilityLabel] isEqual:@"Fully Round"],
          "Appearance updates immediately");
    if (save) {
        CapturePanel(settings, @"v56-round-settings");
        CornerSettings(settings, @"v56-round-lookup");
        for (NSString *section in @[ @"Pages", @"Activities", @"Agents", @"Permissions", @"Shortcuts" ]) {
            [settings act:Format(@"section:%@", section)];
            CapturePanel(settings, Format(@"v56-round-%@", section.lowercaseString));
        }
        [settings act:@"section:Appearance"];
    } else {
        settings.window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
        CapturePanel(settings, @"v56-round-light");
    }
    [settings.window orderOut:nil];
    AddFiles(@[ [NSURL fileURLWithPath:@"docs/ROADMAP.md"] ]);
    [p act:@"basket"];
    ANPane *basket = A.panes.lastObject;
    for (int i = 0; i < 2; ++i) {
        BOOL round = i == 0;
        if (!round && save) {
            [settings show];
            CornerSettings(settings, @"v56-back-to-soft");
            [settings.window orderOut:nil];
        }
        Check(A.roundCorners == round && On(@"roundCorners") == round &&
                  ControlRadius(NSMakeRect(0, 0, 148, 32), 8) == (round ? 16 : 8),
              round ? "capsules use half the painted height" : "switching back restores Soft");
        NSString *prefix = Format(@"v56-%@-%@", round ? @"round" : @"soft", save ? @"island" : @"notch");
        [p act:@"page:tray"];
        NSButton *add = Find(p, @"add", NSButton.class);
        NSButton *detach = Find(p, @"basket", NSButton.class);
        Check(NSEqualSizes(add.frame.size, NSMakeSize(32, 32)) && NSEqualSizes(detach.frame.size, add.frame.size) &&
                  NSHeight([Find(p, @"clearTray", NSButton.class) frame]) == 32, "Tray hit targets stay aligned");
        [detach mouseEntered:WidgetHover(detach, NSEventTypeMouseEntered)];
        CapturePanel(p, Format(@"%@-tray", prefix));
        CapturePanel(basket, Format(@"%@-basket", prefix));
        [p act:@"page:home"];
        ANPane *player = [p popout];
        NSButton *play = Find(player, @"play", NSButton.class);
        [play mouseEntered:WidgetHover(play, NSEventTypeMouseEntered)];
        Check(NSEqualRects(play.frame, NSMakeRect(192, 122, 48, 48)),
              "playback hover keeps its 48 pt target after switching styles");
        CapturePanel(player, Format(@"%@-player", prefix));
        [play mouseExited:WidgetHover(play, NSEventTypeMouseExited)];
        if (save) {
            ApplyLyrics(PlaybackKey(), @"[00:10.00] First line\n[01:34.00] Current line\n[01:48.00] Next line", @"");
            LyricButton(player, @"lyrics", Format(@"%@-press", prefix), YES);
            [player act:@"lyrics"];
            LyricButton(player, @"lyrics", Format(@"%@-lyrics", prefix), NO);
        }
        [player.window close];
        [p act:@"page:home"];
        [p show];
        if (save) {
            [p act:@"karaoke"];
            LyricButton(p, @"karaoke", Format(@"%@-karaoke", prefix), NO);
            [p act:@"karaoke"];
        }
        [p act:@"page:widgets"];
        NSButton *tile = Find(p, @"page:downloads", NSButton.class);
        Check(tile && NSHeight(tile.frame) == 88, "widget keeps its original target height");
        [tile mouseEntered:WidgetHover(tile, NSEventTypeMouseEntered)];
        CapturePanel(p, Format(@"%@-widgets", prefix));
        [p act:@"page:clips"];
        CapturePanel(p, Format(@"%@-clips", prefix));
        // Keep synthetic questions on a private, never-ordered canvas. Hiding
        // the live test panel mid-gesture can leave a stale WindowServer frame.
        ANPane *sample = [[ANPane alloc] initWithKind:@"panel" screen:p.display];
        [sample act:@"session:sample-a"];
        Check(Find(sample, @"send", NSTextField.class) && Find(sample, @"send", NSButton.class),
              "agent composer and reply action remain available");
        CapturePanel(sample, Format(@"%@-question", prefix));
        sample.state[@"question"] = @{@"permission": @YES, @"question": @"Run the local checks?",
                                  @"options": @[ @{@"key": @"allow", @"label": @"Allow once"},
                                                 @{@"key": @"deny", @"label": @"Deny"},
                                                 @{@"key": @"pass", @"label": @"Decide in agent"} ]};
        [sample render];
        CapturePanel(sample, Format(@"%@-permission", prefix));
        Check(!sample.window.isVisible, "sample permission choices stay off screen");
        p.fields[@"musicSearch"] = @"";
        [p act:@"find:youtube"];
        NSTextField *field = Find(p, @"musicSearch", NSTextField.class);
        NSTextView *editor = (NSTextView *)field.currentEditor;
        [editor insertText:@"Studio session" replacementRange:NSMakeRange(0, 0)];
        [editor setSelectedRange:NSMakeRange(3, 2)];
        Check(editor && [field.stringValue isEqual:@"Studio session"] && NSHeight(field.frame) == 32,
              "music search accepts input without changing its height");
        CapturePanel(p, Format(@"%@-search", prefix));
        [ChoiceMenu(settings, @"corners") performActionForItemAtIndex:round ? 0 : 1];
        Check(field.currentEditor == editor && NSEqualRanges(editor.selectedRange, NSMakeRange(3, 2)) &&
                  [editor.string isEqual:@"Studio session"], "changing corners keeps text and selection");
        CapturePanel(p, Format(@"%@-switched", prefix));
        [p.window makeFirstResponder:nil];
    }
    Finish();
}

// Exercise the same Carbon handler as a global key. The isolated test profile
// never reserves a user's shortcut and never sends keystrokes to another app.
static BOOL ShortcutEvent(UInt32 command) {
    EventRef event = NULL;
    if (CreateEvent(NULL, kEventClassKeyboard, kEventHotKeyPressed, GetCurrentEventTime(),
                    kEventAttributeNone, &event) != noErr)
        return NO;
    EventHotKeyID hot = {0x424c5443, command};
    OSStatus result = SetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, sizeof hot, &hot);
    if (result == noErr)
        result = SendEventToEventTarget(event, GetApplicationEventTarget());
    ReleaseEvent(event);
    return result == noErr;
}

static void ShortcutProbe(BOOL save) {
    ANPane *panel = A.panes.firstObject;
    [A.prefs setBool:NO forKey:@"fileAlerts"];
    [A.prefs setBool:YES forKey:@"clipboard"];
    [panel act:save ? @"choose:island" : @"choose:notch"];
    [panel act:@"choose:Black"];
    [panel collapse];
    [panel show];
    ANPane *settings = [A make:@"settings" screen:panel.display];
    settings.window.animationBehavior = NSWindowAnimationBehaviorNone;
    settings.window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    settings.state[@"section"] = @"Shortcuts";
    [settings show];
    RegisterShortcuts();
    if (save) {
        [settings act:@"bind:note"];
        NSEvent *e = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
            modifierFlags:NSEventModifierFlagOption timestamp:0 windowNumber:settings.window.windowNumber
            context:nil characters:@"e" charactersIgnoringModifiers:@"e" isARepeat:NO keyCode:kVK_ANSI_E];
        Check(CaptureShortcut(settings, e), "capture the Option-E example in the isolated profile");
    }
    NSDictionary *combo = [A.prefs dictionaryForKey:@"bindings"][@"note"];
    Check([combo[@"code"] intValue] == kVK_ANSI_E && [combo[@"flags"] intValue] == optionKey &&
              [combo[@"display"] isEqual:@"⌥E"], "Option-E is assigned to Quick Notes");
    NSButton *picker = Find(settings, @"choose:shortcutTarget", NSButton.class);
    Check([picker.accessibilityLabel isEqual:save ? @"New Window" : @"Notch or Island"],
          save ? "shortcuts default to New Window" : "panel preference survives a new process");
    CapturePanel(settings, save ? @"v57-shortcuts-window" : @"v57-shortcuts-panel");
    [settings.window orderOut:nil];

    NSUInteger base = A.panes.count;
    Check(ShortcutEvent(2), "the Carbon event reaches the registered Quick Notes handler");
    ANPane *note = A.panes.lastObject;
    if (save) {
        Check(note != settings && !note.overlay && ![panel.state[@"expanded"] boolValue] &&
                  [note.state[@"page"] isEqual:@"note"] && note.window.isVisible,
              "Option-E opens only a detached note while the island stays compact");
        if (note == settings)
            Finish();
    } else {
        Check(A.panes.count == base && [panel.state[@"page"] isEqual:@"note"] &&
                  panel.window.firstResponder == NoteEditor(panel), "panel mode opens Quick Notes in the notch");
        CapturePanel(panel, @"v57-note-panel");
        ShortcutEvent(2);
        Check(![panel.state[@"expanded"] boolValue], "Option-E again collapses the note");
        ShortcutEvent(4);
        Check([panel.state[@"page"] isEqual:@"tray"] && [panel.state[@"expanded"] boolValue],
              "File Tray respects the chosen panel destination");
        ShortcutEvent(1);
        Check([panel.state[@"page"] isEqual:@"home"] && [panel.state[@"expanded"] boolValue],
              "a different shortcut switches pages");
        ShortcutEvent(1);
        Check(![panel.state[@"expanded"] boolValue], "Now Playing toggles closed in the notch");
        [panel.window close];
        ShortcutEvent(2);
        Check(NoteEditor(A.panes.lastObject) && A.panes.count == base, "hidden display falls back to a note window");
        ShortcutEvent(2);
        Check(A.panes.count == base - 1, "second fallback shortcut closes the window");
        Finish();
        return;
    }

    NSTextView *editor = NoteEditor(note);
    Check(note.window.movable && editor && note.window.firstResponder == editor, "detached note can move and type immediately");
    [editor insertText:@"Check the set list" replacementRange:NSMakeRange(0, editor.string.length)];
    NSRect frame = note.window.frame;
    frame.size.width += 64;
    [note resizeNote:frame];
    [note.window setFrameOrigin:NSMakePoint(NSMinX(note.display.visibleFrame) + 120, NSMinY(note.display.visibleFrame) + 100)];
    frame = note.window.frame;
    CapturePanel(note, @"v57-note-window");
    ShortcutEvent(2);
    Check(!note.window.isVisible && A.panes.count == base && ![panel.state[@"expanded"] boolValue],
          "Option-E again closes the note and leaves the island compact");
    ShortcutEvent(2);
    note = A.panes.lastObject;
    Check([NoteEditor(note).string isEqual:@"Check the set list"] && NSEqualRects(note.window.frame, frame) &&
              note.window.firstResponder == NoteEditor(note), "reopening restores the draft, size, position and caret");

    AddFiles(@[ [NSURL fileURLWithPath:@"docs/ROADMAP.md"] ]);
    ShortcutEvent(4);
    ANPane *tray = A.panes.lastObject;
    Check([tray.state[@"kind"] isEqual:@"basket"] && tray.window.movable && tray.window.isVisible &&
              [A.data[@"files"] count] == 1, "File Tray opens the shared floating tray");
    CapturePanel(tray, @"v57-tray-window");
    ShortcutEvent(4);
    Check(!tray.window.isVisible && note.window.isVisible && [A.data[@"files"] count] == 1,
          "closing Tray preserves its contents and the open note");
    ShortcutEvent(1);
    ANPane *player = DetachedPlayer();
    Check(player && player.window.isVisible && [PaneMusic(player)[@"title"] length] &&
              ![panel.state[@"expanded"] boolValue], "Now Playing opens a detached player without expanding the island");
    if (player)
        CapturePanel(player, @"v57-music-window");
    ShortcutEvent(1);
    Check(!DetachedPlayer() && note.window.isVisible, "the music shortcut closes only the player");
    ShortcutEvent(2);
    for (NSNumber *command in @[ @3, @5, @6 ]) {
        NSString *key = settings.state[@"bindings"][command.integerValue - 1][@"key"];
        ShortcutEvent(command.unsignedIntValue);
        Check(A.panes.count == base + 1 && [A.panes.lastObject.state[@"page"] isEqual:key] &&
                  ![panel.state[@"expanded"] boolValue], Format(@"%@ opens in its own window", key).UTF8String);
        ShortcutEvent(command.unsignedIntValue);
        Check(A.panes.count == base, Format(@"%@ closes on repeat", key).UTF8String);
    }
    ShortcutEvent(7);
    Check(A.panes.count == base && !A.data[@"recorder"], "Record Screen bypasses page navigation and is disabled in tests");
    A.locked = YES;
    ShortcutEvent(2);
    A.locked = NO;
    Check(A.panes.count == base && ![panel.state[@"expanded"] boolValue], "locked shortcuts leave all windows alone");
    [panel act:@"page:note"];
    Check(panel.window.firstResponder == NoteEditor(panel), "a normal click still opens Quick Notes in the panel");
    ANPane *manual = [panel popout];
    ShortcutEvent(2);
    Check(!manual.window.isVisible && A.panes.count == base, "manual Detach and the shortcut share one note window");
    [settings show];
    NSMenu *menu = ChoiceMenu(settings, @"shortcutTarget");
    Check([menu itemWithTitle:@"New Window"].state == NSControlStateValueOn, "the menu checks the saved destination");
    [menu performActionForItemAtIndex:1];
    Check(On(@"shortcutInPanel") && [[Find(settings, @"choose:shortcutTarget", NSButton.class) accessibilityLabel]
               isEqual:@"Notch or Island"], "choosing Notch or Island updates the setting");
    [A.prefs synchronize];
    Finish();
}

static void SystemPanelProbe(ANPane *p) {
    [A.prefs setBool:NO forKey:@"accessories"];
    [A.prefs setBool:NO forKey:@"bluetooth"];
    [A.prefs setBool:YES forKey:@"clipboard"];
    NSPasteboard *board = NSPasteboard.pasteboardWithUniqueName;
    for (NSString *file in @[ @"Screenshot 2026-12-28 at 14.34.38.png", @"Screenshot 2026-12-28 at 14.36.02.png" ]) {
        [board clearContents];
        [board writeObjects:@[ [NSURL fileURLWithPath:[@"/tmp" stringByAppendingPathComponent:file]] ]];
        TestClip(board);
    }
    [board releaseGlobally];
    for (NSString *style in @[ @"round", @"soft" ]) {
        if ([style isEqual:@"soft"])
            [p act:@"toggle:roundCorners"];
        [p act:@"page:clips"];
        NSView *list = p.scroll.documentView;
        NSView *row = list.subviews.firstObject;
        Check(list.subviews.count == 2 && NSHeight(row.frame) == 38 && NSHeight(list.frame) == 76 &&
                  NSMaxY(row.frame) == NSMinY([list.subviews.lastObject frame]),
              "the Clipboard rows have a compact, continuous hit area");
        [row mouseEntered:WidgetHover(row, NSEventTypeMouseEntered)];
        CapturePanel(p, Format(@"v57-%@-clipboard", style));
        [row mouseExited:WidgetHover(row, NSEventTypeMouseExited)];
    }
    [p act:@"page:stats"];
    UpdateAccessories(@[]);
    CapturePanel(p, @"v57-system-empty");
    CGFloat empty = NSHeight(p.window.frame);
    NSArray *metrics = A.data[@"stats"];
    BOOL valid = metrics.count == 3;
    for (NSDictionary *sample in metrics)
        valid &= sample[@"fraction"] && [sample[@"fraction"] doubleValue] >= 0 &&
                 [sample[@"fraction"] doubleValue] <= 1;
    Check(valid, "real hardware readings provide bounded gauge values");
    UpdateAccessories(AccessoryLevels());
    CapturePanel(p, @"v57-system");
    ANReading *cpu = nil;
    for (NSView *v in p.container.subviews)
        if ([v isKindOfClass:ANReading.class] && [(ANReading *)v index] == 0)
            cpu = (ANReading *)v;
    NSMutableDictionary *updated = [metrics.firstObject mutableCopy];
    updated[@"fraction"] = @.75;
    updated[@"value"] = @"75.0%";
    A.data[@"stats"] = @[ updated, metrics[1], metrics[2] ];
    [A tick];
    Check(cpu.superview == p.container && [cpu.accessibilityLabel containsString:@"75.0%"] &&
              [cpu.sample[@"fraction"] doubleValue] == .75, "the gauge and number refresh together in place");
    CapturePanel(p, @"v57-system-sample");
    A.data[@"stats"] = metrics;
    [A tick];
    NSArray *testDevices = @[
        @{@"type":@"Keyboard", @"name":@"Keyboard", @"level":@20, @"id":@"keyboard"},
        @{@"type":@"Mouse", @"name":@"Mouse", @"level":@10, @"id":@"mouse"}
    ];
    UpdateAccessories(testDevices);
    [p act:@"toggle:roundCorners"];
    Check(NSHeight(p.window.frame) == empty + 56, "two accessories add exactly one row");
    CapturePanel(p, @"v57-system-low");
    NSMutableArray *many = testDevices.mutableCopy;
    for (int i = 0; i < 5; i++)
        [many addObject:@{@"type":@"Bluetooth device", @"name": i ? @"Headphones" : @"Trackpad",
                          @"level":@(i * 25), @"id":Format(@"fixture-%d", i)}];
    UpdateAccessories(many);
    Check(NSHeight(p.window.frame) == empty + 3 * 56 &&
              NSHeight([p.scroll.documentView frame]) > NSHeight(p.scroll.frame),
          "more than six devices fit in a scrollable area");
    UpdateAccessories(@[]);
    Check(NSHeight(p.window.frame) == empty, "disconnecting removes the device rows");
}
static void CompactCoverProbe(void) {
    ANPane *panel = A.panes.firstObject;
    A.data[@"asks"] = A.data[@"working"] = @0;
    [A.prefs setBool:NO forKey:@"tracks"];
    A.data[@"music"] = @{@"title":@"Late Night Transit", @"artist":@"Studio session",
                        @"playing":@NO, @"duration":@240, @"elapsed":@4};
    A.art = [NSImage imageNamed:@"Surface"];
    Check(A.art != nil, "compact art uses the bundled surface");
    [panel act:@"choose:Black"];
    ApplyLyrics(PlaybackKey(), @"[00:12.00] First line\n[00:20.00] Second line\n[00:26.00] Third line", @"");
    for (NSString *style in @[ @"soft", @"round" ]) {
        if ([style isEqual:@"round"])
            [panel act:@"toggle:roundCorners"];
        for (NSString *mode in @[ @"island", @"notch" ]) {
            [panel act:Format(@"choose:%@", mode)];
            [panel collapse];
            [panel show];
            CapturePanel(panel, Format(@"v57-%@-%@-small", style, mode));
        }
        [panel act:@"choose:island"];
        [panel act:@"page:home"];
        CapturePanel(panel, Format(@"v57-%@-large", style));
        ANPane *player = [panel popout];
        // WindowServer can add fractional edge pixels to a detached window.
        // Assert its geometry independently, then compare the actual canvas.
        NSSize expected = NSMakeSize(432, 190);
        Check(NSEqualSizes(player.window.frame.size, expected) &&
                  NSEqualSizes(player.canvas.bounds.size, expected),
              "detached player and content keep the same dimensions in both corner styles");
        CapturePanelImage(player, Format(@"v57-%@-player", style), NO);
        [player.window close];
        [panel act:@"page:home"];
        [panel act:@"karaoke"];
        [panel collapse];
        CapturePanel(panel, Format(@"v57-%@-karaoke", style));
        [panel act:@"page:home"];
        [panel act:@"karaoke"];
    }
    [panel collapse];
    A.art = nil;
    NSImage *inset = [NSImage imageWithSize:NSMakeSize(64, 64) flipped:NO drawingHandler:^BOOL(NSRect r) {
        [NSColor.whiteColor setFill];
        NSRectFill(NSMakeRect(8, 5, 44, 44));
        return YES;
    }];
    for (NSString *site in @[ @"youtube", @"spotify", @"apple music", @"favicon", @"browser" ]) {
        NSMutableDictionary *item = [@{@"title":@"Design session", @"app":site, @"playing":@NO} mutableCopy];
        if ([site isEqual:@"favicon"])
            item[@"favicon"] = inset;
        if ([site isEqual:@"browser"])
            item[@"bundle"] = @"com.apple.Safari";
        A.data[@"music"] = item;
        [panel render];
        CapturePanel(panel, Format(@"v57-icon-%@", [site componentsSeparatedByString:@" "].firstObject));
    }
    SystemPanelProbe(panel);
    Finish();
}

static void TrayProbe(void) {
    ANPane *p = A.panes.firstObject;
    [A.prefs setBool:NO forKey:@"motion"];
    [A.prefs setBool:NO forKey:@"fileAlerts"];
    [A.prefs setBool:NO forKey:@"dense"];
    [p act:@"page:tray"];
    [p show];
    Check(Find(p, @"basket", NSButton.class) && Find(p, @"add", NSButton.class), "Add and Detach remain available");
    NSButton *detach = Find(p, @"basket", NSButton.class);
    Check(NSWidth(detach.frame) == 32 && NSHeight(detach.frame) == 32 &&
        [detach.toolTip isEqual:@"Detach"], "Tray uses the shared icon-only Detach control");
    CapturePanel(p, @"v54-tray");
    [p act:@"toggle:dense"];
    CapturePanel(p, @"v54-tray-small");
    [p act:@"toggle:dense"];
    [p act:@"basket"];
    ANPane *basket = A.panes.lastObject;
    CapturePanel(basket, @"v54-basket");
    ANTestDrop *drop = [ANTestDrop new];
    NSPasteboard *board = NSPasteboard.pasteboardWithUniqueName;
    drop.draggingPasteboard = board;
    [board clearContents];
    [board setString:@"Private item" forType:NSPasteboardTypeString];
    [board setString:@"1" forType:@"org.nspasteboard.ConcealedType"];
    Check(!TrayAccepts(board) && !TrayDrop(board), "Tray ignores concealed text");
    for (NSString *value in @[ @"Design notes", @"https://example.org/preview" ]) {
        [board clearContents];
        NSString *type = [value hasPrefix:@"https:"] ? NSPasteboardTypeURL : NSPasteboardTypeString;
        [board setString:value forType:type];
        Check([(id)basket.canvas draggingEntered:(id)drop] == NSDragOperationCopy &&
              [(id)basket.canvas performDragOperation:(id)drop], "floating Tray accepts a dropped text or link");
        NSDictionary *item = [A.data[@"files"] lastObject];
        if (!item) {
            Finish();
            return;
        }
        [board clearContents];
        [board writeObjects:@[ TrayContent(item) ]];
        Check([[board stringForType:type] isEqual:value], "dragging back out preserves type and value");
        TrayDrop(board);
    }
    [board releaseGlobally];
    AddFiles(@[ [NSURL fileURLWithPath:@"docs/ROADMAP.md"] ]);
    Check([A.data[@"files"] count] == 3 && [[A.prefs arrayForKey:@"files"] count] == 1,
          "deduplication and file-only persistence for mixed Tray contents");
    [p act:@"page:tray"];
    CapturePanel(p, @"v54-filled");
    [p act:@"clearTray"];
    Check(![A.data[@"files"] count], "clearing Tray removes references");
    [basket.window close];
    [p act:@"page:home"];
    [p act:@"pin"];
    WebMedia(@{@"title":@"Game highlights", @"artist":@"Sports desk", @"app":@"WebKit",
        @"site":@"www.youtube.com", @"mediaID":@"game", @"element":@"video",
        @"playing":@YES, @"duration":@300, @"elapsed":@44, @"sourceCount":@2});
    NSTextField *label = Find(p, @"muted", NSTextField.class);
    NSButton *button = Find(p, @"switchSource", NSButton.class);
    CGFloat end = NSMinX(label.frame) + 2 + [label.stringValue sizeWithAttributes:@{NSFontAttributeName:label.font}].width;
    Check(button && NSMinX(button.frame) >= end && NSMinX(button.frame) - end < 6 &&
          fabs(NSMidY(label.frame) - NSMidY(button.frame)) <= 1, "chevron follows the rendered source label");
    CapturePanel(p, @"v54-short");
    WebMedia(@{@"title":@"Game highlights", @"artist":@"The Lakeside broadcast media team and commentary crew",
        @"app":@"WebKit", @"site":@"www.youtube.com", @"mediaID":@"game", @"element":@"video",
        @"playing":@YES, @"duration":@300, @"elapsed":@44, @"sourceCount":@2});
    button = Find(p, @"switchSource", NSButton.class);
    Check(button && NSMaxX(button.frame) <= 412 && NSMaxX(button.frame) >= 408 && NSWidth(button.frame) >= 26,
          "long source labels keep a complete, reachable button inside the trailing margin");
    CapturePanel(p, @"v54-long");
    Finish();
}
static void IntroProbe(void) {
    ANPane *p = A.panes.firstObject;
    [A.prefs setBool:NO forKey:@"tracks"];
    [A.prefs setBool:NO forKey:@"motion"];
    A.data[@"asks"] = A.data[@"working"] = @0;
    [p act:@"page:home"];
    [p show];
    WebMedia(@{@"title":@"The Listening Room", @"artist":@"Studio session", @"site":@"music.youtube.com",
               @"mediaID":@"intro", @"playing":@YES, @"duration":@240, @"elapsed":@4});
    A.art = [NSImage imageNamed:@"Surface"];
    ApplyLyrics(PlaybackKey(), @"[00:12.00] First line\n[00:20.00] Second line\n[00:26.00] Third line\n"
                              @"[00:31.00] Fourth line\n[00:34.00] Final line", @"");
    [p act:@"karaoke"];
    for (int compact = 0; compact <= 1; compact++) {
        if (compact)
            [p collapse];
        [p.window display];
        NSArray *rows = [p.lyricView.documentView subviews];
        NSView *first = At(rows, 0), *third = At(rows, 2);
        Check(first && [p.lyricView.identifier isEqual:@"0"] && NSMinY(first.frame) <= 6 &&
              first.alphaValue > .95 && fabs(p.lyricView.contentView.bounds.origin.y) < 1,
              compact ? "compact karaoke begins on line one during intro" : "expanded lyrics start at top during intro");
        Check(third && NSMaxY(third.frame) <= p.lyricView.contentSize.height,
              "three short lines fit before the first timestamp");
        CapturePanel(p, compact ? @"v54-intro-small" : @"v54-intro");
    }
    Check([[p value:@"music.elapsed"] intValue] == 4, "previewing the first line does not seek");
    Seek(26.1 / 240);
    Check([p.lyricView.identifier isEqual:@"2"] && p.lyricView.contentView.bounds.origin.y > 0,
          "the current line scrolls after the intro");
    Seek(.2);
    Check([p.lyricView.identifier isEqual:@"4"] && NSMaxY(p.lyricView.contentView.bounds) <=
          NSHeight([p.lyricView.documentView frame]) + 1, "the last line remains in view");
    Seek(0);
    Check([p.lyricView.identifier isEqual:@"0"] && p.lyricView.contentView.bounds.origin.y == 0,
          "returning to the intro resets the scroll position");
    Finish();
}

// Network opt-in, public metadata and images only.
static void WaitForShelf(ANPane *p, NSString *tab, int tries, void (^done)(void)) {
    NSDictionary *item = [p.state[@"rows"] firstObject];
    BOOL ready = [p.state[@"shelf"] isEqual:tab] && [item[@"image"] length] && RowImage(item[@"image"]);
    for (NSUInteger i = 1; ready && i < MIN(4, [p.state[@"rows"] count]) && tries > 65; i++) {
        NSString *url = p.state[@"rows"][i][@"image"];
        if (url.length && !RowImage(url))
            ready = NO;
    }
    if (ready) {
        done();
        return;
    }
    if (tries <= 0) {
        Check(NO, Format(@"%@ displays public results with images", tab).UTF8String);
        Finish();
        return;
    }
    Later(.15, ^{ WaitForShelf(p, tab, tries - 1, done); });
}
static void GroupProbe(void) {
    ANPane *p = A.panes.firstObject;
    [A.prefs setBool:NO forKey:@"motion"];
    [A.prefs setObject:@[] forKey:@"Artists"];
    [A.prefs setObject:@[] forKey:@"Albums"];
    A.data[@"catalogCheck"] = @YES;
    [p act:@"find:youtube"];
    [p show];
    [p act:@"musicSearch" input:@"Saosin"];
    [p act:@"shelf:Albums"];
    [p act:@"shelf:Artists"];
    [p act:@"shelf:Liked"];
    Check([p.fields[@"musicSearch"] isEqual:@"Saosin"] && ![p.state[@"rows"] count],
          "Liked stays local while catalog queries run");
    [p act:@"shelf:Artists"];
    WaitForShelf(p, @"Artists", 95, ^{
        NSDictionary *artist = [p.state[@"rows"] firstObject];
        Check([artist[@"title"] caseInsensitiveCompare:@"Saosin"] == NSOrderedSame &&
              [artist[@"browseID"] hasPrefix:@"UC"] && [p.fields[@"musicSearch"] isEqual:@"Saosin"],
              "Artists shows an actual artist with a profile photo and the retained search");
        [p act:@"library:save:0"];
        Check([p.state[@"rows"][0][@"saved"] boolValue], "a search result can be followed");
        CapturePanel(p, @"v54-artists");
        [p act:@"library:play:0"];
        WaitForShelf(p, @"Songs", 95, ^{
            Check([p.state[@"rows"] count] && [p.state[@"rows"][0][@"video"] length],
                  "opening an artist displays songs");
            [p act:@"shelf:Albums"];
            WaitForShelf(p, @"Albums", 95, ^{
                NSDictionary *album = [p.state[@"rows"] firstObject];
                Check([album[@"group"] isEqual:@"Albums"] && [album[@"browseID"] length] &&
                      ![album[@"image"] isEqual:artist[@"image"]] && [p.fields[@"musicSearch"] isEqual:@"Saosin"],
                      "Albums has its own artwork and result type");
                [p act:@"library:save:0"];
                CapturePanel(p, @"v54-albums");
                [p act:@"library:play:0"];
                WaitForShelf(p, @"Songs", 95, ^{
                    Check([p.state[@"rows"] count] > 1 &&
                          [p.state[@"rows"][0][@"album"] isEqual:album[@"title"]] &&
                          [p.state[@"rows"][0][@"image"] isEqual:album[@"image"]],
                          "the album opens its actual track list and retains the cover");
                    CapturePanel(p, @"v54-tracks");
                    [p.fields removeObjectForKey:@"musicSearch"];
                    FilterMusicOnEdit(p);
                    [p act:@"shelf:Albums"];
                    Check([p.state[@"rows"] count] == 1 && [p.state[@"rows"][0][@"image"] isEqual:album[@"image"]],
                          "saved albums retain artwork after clearing search");
                    [p act:@"shelf:Artists"];
                    Check([p.state[@"rows"] count] == 1 && [p.state[@"rows"][0][@"image"] isEqual:artist[@"image"]],
                          "followed artists retain profile images after clearing search");
                    [p act:@"library:save:0"];
                    Check(![p.state[@"rows"] count], "unfollowing removes the saved profile");
                    [A.prefs setObject:@[ @"Saosin" ] forKey:@"Artists"];
                    [p render];
                    WaitForShelf(p, @"Artists", 95, ^{
                        Check([p.state[@"rows"][0][@"browseID"] isEqual:artist[@"browseID"]],
                              "previous name-only follows receive exact-match profile artwork");
                        Finish();
                    });
                });
            });
        });
    });
}

// A custom local scheme exercises the same compiled WebKit rules while
// every allowed response is satisfied by the test itself.
@interface ANAdRequestProbe : NSObject <WKURLSchemeHandler>
@property NSMutableArray *paths;
@end
@implementation ANAdRequestProbe
- (void)webView:(WKWebView *)web startURLSchemeTask:(id<WKURLSchemeTask>)task {
    NSURL *url = task.request.URL;
    [_paths addObject:url.path];
    NSData *data = [@"OK" dataUsingEncoding:NSUTF8StringEncoding];
    [task didReceiveResponse:[[NSURLResponse alloc] initWithURL:url MIMEType:@"text/plain"
                                        expectedContentLength:data.length textEncodingName:@"utf-8"]];
    [task didReceiveData:data];
    [task didFinish];
}
- (void)webView:(WKWebView *)web stopURLSchemeTask:(id<WKURLSchemeTask>)task {}
@end
static void CheckUpdate(int tries) {
    if ([A.prefs objectForKey:@"musicAdRules.date"] || tries == 0) {
        NSArray *rules = [A.prefs arrayForKey:@"musicAdRules.v1"];
        Check(rules.count > 2 && [rules containsObject:@"||youtube.com/pagead/"],
              "automatic EasyList refresh stored relevant ad rules from the live feed");
        Finish();
        return;
    }
    Later(.2, ^{ CheckUpdate(tries - 1); });
}
static void FilterProbe(BOOL online) {
    [A.prefs removeObjectForKey:@"musicAdRules.date"];
    [A.prefs removeObjectForKey:@"musicAdRules.v1"];
    NSArray *rules = MusicAdRules(@"[Adblock Plus 2.0]\n||youtube.com/watch^\n||youtube.com/youtubei/v1/player\n"
        @"||doubleclick.net^\n||youtube.com/pagead/\n||youtube.com/pagead/.*\n##div\n@@script\n"
        @"||googlevideo.com^\n||other.example^\n||youtube.com/adsense/../watch$script");
    Check(rules.count == 2 && !MusicAdRules(@"broken\n||doubleclick.net^\n||youtube.com/pagead/"),
          "the filter accepts only literal ad requests and rejects invalid updates");
    [[NSBundle bundleWithPath:@"/System/Library/Frameworks/WebKit.framework"] load];
    WKWebViewConfiguration *cfg = [NSClassFromString(@"WKWebViewConfiguration") new];
    cfg.websiteDataStore = [NSClassFromString(@"WKWebsiteDataStore") nonPersistentDataStore];
    ANAdRequestProbe *sink = [ANAdRequestProbe new];
    sink.paths = [NSMutableArray array];
    [cfg setURLSchemeHandler:sink forURLScheme:@"blotchprobe"];
    WKWebView *web = [[NSClassFromString(@"WKWebView") alloc] initWithFrame:NSMakeRect(0, 0, 300, 120)
                                                                configuration:cfg];
    WKUserContentController *controller = web.configuration.userContentController;
    ApplyMusicFilter(controller, ^(BOOL active) {
        Check(active, "WebKit compiles the built-in rules without waiting for the network");
        NSString *test = @"<img src='blotchprobe://music.youtube.com/pagead/test'>"
                          "<img src='blotchprobe://www.youtube.com/youtubei/v1/player/ad_break'>"
                          "<img src='blotchprobe://ads.doubleclick.net/campaign'>"
                          "<img src='blotchprobe://music.youtube.com/youtubei/v1/player'>"
                          "<img src='blotchprobe://music.youtube.com/watch'>"
                          "<img src='blotchprobe://music.youtube.com.example/pagead/other'>";
        [web loadHTMLString:test baseURL:nil];
        Later(1.4, ^{
            NSArray *allowed = sink.paths.copy;
            Check([allowed containsObject:@"/youtubei/v1/player"] && [allowed containsObject:@"/watch"] &&
                  [allowed containsObject:@"/pagead/other"], "ordinary playback paths and unrelated hosts pass");
            Check(allowed.count == 3 && ![allowed containsObject:@"/campaign"] &&
                  ![allowed containsObject:@"/pagead/test"] && ![allowed containsObject:@"/youtubei/v1/player/ad_break"],
                  "WebKit blocks test ad paths and subdomains before a request leaves the player");
            if (online) {
                CheckUpdate(145);
                return;
            }
            [A.prefs setBool:NO forKey:@"blockMusicAds"];
            ApplyMusicFilter(controller, ^(BOOL enabled) {
                Check(!enabled, "the filter switch removes the rules");
                [web loadHTMLString:@"<img src='blotchprobe://music.youtube.com/pagead/off'>" baseURL:nil];
                Later(.8, ^{
                    Check(web && [sink.paths containsObject:@"/pagead/off"] && ![A.prefs objectForKey:@"musicAdRules.date"],
                          "disabling the filter restores the request, with no offline update traffic");
                    Finish();
                });
            });
        });
    });
}

// Change sensor readings upstream of the notice queue. This never switches
// audio devices, toggles Wi-Fi, locks the Mac or reads the general clipboard.
static void ClearEvents(void) {
    [A.notices removeAllObjects];
    [A advanceNotices];
}
static NSDictionary *Device(NSString *name, int level) {
    return @{@"id": name, @"name": name, @"type": name, @"level": @(level)};
}
static BOOL HasEvent(NSString *title, NSString *text) {
    return [A.data[@"noticeHead"] isEqual:title] && [A.data[@"notice"] containsString:text];
}
static void ActivityProbe(void) {
    ANPane *p = A.panes.firstObject;
    BOOL notch = [NSProcessInfo.processInfo.arguments containsObject:@"--notch"];
    NSString *mode = notch ? @"notch" : @"island";
    [p act:Format(@"choose:%@", mode)];
    [p act:@"choose:Black"];
    A.data[@"working"] = A.data[@"asks"] = @0;
    A.data[@"music"] = @{};
    [p collapse];
    ANPane *settings = [A make:@"settings" screen:p.display];
    [settings show];
    [settings act:@"section:Activities"];
    NSArray *keys = @[
        @"tracks", @"headphones", @"hud", @"brightness", @"caps", @"mic", @"battery", @"accessories",
        @"bluetooth", @"drives", @"wifi", @"network", @"fileAlerts", @"downloads", @"clipAlerts", @"appRemoval",
        @"unlock", @"cpuAlert", @"clockAlerts", @"builds", @"vpn", @"recording", @"trayReopen", @"lyricStrip",
        @"displayAlerts", @"paired"
    ];
    for (NSString *key in keys) {
        NSString *target = Format(@"toggle:%@", key);
        BOOL before = On(key);
        [(NSButton *)Child(settings.scroll.documentView, target) performClick:nil];
        BOOL changed = On(key) != before;
        if (!On(key))
            [(NSButton *)Child(settings.scroll.documentView, target) performClick:nil];
        Check(changed && On(key), Format(@"%@ activity switch reaches its preference", key).UTF8String);
    }
    [settings act:@"section:Agents"];
    CapturePanel(settings, @"v55-agents");
    for (NSString *client in @[ @"Claude Code", @"Codex", @"Grok Build", @"Antigravity" ]) {
        [settings.state removeObjectForKey:@"testSetup"];
        [(NSButton *)Child(settings.container, Format(@"setup:ask:%@", client)) performClick:nil];
        NSString *command = settings.state[@"testSetup"];
        Check([command containsString:@"mcp add"] && [command containsString:@"BlotchAgent"] &&
              [command containsString:client], Format(@"%@ setup command links this build", client).UTF8String);
        [(NSButton *)Child(settings.container, Format(@"setup:hook:%@", client)) performClick:nil];
        NSData *json = [settings.state[@"testSetup"] dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary *config = json ? [NSJSONSerialization JSONObjectWithData:json options:0 error:nil] : nil;
        BOOL agy = [client isEqual:@"Antigravity"];
        NSDictionary *hooks = config[agy ? @"blotch" : @"hooks"];
        BOOL approvals = [client isEqual:@"Codex"] || [client isEqual:@"Claude Code"];
        Check(hooks[agy ? @"PreInvocation" : @"UserPromptSubmit"] && hooks[@"Stop"] &&
              (hooks[@"PermissionRequest"] != nil) == approvals, Format(@"%@ hook capabilities", client).UTF8String);
    }
    [settings collapse];
    ClearEvents();
    UpdateAccessories(@[ Device(@"Keyboard", 55), Device(@"Mouse", 92) ]);
    Check(!A.notices.count && [[A.data[@"deviceLevels"] valueForKey:@"level"] containsObject:@55], "first normal sample is silent");
    UpdateAccessories(@[ Device(@"Keyboard", 20), Device(@"Mouse", 10) ]);
    Check(A.notices.count == 2 && HasEvent(@"Low battery", @"Keyboard") && [A.data[@"batteryLevel"] intValue] == 20,
          "simultaneous low accessories keep independent readings");
    CapturePanel(p, Format(@"v55-%@-low", mode));
    [p act:@"hover"];
    Check([p.state[@"page"] isEqual:@"stats"], "hover on accessory opens System");
    [p collapse];
    UpdateAccessories(@[ Device(@"Keyboard", 19), Device(@"Mouse", 9) ]);
    Check(A.notices.count == 2, "same bands do not add alerts");
    UpdateVolume(.5, NO);
    Check(HasEvent(@"Volume", @"50%") && A.notices.count == 3, "volume takes priority without deleting batteries");
    for (NSDictionary *row in A.notices)
        if ([row[@"accessory"] isEqual:@"Keyboard"])
            Check(!row[@"displayUntil"] && [row[@"timeLeft"] doubleValue] > 0, "preemption preserves battery reading time");
    // Expire the leading items as if the HUD and first warning had run their course.
    for (NSMutableDictionary *row in A.notices)
        if (!row[@"accessory"] || [row[@"accessory"] isEqual:@"Keyboard"])
            row[@"end"] = @0;
    [A advanceNotices];
    Check(HasEvent(@"Low battery", @"Mouse") && [A.data[@"batteryLevel"] intValue] == 10,
          "second device keeps critical color and caption");
    CapturePanel(p, Format(@"v55-%@-critical", mode));
    [p act:@"open"];
    Check([p.state[@"page"] isEqual:@"stats"], "click on battery reaches System");
    CapturePanel(p, Format(@"v55-%@-devices", mode));
    [p collapse];
    UpdateAccessories(@[ Device(@"Keyboard", 10), Device(@"Mouse", 85) ]);
    Check(A.notices.count == 1 && HasEvent(@"Low battery", @"Keyboard"), "recovery clears waiting warning and 10% alerts once");
    ClearEvents();
    UpdateAccessories(@[ Device(@"Keyboard", 9), Device(@"Mouse", 83) ]);
    Check(!A.notices.count, "critical reading does not repeat");
    UpdateAccessories(@[ Device(@"Keyboard", 90), Device(@"Mouse", 83) ]);
    UpdateAccessories(@[ Device(@"Keyboard", 20), Device(@"Mouse", 83) ]);
    Check(HasEvent(@"Low battery", @"20%"), "charging re-arms the next low crossing");
    [p act:@"toggle:accessories"];
    UpdateAccessories(@[ Device(@"Keyboard", 8) ]);
    Check(!A.notices.count, "disabling accessories cancels its pending alerts");
    [p act:@"toggle:accessories"];
    UpdateAccessories(@[ Device(@"Keyboard", 8) ]);
    Check(HasEvent(@"Low battery", @"8%"), "already low device alerts on re-enable");
    ClearEvents();
    UpdateAccessories(@[]);
    Check(HasEvent(@"Disconnected", @"Keyboard"), "HID disconnect still works without broad Bluetooth access");
    UpdateAccessories(@[ Device(@"Mouse", 92) ]);
    Check(HasEvent(@"Connected", @"Mouse"), "HID connection passes through the input setting");
    A.data[@"pairedAccess"] = @YES;
    ClearEvents();
    UpdatePairedDevices(@{});
    UpdateAccessories(@[]);
    Check(!A.notices.count, "paired source suppresses duplicate input notices");
    UpdatePairedDevices(@{@"test": @"Headset"});
    Check(HasEvent(@"Bluetooth", @"Headset connected"), "paired device connection");
    UpdatePairedDevices(@{});
    Check(HasEvent(@"Bluetooth", @"Headset disconnected"), "paired device disconnect");

    for (NSArray *pair in @[ @[@"caps", @"Caps Lock"], @[@"mic", @"Input device"], @[@"builds", @"Xcode"], @[@"vpn", @"VPN"] ]) {
        NSString *key = pair[0];
        ClearEvents();
        UpdateActivityState(key, NO);
        BOOL quiet = !A.notices.count;
        UpdateActivityState(key, YES);
        NSString *first = A.data[@"notice"];
        BOOL rose = [A.data[@"noticeHead"] isEqual:pair[1]];
        ClearEvents();
        UpdateActivityState(key, YES);
        quiet &= !A.notices.count;
        UpdateActivityState(key, NO);
        Check(quiet && rose && [A.data[@"noticeHead"] isEqual:pair[1]] && ![A.data[@"notice"] isEqual:first],
              Format(@"%@ detects both transitions without repeating", key).UTF8String);
        ClearEvents();
        [p act:Format(@"toggle:%@", key)];
        UpdateActivityState(key, YES);
        [p act:Format(@"toggle:%@", key)];
        UpdateActivityState(key, NO);
        Check(!A.notices.count, "disabled sensor and its new baseline stay quiet");
    }
    UpdateOutputDevice(1, @"Speakers");
    UpdateOutputDevice(2, @"Headphones");
    Check(HasEvent(@"Audio output", @"Headphones"), "output route changed");
    UpdateVolume(.8, YES);
    Check(HasEvent(@"Volume", @"Muted"), "mute state");
    UpdateBrightness(@1, .5);
    UpdateBrightness(@2, .8);
    Check(HasEvent(@"Volume", @"Muted"), "separate display baselines are quiet");
    UpdateBrightness(@1, .75);
    Check(HasEvent(@"Brightness", @"75%"), "display brightness changed");
    UpdatePower(22, NO, NO);
    UpdatePower(20, NO, NO);
    Check(HasEvent(@"Battery", @"20%"), "Mac battery low crossing");
    UpdatePower(10, NO, NO);
    Check(HasEvent(@"Battery", @"10%"), "Mac battery critical crossing");
    UpdatePower(36, YES, YES);
    Check(HasEvent(@"Battery", @"Charging"), "Mac power source change");
    UpdatePower(100, YES, NO);
    Check(HasEvent(@"Battery", @"Battery full"), "Mac battery full crossing");
    UpdateNetwork(YES, YES);
    UpdateNetwork(YES, NO);
    Check(HasEvent(@"Wi-Fi", @"inactive"), "route switched away from Wi-Fi");
    UpdateNetwork(NO, NO);
    Check(HasEvent(@"Network", @"Offline"), "network loss");
    UpdateNetwork(YES, YES);
    Check(HasEvent(@"Network", @"Back online"), "reconnection wins over a simultaneous Wi-Fi change");
    UpdateDisplayCount(1);
    UpdateDisplayCount(2);
    Check(HasEvent(@"Displays", @"connected"), "display attached");
    UpdateDisplayCount(1);
    Check(HasEvent(@"Displays", @"disconnected"), "display detached");
    StartActivities();
    for (NSString *name in @[ NSWorkspaceDidMountNotification, NSWorkspaceDidUnmountNotification ]) {
        [NSWorkspace.sharedWorkspace.notificationCenter postNotificationName:name object:nil
            userInfo:@{NSWorkspaceVolumeURLKey:[NSURL fileURLWithPath:@"/Volumes/Probe"]}];
        Check(HasEvent(@"External drive", [name isEqual:NSWorkspaceDidMountNotification] ? @"mounted" : @"ejected"),
              "workspace volume event reached HUD");
    }
    ClearEvents();
    for (int i=0; i<24; i++)
        SampleCPUAlert(93);
    Check(!A.notices.count, "short CPU peaks stay quiet");
    SampleCPUAlert(93);
    Check(HasEvent(@"CPU", @"90%"), "25 consecutive high CPU samples");
    ClearEvents();
    SampleCPUAlert(94);
    Check(!A.notices.count, "CPU does not repeat while load stays high");
    SampleCPUAlert(5);
    [A screenLock:[NSNotification notificationWithName:@"com.apple.screenIsLocked" object:nil]];
    UpdateVolume(.2, NO);
    Check(!A.notices.count && A.locked, "lock discards notifications");
    [A screenLock:[NSNotification notificationWithName:@"com.apple.screenIsUnlocked" object:nil]];
    p = A.panes.firstObject;
    Check(HasEvent(@"Screen", @"Unlocked"), "unlock returns to a visible panel");
    ClearEvents();
    [A.prefs setBool:YES forKey:@"clipboard"];
    NSPasteboard *board = NSPasteboard.pasteboardWithUniqueName;
    [board clearContents];
    [board setString:@"Only a test" forType:NSPasteboardTypeString];
    TestClip(board);
    [board releaseGlobally];
    Check(HasEvent(@"Clipboard", @"1 clip"), "private clipboard count");
    [p act:@"open"];
    Check([p.state[@"page"] isEqual:@"clips"], "clipboard notice opens history");
    [p collapse];
    AddFiles(@[NSBundle.mainBundle.executableURL]);
    Check(HasEvent(@"File Tray", @"1 item"), "adding a file posts a Tray notice");
    ANPane *tray = [A make:@"basket" screen:p.display];
    [tray show];
    [tray collapse];
    Check(HasEvent(@"File Tray", @"Reopen"), "closing nonempty Tray offers reopen");
    [p act:@"open"];
    Check([p.state[@"page"] isEqual:@"tray"], "Tray notice opens Tray");
    [p collapse];
    ClearEvents();
    EmbeddedMedia(@{@"title": @"Test signal", @"app": @"Local", @"playing": @YES, @"embedded": @YES});
    Check(HasEvent(@"Local", @"Test signal"), "source change posts Now Playing");
    EmbeddedMedia(nil);
    ClearEvents();
    [A.prefs setInteger:1 forKey:@"deadline"];
    SampleServices();
    Check(HasEvent(@"Timer", @"Time") && ![A.prefs integerForKey:@"deadline"] && On(@"clockAlerts"),
          "timer completion clears the deadline, sound suppressed in test");
    [p act:@"open"];
    Check([p.state[@"page"] isEqual:@"focus"], "timer opens Focus");
    [p collapse];
    ClearEvents();
    for (NSString *key in @[ @"working", @"asks", @"remaining", @"downloads" ]) {
        A.data[key] = [key isEqual:@"downloads"] ? (id)@[ @{@"name": @"Check", @"size": @"1 MB"} ] : @1;
        [A advanceNotices];
        [p act:@"open"];
        NSString *page = [key isEqual:@"remaining"] ? @"focus" : [key isEqual:@"downloads"] ? @"downloads" : @"work";
        Check([p.state[@"page"] isEqual:page], Format(@"%@ still opens its page after the alert expires", key).UTF8String);
        [A.data removeObjectForKey:key];
        [p collapse];
    }
    // Use a private empty .app directory, never an installed application.
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSString *dummy = [root stringByAppendingPathComponent:@"Sample.app"];
    [fm createDirectoryAtPath:dummy withIntermediateDirectories:YES attributes:nil error:nil];
    WatchApplications(root);
    Later(.45, ^{
        [fm removeItemAtPath:dummy error:nil];
        Later(3.5, ^{
            Check(HasEvent(@"Applications", @"Sample removed"), "actual removal of temporary .app detected");
            [fm removeItemAtPath:root error:nil];
            ClearEvents();
            DownloadCheck(A.panes.firstObject);
        });
    });
}

static void PowerProbe(void) {
    ANPane *p = A.panes.firstObject;
    [p.window orderFrontRegardless];
    A.data[@"working"] = A.data[@"asks"] = @0;
    [A.data removeObjectForKey:@"music"];
    [A.prefs setBool:NO forKey:@"agentOptIn"];
    [A.prefs setBool:NO forKey:@"unlock"];
    ClearEvents();
    for (NSString *shape in @[ @"notch", @"island" ]) {
        [p act:Format(@"choose:%@", shape)];
        [p collapse];
        ServiceAction(p, @"startClock", @"1500");
        int rebuilt = 0;
        uint64_t began = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID);
        for (int i = 0; i < 60; ++i) {
            @autoreleasepool {
                [A.prefs setInteger:(NSInteger)NSDate.date.timeIntervalSince1970 + 1499 - i forKey:@"deadline"];
                NSView *before = p.container;
                [A tick];
                rebuilt += p.container != before;
            }
        }
        printf("Timer %s: %d rebuilds / 60 updates, CPU %.2f ms\n", shape.UTF8String, rebuilt,
               (clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - began) / 1e6);
        Check(rebuilt == 0, "compact timer keeps its controls during a countdown");
        NSString *alignment = [shape isEqual:@"notch"] ? @"right" : @"center";
        NSTextField *status = Find(p, alignment, NSTextField.class);
        Check([status.stringValue hasPrefix:@"24:"] || [status.stringValue isEqual:@"23:59"],
              "the visible countdown still changes");
        A.data[@"recordTime"] = @"REC 0:00";
        [A advanceNotices];
        NSView *before = p.container;
        A.data[@"recordTime"] = @"REC 0:01";
        [A advanceNotices];
        [A tick];
        status = Find(p, alignment, NSTextField.class);
        Check(before == p.container && [status.stringValue isEqual:@"REC 0:01"],
              "recording time updates in place and takes priority over the timer");
        [A.data removeObjectForKey:@"recordTime"];
        [A advanceNotices];
        [A.prefs setInteger:(NSInteger)NSDate.date.timeIntervalSince1970 - 1 forKey:@"deadline"];
        [A tick];
        Check([A.data[@"notice"] isEqual:@"Time’s up"], "timer completion replaces the countdown");
        ClearEvents();
    }
    NSNotification *sleep = [NSNotification notificationWithName:NSWorkspaceScreensDidSleepNotification object:nil];
    NSNotification *wake = [NSNotification notificationWithName:NSWorkspaceScreensDidWakeNotification object:nil];
    [A screenPower:sleep];
    Check(A.screensAsleep && A.serviceTimer.fireDate.timeIntervalSinceNow > 3600,
          "screen sleep parks background polling");
    [A screenPower:wake];
    ServiceAction(p, @"startClock", @"300");
    [A screenPower:sleep];
    Check(fabs(A.serviceTimer.fireDate.timeIntervalSinceNow - 300) < 2,
          "sleeping display keeps a single wakeup for the timer deadline");
    [A.prefs setInteger:(NSInteger)NSDate.date.timeIntervalSince1970 - 1 forKey:@"deadline"];
    [A tick];
    Check([A.data[@"notice"] isEqual:@"Time’s up"] && A.serviceTimer.fireDate.timeIntervalSinceNow > 3600,
          "timer still completes while the display sleeps");
    [A screenLock:[NSNotification notificationWithName:@"com.apple.screenIsLocked" object:nil]];
    [A screenPower:wake];
    Check(A.serviceTimer.fireDate.timeIntervalSinceNow > 3600,
          "lock stops the one-second service timer");
    [A screenLock:[NSNotification notificationWithName:@"com.apple.screenIsUnlocked" object:nil]];
    Check(A.serviceTimer.valid && A.serviceTimer.fireDate.timeIntervalSinceNow < 2, "unlock resumes live services");
    Finish();
}

static void CheckTourHeader(ANPane *pane) {
    NSString *step = Format(@"Step %ld of 5", [pane.state[@"tourStep"] integerValue] + 1);
    NSView *progress = Find(pane, @"tourProgress", NSView.class);
    Check(progress.isAccessibilityElement && [progress.accessibilityLabel isEqual:step] &&
          [progress.accessibilityRole isEqual:NSAccessibilityStaticTextRole],
          "VoiceOver can read the current setup step");
    NSControl *skip = Find(pane, @"tour:skip", NSControl.class);
    if ([pane.state[@"tourStep"] integerValue] == 4) {
        Check(!skip, "final step offers only the finish action");
        return;
    }
    NSRect r = skip.frame;
    Check(skip && NSMinX(r) > NSWidth(pane.container.bounds) * .8 && NSMaxY(r) <= 48 &&
          NSHeight(r) >= 28 && NSWidth(pane.container.bounds) - NSMaxX(r) >= 12,
          "Skip tour stays in the upper right, separate from Continue and the preview");
    NSPoint point = [skip convertPoint:NSMakePoint(NSMidX(skip.bounds), NSMidY(skip.bounds)) toView:nil];
    NSView *frame = pane.window.contentView.superview;
    Check(skip && [frame hitTest:point] == skip, "the title bar does not intercept Skip tour");
}

static void TourClick(ANPane *pane, NSString *key) {
    NSControl *button = Find(pane, key, NSControl.class);
    Check(button && button.enabled && [button sendAction:button.action to:button.target], key.UTF8String);
}
static NSUInteger GlassExamples(NSView *root, BOOL clear) {
    if (@available(macOS 26, *)) {
        if ([root isKindOfClass:NSGlassEffectView.class]) {
            NSGlassEffectView *glass = (NSGlassEffectView *)root;
            return glass.style == (clear ? NSGlassEffectViewStyleClear : NSGlassEffectViewStyleRegular);
        }
    }
    NSUInteger count = 0;
    for (NSView *v in root.subviews)
        count += GlassExamples(v, clear);
    return count;
}

static void CaptureMaterials(ANPane *pane, NSInteger index) {
    BOOL settings = [pane.state[@"kind"] isEqual:@"settings"];
    if (index == 4) {
        if (settings) {
            Finish();
        } else {
            [pane.window close];
            ANPane *preferences = [A make:@"settings" screen:pane.display];
            [preferences show];
            CaptureMaterials(preferences, 0);
        }
        return;
    }
    if (index == 2) {
        TourClick(pane, @"lightDesktop");
        Check([pane.state[@"lightDesktop"] boolValue] && !On(@"alwaysDark"), "desktop choice stays local");
    }
    BOOL clear = index % 2 == 1;
    NSString *material = clear ? @"Clear Glass" : @"Liquid Glass";
    TourClick(pane, Format(@"choose:%@", material));
    NSPanel *back = PanelBackground(pane);
    [back setFrame:pane.window.frame display:NO];
    back.backgroundColor = [NSColor colorWithWhite:.08 alpha:1];
    pane.window.level = back.level + 1;
    [back orderWindow:NSWindowBelow relativeTo:pane.window.windowNumber];
    Later(.65, ^{
        if (@available(macOS 26, *))
            Check(GlassExamples(pane.container, clear) >= (settings ? 2u : 1u),
                  "preview uses the selected AppKit material");
        NSString *name = Format(@"%@%@-%@", settings ? @"settings" : @"welcome",
                                index > 1 ? @"-light" : @"", clear ? @"clear" : @"liquid");
        GlassShot(pane, back, name);
        [back close];
        CaptureMaterials(pane, index + 1);
    });
}

static void MaterialProbe(void) {
    ANPane *panel = A.panes.firstObject;
    [A.prefs setBool:NO forKey:@"alwaysDark"];
    [A.prefs setBool:NO forKey:@"motion"];
    [A.prefs setObject:@"Medium" forKey:@"waveWidth"];
    [panel act:@"choose:island"];
    ANPane *tour = ShowWelcome(panel.display);
    TourClick(tour, @"tour:next");
    CaptureMaterials(tour, 0);
}

static void WelcomeProbe(void) {
    NSUserDefaults *profile = [[ANProbeDefaults alloc] initWithSuiteName:@"dev.blotch.app.tests.upgrade"];
    [profile setBool:NO forKey:@"brightness"];
    Check(!ShouldWelcome(profile) && ![profile objectForKey:@"waveWidth"] &&
              ![profile objectForKey:@"waveform"], "upgrading leaves previous preferences untouched");
    profile = [[ANProbeDefaults alloc] initWithSuiteName:@"dev.blotch.app.tests.fresh"];
    Check(ShouldWelcome(profile) && ![profile boolForKey:@"waveform"] &&
              ![profile boolForKey:@"clipboard"] && [[profile stringForKey:@"waveWidth"] isEqual:@"Medium"],
          "first run keeps optional capture off");
    [profile setObject:@"Short" forKey:@"waveWidth"];
    Check(ShouldWelcome(profile) && [[profile stringForKey:@"waveWidth"] isEqual:@"Short"],
          "an interrupted setup preserves explicit choices");


    ANPane *panel = A.panes.firstObject;
    A.data[@"working"] = A.data[@"asks"] = @0;
    A.data[@"music"][@"title"] = @"Midnight Drive in Tokyo";
    [A.prefs setBool:NO forKey:@"waveform"];
    [A.prefs setBool:NO forKey:@"motion"];
    [A.prefs setObject:@"Medium" forKey:@"waveWidth"];
    [panel act:@"choose:island"];
    [panel act:@"choose:Clear Glass"];
    [A.prefs setBool:NO forKey:@"agentOptIn"];
    [A.prefs setBool:NO forKey:@"didWelcome"];
    ANPane *first = ShowWelcome(panel.display);
    TourClick(first, @"tour:skip");
    Check(!first.window.visible && !ShouldWelcome(A.prefs) && !On(@"waveform") &&
          ![first.state[@"requestedAccess"] boolValue], "Skip on first launch leaves opt-in access off");
    ANPane *tour = ShowWelcome(panel.display);
    Check(tour.window.isVisible && tour == ShowWelcome(panel.display), "one welcome window");
    CheckTourHeader(tour);
    CapturePanel(tour, @"welcome-start");
    TourClick(tour, @"tour:next");
    TourClick(tour, @"lightDesktop");
    Check([tour.state[@"lightDesktop"] boolValue] && !On(@"alwaysDark"), "sample desktop does not change preferences");
    CheckTourHeader(tour);
    CapturePanel(tour, @"welcome-appearance");
    TourClick(tour, @"contrast:dark");
    Check(On(@"alwaysDark") && ![panel.canvas valueForKey:@"meter"], "forced dark stops sampling");
    CapturePanel(tour, @"welcome-dark");
    TourClick(tour, @"choose:notch");
    TourClick(tour, @"tour:next");
    TourClick(tour, @"tour:back");
    Check([tour.state[@"tourStep"] intValue] == 1 && ![panel.state[@"island"] boolValue], "Back preserves mode");
    TourClick(tour, @"contrast:auto");
    TourClick(tour, @"choose:island");
    TourClick(tour, @"tour:next");
    for (NSString *size in @[ @"Long", @"Medium", @"Short" ]) {
        TourClick(tour, Format(@"width:%@", size));
        CapturePanel(tour, Format(@"welcome-wave-%@", size.lowercaseString));
    }
    CheckTourHeader(tour);
    TourClick(tour, @"waveStyle:Contour");
    TourClick(tour, @"waveStyle:Bars");
    Check(!On(@"waveform") && !tour.state[@"requestedAccess"] && !tour.waveView,
          "preview is isolated from live audio access");
    TourClick(tour, @"tour:next");
    CheckTourHeader(tour);
    CapturePanel(tour, @"welcome-tray");
    TourClick(tour, @"tour:next");
    TourClick(tour, @"toggle:showStats");
    Check(!On(@"showStats"), "widget selection updates preferences");
    CheckTourHeader(tour);
    CapturePanel(tour, @"welcome-widgets");
    TourClick(tour, @"tour:next");
    Check(!tour.window.isVisible && !ShouldWelcome(A.prefs), "finished tour stays closed");
    ANPane *s = [A make:@"settings" screen:panel.display];
    [s show];
    TourClick(s, @"section:Updates");
    Check([s.state[@"history"] count] >= 3 &&
          [s.state[@"history"][0][@"version"] isEqual:[s value:@"version"]] &&
          !Find(s, @"checkUpdate", NSButton.class), "local release notes match the build without an online check");
    Check(!Find(s, @"choose:release", NSButton.class), "release history starts collapsed");
    CapturePanel(s, @"updates-local");
    TourClick(s, @"showChanges");
    NSMenu *versions = ChoiceMenu(s, @"release");
    Check(versions.numberOfItems == (NSInteger)[s.state[@"history"] count] &&
              [[Find(s, @"choose:release", NSButton.class) accessibilityLabel] isEqual:[s value:@"version"]],
          "one current version is visible, older releases are in a picker");
    CapturePanel(s, @"updates-changes");
    [versions performActionForItemAtIndex:1];
    Check([[Find(s, @"choose:release", NSButton.class) accessibilityLabel] isEqual:s.state[@"history"][1][@"version"]],
          "a previous version replaces the current one");
    TourClick(s, @"showChanges");
    Check(!Find(s, @"choose:release", NSButton.class), "release notes can be hidden again");
    TourClick(s, @"welcome");
    ANPane *again = A.panes.lastObject;
    Check([again.state[@"kind"] isEqual:@"welcome"] && ![again.state[@"tourStep"] integerValue],
          "replay starts at the beginning");
    TourClick(again, @"tour:skip");
    Check(!again.window.isVisible && !ShouldWelcome(A.prefs) && !On(@"showStats"), "skip preserves choices");
    TourClick(s, @"section:Appearance");
    for (NSString *shape in @[ @"island", @"notch" ]) {
        TourClick(s, Format(@"choose:%@", shape));
        CGFloat outer = 0, previous = 0;
        for (NSInteger i = 0; i < 3; ++i) {
            NSString *size = @[ @"Long", @"Medium", @"Short" ][i];
            TourClick(s, Format(@"width:%@", size));
            BOOL island = [shape isEqual:@"island"];
            NSView *label = Find(panel, island ? @"center" : @"body", NSTextField.class);
            CGFloat width = NSWidth(label.frame);
            if (!i)
                outer = panel.target.width;
            Check(label && panel.waveView && NSWidth(panel.waveView.frame) == 46 - 12 * i &&
                  (!i || width == previous + 12) && outer == panel.target.width &&
                  NSMaxX(label.frame) < NSMinX(panel.waveView.frame),
                  "shorter waveform gives the title the same number of points");
            previous = width;
            if (island && i != 1)
                CapturePanel(s, Format(@"settings-width-%@", size.lowercaseString));
        }
    }
    TourClick(s, @"contrast:dark");
    [A.prefs synchronize];
    Check([A.prefs boolForKey:@"alwaysDark"] && [[A.prefs stringForKey:@"waveWidth"] isEqual:@"Short"],
          "appearance choices persist");
    Finish();
}

void ProbeStart(void) {
    if (A.demo && [NSProcessInfo.processInfo.arguments containsObject:@"--preview-check"]) {
        MaterialProbe();
        return;
    }
    if (A.demo && [NSProcessInfo.processInfo.arguments containsObject:@"--welcome-check"]) {
        WelcomeProbe();
        return;
    }
    if (A.demo && [NSProcessInfo.processInfo.arguments containsObject:@"--power-check"]) {
        PowerProbe();
        return;
    }
    if (A.demo && [NSProcessInfo.processInfo.arguments containsObject:@"--activity-check"]) {
        ActivityProbe();
        return;
    }
    if (A.demo && [NSProcessInfo.processInfo.arguments containsObject:@"--compact-cover-check"]) {
        CompactCoverProbe();
        return;
    }
    if (A.demo && [NSProcessInfo.processInfo.arguments containsObject:@"--tray-check"]) {
        TrayProbe();
        return;
    }
    BOOL liveFilter = [NSProcessInfo.processInfo.arguments containsObject:@"--filter-check"];
    if (A.demo && (liveFilter || [NSProcessInfo.processInfo.arguments containsObject:@"--filter-local-check"])) {
        FilterProbe(liveFilter);
        return;
    }
    if (A.demo && [NSProcessInfo.processInfo.arguments containsObject:@"--intro-check"]) {
        IntroProbe();
        return;
    }
    if (A.demo && [NSProcessInfo.processInfo.arguments containsObject:@"--group-check"]) {
        GroupProbe();
        return;
    }
    BOOL site = [NSProcessInfo.processInfo.arguments containsObject:@"--song-site-check"];
    if (A.demo && (site || [NSProcessInfo.processInfo.arguments containsObject:@"--song-route-check"])) {
        SongRouteProbe(site);
        return;
    }
    if (A.demo && [NSProcessInfo.processInfo.arguments containsObject:@"--find-setting-check"]) {
        FindSettingProbe();
        return;
    }
    if (A.demo && [NSProcessInfo.processInfo.arguments containsObject:@"--placement-check"]) {
        PlayerPlacementProbe([NSProcessInfo.processInfo.arguments containsObject:@"--restore"]);
        return;
    }
    if (A.demo && [NSProcessInfo.processInfo.arguments containsObject:@"--widget-check"]) {
        WidgetProbe();
        return;
    }
    if (A.demo && [NSProcessInfo.processInfo.arguments containsObject:@"--navigation-check"]) {
        NavigationProbe();
        return;
    }
    if (A.demo && [NSProcessInfo.processInfo.arguments containsObject:@"--echo-check"]) {
        EchoProbe();
        return;
    }
    if (A.demo && [NSProcessInfo.processInfo.arguments containsObject:@"--timing-check"]) {
        TimingProbe();
        return;
    }
    if (A.demo && [NSProcessInfo.processInfo.arguments containsObject:@"--experience-check"]) {
        ExperienceProbe();
        return;
    }
    if (A.demo && [NSProcessInfo.processInfo.arguments containsObject:@"--song-motion"]) {
        SongProbe();
        return;
    }
    if (A.demo && [NSProcessInfo.processInfo.arguments containsObject:@"--wave-motion"]) {
        CaptureWaveFrames(A.panes.firstObject);
        return;
    }
    if (A.demo && [NSProcessInfo.processInfo.arguments containsObject:@"--idle-check"]) {
        CheckIdleIcon();
        return;
    }
    if (A.demo && [NSProcessInfo.processInfo.arguments containsObject:@"--features-check"]) {
        FeatureProbe();
        return;
    }
    if (A.demo && [NSProcessInfo.processInfo.arguments containsObject:@"--window-video-check"]) {
        WindowVideoProbe();
        return;
    }
    if (A.demo && [NSProcessInfo.processInfo.arguments containsObject:@"--video-check"]) {
        BrowserStart();
        ANPane *p = [A make:@"detail" screen:NSScreen.mainScreen];
        p.state[@"expanded"] = @YES;
        CheckVideoSource(p, 140);
        return;
    }
    if (A.demo && [NSProcessInfo.processInfo.arguments containsObject:@"--settings-check"]) {
        ANPane *panel = A.panes.firstObject;
        NSApp.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
        [panel act:@"page:home"];
        [panel.window.effectiveAppearance performAsCurrentDrawingAppearance:^{
            NSMenu *menu = PanelMenu(panel);
            [menu performActionForItemAtIndex:[menu indexOfItemWithRepresentedObject:@"settings"]];
        }];
        ANPane *s = A.panes.lastObject;
        Check([s.state[@"kind"] isEqual:@"settings"], "Settings opens from the three-dot menu");
        CaptureSettings(s, 0);
        return;
    }
    if (A.demo && [NSProcessInfo.processInfo.arguments containsObject:@"--player-check"]) {
        Check(!StartYouTube(nil, @{@"video" : @"bad'&<"}), "invalid video ID rejected");
        ANPane *p = A.panes.firstObject;
        [A.prefs setBool:YES forKey:@"showMusicVideo"];
        [A.prefs setBool:NO forKey:@"tracks"];
        [p act:@"page:home"];
        A.data[@"asks"] = @0;
        // Load the real poster for this spoken clip. No online recommendations.
        [A.prefs setBool:NO forKey:@"autoplay"];
        A.data[@"catalogCheck"] = @YES;
        [p act:@"find:youtube"];
        p.fields[@"musicSearch"] = @"Me at the zoo";
        p.state[@"results"] = @[ @{
            @"title" : @"Me at the zoo",
            @"image" : @"https://i.ytimg.com/vi/jNQXAC9IVRw/hqdefault.jpg",
            @"app" : @"YouTube",
            @"artist" : @"jawed",
            @"video" : @"jNQXAC9IVRw"
        } ];
        [p render];
        [p act:@"library:play:0"];
        [A.data removeObjectForKey:@"catalogCheck"];
        [A.prefs setBool:YES forKey:@"autoplay"];
        Check([p.state[@"page"] isEqual:@"home"] && [A.data[@"queueCurrent"][@"video"] isEqual:@"jNQXAC9IVRw"],
              "a spoken test clip selected in Music reaches the player");
        Check(p.playerView != nil, "WebKit is available on demand");
        if (!p.playerView)
            Finish();
        PlayerProbe(p, 88);
        return;
    }
    if (A.demo && [NSProcessInfo.processInfo.arguments containsObject:@"--devices-check"]) {
        NSArray *devices = AccessoryLevels();
        NSMutableSet *seen = [NSMutableSet set];
        for (NSDictionary *item in devices) {
            NSNumber *level = item[@"level"];
            Check(![seen containsObject:item[@"id"]] &&
                      (!level || (level.intValue >= 0 && level.intValue <= 100)),
                  "unique accessory with bounded battery reading");
            [seen addObject:item[@"id"]];
            if (level)
                printf("%s %d%%\n", String(item[@"type"]).UTF8String, level.intValue);
        }
        printf("%lu connected HID services\n", (unsigned long)devices.count);
        Finish();
        return;
    }
    if (A.demo && [NSProcessInfo.processInfo.arguments containsObject:@"--catalog-check"]) {
        A.data[@"catalogCheck"] = @YES;
        ANPane *p = A.panes.firstObject;
        [p act:@"find:youtube"];
        p.fields[@"musicSearch"] = @"piano practice";
        [p act:@"musicSearch" input:@"piano practice"];
        NSString *ticket = p.state[@"catalogTicket"];
        [p act:@"shelf:Liked"];
        Check(ticket && [p.state[@"catalogTicket"] isEqual:ticket] &&
                  [p.fields[@"musicSearch"] isEqual:@"piano practice"],
              "browsing a collection does not cancel the catalog request");
        Later(6, ^{
            Check([p.state[@"shelf"] isEqual:@"Liked"] && ![p.state[@"rows"] count] &&
                      [p.state[@"resultNote"] isEqual:@"No matches in this collection."] &&
                      [p.state[@"results"] count],
                  "a late response caches Songs without changing the current collection");
            [p act:@"shelf:Songs"];
            Check(!p.state[@"catalogTicket"] && [p.fields[@"musicSearch"] isEqual:@"piano practice"],
                  "returning to Songs reuses matching results without another request");
            printf("catalog rows=%lu\n", (unsigned long)[p.state[@"rows"] count]);
            Check([p.state[@"rows"] count] > 0 && [p.state[@"page"] isEqual:@"find"],
                  "public metadata search rendered in Blotch");
            CapturePanel(p, @"catalog-live");
            // Exercise both cache sizes for the same public metadata result.
            NSDictionary *result = [p.state[@"rows"] firstObject];
            A.data[@"music"] = result;
            A.art = nil;
            PlayerPicture(p.canvas);
            if (![p.state[@"rows"] count]) {
                Finish();
                return;
            }
            [p act:@"library:radio:0"];
            Later(5, ^{
                NSArray *rows = p.state[@"rows"];
                Check(rows.count && rows.count <= 12 &&
                          ![[rows valueForKey:@"video"] containsObject:p.state[@"mixSeed"]],
                      "public song mix has distinct related tracks and excludes the seed");
                CapturePanel(p, @"mix-live");
                CGFloat small = RowImage(result[@"image"]).size.width;
                CGFloat large = PlayerPicture(p.canvas).size.width;
                printf("Cover widths: queue %.0f, player %.0f\n", small, large);
                Check(small > 0 && small <= 160 && large > small && large <= 896,
                      "a live catalog cover uses separate thumbnail and player resolutions");
                [p act:@"library:addMix"];
                Check(rows.count && [A.data[@"upNext"] count] == rows.count,
                      "add a mix without starting playback");
                Finish();
            });
        });
        return;
    }
    if (A.demo && [NSProcessInfo.processInfo.arguments containsObject:@"--bridge-check"]) {
        // Synthetic questions and approvals must never appear in the active Space.
        for (ANPane *pane in A.panes)
            [pane.window orderOut:nil];
        if ([NSProcessInfo.processInfo.arguments containsObject:@"--client-check"]) {
            [A.prefs setBool:YES forKey:@"agentOptIn"];
            [A.prefs setBool:YES forKey:@"decisions"];
            WorkConnect();
            // Export the same setup as the visible buttons without touching
            // the user's pasteboard. The test adds only its isolated socket ID.
            ANPane *form = [A make:@"settings" screen:A.panes.firstObject.display];
            form.state[@"section"] = @"Agents";
            NSMutableDictionary *setup = [NSMutableDictionary dictionary];
            for (NSString *runner in @[ @"Codex", @"Claude Code", @"Grok Build", @"Antigravity" ]) {
                [form act:Format(@"setup:ask:%@", runner)];
                NSString *command = form.state[@"testSetup"];
                [form act:Format(@"setup:hook:%@", runner)];
                setup[runner] = @[ command, form.state[@"testSetup"] ];
            }
            [form collapse];
            BOOL saved = [[NSJSONSerialization dataWithJSONObject:setup options:0 error:nil]
                writeToFile:@".build/evidence/test-setup.json" atomically:YES];
            Check(saved && [A.data[@"connected"] boolValue], "test listener ready");
            ClientPoll(1400);
            return;
        }
        BridgeTest(0);
        return;
    }
    if (A.demo && [NSProcessInfo.processInfo.arguments containsObject:@"--contrast-check"]) {
        CheckContrast();
        return;
    }
    if (A.demo && [NSProcessInfo.processInfo.arguments containsObject:@"--cover-check"]) {
        CoverCheck();
        return;
    }
    if ([NSProcessInfo.processInfo.arguments containsObject:@"--panel-check"] && A.demo) {
        CheckPresentation();
        return;
    }
    NSArray *args = NSProcessInfo.processInfo.arguments;
    if ([args containsObject:@"--probe"] &&
        ([args containsObject:@"--save-style"] || [args containsObject:@"--read-style"])) {
        if ([args containsObject:@"--shortcut-check"])
            ShortcutProbe([args containsObject:@"--save-style"]);
        else if ([args containsObject:@"--corners-check"])
            CornersProbe([args containsObject:@"--save-style"]);
        else
            StylePreference([args containsObject:@"--save-style"]);
        return;
    }
    if ([args containsObject:@"--wave-output-check"]) {
        OutputProbe();
        return;
    }
    if ([args containsObject:@"--wave-check"]) {
        LocalWaveCheck();
        return;
    }
    if ([args containsObject:@"--offline-check"]) {
        ANPane *p = A.panes.firstObject;
        [p act:@"page:work"];
        Check(p.window.isVisible && !On(@"agentOptIn") && !On(@"media") && ![A.data[@"connected"] boolValue],
              "standalone without connected agents or media service");
        [p act:@"page:home"];
        NSString *path = [NSFileManager.defaultManager.currentDirectoryPath
            stringByAppendingPathComponent:@".build/silent.wav"];
        A.data[@"liked"] = @[ @{@"path" : path} ];
        [p act:@"track:0"];
        Check([A.data[@"music"][@"playing"] boolValue], "local file plays");
        [p act:@"play"];
        Check(![A.data[@"music"][@"playing"] boolValue], "local pause");
        Seek(.5);
        [p act:@"play"];
        Check([A.data[@"music"][@"playing"] boolValue] && [A.data[@"music"][@"elapsed"] doubleValue] >= 4,
              "local seek and resume");
        NSString *second =
            [path.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"second-silent.wav"];
        [A.data[@"upNext"] addObject:@{@"title" : @"Second", @"path" : second}];
        [p act:@"next"];
        Check([A.data[@"music"][@"path"] isEqual:second] && ![A.data[@"upNext"] count],
              "next consumes one local item");
        [p act:@"prev"];
        Check([A.data[@"music"][@"path"] isEqual:path] && [A.data[@"upNext"] count] == 1,
              "previous restores local queue");
        [p act:@"page:stats"];
        Check([A.data[@"stats"] count] == 3, "native system readings");
        Finish();
        return;
    }
    if ([args containsObject:@"--host-check"]) {
        BrowserStart();
        puts("waiting for test host");
        fflush(stdout);
        Later(1, ^{
            Check([A.data[@"music"][@"title"] isEqual:@"Silent browser fixture"], "BrowserHost to Now Playing");
            Check([A.data[@"music"][@"app"] isEqual:@"www.youtube.com"], "site attribution");
            Check([A.data[@"music"][@"mediaID"] isEqual:@"fixture-www.youtube.com"] &&
                      [A.data[@"music"][@"favicon"] isKindOfClass:NSImage.class] &&
                      MediaIcon(A.data[@"music"]) == A.data[@"music"][@"favicon"],
                  "the browser relays the video identity and favicon to the panel");
            ANPane *owner = A.panes.firstObject;
            Check(PlayCatalogSong(owner, ExampleTrack(1)) && OwnsYouTube(owner) && !owner.playerView,
                  "connected browser host receives no tab request for a Blotch song");
            EndYouTube();
            [A.panes.firstObject act:@"switchSource"];
            Check([A.data[@"music"][@"title"] isEqual:@"Background fixture"], "switch to the first browser");
            [A.panes.firstObject act:@"switchSource"];
            Check([A.data[@"music"][@"title"] isEqual:@"Silent browser fixture"], "switch to the next browser");
            [A.panes.firstObject act:@"play"];
            Later(.55, ^{
                Check([A.data[@"music"][@"title"] isEqual:@"Background fixture"],
                      "previous browser resumes after selected browser closes");
                [A.panes.firstObject act:@"play"];
                Later(.55, ^{
                    Check(![A.data[@"music"][@"title"] length], "remove disconnected browser");
                    unlink(Format(@"/tmp/dev.blotch.app.%d.sock", getpid()).fileSystemRepresentation);
                    Finish();
                });
            });
        });
        return;
    }
    if ([args containsObject:@"--spaces-check"]) {
        CheckSpaces();
        return;
    }
    if (A.demo) {
        Interactions();
        return;
    }
    if ([NSProcessInfo.processInfo.arguments containsObject:@"--live-check"]) {
        Later(4, ^{
            printf("connected=%d sessions=%lu working=%d player=%d source=%s\n",
                   [A.data[@"connected"] boolValue], (unsigned long)[A.data[@"agents"] count],
                   [A.data[@"working"] intValue], [A.data[@"music"][@"playing"] boolValue],
                   String(A.data[@"music"][@"app"]).UTF8String);
            printf("title_present=%d artist_present=%d artwork_present=%d\n",
                   String(A.data[@"music"][@"title"]).length > 0,
                   String(A.data[@"music"][@"artist"]).length > 0, A.art != nil);
            Finish();
        });
        return;
    }
    Later(24, ^{
        A.samples = [NSMutableArray array];
        Animate(0);
    });
}
