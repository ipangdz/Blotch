// Standalone update fixture. All UI actions are limited to this process.
// The installed second build writes its receipt and quits.
#import <AppKit/AppKit.h>
#import "../src/UpdateBridge.h"
static void Log(NSString *info) {
    NSURL *directory = [NSBundle.mainBundle.bundleURL URLByDeletingLastPathComponent];
    NSURL *log = [directory URLByAppendingPathComponent:@"probes.txt"];
    if (![NSFileManager.defaultManager fileExistsAtPath:log.path])
        [NSData.data writeToURL:log atomically:YES];
    NSFileHandle *out = [NSFileHandle fileHandleForWritingAtPath:log.path];
    [out seekToEndOfFile];
    [out writeData:[[info stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding]];
    [out closeFile];
}
static NSButton *FindInstall(NSView *parent) {
    for (NSView *view in parent.subviews) {
        if ([view isKindOfClass:NSButton.class] && !view.hidden && ((NSButton *)view).enabled &&
            [[(NSButton *)view title] hasPrefix:@"Install"]) return (NSButton *)view;
        NSButton *button = FindInstall(view);
        if (button) return button;
    }
    return nil;
}
@interface TestApp : NSObject <NSApplicationDelegate>
@property id<ANUpdateBridge> bridge;
@end
@implementation TestApp
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    NSBundle *host = NSBundle.mainBundle;
    NSString *version = [host objectForInfoDictionaryKey:@"CFBundleVersion"];
    Log([@"launched " stringByAppendingString:version]);
    if ([version isEqual:@"2"]) {
        [NSUserDefaults.standardUserDefaults removePersistentDomainForName:host.bundleIdentifier];
        [NSApp terminate:nil];
        return;
    }
    NSURL *feed = [NSURL URLWithString:[host objectForInfoDictionaryKey:@"SUFeedURL"]];
    if (![feed.host isEqual:@"127.0.0.1"] || ![host.bundleIdentifier hasPrefix:@"test.blotch."])
        exit(11);
    NSBundle *plugin = [NSBundle bundleWithURL:[host.builtInPlugInsURL URLByAppendingPathComponent:@"Updates.bundle"]];
    if (![plugin loadAndReturnError:NULL]) exit(12);
    self.bridge = [plugin.principalClass new];
    if (![self.bridge start]) exit(13);
    self.bridge.automatic = NO;
    if (self.bridge.automatic) exit(14);
    [self.bridge check];
    __block BOOL clicked = NO;
    __block int ticks = 0, ready = 0;
    [NSTimer scheduledTimerWithTimeInterval:.2 repeats:YES block:^(NSTimer *timer) {
        if (++ticks > 225) { Log(@"timeout"); exit(15); }
        for (NSWindow *window in NSApp.windows.copy) {
            if (!window.isVisible) continue;
            if (ticks % 15 == 0) Log(window.title);
            NSButton *install = FindInstall(window.contentView);
            if (!clicked && install && ++ready >= 8) {
                clicked = YES;
                Log(install.title);
                if (getenv("BLOTCH_UPDATE_SNAPSHOT")) {
                    NSURL *root = [NSBundle.mainBundle.bundleURL URLByDeletingLastPathComponent];
                    NSTask *shot = [NSTask new];
                    shot.executableURL = [NSURL fileURLWithPath:@"/usr/sbin/screencapture"];
                    shot.arguments = @[ @"-x", @"-o", [NSString stringWithFormat:@"-l%ld", (long)window.windowNumber],
                                        [root URLByAppendingPathComponent:@"update.png"].path ];
                    if ([shot launchAndReturnError:NULL])
                        [shot waitUntilExit];
                }
                [install performClick:nil];
                break;
            }
        }
    }];
}
@end
int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        TestApp *app = [TestApp new];
        NSApp.delegate = app;
        [NSApp run];
    }
    return 0;
}
