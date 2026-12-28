#import "Native.h"
#import <Carbon/Carbon.h>
#import <CoreBluetooth/CoreBluetooth.h>

// Register only explicit choices. A failed change must leave the previous key usable.
static NSArray *Commands(void) {
    return @[
        @[ @"home", @"Now Playing", @"music.note" ], @[ @"note", @"Quick Notes", @"square.and.pencil" ],
        @[ @"clips", @"Clipboard", @"doc.on.clipboard" ], @[ @"tray", @"File Tray", @"tray" ],
        @[ @"focus", @"Pomodoro", @"timer" ], @[ @"work", @"Agents", @"terminal" ],
        @[ @"record", @"Record Screen", @"record.circle" ]
    ];
}
static EventHotKeyRef registrations[7];
static NSMutableSet *conflicts;
// Treat a music search and an open conversation as part of their parent
// command. Toggling must never create a second player or agent window.
static BOOL ShortcutMatches(ANPane *pane, NSString *key) {
    NSString *page = pane.state[@"page"];
    return [page isEqual:key] || ([key isEqual:@"work"] && [page isEqual:@"conversation"]) ||
           ([key isEqual:@"home"] && [page isEqual:@"find"]);
}
static ANPane *ShortcutWindow(NSString *key) {
    if ([key isEqual:@"home"])
        return DetachedPlayer();
    for (ANPane *pane in A.panes) {
        NSString *kind = pane.state[@"kind"];
        if ([key isEqual:@"tray"] && [kind isEqual:@"basket"])
            return pane;
        if ([kind isEqual:@"detail"] && ![pane.state[@"detachedMusic"] boolValue] && ShortcutMatches(pane, key))
            return pane;
    }
    return nil;
}
static void ToggleShortcutWindow(NSString *key, ANPane *panel) {
    ANPane *pane = ShortcutWindow(key);
    NSString *position = Format(@"shortcutOrigin.%@", key);
    BOOL music = [key isEqual:@"home"];
    if (pane.window.isVisible) {
        if (!music)
            A.data[position] = [NSValue valueWithPoint:pane.window.frame.origin];
        [pane collapse];
        return;
    }
    if (!pane) {
        pane = [A make:[key isEqual:@"tray"] ? @"basket" : @"detail" screen:panel.display ?: NSScreen.mainScreen];
        pane.state[@"page"] = key;
        pane.state[@"expanded"] = @YES;
    }
    if (music) {
        pane.state[@"detachedMusic"] = @YES;
        for (ANPane *source in A.panes) {
            if (source == pane || !OwnsYouTube(source))
                continue;
            TransferYouTube(source, pane);
            if (!source.editing)
                [source render];
            break;
        }
    }
    if ([panel.state[@"expanded"] boolValue] && ShortcutMatches(panel, key) && ![panel.state[@"pinned"] boolValue])
        [panel collapse];
    [pane showAtOrigin:music ? nil : A.data[position]];
}
void RunShortcut(NSString *key) {
    if (A.locked || ([key isEqual:@"work"] && !On(@"agentOptIn")))
        return;
    ANPane *panel = nil;
    for (ANPane *candidate in A.panes)
        if (candidate.overlay && candidate.window.isVisible && (!panel || candidate.display == NSScreen.mainScreen))
            panel = candidate;
    if ([key isEqual:@"record"]) {
        ToggleRecording(panel);
    } else if (!panel || !On(@"shortcutInPanel")) {
        ToggleShortcutWindow(key, panel);
    } else if ([panel.state[@"expanded"] boolValue] && ShortcutMatches(panel, key)) {
        [panel collapse];
    } else {
        panel.generation++; // Cancel pending mouse-exit collapse.
        [panel act:Format(@"page:%@", key)];
        [panel.window orderFrontRegardless];
    }
}
static OSStatus HandleShortcut(EventHandlerCallRef handler, EventRef event, void *ctx) {
    EventHotKeyID hot = {0};
    if (GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, NULL, sizeof hot, NULL, &hot) !=
            noErr ||
        hot.signature != 0x424c5443 || !hot.id || hot.id > Commands().count)
        return eventNotHandledErr;
    RunShortcut(Commands()[hot.id - 1][0]);
    return noErr;
}
static BOOL Bind(NSUInteger index, NSDictionary *combo) {
    EventHotKeyRef change = NULL;
    if ([Commands()[index][0] isEqual:@"work"] && !On(@"agentOptIn"))
        combo = nil;
    if (combo && !A.testing) {
        EventHotKeyID hot = {0x424c5443, (UInt32)index + 1};
        OSStatus result =
            RegisterEventHotKey([combo[@"code"] unsignedIntValue], [combo[@"flags"] unsignedIntValue], hot,
                                GetApplicationEventTarget(), kEventHotKeyExclusive, &change);
        if (result != noErr)
            return NO;
    }
    if (registrations[index])
        UnregisterEventHotKey(registrations[index]);
    registrations[index] = change;
    return YES;
}
// Keep the original Carbon IDs even when the Agents row is hidden.
static NSUInteger CommandIndex(NSString *key) {
    return [Commands() indexOfObjectPassingTest:^BOOL(NSArray *row, NSUInteger i, BOOL *stop) {
        return [row[0] isEqual:key];
    }];
}
void UpdateAgentShortcut(void) {
    NSDictionary *saved = [A.prefs dictionaryForKey:@"bindings"];
    if (Bind(CommandIndex(@"work"), saved[@"work"]))
        [conflicts removeObject:@"work"];
    else
        [conflicts addObject:@"work"];
}
void RegisterShortcuts(void) {
    EventTypeSpec event = {kEventClassKeyboard, kEventHotKeyPressed};
    InstallApplicationEventHandler(&HandleShortcut, 1, &event, NULL, NULL);
    conflicts = [NSMutableSet set];
    NSDictionary *bindings = [A.prefs dictionaryForKey:@"bindings"];
    NSUInteger i = 0;
    for (NSArray *command in Commands())
        if (!Bind(i++, bindings[command[0]]))
            [conflicts addObject:command[0]];
}
BOOL CaptureShortcut(ANPane *p, NSEvent *event) {
    NSString *key = p.state[@"recordKey"];
    if (!key || ![p.state[@"section"] isEqual:@"Shortcuts"] || A.locked)
        return NO;
    if (p.activeField || event.isARepeat)
        return !p.activeField;
    [p.state removeObjectForKey:@"keyHint"];
    if (event.keyCode != kVK_Escape) {
        NSMutableDictionary *saved =
            [[A.prefs dictionaryForKey:@"bindings"] mutableCopy] ?: [NSMutableDictionary dictionary];
        NSDictionary *combo = nil;
        if (event.keyCode != kVK_Delete && event.keyCode != kVK_ForwardDelete) {
            NSEventModifierFlags f = event.modifierFlags;
            UInt32 flags = ((f & NSEventModifierFlagControl) ? controlKey : 0) |
                           ((f & NSEventModifierFlagOption) ? optionKey : 0) |
                           ((f & NSEventModifierFlagShift) ? shiftKey : 0) |
                           ((f & NSEventModifierFlagCommand) ? cmdKey : 0);
            NSString *name = @{
                @(kVK_Space) : @"Space",
                @(kVK_Return) : @"↩",
                @(kVK_Tab) : @"⇥",
                @(kVK_LeftArrow) : @"←",
                @(kVK_RightArrow) : @"→",
                @(kVK_UpArrow) : @"↑",
                @(kVK_DownArrow) : @"↓"
            }[@(event.keyCode)]
                                 ?: event.charactersIgnoringModifiers.uppercaseString;
            if (!(flags & (cmdKey | controlKey | optionKey)) || !name.length ||
                [name characterAtIndex:0] >= 0xf700) {
                p.state[@"keyHint"] = @"Use ⌘, ⌥ or ⌃ with a letter, number, arrow or Space.";
            } else {
                NSString *display =
                    Format(@"%@%@%@%@%@", flags & controlKey ? @"⌃" : @"", flags & optionKey ? @"⌥" : @"",
                           flags & shiftKey ? @"⇧" : @"", flags & cmdKey ? @"⌘" : @"", name);
                combo = @{@"code" : @(event.keyCode), @"flags" : @(flags), @"display" : display};
                for (NSString *other in saved)
                    if (![key isEqual:other] && [saved[other][@"code"] isEqual:combo[@"code"]] &&
                        [saved[other][@"flags"] isEqual:combo[@"flags"]])
                        p.state[@"keyHint"] = @"Already in use. Choose another shortcut.";
            }
        }
        NSUInteger index = CommandIndex(key);
        if (!p.state[@"keyHint"] && index < Commands().count) {
            if (([combo isEqual:saved[key]] && ![conflicts containsObject:key]) || Bind(index, combo)) {
                saved[key] = combo;
                [conflicts removeObject:key];
                [A.prefs setObject:saved forKey:@"bindings"];
            } else
                p.state[@"keyHint"] = @"macOS could not register that shortcut. Try another.";
        }
    }
    if (!p.state[@"keyHint"])
        [p.state removeObjectForKey:@"recordKey"];
    [p render];
    return YES;
}

