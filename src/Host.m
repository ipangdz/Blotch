#import "Native.h"
ANApp *A;
ANPane *C;
static NSData *readback;
BOOL On(NSString *name) {
    return [A.prefs boolForKey:name];
}
static NSString *ScreenID(NSScreen *screen) {
    CGDirectDisplayID d = [screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
    CFUUIDRef uuid = CGDisplayCreateUUIDFromDisplayID(d);
    if (!uuid)
        return Format(@"%u", d);
    NSString *s = CFBridgingRelease(CFUUIDCreateString(NULL, uuid));
    CFRelease(uuid);
    return s;
}

uint64_t an_size(const void *name, size_t n) {
    readback = [String([C value:UTF(name, n)]) dataUsingEncoding:NSUTF8StringEncoding];
    return readback.length;
}
uint64_t an_read(void *out, size_t n) {
    if (n != readback.length)
        return 0;
    [readback getBytes:out length:n];
    readback = nil;
    return n;
}
uint8_t an_set(const void *key, size_t n, const void *v, size_t m) {
    NSString *k = UTF(key, n), *value = UTF(v, m);
    if ([k hasPrefix:@"pref."]) {
        k = [k substringFromIndex:5];
        [A.prefs setObject:value forKey:[k isEqual:@"visible"] ? [C displayKey:k] : k];
    } else
        C.state[k] = value;
    return 0;
}
uint8_t an_area(uint64_t w, uint64_t h) {
    C.playerInset = !C.overlay && C.playerView ? NSMaxY(C.playerView.frame) : 0;
    [C sizeTo:NSMakeSize(w, h + C.playerInset)];
    return 0;
}
static void ShowChoices(ANPane *p, NSMenu *menu) {
    p.holding = YES;
    [menu popUpMenuPositioningItem:nil atLocation:NSEvent.mouseLocation inView:nil];
    p.holding = NO;
    if (p.dirty && !p.editing && p.window.isVisible)
        [p render];
}
static void Pick(ANPane *p, NSString *value) {
    if ([value isEqual:@"release"] || [value isEqual:@"corners"] || [value isEqual:@"shortcutTarget"]) {
        ShowChoices(p, ChoiceMenu(p, value));
        return;
    }
    if ([value isEqual:@"start"]) {
        [p menu:On(@"agentOptIn") ? @[ @"Home", @"Tray", @"Widgets", @"Agents" ] : @[ @"Home", @"Tray", @"Widgets" ]
            selected:^(NSString *s) {
                [A.prefs setObject:[s isEqual:@"Agents"] ? @"work" : s.lowercaseString forKey:@"start"];
                [p render];
            }];
        return;
    }
    if ([@[ @"notch", @"island" ] containsObject:value])
        [A.prefs setObject:value forKey:[p displayKey:@"mode"]];
    if ([@[ @"Black", @"Liquid Glass", @"Clear Glass" ] containsObject:value])
        [A.prefs setObject:value forKey:[p displayKey:@"style"]];
    [A refresh];
}
uint8_t an_perform(const void *o, size_t n, const void *d, size_t m) {
    ANPane *p = C;
    NSString *op = UTF(o, n), *data = UTF(d, m);
    if ([op isEqual:@"refresh"]) {
        [p render];
    } else if ([op isEqual:@"collapse"]) {
        [p collapse];
    } else if ([op isEqual:@"choose"]) {
        Pick(p, data);
    } else if ([op isEqual:@"focusSearch"]) {
        [p.window makeKeyWindow];
        for (NSView *v in p.container.subviews)
            if ([v.identifier isEqual:@"musicSearch"] && [v isKindOfClass:NSTextField.class])
                [p.window makeFirstResponder:v];
    } else if ([op isEqual:@"more"]) {
        NSMenu *menu = PanelMenu(p);
        p.holding = YES;
        [menu popUpMenuPositioningItem:nil atLocation:NSEvent.mouseLocation inView:nil];
        p.holding = NO;
        [p hover:NO];
    } else if ([op isEqual:@"selectDisplay"]) {
        NSArray *screens = NSScreen.screens;
        NSMutableArray *names = [NSMutableArray array];
        for (NSScreen *s in screens)
            [names addObject:Format(@"%lu · %@", names.count + 1, s.localizedName)];
        [p menu:names
            selected:^(NSString *name) {
                p.display = screens[[names indexOfObject:name]];
                [p render];
            }];
    } else if ([op isEqual:@"changed"]) {
        if ([data isEqual:@"alwaysDark"]) {
            for (ANPane *pane in A.panes)
                UpdateGlassContrast(pane);
        }
        if ([data isEqual:@"menuBarIcon"]) {
            [A updateMenuBar];
            [p render];
            return 0;
        }
        if ([data isEqual:@"shortcutInPanel"]) {
            [p.state removeObjectsForKeys:@[ @"recordKey", @"keyHint" ]];
            [p render];
            return 0;
        }
        if ([data isEqual:@"roundCorners"]) {
            A.roundCorners = On(@"roundCorners");
            // Refresh skips live editors. Repaint them without rebuilding the
            // field, changing its selection or ending composition.
            for (ANPane *pane in A.panes) {
                if (!pane.editing)
                    continue;
                for (NSView *v in pane.container.subviews)
                    v.needsDisplay = YES;
                for (NSView *v in [pane.scroll.documentView subviews])
                    v.needsDisplay = YES;
            }
        }
        if ([data isEqual:@"visible"])
            [A displays];
        ActivitySettingChanged(data);
        if ([data isEqual:@"agentOptIn"]) {
            BOOL enabled = On(@"agentOptIn");
            [A.item.menu itemWithTitle:@"Agents"].hidden = !enabled;
            UpdateAgentShortcut();
            [p.state removeObjectForKey:@"setupNote"];
            WorkConnect();
            if (!enabled) {
                for (ANPane *pane in A.panes.copy) {
                    if (![@[ @"conversation", @"work" ] containsObject:pane.state[@"page"]])
                        continue;
                    if (pane.overlay)
                        [pane act:@"page:home"];
                    else
                        [pane collapse];
                }
            }
        }
        if ([data isEqual:@"decisions"] && !On(@"decisions"))
            CancelPendingDecisions();
        if (([data isEqual:@"showMusicVideo"] && !On(@"showMusicVideo")) ||
            ([data isEqual:@"catalog"] && !On(@"catalog")))
            EndYouTube();
        if ([data isEqual:@"blockMusicAds"] || ([data isEqual:@"catalog"] && !On(@"catalog")))
            MusicFilterChanged();
        if ([data isEqual:@"catalog"] || [data isEqual:@"autoplay"])
            QueueOptionsChanged();
        if ([data isEqual:@"catalog"] && !On(@"catalog")) {
            for (ANPane *pane in A.panes)
                [pane.state removeObjectsForKeys:@[
                    @"imageLookups", @"resolvingImage", @"Artists", @"Albums", @"catalogTicket", @"catalogQuery", @"catalogNote", @"results", @"resultNote", @"mixSeed",
                    @"collection"
                ]];
        }
        if ([data isEqual:@"lyricStrip"] || [data isEqual:@"lyricsOnline"]) {
            if ([data isEqual:@"lyricsOnline"]) {
                for (NSMutableDictionary *state in A.songPlayback ? @[ A.data, A.songPlayback ] : @[ A.data ])
                    if (![state[@"lyricLines"] count])
                        [state removeObjectsForKeys:@[ @"lyricKey", @"lyricRequest" ]];
            }
            UpdateLyrics();
        }
        if ([data isEqual:@"waveform"])
            ConfigureWaveform();
        if ([data isEqual:@"media"]) {
            MusicConnect();
        }
        ConfigureServices(data);
        [A refresh];
    } else if ([op isEqual:@"record"]) {
        ToggleRecording(p);
    } else if ([op isEqual:@"agentSettings"]) {
        ANPane *settings = [A make:@"settings" screen:p.display];
        settings.state[@"section"] = @"Agents";
        [settings show];
    } else if ([op isEqual:@"settings"] || [op isEqual:@"basket"]) {
        [[A make:op screen:p.display] show];
    } else if ([op isEqual:@"welcome"]) {
        ShowWelcome(p.display);
    } else if ([op isEqual:@"launchAtLogin"]) {
        ToggleLogin(p);
    } else if ([op isEqual:@"checkUpdate"] || [op isEqual:@"autoUpdates"]) {
        UpdateAction(p, op);
    } else if ([op isEqual:@"popout"]) {
        [p popout];
    } else if ([op isEqual:@"error"]) {
        [p warn:data];
    } else if ([op isEqual:@"quit"]) {
        [NSApp terminate:nil];
    } else if ([op isEqual:@"connect"]) {
        InstallBridge();
    } else if (!PreferenceAction(p, op, data) && !VideoAction(p, op) && !WorkAction(p, op, data) &&
               !LibraryAction(p, op, data) && !MusicAction(p, op, data))
        ServiceAction(p, op, data);
    return 0;
}

// Route a trackpad or Magic Mouse event before a nested list consumes it.
static BOOL NavigateWindow(NSWindow *window, NSEvent *event) {
    BOOL swipe = event.type == NSEventTypeSwipe;
    if (!swipe && (event.type != NSEventTypeScrollWheel || !event.hasPreciseScrollingDeltas))
        return NO;
    ANPane *pane = (ANPane *)window.delegate;
    NSPoint delta = swipe ? NSMakePoint(event.deltaX * 64, event.deltaY * 64)
                          : NSMakePoint(event.scrollingDeltaX, event.scrollingDeltaY);
    return [pane pageDelta:delta
                     phase:swipe ? NSEventPhaseEnded : event.phase
                  momentum:swipe ? NSEventPhaseNone : event.momentumPhase
                      time:event.timestamp];
}
@interface ANSettingsWindow : NSWindow
@end
@implementation ANSettingsWindow
// AppKit flattens both glass styles in a background window. Keep the
// material visible while another application has keyboard focus.
- (BOOL)_hasActiveAppearanceIgnoringKeyFocus {
    return YES;
}
- (void)sendEvent:(NSEvent *)event {
    if (!NavigateWindow(self, event))
        [super sendEvent:event];
}
@end

@interface ANPanel : NSPanel
@end
@implementation ANPanel
- (void)sendEvent:(NSEvent *)event {
    if (!NavigateWindow(self, event))
        [super sendEvent:event];
}
// AppKit asks this appearance-only question
// before drawing glass in a nonactivating panel. Keep real keyboard focus
// with the foreground app. Older systems that don't ask use normal AppKit.
- (BOOL)_hasActiveAppearanceIgnoringKeyFocus {
    return YES;
}
- (BOOL)canBecomeKeyWindow {
    return YES;
}
- (BOOL)canBecomeMainWindow {
    return NO;
}
@end

@interface ANMenuItem : NSMenuItem
@property(copy) void (^picked)(void);
@end
@implementation ANMenuItem
- (void)run:(id)sender {
    if (self.picked)
        self.picked();
}
@end
static void AddMenu(NSMenu *menu, NSString *name, NSString *shortcut, void (^click)(void)) {
    ANMenuItem *item = [[ANMenuItem alloc] initWithTitle:name action:@selector(run:) keyEquivalent:shortcut];
    item.target = item;
    item.picked = click;
    [menu addItem:item];
}

NSMenu *ChoiceMenu(ANPane *pane, NSString *choice) {
    if ([choice isEqual:@"release"]) {
        NSMenu *releases = [[NSMenu alloc] initWithTitle:@"Version"];
        NSArray *history = pane.state[@"history"];
        for (NSUInteger i = 0; i < history.count; ++i) {
            AddMenu(releases, history[i][@"version"], @"", ^{
                pane.state[@"releaseIndex"] = @(i);
                [pane render];
            });
            releases.itemArray.lastObject.state = [pane.state[@"releaseIndex"] integerValue] == (NSInteger)i;
        }
        return releases;
    }
    BOOL corners = [choice isEqual:@"corners"];
    NSString *flag = corners ? @"roundCorners" : @"shortcutInPanel";
    NSArray *options = corners ? @[ @"Soft", @"Fully Round" ] : @[ @"New Window", @"Notch or Island" ];
    NSMenu *menu = [[NSMenu alloc] initWithTitle:corners ? @"Corners" : @"Open shortcuts in"];
    for (NSUInteger index = 0; index < options.count; index++) {
        AddMenu(menu, options[index], @"", ^{
            if (On(flag) != index)
                [pane act:Format(@"toggle:%@", flag)];
        });
        menu.itemArray.lastObject.state = On(flag) == index ? NSControlStateValueOn : NSControlStateValueOff;
    }
    return menu;
}

NSMenu *PanelMenu(ANPane *p) {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"More"];
    void (^entry)(NSString *, NSString *, NSString *) = ^(NSString *title, NSString *action, NSString *icon) {
        AddMenu(menu, title, @"", ^{
            [p act:action];
        });
        NSMenuItem *item = menu.itemArray.lastObject;
        item.representedObject = action;
        item.image = [NSImage imageWithSystemSymbolName:icon accessibilityDescription:nil];
    };
    if ([p.state[@"page"] isEqual:@"home"]) {
        entry(@"Search music…", @"find:youtube", @"magnifyingglass");
        entry(@"Liked Songs", @"library:liked", @"heart");
        entry(@"Queue", @"library:queue", @"list.bullet");
        entry(@"Open audio…", @"openAudio", @"folder");
        NSDictionary *music = PaneMusic(p);
        if ([music[@"musicPage"] boolValue])
            entry(p.playerView ? @"Hide YouTube Music" : @"Show YouTube Music", @"openSource", @"music.note");
        else if ([p.state[@"kind"] isEqual:@"detail"] && [music[@"title"] length]) {
            if ((![music[@"isVideo"] boolValue] && ![p.state[@"videoOpen"] boolValue]) ||
                ([p.state[@"videoOpen"] boolValue] && [music[@"bundle"] length]))
                entry(@"Show source", @"openSource", @"arrow.up.right");
            if (![music[@"embedded"] boolValue] &&
                ([music[@"browser"] boolValue] || [music[@"site"] length] || [music[@"isVideo"] boolValue]))
                entry(@"Choose video window…", @"videoWindow", @"macwindow");
            if ([music[@"isVideo"] boolValue] || [p.state[@"videoOpen"] boolValue]) {
                entry(@"Find lyrics on LRCLIB", @"lyricSearch", @"text.magnifyingglass");
                entry(@"Open lyric file…", @"lyricFile", @"text.document");
            }
        }
        [menu addItem:NSMenuItem.separatorItem];
        if (On(@"shortcuts")) {
            if (On(@"agentOptIn"))
                entry(@"Agents", @"page:work", @"terminal");
            entry(@"File Tray", @"page:tray", @"tray");
            entry(@"Focus", @"page:focus", @"timer");
            entry(@"Quick Notes", @"page:note", @"square.and.pencil");
            [menu addItem:NSMenuItem.separatorItem];
        }
    }
    if ([p.state[@"page"] isEqual:@"clips"] && A.clips.count) {
        entry(@"Clear Clipboard History…", @"clearClips", @"trash");
        [menu addItem:NSMenuItem.separatorItem];
    }
    if (p.overlay) {
        BOOL pinned = [p.state[@"pinned"] boolValue];
        entry(pinned ? @"Unpin" : @"Keep open", @"pin", pinned ? @"pin.slash" : @"pin");
        entry(@"Detach", @"popout", @"arrow.up.right");
    }
    if (On(@"recording") || A.data[@"recorder"])
        entry(A.data[@"recorder"] ? @"Stop recording" : @"Record screen…", @"record", @"record.circle");
    entry(@"Settings…", @"settings", @"gearshape");
    if (!On(@"menuBarIcon")) {
        [menu addItem:NSMenuItem.separatorItem];
        entry(@"Quit Blotch", @"quit", @"power");
    }
    return menu;
}

