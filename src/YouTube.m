#import "Native.h"
#import <WebKit/WebKit.h>

// One WebKit session, owned by Blotch. Music is a first-party document with
// a native Now Playing view and an expandable site view. The optional video
// mode has its own visible iframe and pauses whenever that frame is removed.
@interface ANYouTube : NSObject <WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate>
@property BOOL suspended, music, advertising, preview;
@property NSString *hint;
@property WKContentWorld *world;
- (void)unavailable;
@property(weak) ANPane *pane;
@property WKWebView *web;
@property NSDictionary *song;
@property BOOL started, completed, failed, receivedMedia;
@property double began;
@end
static ANYouTube *session;
static BOOL BeginSession(ANPane *pane, NSDictionary *song, BOOL music, BOOL preview);
void MusicFilterChanged(void) {
    WKUserContentController *controller = session.music ? session.web.configuration.userContentController : nil;
    ANYouTube *owner = session;
    ApplyMusicFilter(controller, ^(BOOL active) {
        if (owner != session || !owner.music || !owner.world)
            return;
        [owner.web evaluateJavaScript:On(@"blockMusicAds") ? @"globalThis.setMusicFilter?.(true)" :
                                                            @"globalThis.setMusicFilter?.(false)"
                              inFrame:nil inContentWorld:owner.world completionHandler:nil];
    });
}
static BOOL SongTest(NSString *arg) {
    return A.testing && [NSProcessInfo.processInfo.arguments containsObject:arg];
}
static NSString *Origin(void) {
    return Format(@"https://%@", NSBundle.mainBundle.bundleIdentifier);
}
static BOOL CheckPlayer(void) {
    return A.testing && [NSProcessInfo.processInfo.arguments containsObject:@"--player-check"];
}
// Break the script-handler cycle even when retaining the track for replay.
static void ReleaseDocument(ANYouTube *old) {
    if (!old.web)
        return;
    ANPane *p = old.pane;
    if (old.world)
        [old.web.configuration.userContentController removeScriptMessageHandlerForName:@"blotch" contentWorld:old.world];
    else
        [old.web.configuration.userContentController removeScriptMessageHandlerForName:@"blotch"];
    [p.state removeObjectForKey:@"musicSourceOpen"];
    old.web.navigationDelegate = nil;
    old.web.UIDelegate = nil;
    [old.web stopLoading];
    [old.web pauseAllMediaPlaybackWithCompletionHandler:nil];
    [old.web removeFromSuperview];
    p.playerView = nil;
    p.musicDocument = nil;
    old.web = nil;
    old.world = nil;
}
static void RetireFinishedMusic(void) {
    if (session.music && session.completed && session.web.hidden && !A.data[@"waitingNext"])
        ReleaseDocument(session);
}
static void ReleasePlayer(BOOL replacing) {
    ANYouTube *old = session;
    if (!old)
        return;
    session = nil;
    ANPane *p = old.pane;
    ReleaseDocument(old);
    if (replacing)
        return;
    EmbeddedMedia(nil);
    if (p.window.isVisible && [A.panes containsObject:p] && !A.locked)
        [p render];
}
void EndYouTube(void) {
    // A delayed recommendation must never reopen a closed source window.
    if (session)
        [A.data removeObjectForKey:@"waitingNext"];
    ReleasePlayer(NO);
}
void ControlYouTube(NSString *action, double seconds) {
    if (session.suspended && [action isEqual:@"play"])
        RevealYouTube();
    if (!session || session.suspended || !isfinite(seconds) || ![@[ @"play", @"pause", @"seek" ] containsObject:action])
        return;
    if (session.music && (session.failed || session.completed || session.preview)) {
        if ([action isEqual:@"play"])
            BeginSession(session.pane, session.song, YES, NO);
        return;
    }
    NSString *command = Format(@"control('%@',%.3f)", action, MAX(0, seconds));
    if (!session.music) {
        [session.web evaluateJavaScript:command completionHandler:nil];
        return;
    }
    ANYouTube *owner = session;
    [owner.web evaluateJavaScript:command inFrame:nil inContentWorld:owner.world
                completionHandler:^(id result, NSError *error) {
        if (error && session == owner && !owner.started && [action isEqual:@"play"])
            [owner unavailable];
    }];
}
void RevealYouTube(void) {
    ANPane *p = session.pane;
    if (!p)
        return;
    if (session.music) {
        // The user may inspect the source of a finished song without
        // restarting playback. Recreate it only on that explicit action.
        if (session.completed && !session.web && !BeginSession(p, session.song, YES, YES))
            return;
        p.state[@"musicSourceOpen"] = @(![p.state[@"musicSourceOpen"] boolValue]);
        [p.state removeObjectsForKeys:@[ @"lyricsOpen", @"coverOpen", @"karaokeOpen" ]];
    }
    [p act:@"page:home"];
    [p.window orderFrontRegardless];
}
BOOL OwnsYouTube(ANPane *pane) {
    return session && session.pane == pane;
}
BOOL VisibleSongSource(void) {
    return session.web && !session.suspended && !session.web.hidden && session.pane.window.isVisible &&
           session.web.window == session.pane.window;
}
// The official frame belongs to one visible surface. Remove it only after
// asking WebKit to stop playback. Never park a running player off screen.
void LayoutYouTube(ANPane *p) {
    if (!OwnsYouTube(p))
        return;
    if (session.music) {
        if (!session.web)
            return;
        // Switching views changes only the UI. Playback belongs to the site.
        BOOL showPage = !A.locked && [p.state[@"expanded"] boolValue] && [p.state[@"page"] isEqual:@"home"] &&
                        [p.state[@"musicSourceOpen"] boolValue] && [PaneMusic(p)[@"musicPage"] boolValue];
        // An opened preview can be dismissed without ever starting playback.
        if (!showPage && session.preview && p.playerView == session.web) {
            session.completed = YES;
            ReleaseDocument(session);
            return;
        }
        if (!showPage)
            [p.state removeObjectForKey:@"musicSourceOpen"];
        CGFloat y = p.overlay ? [p.state[@"inset"] doubleValue] + 60 : 16;
        NSRect frame = NSMakeRect(20, y, 392, 330);
        if (!NSEqualRects(session.web.frame, frame))
            session.web.frame = frame;
        p.musicDocument = session.web;
        if (session.web.hidden == showPage)
            session.web.hidden = !showPage;
        p.playerView = showPage ? session.web : nil;
        RetireFinishedMusic();
        return;
    }
    BOOL show = [p.state[@"expanded"] boolValue] && !A.locked &&
                ([p.state[@"page"] isEqual:@"home"] || [p.state[@"page"] isEqual:@"find"]) &&
                [PaneMusic(p)[@"embedded"] boolValue];
    if (!show) {
        if (!session.suspended) {
            session.suspended = YES;
            [session.web evaluateJavaScript:@"setPresented(false)" completionHandler:nil];
            [session.web pauseAllMediaPlaybackWithCompletionHandler:nil];
            [session.web removeFromSuperview];
            p.playerView = nil;
            [A.data removeObjectForKey:@"waitingNext"];
        }
        return;
    }
    if (session.suspended) {
        session.suspended = NO;
        [session.web evaluateJavaScript:@"setPresented(true)" completionHandler:nil];
    }
    p.playerView = session.web;
    CGFloat y = p.overlay ? [p.state[@"inset"] doubleValue] + 60 : 16;
    session.web.frame = NSMakeRect(20, y, 392, 221);
}
void TransferYouTube(ANPane *from, ANPane *to) {
    if (!OwnsYouTube(from) || !to || to == from)
        return;
    from.playerView = nil;
    from.musicDocument = nil;
    [from.state removeObjectForKey:@"musicSourceOpen"];
    [session.web removeFromSuperview];
    session.pane = to;
    LayoutYouTube(to);
}
void PlayerPaneClosed(ANPane *pane) {
    if (!OwnsYouTube(pane))
        return;
    if (session.music && !A.locked) {
        for (ANPane *other in A.panes) {
            if (other.overlay && other != pane) {
                TransferYouTube(pane, other);
                [other render];
                return;
            }
        }
    }
    EndYouTube();
}
@implementation ANYouTube
- (void)update:(BOOL)playing time:(double)elapsed duration:(double)duration {
    NSMutableDictionary *item = [_song mutableCopy];
    item[@"embedded"] = @YES;
    item[@"limited"] = @YES;
    if (_music) {
        item[@"app"] = @"YouTube Music";
        item[@"musicPage"] = @YES;
        item[@"playbackHint"] = _advertising ? @"Ad · YouTube Music" : _hint ?: @"";
    }
    item[@"c2"] = @(_music || !_failed);
    item[@"c5"] = @(!_failed);
    item[@"c24"] = @(!_failed && !_advertising);
    item[@"mediaID"] = item[@"video"];
    item[@"art"] = RowImage(item[@"image"]);
    if (A.testing && _music && !item[@"art"])
        item[@"art"] = [NSImage imageNamed:@"Surface"];
    item[@"playing"] = @(playing);
    item[@"elapsed"] = @(elapsed);
    item[@"duration"] = @(duration);
    EmbeddedMedia(item);
}
- (void)unavailable {
    if (!_music || self != session || _failed)
        return;
    _failed = YES;
    _advertising = NO;
    _hint = @"Unavailable · Press Play to retry";
    [self update:NO time:0 duration:0];
}
- (void)userContentController:(WKUserContentController *)controller
      didReceiveScriptMessage:(WKScriptMessage *)msg {
    if (self != session || msg.webView != _web || !msg.frameInfo.isMainFrame ||
        ![msg.body isKindOfClass:NSDictionary.class] || A.locked || !On(@"catalog"))
        return;
    NSDictionary *d = msg.body;
    NSString *kind = String(d[@"kind"]);
    if (_music && ![msg.frameInfo.securityOrigin.host isEqual:@"music.youtube.com"])
        return;
    if (_music)
        _receivedMedia = YES;
    if (_music && [kind isEqual:@"canStart"] && !_started && !_failed && !_preview) {
        ControlYouTube(@"play", 0);
        return;
    }
    if (_suspended && [kind isEqual:@"ready"])
        [_web evaluateJavaScript:@"setPresented(false)" completionHandler:nil];
    if ([kind isEqual:@"sample"] && (!_failed || _music)) {
        if (![d[@"state"] isKindOfClass:NSNumber.class])
            return;
        int state = [d[@"state"] intValue];
        double elapsed = String(d[@"elapsed"]).doubleValue, duration = String(d[@"duration"]).doubleValue;
        if (!isfinite(elapsed) || !isfinite(duration) || elapsed < 0 || duration < 0 || duration > 864000)
            return;
        if (_suspended && state == 1) {
            [_web evaluateJavaScript:@"setPresented(false)" completionHandler:nil];
            [_web pauseAllMediaPlaybackWithCompletionHandler:nil];
            state = 2;
        }
        if (_music) {
            if (_completed || (_failed && state != 1))
                return;
            _advertising = [d[@"ad"] boolValue];
            if (state == 1) {
                _hint = nil;
                _failed = NO;
                _preview = NO;
            }
        }
        if (state == 1) {
            _started = YES;
            _completed = NO;
        }
        [self update:state == 1 time:elapsed duration:duration];
        if (state == 0 && _started && !_completed && !_suspended) {
            _completed = YES;
            // Blotch owns Up Next. Do not let a second, site-side queue
            // start while waiting for a mix or after our last song.
            if (_music)
                [_web setAllMediaPlaybackSuspended:YES completionHandler:nil];
            Later(0, ^{
                if (session == self && self.completed && !self.suspended && !A.locked) {
                    AdvanceQueue();
                    if (session == self)
                        RetireFinishedMusic();
                }
            });
        }
    } else if (_music && ([kind isEqual:@"error"] || [kind isEqual:@"blocked"])) {
        [self unavailable];
    } else if ([kind isEqual:@"error"]) {
        _failed = YES;
        [self update:NO time:0 duration:0];
    } else if ([kind isEqual:@"blocked"]) {
        [_pane warn:@"Press Play in the YouTube player."];
    } else if (_failed && [kind isEqual:@"retry"]) {
        PlayCatalogSong(_pane, _song);
    } else if (!_music && _failed && [kind isEqual:@"music"] && !A.testing) {
        BeginSession(_pane, _song, YES, NO);
    }
    if (SongTest(@"--song-site-check") && _music) {
        printf("Music site %s / state %d / %.2f of %.2f s\n", kind.UTF8String,
               [d[@"state"] intValue], [d[@"elapsed"] doubleValue], [d[@"duration"] doubleValue]);
        fflush(stdout);
    }
    if (CheckPlayer()) {
        A.data[@"playerEvent"] = d;
        if (![kind isEqual:@"sample"] || !A.data[@"firstSample"]) {
            printf("Player %s %.0f ms state=%d error=%d\n", kind.UTF8String,
                   (CACurrentMediaTime() - _began) * 1000, [d[@"state"] intValue], [d[@"code"] intValue]);
            fflush(stdout);
        }
        if ([kind isEqual:@"ready"] && [d[@"origin"] isEqual:Origin()]) {
            A.data[@"playerReady"] = @YES;
            A.data[@"iframeControls"] = String(d[@"controls"]);
        }
        if ([kind isEqual:@"sample"]) {
            if ([d[@"state"] intValue] == 1 && !A.data[@"firstPlaying"]) {
                printf("Playing at %.0f ms\n", (CACurrentMediaTime() - _began) * 1000);
                A.data[@"firstPlaying"] = @YES;
            }
            printf("sample state %d at %.2f s\n", [d[@"state"] intValue], [d[@"elapsed"] doubleValue]);
            A.data[@"firstSample"] = @YES;
        }
    }
}
- (void)webView:(WKWebView *)web
    decidePolicyForNavigationAction:(WKNavigationAction *)action
                    decisionHandler:(void (^)(WKNavigationActionPolicy))reply {
    NSURL *url = action.request.URL;
    BOOL https = [url.scheme.lowercaseString isEqual:@"https"];
    BOOL external = !action.targetFrame || action.targetFrame.isMainFrame;
    if (_music) {
        // Navigation stays in the app. Never dispatch schemes or pop-ups to macOS.
        BOOL allowed = action.targetFrame && (https || [url.absoluteString isEqual:@"about:blank"]);
        if (external && https)
            allowed = action.targetFrame && [@[ @"music.youtube.com", @"consent.youtube.com", @"accounts.google.com" ] containsObject:url.host.lowercaseString];
        reply(allowed ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
        return;
    }
    BOOL own = [url.absoluteString isEqual:@"about:blank"] ||
               ([url.host isEqual:NSBundle.mainBundle.bundleIdentifier] && https && [url.path isEqual:@"/"]);
    reply((own || (!external && https)) ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}
- (void)webView:(WKWebView *)web didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    if (web == _web && error.code != NSURLErrorCancelled)
        [self unavailable];
}
- (void)webView:(WKWebView *)web didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    if (web == _web && error.code != NSURLErrorCancelled)
        [self unavailable];
}
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)web {
    if (session != self || web != _web)
        return;
    if (_music) {
        [self unavailable];
        return;
    }
    ANPane *pane = _pane;
    EndYouTube();
    [pane warn:@"The YouTube player stopped. Select the song again."];
}
@end