// Read preflight information only. Opening this section never requests access.
static NSArray *AccessRows(BOOL preflight) {
    BOOL paste = NO, bluetooth = NO, screen = NO, ax = NO;
    if (preflight && !A.testing) {
        if (@available(macOS 15.4, *))
            paste = NSPasteboard.generalPasteboard.accessBehavior == NSPasteboardAccessBehaviorAlwaysAllow;
        bluetooth = CBManager.authorization == CBManagerAuthorizationAllowedAlways;
        screen = CGPreflightScreenCaptureAccess();
        ax = AXIsProcessTrusted();
    } else {
        ax = YES;
        bluetooth = YES;
    }
    BOOL tapped = A.data[@"tapStatus"] && [A.data[@"tapStatus"] intValue] == 0;
    return @[
        @[
            @"Accessibility", @"Accessibility", @"accessibility", @"Paste directly into the previous app.",
            @(ax)
        ],
        @[
            @"ScreenCapture", @"Screen Recording", @"record.circle", @"Record the chosen screen without audio.",
            @(screen)
        ],
        @[ @"AudioCapture", @"System Audio", @"waveform", @"Show a live waveform from Mac audio.", @(tapped) ],
        @[
            @"Pasteboard", @"Clipboard", @"doc.on.clipboard", @"Read copied items for local history.", @(paste)
        ],
        @[
            @"FilesAndFolders", @"Downloads", @"folder", @"Follow downloads in the Downloads folder.",
            @([A.data[@"downloadsReadable"] boolValue])
        ],
        @[ @"Bluetooth", @"Bluetooth", @"keyboard", @"Notify you when paired devices connect.", @(bluetooth) ]
    ];
}
void PreparePreferences(ANPane *p) {
    if ([p.state[@"section"] isEqual:@"Updates"]) {
        PrepareUpdates(p);
        PrepareWelcome(p);
    } else if ([p.state[@"section"] isEqual:@"Permissions"]) {
        NSMutableArray *rows = [NSMutableArray array];
        NSUInteger granted = 0;
        for (NSArray *r in AccessRows(!p.indexingSettings)) {
            BOOL ok = [r[4] boolValue];
            granted += ok;
            [rows addObject:@{
                @"key" : r[0],
                @"name" : r[1],
                @"icon" : r[2],
                @"note" : r[3],
                @"confirmed" : r[4]
            }];
        }
        p.state[@"access"] = rows;
        p.state[@"accessGranted"] = @(granted);
    } else if ([p.state[@"section"] isEqual:@"Shortcuts"]) {
        NSMutableArray *rows = [NSMutableArray array];
        NSDictionary *saved = [A.prefs dictionaryForKey:@"bindings"];
        for (NSArray *r in Commands()) {
            NSString *key = r[0];
            if ([key isEqual:@"work"] && !On(@"agentOptIn"))
                continue;
            NSString *display=[key isEqual:p.state[@"recordKey"]]?@"Press keys…":[conflicts containsObject:key]?@"Conflict":saved[key][@"display"] ?: @"None";
            [rows addObject:@{@"key" : key, @"name" : r[1], @"icon" : r[2], @"display" : display}];
        }
        p.state[@"bindings"] = rows;
    }
}
// Use the actual forms as the index. Only the search pass receives this collector.
// No windows, permission requests, shortcut registrations or changes to preferences.
static NSString *SearchText(NSString *text) {
    return [[text lowercaseString]
        stringByFoldingWithOptions:NSDiacriticInsensitiveSearch | NSWidthInsensitiveSearch
                            locale:NSLocale.currentLocale];
}
static void AddSetting(ANPane *p, NSString *key, NSString *title, NSString *note, NSString *aliases) {
    NSString *page = p.state[@"section"];
    [p.indexingSettings addObject:@{
        @"section" : Format(@"section:%@", page),
        @"key" : key,
        @"title" : title,
        @"note" : note ?: @"",
        @"text" : SearchText(Format(@"%@ %@ %@ %@", title, note ?: @"", aliases ?: @"", page))
    }];
}
void IndexSetting(ANPane *p, NSString *style, NSString *key, NSString *label, NSString *icon) {
    NSMutableDictionary *state = p.state;
    if (!key.length) {
        if ([style isEqual:@"body"] || [style isEqual:@"heading"]) {
            state[@"caption"] = label;
            [state removeObjectForKey:@"hint"];
        } else if ([style isEqual:@"small"] || [style isEqual:@"muted"]) {
            state[@"hint"] = state[@"hint"] ? Format(@"%@ %@", state[@"hint"], label) : label;
        }
        return;
    }
    NSString *title = label, *note = nil;
    static NSDictionary *synonyms;
    if (!synonyms)
        synonyms = @{
            @"toggle:showMusicVideo" : @"in app player video song playback compact",
            @"showChanges" : @"changelog release notes history what is new updates",
            @"welcome" : @"onboarding getting started replay tour",
            @"choose:Black" : @"material",
            @"width:Short" : @"waveform length compact shorter title equalizer",
            @"contrast:auto" : @"automatic brightness background light",
            @"contrast:dark" : @"dark mode always dark glass",
            @"toggle:menuBarIcon" : @"show blotch in the menu bar",
            @"toggle:motion" : @"reduce motion",
            @"toggle:fullArtwork" : @"album art inset",
            @"toggle:lyricStrip" : @"karaoke",
            @"toggle:lyricsOnline" : @"karaoke",
            @"toggle:blockMusicAds" : @"adblock EasyList filter advertising YouTube Music",
            @"toggle:wifi" : @"wifi",
            @"toggle:hud" : @"speaker",
            @"toggle:decisions" : @"hooks",
            @"toggle:agentOptIn" : @"experimental",
            @"toggle:accessories" : @"mouse keyboard",
            @"toggle:appRemoval" : @"uninstall",
            @"toggle:recording" : @"silent screen recordings",
            @"toggle:paired" : @"Bluetooth access input devices",
            @"selectDisplay" : @"monitor display",
            @"choose:corners" : @"soft fully round rounded corners pill capsule radius shape buttons",
            @"choose:shortcutTarget" : @"shortcut hotkey detached floating window panel notch island open close",
            @"choose:start" : @"home widgets tray agents"
        };
    NSString *aliases = synonyms[key];
    if ([key isEqual:@"toggle:agentOptIn"] && !On(@"agentOptIn"))
        aliases = @"experimental Codex Claude Code Grok Build Antigravity MCP hooks questions approvals finished turns";
    if ([style isEqual:@"switch"]) {
        title = icon;
        note = state[@"hint"];
    } else if ([style isEqual:@"segment"] || [style isEqual:@"selected"] || [style isEqual:@"waveChoice"]) {
        title = Format(@"%@ · %@", state[@"caption"], label);
        note = state[@"hint"];
    } else if ([style hasPrefix:@"activity"]) {
        note = state[@"caption"];
        aliases = Format(@"%@ %@", aliases ?: @"", [icon componentsSeparatedByString:@"|"].lastObject);
    } else if ([style isEqual:@"accessRow"] || [style isEqual:@"shortcutKey"]) {
        BOOL access = [style isEqual:@"accessRow"];
        for (NSDictionary *row in state[access ? @"access" : @"bindings"]) {
            if ([key hasSuffix:Format(@":%@", row[@"key"])]) {
                note = access                              ? row[@"note"]
                       : [row[@"display"] isEqual:@"None"] ? @"No shortcut assigned"
                                                           : row[@"display"];
                break;
            }
        }
        if (!access)
            aliases = @"keyboard hotkeys shortcut";
    } else if ([key isEqual:@"choose:start"] || [key isEqual:@"choose:corners"] ||
               [key isEqual:@"choose:shortcutTarget"] || [key isEqual:@"connect"]) {
        title = Format(@"%@ · %@", state[@"caption"], label);
        note = state[@"hint"];
    } else if ([key hasPrefix:@"setup:"]) {
        title = Format(@"%@ · %@", [key componentsSeparatedByString:@":"].lastObject, label);
        aliases = [key hasPrefix:@"setup:ask:"] ? @"copy MCP ask_user" : @"copy hooks running";
    } else if ([key isEqual:@"agentHelp"]) {
        note = state[@"caption"];
    } else if ([style hasPrefix:@"widget"]) {
        note = state[@"caption"];
    }
    AddSetting(p, key, title, note, aliases);
}

