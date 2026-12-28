#import "Native.h"
#import <WebKit/WebKit.h>

// Only a first-party Music document gets this controller. No filter list
// code, selectors, redirects, or third-party JavaScript enter the web view.
static NSString *const feed = @"https://easylist.to/easylist/easylist.txt";
static NSString *const cache = @"musicAdRules.v1";
static NSString *const lastSuccess = @"musicAdRules.date";
static WKContentRuleList *compiled;
static NSArray *compiledRules;
static NSURLSessionDownloadTask *update;
static NSDate *retry;
static NSArray *BaseRules(void) {
    return @[@"||doubleclick.net^", @"||googlesyndication.com^", @"||googleadservices.com^",
             @"||youtube.com/pagead/", @"||youtube.com/youtubei/v1/player/ad_break"];
}

// Accept literal ad hosts or a narrow set of ad-specific path prefixes.
// Revalidate cached data too. A list can never block watch, player, CDN
// audio, login, thumbnails, or arbitrary sites.
static BOOL Allowed(NSString *line) {
    if (![line isKindOfClass:NSString.class] || line.length > 160 || ![line hasPrefix:@"||"])
        return NO;
    static NSRegularExpression *allow;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        allow = [NSRegularExpression regularExpressionWithPattern:
            @"^\\|\\|(?:([a-z0-9-]+\\.)*(doubleclick\\.net|googlesyndication\\.com|googleadservices\\.com)\\^|"
            @"([a-z0-9-]+\\.)?(google\\.com|youtube\\.com|googlesyndication\\.com)/"
            @"(pagead/|adsense/|safeframe/|youtubei/v1/player/ad_break)[a-zA-Z0-9./_-]*)$"
            options:0 error:nil];
    });
    NSRange r = NSMakeRange(0, line.length);
    return NSEqualRanges([allow rangeOfFirstMatchInString:line options:0 range:r], r);
}
NSArray *MusicAdRules(NSString *list) {
    if (![list hasPrefix:@"[Adblock Plus"] || list.length > 5000000)
        return nil;
    NSMutableOrderedSet *rules = [NSMutableOrderedSet orderedSet];
    [list enumerateLinesUsingBlock:^(NSString *line, BOOL *stop) {
        if (Allowed(line))
            [rules addObject:line];
        if (rules.count > 128)
            *stop = YES;
    }];
    if (rules.count < 2 || rules.count > 128)
        return nil;
    return rules.array;
}
static NSArray *CurrentRules(void) {
    NSMutableOrderedSet *lines = [NSMutableOrderedSet orderedSetWithArray:BaseRules()];
    NSArray *saved = [A.prefs arrayForKey:cache];
    if (saved.count <= 128)
        for (NSString *item in saved)
            if (Allowed(item))
                [lines addObject:item];
    return lines.array;
}
static NSString *EncodedRules(NSArray *lines) {
    NSMutableArray *rules = [NSMutableArray array];
    for (NSString *entry in lines) {
        NSString *pattern = [entry substringFromIndex:2];
        if ([pattern hasSuffix:@"^"])
            pattern = [[pattern substringToIndex:pattern.length - 1] stringByAppendingString:@"/"];
        NSString *literal = [pattern stringByReplacingOccurrencesOfString:@"." withString:@"\\."];
        NSString *url = [@"^[a-z]+://([a-z0-9-]+\\.)*" stringByAppendingString:literal];
        [rules addObject:@{@"trigger":@{@"url-filter":url}, @"action":@{@"type":@"block"}}];
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:rules options:0 error:nil];
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}
static void Compile(NSArray *lines, void (^done)(WKContentRuleList *)) {
    WKContentRuleListStore *store = [NSClassFromString(@"WKContentRuleListStore") defaultStore];
    if (!store || [compiledRules isEqual:lines]) {
        done(compiled);
        return;
    }
    [store compileContentRuleListForIdentifier:A.testing ? @"BlotchTestAds" : @"BlotchMusicAds"
                         encodedContentRuleList:EncodedRules(lines)
                             completionHandler:^(WKContentRuleList *list, NSError *error) {
        if (list && !error) {
            compiled = list;
            compiledRules = lines;
        }
        done(compiled);
    }];
}
static void RefreshIfDue(void) {
    if (update || !On(@"blockMusicAds") || !On(@"catalog") || [retry timeIntervalSinceNow] > 0 ||
        (A.testing && ![NSProcessInfo.processInfo.arguments containsObject:@"--filter-check"]))
        return;
    NSDate *previous = [A.prefs objectForKey:lastSuccess];
    if ([previous isKindOfClass:NSDate.class] && previous.timeIntervalSinceNow <= 0 &&
        previous.timeIntervalSinceNow > -86400)
        return;
    retry = [NSDate dateWithTimeIntervalSinceNow:3600];
    NSURLSessionConfiguration *cfg = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    cfg.HTTPCookieStorage = nil;
    cfg.URLCredentialStorage = nil;
    cfg.URLCache = nil;
    cfg.timeoutIntervalForResource = 30;
    NSURLSession *client = [NSURLSession sessionWithConfiguration:cfg];
    update = [client downloadTaskWithURL:[NSURL URLWithString:feed]
        completionHandler:^(NSURL *location, NSURLResponse *response, NSError *error) {
            NSArray *rules = nil;
            if (!error && [response.URL.absoluteString isEqual:feed] &&
                [(NSHTTPURLResponse *)response statusCode] == 200 &&
                [[NSFileManager.defaultManager attributesOfItemAtPath:location.path error:nil] fileSize] <= 5000000) {
                NSString *text = [NSString stringWithContentsOfURL:location encoding:NSUTF8StringEncoding error:nil];
                rules = MusicAdRules(text);
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                update = nil;
                if (rules && On(@"blockMusicAds") && On(@"catalog")) {
                    [A.prefs setObject:rules forKey:cache];
                    [A.prefs setObject:NSDate.date forKey:lastSuccess];
                }
            });
        }];
    [update resume];
    [client finishTasksAndInvalidate];
}
void ApplyMusicFilter(WKUserContentController *controller, void (^ready)(BOOL)) {
    if (!On(@"blockMusicAds") || !On(@"catalog")) {
        [update cancel];
        [controller removeAllContentRuleLists];
        ready(NO);
        return;
    }
    if (!controller) {
        ready(NO);
        return;
    }
    // Never wait on the network to start or advance a song. A new snapshot
    // takes effect on the next load, without interrupting current playback.
    RefreshIfDue();
    Compile(CurrentRules(), ^(WKContentRuleList *list) {
        BOOL active = list && On(@"blockMusicAds") && On(@"catalog");
        if (active) {
            [controller removeAllContentRuleLists];
            [controller addContentRuleList:list];
        }
        ready(active);
    });
}
