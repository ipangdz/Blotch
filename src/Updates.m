#import "Native.h"
#import "UpdateBridge.h"

// Local builds do not bundle or initialize a network updater.
static id<ANUpdateBridge> updater;
static BOOL configured;

void StartUpdates(void) {
    NSBundle *host = NSBundle.mainBundle;
    NSString *url = [host objectForInfoDictionaryKey:@"SUFeedURL"];
    if (!url.length)
        return;
    configured = YES;
    NSURL *feed = [NSURL URLWithString:url];
    NSString *key = [host objectForInfoDictionaryKey:@"SUPublicEDKey"];
    if (!feed.host.length || ![feed.scheme isEqual:@"https"] ||
        [[NSData alloc] initWithBase64EncodedString:key ?: @"" options:0].length != 32)
        return;
    NSBundle *plugin = [NSBundle bundleWithURL:[host.builtInPlugInsURL URLByAppendingPathComponent:@"Updates.bundle"]];
    if ([plugin loadAndReturnError:NULL]) {
        id<ANUpdateBridge> bridge = [plugin.principalClass new];
        if ([bridge start])
            updater = bridge;
    }
}

void PrepareUpdates(ANPane *p) {
    static NSArray *history;
    if (!history) {
        NSURL *path = [NSBundle.mainBundle URLForResource:@"Changes" withExtension:@"json"];
        NSData *changes = [NSData dataWithContentsOfURL:path];
        history = (changes ? [NSJSONSerialization JSONObjectWithData:changes options:0 error:NULL] : nil) ?: @[];
    }
    p.state[@"history"] = history;
    p.state[@"canUpdate"] = @(updater != nil);
    p.state[@"autoUpdates"] = @(updater.automatic);
    p.state[@"channel"] = configured ? @"Updates unavailable" : @"Local preview";
    p.state[@"channelNote"] = configured ? @"Reinstall Blotch from the original release to enable updates."
                                          : @"Automatic updates are available in release builds.";
}

void UpdateAction(ANPane *p, NSString *action) {
    if (!updater)
        return;
    if ([action isEqual:@"checkUpdate"])
        [updater check];
    else {
        updater.automatic = !updater.automatic;
        [p render];
    }
}