static NSArray *SettingIndex(ANPane *p) {
    if (p.state[@"settingIndex"])
        return p.state[@"settingIndex"];
    ANPane *prior = C;
    NSMutableDictionary *state = p.state;
    C = p;
    p.indexingSettings = [NSMutableArray array];
    for (NSView *v in p.container.subviews) {
        if (![v.identifier hasPrefix:@"section:"])
            continue;
        p.state = state.mutableCopy;
        NSString *page = [v.identifier substringFromIndex:8];
        p.state[@"section"] = page;
        AddSetting(p, @"", page, @"", nil);
        PreparePreferences(p);
        an_settings_form();
    }
    p.state = state;
    C = prior;
    state[@"settingIndex"] = p.indexingSettings;
    p.indexingSettings = nil;
    return state[@"settingIndex"];
}

void SearchPreferences(ANPane *p, NSString *query) {
    NSCharacterSet *spaces = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    NSString *term = SearchText([query stringByTrimmingCharactersInSet:spaces]);
    NSMutableArray *matches = nil;
    NSMutableSet *sections = [NSMutableSet set];
    if (term.length) {
        NSArray *words = [term componentsSeparatedByCharactersInSet:spaces];
        NSMutableArray *exact = [NSMutableArray array], *names = [NSMutableArray array];
        matches = [NSMutableArray array];
        for (NSDictionary *row in SettingIndex(p)) {
            BOOL found = YES;
            for (NSString *word in words) {
                if (word.length && ![row[@"text"] containsString:word]) {
                    found = NO;
                    break;
                }
            }
            if (!found)
                continue;
            [sections addObject:row[@"section"]];
            NSString *title = SearchText(row[@"title"]);
            NSMutableArray *rank = [title isEqual:term] ? exact : [title containsString:term] ? names : matches;
            [rank addObject:row];
        }
        [exact addObjectsFromArray:names];
        [exact addObjectsFromArray:matches];
        matches = exact;
    } else {
        [p.state removeObjectForKey:@"settingIndex"];
    }
    p.state[@"matches"] = matches;
    p.state[@"firstMatch"] = matches.firstObject[@"section"];
    NSUInteger n = 0;
    for (NSView *v in p.container.subviews) {
        if ([v.identifier hasPrefix:@"section:"]) {
            v.hidden = matches && ![sections containsObject:v.identifier];
            if (!v.hidden)
                [v setFrameOrigin:NSMakePoint(NSMinX(v.frame), 84 + 34 * n++)];
        } else if ([v.identifier isEqual:@"noMatches"])
            v.hidden = !matches || matches.count;
    }
    [p showSettingMatches:matches];
}