// Retry only a silent first load. A media event, site refusal, redirect,
// or opening the full source hands control back to the site and the user.
static void LoadMusicPage(ANYouTube *owner, NSURL *address, NSString *fixture, BOOL first) {
    BOOL stall = fixture && first && SongTest(@"--stall-once");
    if (fixture)
        [owner.web loadHTMLString:stall ? @"<!doctype html><title>Waiting</title>" : fixture baseURL:address];
    else
        [owner.web loadRequest:[NSURLRequest requestWithURL:address]];
    __weak ANYouTube *weak = owner;
    Later(stall ? .75 : 12, ^{
        ANYouTube *current = weak;
        if (!current || current != session || current.started || current.failed || current.preview || A.locked)
            return;
        if (first && !current.receivedMedia && current.web.hidden &&
            (!current.web.URL || [current.web.URL isEqual:address])) {
            if (SongTest(@"--stall-once") || SongTest(@"--song-site-check"))
                puts("Music document unresponsive, reloading once");
            LoadMusicPage(current, address, fixture, NO);
            return;
        }
        [current unavailable];
    });
}

static BOOL BeginSession(ANPane *p, NSDictionary *song, BOOL music, BOOL preview) {
    NSString *identifier = String(song[@"video"]);
    if (!On(@"catalog") || !ValidVideoID(identifier) || A.locked)
        return NO;
    ANPane *target = p ?: session.pane;
    if (music && target.overlay)
        target = DetachedPlayer() ?: target;
    if (!target || (!target.overlay && ![target.state[@"kind"] isEqual:@"detail"]))
        return NO;
    BOOL live = SongTest(@"--song-site-check");
    BOOL fixture = SongTest(@"--song-route-check");
    if (live && ![identifier isEqual:@"rIhOLQxeuNY"])
        return NO;
    if (A.testing && !music && !CheckPlayer())
        return NO;
    ANYouTube *next = [ANYouTube new];
    next.began = CACurrentMediaTime();
    next.music = music;
    next.preview = preview;
    next.pane = target;
    next.song = song;
    NSString *html;
    NSString *url = Format(@"https://music.youtube.com/watch?v=%@", identifier);
    // General UI tests exercise the actual session lifecycle without network
    // requests. The two song probes additionally exercise WebKit itself.
    if (!A.testing || fixture || live || CheckPlayer()) {
        NSBundle *kit = [NSBundle bundleWithPath:@"/System/Library/Frameworks/WebKit.framework"];
        if (![kit load])
            return NO;
        WKWebViewConfiguration *cfg = [NSClassFromString(@"WKWebViewConfiguration") new];
        cfg.websiteDataStore = session.music && session.web && music
                                   ? session.web.configuration.websiteDataStore
                                   : [NSClassFromString(@"WKWebsiteDataStore") nonPersistentDataStore];
        cfg.mediaTypesRequiringUserActionForPlayback = preview ? WKAudiovisualMediaTypeAll : WKAudiovisualMediaTypeNone;
        NSBundle *bundle = NSBundle.mainBundle;
        if (music) {
            // The Music site serves its unsupported-client page to the bare
            // WebKit user agent. Keep the engine UA and declare compatibility
            // with the installed Safari version alongside our own app name.
            NSString *version = [[NSBundle bundleWithPath:@"/Applications/Safari.app"]
                objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
            cfg.applicationNameForUserAgent = Format(@"Version/%@ Safari/605.1.15 Blotch/%@", version ?: @"18.0",
                    [bundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"]);
            NSString *script = [NSString stringWithContentsOfURL:[bundle URLForResource:@"Music" withExtension:@"js"]
                                                        encoding:NSUTF8StringEncoding error:nil];
            if (!cfg || !script.length)
                return NO;
            if (On(@"blockMusicAds"))
                script = [script stringByAppendingString:@"\nglobalThis.setMusicFilter?.(true);"];
            if (live)
                script = [@"document.addEventListener('loadstart',e=>{if(e.target instanceof HTMLMediaElement)e.target.muted=true},true);" stringByAppendingString:script];
            next.world = [NSClassFromString(@"WKContentWorld") defaultClientWorld];
            WKUserScript *observer = [[NSClassFromString(@"WKUserScript") alloc] initWithSource:script
                      injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES inContentWorld:next.world];
            [cfg.userContentController addUserScript:observer];
            [cfg.userContentController addScriptMessageHandler:next contentWorld:next.world name:@"blotch"];
            next.hint = preview ? nil : @"Loading YouTube Music…";
            if (fixture) {
                NSData *clip = [NSData dataWithContentsOfFile:@".build/silent.wav"];
                if (!clip.length)
                    return NO;
                html = Format(@"<!doctype html><meta charset=utf-8><title>Local playback test</title>"
                              @"<audio controls autoplay src='data:audio/wav;base64,%@'></audio>",
                              [clip base64EncodedStringWithOptions:0]);
            }
        } else {
            html = [NSString stringWithContentsOfURL:[bundle URLForResource:@"Player" withExtension:@"html"]
                                           encoding:NSUTF8StringEncoding error:nil];
            if (!cfg || !html.length)
                return NO;
            html = [html stringByReplacingOccurrencesOfString:@"__VIDEO__" withString:identifier];
            html = [html stringByReplacingOccurrencesOfString:@"__CHECK__" withString:CheckPlayer() ? @"true" : @"false"];
            html = [html stringByReplacingOccurrencesOfString:@"__CONTROLS__" withString:@"0"];
            [cfg.userContentController addScriptMessageHandler:next name:@"blotch"];
        }
        WKWebView *web = [[NSClassFromString(@"WKWebView") alloc] initWithFrame:NSMakeRect(20, 16, 392, music ? 330 : 221)
                                                                  configuration:cfg];
        if (!web)
            return NO;
        web.underPageBackgroundColor = NSColor.blackColor;
        if (music)
            web.pageZoom = .6;
        web.navigationDelegate = next;
        web.UIDelegate = next;
        next.web = web;
    }
    BOOL continuing = OwnsYouTube(target) && target.window.isVisible && [target.state[@"expanded"] boolValue];
    ANPane *old = session.pane;
    if (session)
        ReleasePlayer(YES);
    else
        StopLocalFile();
    session = next;
    if (!music && !continuing) {
        target.state[@"page"] = @"home";
        target.state[@"expanded"] = @YES;
    }
    [target.state removeObjectsForKeys:@[ @"coverOpen", @"lyricsOpen", @"musicSourceOpen" ]];
    if (next.web)
        LoadRowImage(next.web, song[@"image"]);
    [next update:NO time:0 duration:0];
    if (old && old != target && old.window.isVisible)
        [old render];
    if (music) {
        if (!next.web)
            return YES;
        // A text editor or drag can defer the normal refresh. Attach the
        // document before loading even when that refresh has to wait.
        if (!next.web.superview) {
            LayoutYouTube(target);
            [target.canvas addSubview:next.web];
        }
        __weak ANYouTube *weak = next;
        ApplyMusicFilter(next.web.configuration.userContentController, ^(BOOL filtered) {
            ANYouTube *owner = weak;
            if (!owner || owner != session || !owner.web || A.locked || !On(@"catalog"))
                return;
            if (A.testing)
                A.data[@"musicFiltered"] = @(filtered);
            LoadMusicPage(owner, [NSURL URLWithString:url], html, YES);
        });
    } else {
        if (continuing)
            [target render];
        else
            [target show];
        [next.web loadHTMLString:html baseURL:[NSURL URLWithString:[Origin() stringByAppendingString:@"/"]]];
    }
    return YES;
}
BOOL StartYouTube(ANPane *p, NSDictionary *song) {
    return BeginSession(p, song, !On(@"showMusicVideo"), NO);
}
