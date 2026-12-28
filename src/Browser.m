#import "Native.h"
#import <sys/socket.h>
#import <sys/un.h>
#import <sys/stat.h>
#import <libproc.h>
#import <fcntl.h>

static dispatch_source_t server;
static NSMutableSet<NSFileHandle *> *peers;
static NSFileHandle *current;
static __weak NSFileHandle *picked;
static BOOL SendTo(NSFileHandle *, NSDictionary *);
static NSMapTable<NSFileHandle *, NSDictionary *> *webPlayers;
static NSMutableOrderedSet<NSFileHandle *> *recent;
void ClearWebPlayers(void) {
    picked = nil;
    current = nil;
    [recent removeAllObjects];
    [webPlayers removeAllObjects];
}
// Only a playback start or a track change can take priority from another
// browser. Position updates from an older player must not move the controls.
static void Elect(NSFileHandle *changed, BOOL userChoice) {
    NSFileHandle *best = recent.lastObject;
    for (NSFileHandle *candidate in recent.reverseObjectEnumerator) {
        if ([[webPlayers objectForKey:candidate][@"playing"] boolValue]) {
            best = candidate;
            break;
        }
    }
    if (picked && [webPlayers objectForKey:picked])
        best = picked;
    if (best != current || changed == best) {
        current = best;
        NSDictionary *media = best ? [webPlayers objectForKey:best] : nil;
        if (userChoice && picked == best) {
            NSMutableDictionary *selection = [media mutableCopy];
            selection[@"selectedByUser"] = @YES;
            media = selection;
        }
        WebMedia(media);
    } else if (best && [A.data[@"browserCount"] unsignedIntegerValue] != recent.count) {
        WebMedia([webPlayers objectForKey:best]);
    }
}
static void EndWeb(NSFileHandle *client) {
    if (client == picked)
        picked = nil;
    [webPlayers removeObjectForKey:client];
    [recent removeObject:client];
    Elect(client, NO);
}
static NSString *Directory(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Blotch"];
}
static BOOL PeerAllowed(int fd) {
    uid_t uid;
    gid_t gid;
    pid_t pid;
    socklen_t len = sizeof(pid);
    char path[PROC_PIDPATHINFO_MAXSIZE];
    if (getpeereid(fd, &uid, &gid) || uid != getuid() || getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &len) ||
        proc_pidpath(pid, path, sizeof(path)) <= 0)
        return NO;
    NSString *expected = [NSBundle.mainBundle.executablePath.stringByDeletingLastPathComponent
        stringByAppendingPathComponent:@"BrowserHost"];
    return [expected isEqual:[NSString stringWithUTF8String:path]];
}
static void ReceiveWeb(NSFileHandle *client, NSDictionary *info) {
    if (![peers containsObject:client])
        return;
    // Older helpers still announce tab support. Playback is always owned by Blotch.
    if (!On(@"media") || info[@"musicTabs"] || info[@"opened"] || info[@"finishedTicket"])
        return;
    if (info[@"preview"]) {
        if (client == current && [[webPlayers objectForKey:client][@"mediaID"] isEqual:info[@"mediaID"]])
            AcceptBrowserFrame(info);
        return;
    }
    if ([info[@"end"] isEqual:@YES]) {
        EndWeb(client);
        return;
    }
    NSDictionary *last = [webPlayers objectForKey:client];
    BOOL playing = [info[@"playing"] isEqual:@YES];
    if (!playing && !last && ![info[@"selectedByUser"] isEqual:@YES])
        return;
    NSString *site = String(info[@"site"]), *title = String(info[@"title"]);
    if ((!title.length && !site.length) || title.length > 600 || site.length > 253 ||
        String(info[@"mediaID"]).length > 80)
        return;
    NSString *artist = String(info[@"artist"]);
    NSString *element = String(info[@"element"]);
    NSDictionary *data = @{
        @"element" : [@[ @"audio", @"video" ] containsObject:element] ? element : @"",
        @"title" : title,
        @"artist" : artist,
        @"app" : site,
        @"site" : site,
        @"mediaID" : String(info[@"mediaID"]),
        @"sourceIndex" : @(MIN(127, String(info[@"sourceIndex"]).integerValue)),
        @"sourceCount" : @(MAX(1, MIN(128, String(info[@"sourceCount"]).integerValue))),
        @"faviconData" : String(info[@"faviconData"]),
        @"artworkData" : String(info[@"artworkData"]),
        @"playing" : info[@"playing"] ?: @NO,
        @"duration" : info[@"duration"] ?: @0,
        @"elapsed" : info[@"elapsed"] ?: @0
    };
    if (playing && (![last[@"playing"] boolValue] || ![last[@"title"] isEqual:title] ||
                    ![last[@"app"] isEqual:site] || ![last[@"mediaID"] isEqual:data[@"mediaID"]])) {
        picked = nil;
        [recent removeObject:client];
        [recent addObject:client];
    }
    if (!playing && [last[@"playing"] boolValue] && picked == client)
        picked = nil;
    [webPlayers setObject:data forKey:client];
    BOOL selected = [info[@"selectedByUser"] isEqual:@YES];
    if (selected)
        picked = client;
    Elect(client, selected);
}
static void Attach(NSFileHandle *file) {
    [peers addObject:file];
    NSMutableData *pending = [NSMutableData data];
    file.readabilityHandler = ^(NSFileHandle *f) {
        @autoreleasepool {
            NSData *chunk = [f availableData];
            if (chunk.length)
                [pending appendData:chunk];
            while (chunk.length && pending.length >= 4) {
                uint32_t n;
                [pending getBytes:&n length:4];
                if (!n || n > 65536) {
                    chunk = nil;
                    break;
                }
                if (pending.length < n + 4)
                    return;
                id message =
                    [NSJSONSerialization JSONObjectWithData:[pending subdataWithRange:NSMakeRange(4, n)]
                                                    options:0
                                                      error:nil];
                [pending replaceBytesInRange:NSMakeRange(0, n + 4) withBytes:NULL length:0];
                if ([message isKindOfClass:NSDictionary.class])
                    Later(0, ^{
                        ReceiveWeb(f, message);
                    });
            }
            if (!chunk.length) {
                f.readabilityHandler = nil;
                Later(0, ^{
                    EndWeb(f);
                    [peers removeObject:f];
                    [f closeFile];
                });
            }
        }
    };
}
void BrowserStart(void) {
    if (server)
        return;
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:Directory()
        withIntermediateDirectories:YES
                         attributes:@{
                             NSFilePosixPermissions : @0700
                         }
                              error:nil];
    NSString *path = [Directory() stringByAppendingPathComponent:@"browser.sock"];
    if (A.testing)
        path = Format(@"/tmp/dev.blotch.app.%d.sock", getpid());
    struct sockaddr_un addr = {.sun_family = AF_UNIX};
    if (strlcpy(addr.sun_path, path.fileSystemRepresentation, sizeof(addr.sun_path)) >= sizeof(addr.sun_path))
        return;
    struct stat st;
    if (!lstat(addr.sun_path, &st)) {
        if (!S_ISSOCK(st.st_mode) || st.st_uid != getuid())
            return;
        int test = socket(AF_UNIX, SOCK_STREAM, 0);
        BOOL occupied = !connect(test, (struct sockaddr *)&addr, sizeof(addr));
        close(test);
        if (occupied)
            return;
        unlink(addr.sun_path);
    }
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0)
        return;
    fcntl(fd, F_SETFD, FD_CLOEXEC);
    fcntl(fd, F_SETFL, O_NONBLOCK);
    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) || chmod(addr.sun_path, 0600) || listen(fd, 6)) {
        close(fd);
        return;
    }
    peers = [NSMutableSet set];
    webPlayers = [NSMapTable strongToStrongObjectsMapTable];
    recent = [NSMutableOrderedSet orderedSet];
    server = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, fd, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(server, ^{
        int client = accept(fd, NULL, NULL);
        if (client < 0)
            return;
        if (peers.count >= 12 || !PeerAllowed(client)) {
            close(client);
            return;
        }
        int yes = 1;
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes));
        fcntl(client, F_SETFD, FD_CLOEXEC);
        Attach([[NSFileHandle alloc] initWithFileDescriptor:client closeOnDealloc:YES]);
    });
    dispatch_resume(server);
}
static BOOL SendTo(NSFileHandle *client, NSDictionary *message) {
    if (!client)
        return NO;
    NSData *body = [NSJSONSerialization dataWithJSONObject:message options:0 error:nil];
    uint32_t n = (uint32_t)body.length;
    NSMutableData *packet = [NSMutableData dataWithBytes:&n length:4];
    [packet appendData:body];
    return [client writeData:packet error:nil];
}
static BOOL SendPacket(NSDictionary *message) {
    return SendTo(current, message);
}
NSUInteger BrowserCount(void) {
    return recent.count;
}
BOOL CycleBrowser(BOOL wrap) {
    NSDictionary *m = current ? [webPlayers objectForKey:current] : nil;
    if (!m || A.locked || !On(@"media"))
        return NO;
    NSInteger next = [m[@"sourceIndex"] integerValue] + 1;
    if (!wrap && next < [m[@"sourceCount"] integerValue])
        return SendPacket(@{@"selectIndex":@(next)});
    NSUInteger i = wrap ? 0 : [recent indexOfObject:current] + 1;
    if (i >= recent.count)
        return NO;
    picked = recent[i];
    if ([[webPlayers objectForKey:picked][@"sourceIndex"] integerValue] > 0)
        SendTo(picked, @{@"selectIndex":@0});
    Elect(picked, YES);
    return YES;
}
void BrowserSend(NSString *command) {
    SendPacket(@{@"command" : command});
}
BOOL RequestBrowserFrame(NSString *mediaID, NSUInteger serial) {
    NSDictionary *media = current ? [webPlayers objectForKey:current] : nil;
    return On(@"media") && !A.locked && [media[@"element"] isEqual:@"video"] &&
           [media[@"mediaID"] isEqual:mediaID] &&
           SendPacket(
               @{@"preview" : @(serial),
                 @"mediaID" : mediaID});
}
// Chrome and ZIP hosts share one native messaging manifest. Only allow both
// identities after both have been explicitly registered on this Mac.
NSArray<NSString *> *BrowserOrigins(NSInteger browser, BOOL both) {
    NSURL *url = [NSBundle.mainBundle URLForResource:@"origins" withExtension:@"json"];
    NSData *data = url ? [NSData dataWithContentsOfURL:url] : nil;
    NSDictionary *ids = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![ids isKindOfClass:NSDictionary.class] || browser < 0 || browser > 5)
        return nil;
    for (NSString *key in @[ @"chromium", @"webkitZip", @"firefox" ])
        if (![ids[key] isKindOfClass:NSString.class] || ![ids[key] length])
            return nil;
    if (browser == 5)
        return @[ ids[@"firefox"] ];
    if (both && browser <= 1)
        return @[ ids[@"chromium"], ids[@"webkitZip"] ];
    return @[ ids[browser == 0 ? @"webkitZip" : @"chromium"] ];
}
void InstallBridge(void) {
    NSString *app = NSBundle.mainBundle.resourcePath;
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Connect browser playback";
    alert.informativeText =
        @"Register the local helper, then load the extension in your browser and allow the sites you use. It "
        @"reports media titles, artists, site, playback position and small images. Opening a video preview "
        @"requests live frames from that video on this Mac. "
        @"Private tabs are excluded.";
    NSPopUpButton *pick = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, 300, 28)];
    [pick addItemsWithTitles:@[ @"WebKit (ZIP)", @"Chrome", @"Brave", @"Edge", @"Chromium", @"Firefox" ]];
    alert.accessoryView = pick;
    [alert addButtonWithTitle:@"Register & Show Extension"];
    [alert addButtonWithTitle:@"Cancel"];
    if ([alert runModal] != NSAlertFirstButtonReturn)
        return;
    NSInteger i = pick.indexOfSelectedItem;
    NSArray *origins = BrowserOrigins(i, NO);
    if (!origins.count) {
        NSBeep();
        return;
    }
    NSString *folder = @[
        @"Google/Chrome", @"Google/Chrome", @"BraveSoftware/Brave-Browser", @"Microsoft Edge", @"Chromium",
        @"Mozilla"
    ][i];
    NSString *dir = [NSHomeDirectory()
        stringByAppendingPathComponent:Format(@"Library/Application Support/%@/NativeMessagingHosts", folder)];
    [NSFileManager.defaultManager createDirectoryAtPath:dir
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:nil];
    NSString *host = [NSBundle.mainBundle.executablePath.stringByDeletingLastPathComponent
        stringByAppendingPathComponent:@"BrowserHost"];
    NSString *manifest = [dir stringByAppendingPathComponent:@"dev.blotch.app.json"];
    if (i <= 1) {
        // Deleting the shared manifest revokes both choices. A stale preference
        // alone must not silently re-enable the other browser on registration.
        NSString *otherKey = i == 0 ? @"registeredChrome" : @"registeredWebKitZip";
        NSData *saved = [NSData dataWithContentsOfFile:manifest];
        id prior = saved ? [NSJSONSerialization JSONObjectWithData:saved options:0 error:nil] : nil;
        id allowed = [prior isKindOfClass:NSDictionary.class] ? prior[@"allowed_origins"] : nil;
        if (On(otherKey) && [allowed isKindOfClass:NSArray.class] &&
            [allowed containsObject:BrowserOrigins(1 - i, NO).firstObject])
            origins = BrowserOrigins(i, YES);
    }
    NSDictionary *dict = @{
        @"name" : @"dev.blotch.app",
        @"path" : host,
        @"type" : @"stdio",
        @"description" : @"Blotch Media",
        (i == 5 ? @"allowed_extensions" : @"allowed_origins") : origins
    };
    if (![[NSJSONSerialization dataWithJSONObject:dict options:0 error:nil]
            writeToFile:manifest
             atomically:YES]) {
        NSBeep();
        return;
    }
    if (i <= 1)
        [A.prefs setBool:YES forKey:i == 0 ? @"registeredWebKitZip" : @"registeredChrome"];
    [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[
        [NSURL fileURLWithPath:[app stringByAppendingPathComponent:i == 0 ? @"Blotch-Media.zip" : @"Extension"]]
    ]];
}