// The transient outline must neither mask the control nor take the first click.
@interface ANSettingMark : NSView
@end
@implementation ANSettingMark
- (NSView *)hitTest:(NSPoint)point {
    return nil;
}
- (void)drawRect:(NSRect)dirty {
    NSRect box = NSInsetRect(self.bounds, 1, 1);
    CGFloat radius = ControlRadius(box, ANRadiusControl);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:box xRadius:radius yRadius:radius];
    path.lineWidth = 1.5;
    [Accent() setStroke];
    [path stroke];
}
@end

void RevealSetting(ANPane *p, NSUInteger index) {
    NSDictionary *match = At(p.state[@"matches"], index);
    if (!match || A.locked)
        return;
    // Route only to the containing page. Selecting a result must never toggle a
    // preference, request access or enter shortcut recording.
    p.matchIndex = index;
    [p act:match[@"section"]];
}
static void HighlightSetting(ANPane *p, NSDictionary *match) {
    if (![match[@"key"] length])
        return;
    NSView *form = p.scroll.documentView ?: p.container;
    for (NSView *v in form.subviews) {
        if (![v.identifier isEqual:match[@"key"]])
            continue;
        [v scrollRectToVisible:NSInsetRect(v.bounds, 0, -12)];
        NSRect rect = v.frame;
        if ([v isKindOfClass:NSSwitch.class])
            rect = NSMakeRect(222, NSMidY(rect) - 18, 468, 36);
        else
            rect = NSInsetRect(rect, 2, 2);
        ANSettingMark *focus = [[ANSettingMark alloc] initWithFrame:rect];
        focus.identifier = @"settingHighlight";
        focus.wantsLayer = YES;
        [form addSubview:focus];
        if (!NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
            CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
            fade.fromValue = @1;
            fade.toValue = @0;
            fade.duration = 1.4;
            fade.beginTime = CACurrentMediaTime() + .65;
            fade.fillMode = kCAFillModeForwards;
            fade.removedOnCompletion = NO;
            [focus.layer addAnimation:fade forKey:@"reveal"];
        }
        Later(2.05, ^{
            [focus removeFromSuperview];
        });
        break;
    }
}