@implementation ANPane
{
    NSPoint _pageTravel;
    BOOL _movingPlayer;
    NSRect _previousHoverFrame;
    id _transitionGlobal, _transitionLocal;
    NSTimeInterval _pageTime;
    BOOL _pageTurned, _verticalScroll, _pageEnded;
}
- (BOOL)pageDelta:(NSPoint)d phase:(NSEventPhase)phase momentum:(NSEventPhase)momentum time:(double)time {
    // A focused field must not prevent going back from Search or Notes.
    // Leave drag selections and marked input to the editor.
    BOOL back = _backButton.enabled && _backButton.window == _window;
    BOOL root = _overlay && [_state[@"expanded"] boolValue] && !_editing &&
                [@[ @"home", @"tray", @"widgets", @"work" ] containsObject:_state[@"page"]];
    if ((!back && !root) || _holding || A.locked || NSEvent.pressedMouseButtons ||
        ([_window.firstResponder isKindOfClass:NSTextView.class] &&
         [(NSTextView *)_window.firstResponder hasMarkedText]))
        return NO;
    if (momentum)
        return _pageTurned;
    if ((phase & (NSEventPhaseBegan | NSEventPhaseMayBegin)) || _pageEnded || time - _pageTime > .25) {
        _pageTravel = NSZeroPoint;
        _verticalScroll = _pageTurned = NO;
    }
    _pageTime = time;
    _pageEnded = (phase & (NSEventPhaseCancelled | NSEventPhaseEnded)) != 0;
    if (_pageTurned || _verticalScroll || (phase & NSEventPhaseCancelled))
        return _pageTurned;
    _pageTravel.x += d.x;
    _pageTravel.y += d.y;
    CGFloat x = fabs(_pageTravel.x), y = fabs(_pageTravel.y);
    if (y >= 6 && y >= x) {
        _verticalScroll = YES;
        return NO;
    }
    BOOL next = _pageTravel.x < 0;
    if (back && next)
        return NO;
    if (x < 34 || x < y * 1.6)
        return x > 5 && x > y * 1.6;
    _pageTurned = YES;
    if (back) {
        NSButton *button = _backButton;
        if (![_window makeFirstResponder:nil])
            return NO;
        [button sendAction:button.action to:button.target];
        if ([_state[@"kind"] isEqual:@"settings"])
            return YES;
    } else {
        [self act:@"swipe" input:next ? @"next" : @"previous"];
    }
    if (On(@"motion") && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
        for (NSView *v in _container.subviews) {
            if (NSMinY(v.frame) < [_state[@"inset"] doubleValue] + 56)
                continue;
            v.wantsLayer = YES;
            CABasicAnimation *slide = [CABasicAnimation animationWithKeyPath:@"transform.translation.x"];
            slide.fromValue = next ? @24 : @(-24);
            slide.toValue = @0;
            slide.duration = .22;
            slide.timingFunction = [CAMediaTimingFunction functionWithControlPoints:.21 :.83 :.28 :1];
            [v.layer addAnimation:slide forKey:@"page"];
        }
    }
    return YES;
}
- (instancetype)initWithKind:(NSString *)kind screen:(NSScreen *)screen {
    if (!(self = [super init]))
        return nil;
    _display = screen ?: NSScreen.mainScreen;
    _state = [@{
        @"kind" : kind,
        @"page" : @"home",
        @"section" : @"Appearance",
        @"group" : @"Agents",
        @"project" : @""
    } mutableCopy];
    _fields = [NSMutableDictionary dictionary];
    _overlay = [kind isEqual:@"panel"];
    BOOL welcome = [kind isEqual:@"welcome"];
    BOOL settings = [kind isEqual:@"settings"] || welcome, floating = !_overlay && !settings;
    if (!settings) {
        ANPanel *panel = [[ANPanel alloc]
            initWithContentRect:NSMakeRect(0, 0, 1, 1)
                      styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                        backing:NSBackingStoreBuffered
                          defer:NO];
        panel.becomesKeyOnlyIfNeeded = YES;
        panel.hidesOnDeactivate = NO;
        panel.floatingPanel = YES;
        panel.level = NSStatusWindowLevel + 2;
        panel.collectionBehavior =
            NSWindowCollectionBehaviorCanJoinAllApplications | NSWindowCollectionBehaviorCanJoinAllSpaces |
            NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorStationary |
            NSWindowCollectionBehaviorIgnoresCycle;
        panel.movableByWindowBackground = floating;
        panel.movable = floating;
        panel.opaque = NO;
        panel.backgroundColor = NSColor.clearColor;
        panel.hasShadow = floating;
        panel.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        _window = panel;
    } else {
        NSWindowStyleMask style =
            NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable;
        if (settings)
            style |= NSWindowStyleMaskFullSizeContentView;
        _window = [[ANSettingsWindow alloc] initWithContentRect:NSMakeRect(0, 0, 540, 380)
                                                      styleMask:style
                                                        backing:NSBackingStoreBuffered
                                                          defer:NO];
        _window.titlebarAppearsTransparent = settings;
        _window.titleVisibility = settings ? NSWindowTitleHidden : NSWindowTitleVisible;
        _window.title = welcome ? @"Welcome to Blotch" : @"Blotch Settings";
        if (welcome)
            _window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        _window.movableByWindowBackground = YES;
        _window.tabbingMode = NSWindowTabbingModeDisallowed;
    }
    _window.releasedWhenClosed = NO;
    _window.delegate = self;
    _window.acceptsMouseMovedEvents = YES;
    BuildRoot(self);
    return self;
}
- (NSString *)displayKey:(NSString *)key {
    return Format(@"%@.%@", ScreenID(_display), key);
}
- (id)value:(NSString *)name {
    if ([name hasPrefix:@"pref."]) {
        NSString *k = [name substringFromIndex:5];
        if ([k isEqual:@"visible"])
            return [A.prefs objectForKey:[self displayKey:k]] ?: @YES;
        if ([k isEqual:@"start"] && !On(@"agentOptIn") && [[A.prefs stringForKey:k] isEqual:@"work"])
            return @"home";
        if ([k isEqual:@"waveStyle"]) {
            // Preserve old profiles without rewriting them until the user picks a style.
            NSString *oldStyle = [A.prefs stringForKey:k];
            if ([oldStyle isEqual:@"Rapat"])
                return @"Dense";
            if ([oldStyle isEqual:@"Kontur"])
                return @"Contour";
            if ([oldStyle isEqual:@"Batang"])
                return @"Bars";
        }
        return [A.prefs objectForKey:k];
    }
    if ([name isEqual:@"switchingMedia"])
        return @(A.data[@"pendingIcon"] != nil);
    if ([name isEqual:@"secureCard"])
        return @(_state[@"question"][@"key"] != nil);
    if ([name isEqual:@"editing"])
        return @(_editing || _holding);
    if ([name isEqual:@"songHeight"]) {
        CGFloat visible = (_window.screen ?: _display).visibleFrame.size.height;
        return @(floor(MAX(440, MIN(616, visible - 16 - ([_state[@"warning"] length] ? 40 : 0)))));
    }
    // The Blood clock accepts whole seconds. Preserve subsecond data for seeking and LRC.
    if ([name isEqual:@"music.elapsed"])
        return @([PaneMusic(self)[@"elapsed"] unsignedIntegerValue]);
    if ([name isEqual:@"inlineHeight"])
        return @(_overlay && _playerView ? NSHeight(_playerView.frame) + 12 : 0);
    if ([name isEqual:@"timedLyrics"])
        return @(HasPaneLyrics(self) && [[PlaybackState(self)[@"lyricLines"] firstObject] objectForKey:@"time"] != nil);
    if ([name isEqual:@"lyricsMatched"])
        return @(HasPaneLyrics(self));
    if ([name isEqual:@"version"])
        return [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    if ([name isEqual:@"displayName"])
        return _display.localizedName;
    NSArray *chain = [name componentsSeparatedByString:@"."];
    NSString *root = chain.firstObject;
    BOOL playback = [root isEqual:@"music"] || [root isEqual:@"lyricNote"] || [root isEqual:@"lyricStrip"];
    id v = playback ? PlaybackState(self)[root] : (_state[root] ?: A.data[root]);
    for (NSUInteger i = 1; i < chain.count; i++) {
        NSString *k = chain[i];
        if ([v isKindOfClass:NSArray.class])
            v = [k isEqual:@"count"] ? @([v count]) : At(v, k.integerValue);
        else if ([v isKindOfClass:NSDictionary.class])
            v = v[k];
        else
            return nil;
    }
    return v;
}
- (void)act:(NSString *)key {
    [self act:key input:@""];
}
- (void)act:(NSString *)key input:(NSString *)input {
    if (!key.length || A.locked)
        return;
    ANPane *prior = C;
    C = self;
    _state[@"action"] = key;
    _state[@"input"] = input ?: @"";
    an_event();
    if ([key isEqual:@"page:note"] || ([key isEqual:@"open"] && [_state[@"page"] isEqual:@"note"]))
        [self focusNote];
    [_state removeObjectForKey:@"input"];
    C = prior;
}
- (void)menu:(NSArray<NSString *> *)items selected:(void (^)(NSString *))block {
    NSMenu *menu = [NSMenu new];
    for (NSString *s in items)
        AddMenu(menu, s, @"", ^{
            block(s);
        });
    if ([_state[@"page"] isEqual:@"clips"])
        [menu itemWithTitle:_state[@"clipType"] ?: @"All"].state = NSControlStateValueOn;
    ShowChoices(self, menu);
}
// Keep a hidden panel out of the hit-test path. Mouse moves wake it without a
// polling timer or a transparent window stealing clicks from the menu bar.
- (NSRect)idleRegion {
    // The shell can still be shrinking. Only its final resting area should wake it.
    NSRect screen = _display.frame;
    CGFloat margin = [_state[@"island"] boolValue] ? ceil(_display.safeAreaInsets.top) + 7 : 0;
    NSRect area =
        NSMakeRect(round(NSMidX(screen) - _target.width / 2), NSMaxY(screen) - margin - _target.height,
                   _target.width, _target.height + margin + 1);
    return area;
}
- (void)trackIdleAt:(NSPoint)point {
    if (!_idleLocal || A.locked || _holding)
        return;
    BOOL inside = NSPointInRect(point, self.idleRegion);
    if (inside == !_window.ignoresMouseEvents)
        return;
    _window.ignoresMouseEvents = !inside;
    _window.alphaValue = inside ? 1 : 0;
    if (inside)
        [self hover:YES];
    else
        _generation++;
}
- (void)watchIdle:(BOOL)enabled {
    if (enabled == (_idleLocal != nil)) {
        if (enabled)
            [self trackIdleAt:NSEvent.mouseLocation];
        return;
    }
    if (!enabled) {
        if (_idleGlobal)
            [NSEvent removeMonitor:_idleGlobal];
        [NSEvent removeMonitor:_idleLocal];
        _idleGlobal = _idleLocal = nil;
        _window.alphaValue = 1;
        _window.ignoresMouseEvents = NO;
        _generation++;
        return;
    }
    __weak ANPane *weakSelf = self;
    NSEventMask mask = NSEventMaskMouseMoved | NSEventMaskLeftMouseDragged;
    _idleGlobal = [NSEvent addGlobalMonitorForEventsMatchingMask:mask
                                                         handler:^(NSEvent *e) {
                                                             [weakSelf trackIdleAt:NSEvent.mouseLocation];
                                                         }];
    _idleLocal = [NSEvent addLocalMonitorForEventsMatchingMask:mask
                                                       handler:^NSEvent *(NSEvent *e) {
                                                           [weakSelf trackIdleAt:NSEvent.mouseLocation];
                                                           return e;
                                                       }];
    [self trackIdleAt:NSEvent.mouseLocation];
}
- (NSPoint)pointerLocation {
    return NSEvent.mouseLocation;
}
- (void)endPointerTransition {
    if (_transitionGlobal)
        [NSEvent removeMonitor:_transitionGlobal];
    if (_transitionLocal)
        [NSEvent removeMonitor:_transitionLocal];
    _transitionGlobal = _transitionLocal = nil;
    _previousHoverFrame = NSZeroRect;
}
- (void)transitionEvent:(NSEvent *)event {
    if (NSIsEmptyRect(_previousHoverFrame))
        return;
    NSPoint point = self.pointerLocation;
    BOOL arrived = NSPointInRect(point, [self frameForSize:_target]);
    BOOL clicked = event.type == NSEventTypeLeftMouseDown || event.type == NSEventTypeRightMouseDown ||
                   event.type == NSEventTypeOtherMouseDown;
    if (!arrived && !clicked && NSPointInRect(point, _previousHoverFrame))
        return;
    [self endPointerTransition];
    if (arrived)
        _generation++;
    else
        [self hover:NO];
}
// A click near the bottom of a tall page can put the pointer below its
// shorter replacement. Preserve just that path, without an invisible
// window intercepting clicks or a time limit on reaching the new page.
- (void)preparePointerTransition {
    NSRect previous = NSIsEmptyRect(_previousHoverFrame) ? [self frameForSize:_canvas.frame.size] : _previousHoverFrame;
    NSPoint point = self.pointerLocation;
    if (![_state[@"expanded"] boolValue] || !NSPointInRect(point, previous) ||
        NSPointInRect(point, [self frameForSize:_target])) {
        [self endPointerTransition];
        return;
    }
    if (!NSIsEmptyRect(_previousHoverFrame))
        return;
    _previousHoverFrame = previous;
    _generation++;
    __weak ANPane *pane = self;
    NSEventMask mask = NSEventMaskMouseMoved | NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseDown |
                       NSEventMaskRightMouseDown | NSEventMaskOtherMouseDown;
    _transitionGlobal = [NSEvent addGlobalMonitorForEventsMatchingMask:mask
                                                               handler:^(NSEvent *event) {
                                                                   [pane transitionEvent:event];
                                                               }];
    _transitionLocal = [NSEvent addLocalMonitorForEventsMatchingMask:mask
                                                             handler:^NSEvent *(NSEvent *event) {
                                                                 [pane transitionEvent:event];
                                                                 return event;
                                                             }];
}
- (void)hover:(BOOL)inside {
    if (!_overlay)
        return;
    NSInteger ticket = ++_generation;
    Later(inside ? .17 : .36, ^{
        if (ticket != self.generation || !self.window.isVisible || self.holding)
            return;
        NSPoint point = self.pointerLocation;
        BOOL here = NSPointInRect(point, self.idleLocal ? self.idleRegion : [self frameForSize:self.canvas.frame.size]);
        if (!NSIsEmptyRect(self->_previousHoverFrame)) {
            if (!here && NSPointInRect(point, self->_previousHoverFrame))
                return;
            if (!here || NSPointInRect(point, [self frameForSize:self.target]))
                [self endPointerTransition];
        }
        if (here == inside)
            [self act:inside ? @"hover" : @"leave"];
    });
}
- (void)collapse {
    _generation++;
    [self endPointerTransition];
    if (!_overlay) {
        [_window close];
        return;
    }
    [self.window makeFirstResponder:nil];
    [_window resignKeyWindow];
    _editing = NO;
    _state[@"expanded"] = @NO;
    _state[@"pinned"] = @NO;
    _state[@"warning"] = @"";
    [_state removeObjectsForKeys:@[ @"question", @"selected", @"detail", @"agent", @"clips" ]];
    [_fields removeAllObjects];
    [self render];
}
- (ANPane *)popout {
    if (_overlay && ([_state[@"page"] isEqual:@"home"] || [_state[@"page"] isEqual:@"find"])) {
        for (ANPane *pane in A.panes.copy) {
            if (![pane.state[@"kind"] isEqual:@"detail"] || ![pane.state[@"detachedMusic"] boolValue])
                continue;
            TransferYouTube(self, pane);
            if ([_state[@"page"] isEqual:@"find"]) {
                [pane.fields addEntriesFromDictionary:_fields];
                [pane.state addEntriesFromDictionary:_state];
                pane.state[@"kind"] = @"detail";
                [pane render];
            } else {
                if (PlaybackState(self) == PlaybackState(pane) && [_state[@"karaokeOpen"] boolValue] && HasPaneLyrics(self))
                    pane.state[@"lyricsOpen"] = @YES;
                [pane act:@"page:home"];
            }
            [pane.window orderFrontRegardless];
            [self collapse];
            return pane;
        }
    }
    ANPane *copy = [A make:@"detail" screen:_display];
    [copy.state addEntriesFromDictionary:_state];
    copy.state[@"kind"] = @"detail";
    copy.state[@"expanded"] = @YES;
    if ([_state[@"page"] isEqual:@"home"] || [_state[@"page"] isEqual:@"find"]) {
        copy.state[@"detachedMusic"] = @YES;
        if ([copy.state[@"karaokeOpen"] boolValue] && HasPaneLyrics(copy))
            copy.state[@"lyricsOpen"] = @YES;
        [copy.state removeObjectForKey:@"karaokeOpen"];
        TransferYouTube(self, copy);
    }
    [copy.fields addEntriesFromDictionary:_fields];
    [copy show];
    if (_overlay)
        [self collapse];
    return copy;
}
- (void)warn:(NSString *)why {
    _state[@"warning"] = why;
    [self render];
    Later(5, ^{
        if ([self.state[@"warning"] isEqual:why] && self.window.isVisible) {
            self.state[@"warning"] = @"";
            [self render];
        }
    });
}
- (void)show {
    [self showAtOrigin:nil];
}
- (void)showAtOrigin:(NSValue *)origin {
    [self render];
    if (A.locked)
        return;
    if (origin) {
        // Keep the user's drag position between toggles when it still fits.
        NSRect frame = _window.frame;
        frame.origin = origin.pointValue;
        for (NSScreen *screen in NSScreen.screens)
            if (NSContainsRect(screen.visibleFrame, frame)) {
                _display = screen;
                [_window setFrameOrigin:frame.origin];
                break;
            }
    }
    if (_overlay || [_state[@"kind"] isEqual:@"basket"])
        [_window orderFrontRegardless];
    else {
        [_window makeKeyAndOrderFront:nil];
        if ([_state[@"page"] isEqual:@"note"])
            [self focusNote];
        else
            [_window makeFirstResponder:nil];
        if (!A.testing)
            [NSApp activateIgnoringOtherApps:YES];
    }
}
- (void)focusNote {
    NSTextView *editor = _noteScroll.documentView;
    if (!editor || ![_state[@"page"] isEqual:@"note"] || !_window.isVisible)
        return;
    [_window makeKeyWindow];
    if ([_window makeFirstResponder:editor]) {
        editor.selectedRange = NSMakeRange(editor.string.length, 0);
        [editor scrollRangeToVisible:editor.selectedRange];
    }
}
// Keep the text view, undo manager and insertion point alive throughout a drag.
- (void)resizeNote:(NSRect)frame {
    if (!_noteScroll || ![_state[@"page"] isEqual:@"note"])
        return;
    [_link invalidate];
    _link = nil;
    NSRect screen = (_window.screen ?: _display).visibleFrame;
    CGFloat top = NSMaxY(_window.frame), minimum = 264 + [_state[@"inset"] doubleValue];
    CGFloat width = round(MAX(432, MIN(NSWidth(frame), NSWidth(screen))));
    CGFloat height = round(MAX(minimum, MIN(NSHeight(frame), top - NSMinY(screen))));
    _state[@"noteExtraW"] = @(width - 432);
    _state[@"noteExtraH"] = @(height - minimum);
    [A.prefs setDouble:width - 432 forKey:@"noteExtraW"];
    [A.prefs setDouble:height - minimum forKey:@"noteExtraH"];
    _target = NSMakeSize(width, height);
    if (_overlay)
        [self frame:_target];
    else {
        CGFloat x = MAX(NSMinX(screen), MIN(NSMinX(frame), NSMaxX(screen) - width));
        [_window setFrame:NSMakeRect(x, top - height, width, height) display:NO];
        UpdateOutline(self);
    }
    _container.alphaValue = 1;
    NSTextView *editor = _noteScroll.documentView;
    editor.minSize = _noteScroll.contentSize;
    [editor sizeToFit];
}
// The saved origin follows user drags only. Expanding lyrics or resizing
// around the Dock can move the window temporarily without changing its home.
static NSPoint FitPlayer(NSPoint proposed, NSSize size, NSRect safe) {
    return NSMakePoint(MAX(NSMinX(safe), MIN(proposed.x, NSMaxX(safe) - size.width)),
                       MAX(NSMinY(safe), MIN(proposed.y, NSMaxY(safe) - size.height)));
}
- (void)rememberPlayerOrigin {
    if (![_state[@"detachedMusic"] boolValue] || A.locked || !_window.isVisible)
        return;
    _display = _window.screen ?: _display;
    NSRect safe = _display.visibleFrame;
    NSPoint point = FitPlayer(_window.frame.origin, _window.frame.size, safe);
    [A.prefs setObject:@{
        @"display" : ScreenID(_display),
        @"x" : @(point.x - NSMinX(safe)),
        @"y" : @(point.y - NSMinY(safe))
    }
                forKey:@"playerPosition"];
}
- (void)windowWillMove:(NSNotification *)note {
    _movingPlayer = [_state[@"detachedMusic"] boolValue];
}
- (void)windowDidMove:(NSNotification *)note {
    if (!_movingPlayer || _songMotion)
        return;
    _movingPlayer = NO;
    [self rememberPlayerOrigin];
}
- (NSPoint)playerOriginForSize:(NSSize)size {
    NSDictionary *saved = [A.prefs dictionaryForKey:@"playerPosition"];
    NSPoint offset = NSMakePoint(24, 24);
    if (saved) {
        for (NSScreen *screen in NSScreen.screens) {
            if (![ScreenID(screen) isEqual:saved[@"display"]])
                continue;
            _display = screen;
            offset = NSMakePoint([saved[@"x"] doubleValue], [saved[@"y"] doubleValue]);
            break;
        }
    }
    NSRect safe = _display.visibleFrame;
    return FitPlayer(NSMakePoint(NSMinX(safe) + offset.x, NSMinY(safe) + offset.y), size, safe);
}
- (void)windowDidBecomeKey:(NSNotification *)n {
    if ([_state[@"section"] isEqual:@"Permissions"] && !_editing && _presented)
        [self render];
}
- (void)windowWillClose:(NSNotification *)note {
    if ([_state[@"kind"] isEqual:@"welcome"])
        [A.prefs setBool:YES forKey:@"didWelcome"];
    StopPlayerMotion(self);
    [self endPointerTransition];
    [self watchIdle:NO];
    [_link invalidate];
    _link = nil;
    [A.panes removeObject:self];
    if (OwnsYouTube(self))
        PlayerPaneClosed(self);
    if (_overlay)
        SyncWaveform();
    if ([_state[@"kind"] isEqual:@"basket"] && On(@"trayReopen") && [A.data[@"files"] count])
        [A notice:3
              head:@"File Tray"
              body:@"Reopen Tray"
            symbol:@"tray.and.arrow.up.fill"
              page:@"tray"
             agent:@""];
}
- (void)render {
    if (A.locked)
        return;

    if (_songMotion && !PreparingSong(self))
        StopPlayerMotion(self);
    NSString *mode = [A.prefs stringForKey:[self displayKey:@"mode"]];
    BOOL island = mode ? [mode isEqual:@"island"] : _display.safeAreaInsets.top == 0;
    _state[@"island"] = @(island);
    _state[@"style"] = [A.prefs stringForKey:[self displayKey:@"style"]] ?:
                          [A.prefs stringForKey:@"defaultMaterial"] ?: @"Black";
    [_state removeObjectForKey:@"cameraShift"];
    if ([_state[@"kind"] isEqual:@"welcome"])
        PrepareWelcome(self);
    CGFloat top = _display.safeAreaInsets.top;
    CGFloat gap = top > 0 ? _display.frame.size.width - _display.auxiliaryTopLeftArea.size.width -
                                _display.auxiliaryTopRightArea.size.width
                          : 0;
    _state[@"cameraFree"] = @(top <= 0);
    _state[@"bar"] = @(MAX(34, ceil(top)));
    _state[@"inset"] = @(_overlay && !island ? ceil(top) : 0);
    LayoutYouTube(self);
    _state[@"camera"] = @(gap > 0 && gap < 400 ? 2 * ceil(gap / 2) + 12 : 164);
    if ([_state[@"page"] isEqual:@"note"] && [_state[@"expanded"] boolValue]) {
        NSSize screen = (_window.screen ?: _display).visibleFrame.size;
        _state[@"noteExtraW"] = @(MAX(0, MIN(screen.width - 432, [A.prefs doubleForKey:@"noteExtraW"])));
        _state[@"noteExtraH"] = @(MAX(0, MIN(screen.height - 300, [A.prefs doubleForKey:@"noteExtraH"])));
    } else
        _noteScroll = nil;
    if (![_state[@"page"] isEqual:@"home"])
        StopVideo(self);
    if ([_state[@"page"] isEqual:@"find"])
        PrepareLibrary(self);
    if ([_state[@"page"] isEqual:@"clips"] && ![_lastPage isEqual:@"clips"]) {
        [_fields removeObjectForKey:@"search"];
        _state[@"clipNumber"] = @1;
    }
    if ([_state[@"page"] isEqual:@"clips"])
        ServiceAction(self, @"prepareClips", _state[@"query"] ?: @"");
    if ([_lastPage isEqual:@"find"] && ![_state[@"page"] isEqual:@"find"]) {
        [_window makeFirstResponder:nil];
        [_fields removeObjectForKey:@"musicSearch"];
        [_state removeObjectsForKeys:@[
            @"imageLookups", @"resolvingImage", @"Artists", @"Albums", @"catalogTicket", @"catalogQuery", @"catalogNote", @"resultNote", @"rows", @"mixSeed", @"collection"
        ]];
    }
    if ([_state[@"kind"] isEqual:@"settings"]) {
        _state[@"group"] = _state[@"section"];
        PreparePreferences(self);
    }
    BOOL transition = [_state[@"kind"] isEqual:@"welcome"] && _presented && ![_lastGroup isEqual:String(_state[@"tourStep"])];
    if ([_state[@"kind"] isEqual:@"welcome"])
        _state[@"group"] = String(_state[@"tourStep"]);
    BOOL same = [_lastPage isEqual:_state[@"page"]] && [_lastGroup isEqual:_state[@"group"]];
    _scrollPosition = same ? _scroll.contentView.bounds.origin : NSZeroPoint;
    _lastPage = _state[@"page"];
    _lastGroup = _state[@"group"];
    _scroll = nil;
    _list = nil;
    _waveView = nil;
    _activityTime = nil;
    _backButton = nil;
    _lyricView = nil;
    ANPane *prior = C;
    C = self;
    [_state removeObjectForKey:@"hideEmpty"];
    an_render();
    if (transition && On(@"motion") && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
        _container.wantsLayer = YES;
        CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
        fade.fromValue = @.5;
        fade.toValue = @1;
        fade.duration = .18;
        [_container.layer addAnimation:fade forKey:@"welcome"];
    }
    [self watchIdle:[_state[@"hideEmpty"] boolValue]];
    if ([_fields[@"settingsSearch"] length])
        SearchPreferences(self, _fields[@"settingsSearch"]);
    C = prior;
    if (_overlay)
        SyncWaveform();
    if (_scrollPosition.y > 0 && _scroll) {
        CGFloat limit = MAX(0, _scroll.documentView.frame.size.height - _scroll.contentSize.height);
        [_scroll.contentView scrollToPoint:NSMakePoint(0, MIN(_scrollPosition.y, limit))];
        [_scroll reflectScrolledClipView:_scroll.contentView];
    }
    _dirty = NO;
}
- (void)sizeTo:(NSSize)size {
    NSSize previous = _target;
    // Refreshes replace the content view. Preserve its reveal progress when
    // a media or agent update arrives during the same transition.
    CGFloat reveal = _link && NSEqualSizes(previous, size) ? _container.alphaValue : 0;
    _target = size;
    if (PreparingSong(self)) {
        [self appear];
        return;
    }
    if (_overlay) {
        if (_presented && _window.isVisible && !NSEqualSizes(previous, size))
            [self preparePointerTransition];
        BOOL animate = On(@"motion") && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion;
        if (_presented && !NSEqualSizes(previous, size) && animate) {
            // On interruption, resume from the actual visible shell.
            _start = _canvas.frame.size;
            [_link invalidate];
            _link = [_display displayLinkWithTarget:self selector:@selector(step:)];
            [self frame:_start];
            _began = CACurrentMediaTime();
            _lastTime = 0;
            [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
        } else if (!_link || !animate) {
            [_link invalidate];
            _link = nil;
            [self frame:size];
        }
    } else {
        if (!NSEqualSizes(previous, size)) {
            if (_presented && [_state[@"kind"] isEqual:@"detail"]) {
                NSRect frame = _window.frame, bounds = (_window.screen ?: _display).visibleFrame;
                frame.size = size;
                frame.origin.y = MAX(NSMinY(bounds), MIN(NSMinY(frame), NSMaxY(bounds) - size.height));
                frame.origin.x = MAX(NSMinX(bounds), MIN(NSMinX(frame), NSMaxX(bounds) - size.width));
                [_window setFrame:frame display:YES];
            } else
                [_window setContentSize:size];
        }
        if (!_presented) {
            if ([_state[@"detachedMusic"] boolValue]) {
                [_window setFrameOrigin:[self playerOriginForSize:size]];
            } else if ([_state[@"kind"] isEqual:@"detail"]) {
                NSRect bounds = _display.visibleFrame;
                // Leave room above the mini player for the expanded lyric sheet.
                CGFloat y = MAX(NSMinY(bounds), MIN(NSMinY(bounds) + 40, NSMaxY(bounds) - size.height));
                [_window setFrameOrigin:NSMakePoint(round(NSMidX(bounds) - size.width / 2), y)];
            } else
                [_window center];
        }
    }
    _presented = YES;
    [self appear];
    if (_link && ((_start.height < 60) != (_target.height < 60)))
        _container.alphaValue = reveal;
}
- (NSRect)frameForSize:(NSSize)s {
    NSRect r = _display.frame;
    CGFloat margin = [_state[@"island"] boolValue] ? ceil(_display.safeAreaInsets.top) + 7 : 0;
    if (A.demo)
        margin += [_state[@"probeOffset"] doubleValue];
    CGFloat shift = [_state[@"cameraShift"] doubleValue];
    return NSMakeRect(round(NSMidX(r) - s.width / 2 - shift), NSMaxY(r) - margin - s.height, s.width, s.height);
}
- (void)frame:(NSSize)s {
    // Allocate space once on expansion, return it once after collapse.
    // Keep the native glass and live content together on the same layer tree.
    NSSize outer = _link ? NSMakeSize(MAX(_start.width, _target.width), MAX(_start.height, _target.height)) : s;
    NSRect rect = [self frameForSize:outer];
    NSRect shell = NSMakeRect(round((outer.width - s.width) / 2), 0, s.width, s.height);
    BOOL resize = !NSEqualRects(_window.frame, rect);
    if (!resize && NSEqualRects(_canvas.frame, shell))
        return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (resize)
        [_window setFrame:rect display:NO];
    _canvas.frame = shell;
    UpdateOutline(self);
    [CATransaction commit];
}
- (void)step:(CADisplayLink *)link {
    double now = CACurrentMediaTime();
    double t = MAX(0, (link.targetTimestamp ?: now) - _began);
    if (A.samples && _lastTime > 0)
        [A.samples addObject:@((now - _lastTime) * 1000)];
    _lastTime = now;
    // Reveal the new content after the shell has room for it.
    if (_container.alphaValue < 1) {
        double progress = MIN(1, MAX(0, (t - .04) / .12));
        _container.alphaValue = progress * progress * (3 - 2 * progress);
    }
    // Critically damped spring. Normalize its end so there is no overshoot
    // and no residual jump on the last presented frame.
    const double duration = .32;
    if (t >= duration) {
        [link invalidate];
        _link = nil;
        [self frame:_target];
        return;
    }
    double u = 8 * t / duration;
    double f = (1 - (1 + u) * exp(-u)) / (1 - 9 * exp(-8));
    // Move both edges by exactly the same number of points. Rounding
    // width and origin separately used to shift the contents on odd widths.
    [self frame:NSMakeSize(2 * round((_start.width + (_target.width - _start.width) * f) / 2),
                           round(_start.height + (_target.height - _start.height) * f))];
}
@end

@implementation ANApp
- (void)updateMenuBar {
    if (!On(@"menuBarIcon")) {
        if (_item) {
            [NSStatusBar.systemStatusBar removeStatusItem:_item];
            _item = nil;
        }
        return;
    }
    if (_item)
        return;
    _item = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    NSImage *pixel = [PixelMark() copy];
    pixel.size = NSMakeSize(17, 17);
    _item.button.image = pixel;
    _item.button.accessibilityLabel = @"Blotch";
    NSMenu *menu = [NSMenu new];
    for (NSString *s in @[ @"Home", @"Tray", @"Widgets", @"Agents" ]) {
        AddMenu(menu, s, @"", ^{
            ANPane *p = A.panes.firstObject;
            for (ANPane *v in A.panes)
                if (v.overlay && v.display == NSScreen.mainScreen)
                    p = v;
            if (!p.overlay) {
                p = [A make:@"detail" screen:NSScreen.mainScreen];
                [p show];
            }
            [p act:Format(@"page:%@", [s isEqual:@"Agents"] ? @"work" : s.lowercaseString)];
        });
    }
    [menu itemWithTitle:@"Agents"].hidden = !On(@"agentOptIn");
    AddMenu(menu, @"Detached Tray", @"b", ^{
        [[A make:@"basket" screen:NSScreen.mainScreen] show];
    });
    [menu addItem:NSMenuItem.separatorItem];
    AddMenu(menu, @"Settings…", @",", ^{
        [[A make:@"settings" screen:NSScreen.mainScreen] show];
    });
    AddMenu(menu, @"Welcome to Blotch…", @"", ^{
        ShowWelcome(NSScreen.mainScreen);
    });
    AddMenu(menu, @"Record screen…", @"", ^{
        ToggleRecording(A.panes.firstObject);
    });
    menu.itemArray.lastObject.tag = 100;
    menu.delegate = self;
    AddMenu(menu, @"Quit Blotch", @"q", ^{
        [NSApp terminate:nil];
    });
    _item.menu = menu;
}
// Launching the app again must remain a way back in, even if every
// display has been disabled and the status item is hidden.
- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)visible {
    if (!_locked)
        [[self make:@"settings" screen:NSScreen.mainScreen] show];
    return NO;
}
- (void)menuNeedsUpdate:(NSMenu *)menu {
    NSMenuItem *record = [menu itemWithTag:100];
    record.hidden = !On(@"recording") && !_data[@"recorder"];
    record.title = _data[@"recorder"] ? @"Stop recording" : @"Record screen…";
}
- (ANPane *)make:(NSString *)kind screen:(NSScreen *)screen {
    if ([kind isEqual:@"basket"] || [kind isEqual:@"settings"] || [kind isEqual:@"welcome"])
        for (ANPane *p in _panes)
            if ([p.state[@"kind"] isEqual:kind]) {
                p.display = screen ?: p.display;
                return p;
            }
    ANPane *p = [[ANPane alloc] initWithKind:kind screen:screen];
    [_panes addObject:p];
    return p;
}
- (void)displays {
    // A change to the menu bar can generate the same event as unplugging a
    // display. Preserve each window, its first responder and draft on Space changes.
    NSMutableDictionary *old = [NSMutableDictionary dictionary];
    for (ANPane *p in _panes.copy)
        if (p.overlay)
            old[p.state[@"displayID"] ?: ScreenID(p.display)] = p;
    for (NSScreen *s in NSScreen.screens) {
        NSString *key = ScreenID(s);
        ANPane *p = old[key] ?: [self make:@"panel" screen:s];
        [old removeObjectForKey:key];
        p.state[@"displayID"] = key;
        p.display = s;
        if (![[p value:@"pref.visible"] boolValue]) {
            [p.window close];
            [_panes removeObject:p];
            continue;
        }
        if (!p.editing)
            [p show];
        else
            [p frame:p.target];
    }
    for (ANPane *gone in old.allValues)
        [gone.window close];
}
- (void)refresh {
    for (ANPane *p in _panes.copy) {
        if (p.editing || p.holding) {
            p.dirty = YES;
            continue;
        }
        if (p.window.isVisible)
            [p render];
    }
}
- (void)notice:(int)kind
          head:(NSString *)head
          body:(NSString *)body
        symbol:(NSString *)icon
          page:(NSString *)page
         agent:(NSString *)key {
    if (_locked)
        return;
    NSMutableDictionary *entry = [@{
        @"notice" : body ?: @"",
        @"noticeIcon" : icon,
        @"noticeHead" : head,
        @"noticePage" : page ?: @"",
        @"noticeSession" : key ?: @"",
        @"kind" : @(kind),
        @"priority" : @(an_priority(kind)),
        @"end" : @(CACurrentMediaTime() + (kind == 1   ? 40
                                           : kind == 3 ? 1.9
                                                       : 5))
    } mutableCopy];
    if ([icon hasPrefix:@"battery."])
        entry[@"batteryLevel"] = _data[@"batteryLevel"];
    for (NSDictionary *old in _notices.copy)
        if (!old[@"accessory"] && [entry[@"kind"] isEqual:old[@"kind"]] &&
            [entry[@"noticeSession"] isEqual:old[@"noticeSession"]])
            [_notices removeObject:old];
    [_notices insertObject:entry atIndex:0];
    if (_notices.count > 15)
        [_notices removeLastObject];
    [self advanceNotices];
    Later(kind == 1   ? 40
          : kind == 3 ? 1.9
                      : 5,
          ^{
              [self advanceNotices];
          });
}
// Queue separate low batteries in arrival order. Ordinary HUD messages
// still replace each other, so moving a volume slider never builds a queue.
- (void)warnAccessory:(NSString *)key name:(NSString *)name level:(NSNumber *)level {
    if (_locked)
        return;
    for (NSDictionary *entry in _notices.copy)
        if ([entry[@"accessory"] isEqual:key])
            [_notices removeObject:entry];
    if (_notices.count >= 15)
        return;
    [_notices addObject:[@{
        @"accessory": key, @"batteryLevel": level,
        @"notice": Format(@"%@ · %d%%", name, level.intValue),
        @"noticeIcon": level.intValue <= 10 ? @"battery.0" : @"battery.25",
        @"noticeHead": @"Low battery", @"noticePage": @"stats",
        @"kind": @3, @"priority": @(an_priority(3) - 1),
        @"end": @(CACurrentMediaTime() + 60)
    } mutableCopy]];
    [self advanceNotices];
}
- (void)advanceNotices {
    NSMutableDictionary *best = nil;
    double now = CACurrentMediaTime();
    for (NSMutableDictionary *item in _notices.copy) {
        if ([item[@"end"] doubleValue] <= now ||
            (item[@"accessory"] && [item[@"displayUntil"] doubleValue] > 0 &&
             [item[@"displayUntil"] doubleValue] <= now)) {
            [_notices removeObject:item];
            continue;
        }
        if (!best || [item[@"priority"] intValue] > [best[@"priority"] intValue])
            best = item;
    }
    // Only count time on screen. Pause a warning under a higher priority
    // request and give it its remaining time when that request goes away.
    for (NSMutableDictionary *item in _notices) {
        if (item != best && item[@"displayUntil"]) {
            item[@"timeLeft"] = @([item[@"displayUntil"] doubleValue] - now);
            [item removeObjectForKey:@"displayUntil"];
        }
    }
    if (best[@"accessory"] && !best[@"displayUntil"]) {
        double duration = best[@"timeLeft"] ? [best[@"timeLeft"] doubleValue] : 3;
        best[@"displayUntil"] = @(now + duration);
        Later(duration, ^{ [self advanceNotices]; });
    }
    if (best[@"batteryLevel"])
        _data[@"batteryLevel"] = best[@"batteryLevel"];
    for (NSString *k in @[ @"notice", @"noticeIcon", @"noticeHead", @"noticePage", @"noticeSession" ])
        _data[k] = best[k] ?: @"";
    _data[@"noticeKind"] = best[@"kind"] ?: @0;
    _data[@"noticeID"] = best[@"end"];
    // Agent heartbeats rarely change what the collapsed panel displays.
    NSArray *summary = @[
        _data[@"notice"], _data[@"noticeHead"], _data[@"noticeIcon"], _data[@"noticeKind"], _data[@"noticeSession"],
        _data[@"working"] ?: @0, _data[@"asks"] ?: @0, @([_data[@"remaining"] integerValue] > 0),
        @([_data[@"recordTime"] length] > 0),
        @([_data[@"downloads"] count])
    ];
    if ([_data[@"lastSummary"] isEqual:summary])
        return;
    _data[@"lastSummary"] = summary;
    for (ANPane *p in _panes.copy)
        if (p.overlay && ![p.state[@"expanded"] boolValue] && !p.holding)
            [p render];
}
- (void)tick {
    if (_locked)
        return;
    if (_screensAsleep) {
        UpdateClock();
        [self scheduleServices];
        return;
    }
    BOOL timerRunning = [_data[@"remaining"] integerValue] > 0;
    SampleServices();
    if (!_demo)
        MusicProgress();
    UpdateLyrics();
    for (ANPane *p in _panes.copy) {
        if (p.editing || p.holding || !p.window.isVisible || p.link)
            continue;
        NSString *page = p.state[@"page"];
        BOOL compact = p.overlay && ![p.state[@"expanded"] boolValue];
        if (compact) {
            NSTextField *field = p.activityTime;
            if (!field)
                continue;
            NSInteger seconds = [_data[@"remaining"] integerValue];
            NSString *value = _data[@"recordTime"] ?: Format(@"%ld:%02ld", seconds / 60, seconds % 60);
            if (![field.stringValue isEqual:value]) {
                field.stringValue = value;
                field.toolTip = value;
            }
        } else if ([page isEqual:@"focus"] || [page isEqual:@"stats"]) {
            // A tick updates the visible readings only. Keep the field editor
            // and the rest of the view hierarchy in place.
            NSInteger seconds = [_data[@"remaining"] integerValue];
            for (NSView *view in p.container.subviews) {
                if ([view isKindOfClass:ANReading.class]) {
                    ANReading *tile = (ANReading *)view;
                    tile.sample = At(_data[@"stats"], tile.index);
                    continue;
                }
                if (![view isKindOfClass:NSTextField.class])
                    continue;
                NSTextField *field = (NSTextField *)view;
                NSString *value = nil;
                if ([page isEqual:@"stats"]) {
                    if ([field.identifier isEqual:@"muted"])
                        value = _data[@"systemInfo"];
                } else if ([field.identifier isEqual:@"clock"]) {
                    if (seconds == 0) {
                        if (timerRunning)
                            [p render];
                        break;
                    }
                    value = Format(@"%ld:%02ld", (long)seconds / 60, (long)seconds % 60);
                }
                if (value && ![field.stringValue isEqual:value]) {
                    field.stringValue = value;
                    field.toolTip = value;
                }
            }
        }
    }
}
// While the display sleeps, the only scheduled work is an explicit timer
// deadline. Media completion and hardware events have independent callbacks.
- (void)scheduleServices {
    BOOL paused = _locked || _screensAsleep;
    NSDate *next = paused ? NSDate.distantFuture : [NSDate dateWithTimeIntervalSinceNow:1];
    NSInteger deadline = [_prefs integerForKey:@"deadline"];
    if (_screensAsleep && !_locked && deadline > 0)
        next = [NSDate dateWithTimeIntervalSince1970:deadline];
    _serviceTimer.fireDate = next;
    PauseClipboard(paused);
    if (paused)
        UpdateLyrics();
}
- (void)screenPower:(NSNotification *)note {
    _screensAsleep = [note.name isEqual:NSWorkspaceScreensDidSleepNotification];
    [self scheduleServices];
    ConfigureWaveform();
    if (!_screensAsleep && !_locked)
        [self tick];
}
- (void)screenLock:(NSNotification *)note {
    _locked = [note.name hasSuffix:@"Locked"];
    [self scheduleServices];
    if (_locked) {
        QueueOptionsChanged();
        StopRecording();
        StopVideo(nil);
        EndYouTube();
    }
    WorkConnect();
    ConfigureWaveform();
    if (_locked) {
        [_notices removeAllObjects];
        [_clips removeAllObjects];
        for (ANPane *p in _panes.copy) {
            if (p.overlay) {
                [p collapse];
                [p.window orderOut:nil];
                [p watchIdle:NO];
            } else
                [p.window close];
        }
    } else {
        ConfigureServices(@"battery");
        ConfigureServices(@"headphones");
        [self advanceNotices];
        [self displays];
        if (On(@"unlock"))
            [self notice:3 head:@"Screen" body:@"Unlocked" symbol:@"lock.open.fill" page:@"stats" agent:@""];
    }
}
- (void)applicationDidFinishLaunching:(NSNotification *)n {
    NSArray *args = NSProcessInfo.processInfo.arguments;
    _prefs = NSUserDefaults.standardUserDefaults;
    _data = [NSMutableDictionary dictionary];
#ifdef BLOTCH_PROBES
    PrepareProbe(args);
#endif
    BOOL tour = !_testing && ShouldWelcome(_prefs);
    [_prefs registerDefaults:@{
        @"menuBarIcon" : @YES,
        @"hideIdleIcon" : @NO,
        @"hover" : @YES,
        @"start" : @"home",
        @"motion" : @YES,
        @"waveform" : @YES,
        @"waveStyle" : @"Bars",
        @"waveWidth" : @"Long",
        @"roundCorners" : @NO,
        @"shortcutInPanel" : @NO,
        // Earlier builds could leave agentBridge on. Start with explicit consent for the experiment.
        @"agentOptIn" : @NO,
        @"media" : @YES,
        @"decisions" : @YES,
        @"finished" : @YES,
        @"hud" : @YES,
        @"caps" : @YES,
        @"headphones" : @YES,
        @"accessories" : @YES,
        @"drives" : @YES,
        @"network" : @YES,
        @"bluetooth" : @YES,
        @"fileAlerts" : @YES,
        @"recording" : @YES,
        @"battery" : @YES,
        @"catalog" : @YES,
        @"autoplay" : @YES,
        // The old inAppPlayer default was on. Video now requires an explicit choice.
        @"showMusicVideo" : @NO,
        @"blockMusicAds" : @YES,
        @"fullArtwork" : @YES,
        @"tracks" : @YES,
        @"clockAlerts" : @YES,
        @"shortcuts" : @YES,
        @"showClock" : @YES,
        @"showNote" : @YES,
        @"showMusic" : @YES,
        @"showStats" : @YES,
        @"showClipboard" : @YES,
        @"showDownloads" : @YES
    }];
    _roundCorners = On(@"roundCorners");
    if ([_prefs objectForKey:@"brightness"] == nil)
        [_prefs setBool:On(@"hud") forKey:@"brightness"];
    _notices = [NSMutableArray array];
    _clips = [NSMutableArray array];
    _panes = [NSMutableArray array];
    _data[@"files"] = [_prefs arrayForKey:@"files"] ?: @[];
    _data[@"liked"] = [_prefs arrayForKey:@"liked"] ?: @[];
    _data[@"upNext"] = [NSMutableArray array];
    _previous = NSWorkspace.sharedWorkspace.frontmostApplication;
    NSNotificationCenter *workspace = NSWorkspace.sharedWorkspace.notificationCenter;
    for (NSString *name in @[ NSWorkspaceScreensDidSleepNotification, NSWorkspaceScreensDidWakeNotification ])
        [workspace addObserver:self selector:@selector(screenPower:) name:name object:nil];
    [workspace addObserverForName:NSWorkspaceDidActivateApplicationNotification
                           object:nil
                            queue:NSOperationQueue.mainQueue
                       usingBlock:^(NSNotification *event) {
                           NSRunningApplication *app = event.userInfo[NSWorkspaceApplicationKey];
                           if (app.processIdentifier != getpid() &&
                               app.activationPolicy == NSApplicationActivationPolicyRegular)
                               A.previous = app;
                       }];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(changedScreens:)
                                               name:NSApplicationDidChangeScreenParametersNotification
                                             object:nil];
    for (NSString *name in @[ @"com.apple.screenIsLocked", @"com.apple.screenIsUnlocked" ])
        [NSDistributedNotificationCenter.defaultCenter addObserver:self
                                                          selector:@selector(screenLock:)
                                                              name:name
                                                            object:nil];
    if (!_testing)
        [self updateMenuBar];
    NSMenu *bar = [NSMenu new], *edit = [NSMenu new];
    NSMenuItem *node = [bar addItemWithTitle:@"Edit" action:nil keyEquivalent:@""];
    for (NSString *s in @[ @"Cut", @"Copy", @"Paste", @"Select All" ]) {
        NSString *action = [s isEqual:@"Select All"] ? @"selectAll" : s.lowercaseString;
        [edit addItemWithTitle:s
                        action:NSSelectorFromString([action stringByAppendingString:@":"])
                 keyEquivalent:@{@"Cut" : @"x", @"Copy" : @"c", @"Paste" : @"v", @"Select All" : @"a"}[s]];
    }
    node.submenu = edit;
    NSApp.mainMenu = bar;
    [NSEvent
        addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown
                                     handler:^NSEvent *(NSEvent *event) {
                                         for (ANPane *pane in A.panes.copy)
                                             if (pane.window == event.window && CaptureShortcut(pane, event))
                                                 return nil;
                                         if (event.keyCode == 53) {
                                             for (ANPane *p in A.panes.copy)
                                                 if (p.window == event.window) {
                                                     NSTextView *editor = (NSTextView *)p.activeField.currentEditor;
                                                     NSResponder *first = p.window.firstResponder;
                                                     if ([first isKindOfClass:NSTextView.class] &&
                                                         [(NSTextView *)first hasMarkedText])
                                                         return event;
                                                     if ([p.activeField.identifier isEqual:@"settingsSearch"] &&
                                                         editor.string.length) {
                                                         [editor insertText:@"" replacementRange:NSMakeRange(0, editor.string.length)];
                                                         return nil;
                                                     }
                                                     [p collapse];
                                                     return nil;
                                                 }
                                         }
                                         return event;
                                     }];
    if (!_testing)
        RegisterShortcuts();
#ifdef BLOTCH_PROBES
    if (_demo)
        ProbeFixtures();
    else
#endif
    {
        ConfigureServices(nil);
        if (!_testing || [_data[@"benchmark"] boolValue])
            StartActivities();
        ConfigureWaveform();
        MusicConnect();
        if (!_testing)
            BrowserStart();
    }
    [self displays];
    if (!_testing && !_item && !_panes.count)
        [[self make:@"settings" screen:NSScreen.mainScreen] show];
    WorkConnect();
    NSTimer *timer = [NSTimer scheduledTimerWithTimeInterval:1
                                                     repeats:YES
                                                       block:^(NSTimer *t) {
                                                           [A tick];
                                                       }];
    timer.tolerance = .14;
    _serviceTimer = timer;
    if (!_testing) {
        StartUpdates();
        if (tour || [args containsObject:@"--welcome"])
            ShowWelcome(NSScreen.mainScreen);
    }
#ifdef BLOTCH_PROBES
    if (_testing)
        Later(.24, ^{ ProbeStart(); });
#endif
}
- (void)changedScreens:(NSNotification *)n {
    [self displays];
}
- (void)applicationWillTerminate:(NSNotification *)n {
    _locked = YES;
    WorkConnect();
    StopRecording();
    StopVideo(nil);
    StopMedia();
#ifdef BLOTCH_PROBES
    FinishProbePreferences();
#endif
}
@end
uint8_t an_run(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        A = [ANApp new];
        NSApp.delegate = A;
        [NSApp run];
    }
    return 0;
}