static void OpenPermission(ANPane *p, NSString *key) {
    if (A.testing) {
        p.state[@"requestedAccess"] = key;
        return;
    }
    if ([key isEqual:@"Accessibility"] && !AXIsProcessTrusted()) {
        AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)
                                          @{(__bridge NSString *)kAXTrustedCheckOptionPrompt : @YES});
        return;
    }
    if ([key isEqual:@"ScreenCapture"] && !CGPreflightScreenCaptureAccess() && CGRequestScreenCaptureAccess()) {
        [p render];
        return;
    }
    NSString *section = [key isEqual:@"AudioCapture"] ? @"ScreenCapture" : key;
    NSString *base = @"x-apple.systempreferences:com.apple.preference.security";
    if (![NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:Format(@"%@?Privacy_%@", base, section)]])
        [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:base]];
}
BOOL PreferenceAction(ANPane *p, NSString *op, NSString *value) {
    if (![p.state[@"kind"] isEqual:@"settings"])
        return NO;
    if ([op isEqual:@"refreshAccess"]) {
        [p render];
        return YES;
    }
    BOOL back = [op isEqual:@"settingsBack"], forward = [op isEqual:@"settingsForward"];
    if (!back && !forward && ![op isEqual:@"preferences"])
        return NO;
    if ([value hasPrefix:@"access:"]) {
        OpenPermission(p, [value substringFromIndex:7]);
        return YES;
    }
    [p.window makeFirstResponder:nil];
    [p.state removeObjectsForKeys:@[ @"recordKey", @"keyHint" ]];
    if ([value hasPrefix:@"bind:"]) {
        p.state[@"recordKey"] = [value substringFromIndex:5];
        [p render];
        return YES;
    }
    NSMutableArray *past = p.state[@"past"], *future = p.state[@"future"];
    if (!past)
        p.state[@"past"] = past = [NSMutableArray array];
    if (!future)
        p.state[@"future"] = future = [NSMutableArray array];
    NSString *next = back                            ? past.lastObject
                     : forward                       ? future.lastObject
                     : [value hasPrefix:@"section:"] ? [value substringFromIndex:8]
                                                     : nil;
    if (!next)
        return YES;
    if (![next isEqual:p.state[@"section"]]) {
        [p.state removeObjectsForKeys:@[ @"showChanges", @"releaseIndex" ]];
        NSMutableArray *history = back ? future : past;
        [history addObject:p.state[@"section"]];
        if (history.count > 50)
            [history removeObjectAtIndex:0];
        if (back)
            [past removeLastObject];
        else if (forward)
            [future removeLastObject];
        else
            [future removeAllObjects];
        p.state[@"section"] = next;
    }
    // Selecting a filtered sidebar section should reveal its best result too.
    NSArray *matches = p.state[@"matches"];
    NSDictionary *match = At(matches, p.matchIndex);
    if (![match[@"section"] isEqual:value]) {
        match = nil;
        for (NSDictionary *result in matches)
            if ([result[@"section"] isEqual:value]) {
                match = result;
                break;
            }
    }
    [p.fields removeObjectForKey:@"settingsSearch"];
    [p.state removeObjectsForKeys:@[ @"settingIndex", @"matches", @"firstMatch" ]];
    [p render];
    HighlightSetting(p, match);
    return YES;
}
