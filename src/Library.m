#import "Native.h"
#import <ImageIO/ImageIO.h>

static NSURLSession *CatalogSession(void) {
    static NSURLSession *session;
    if (!session) {
        NSURLSessionConfiguration *cfg = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        cfg.HTTPCookieStorage = nil;
        cfg.URLCredentialStorage = nil;
        cfg.URLCache = nil;
        cfg.timeoutIntervalForRequest = 12;
        cfg.HTTPMaximumConnectionsPerHost = 4;
        session = [NSURLSession sessionWithConfiguration:cfg];
    }
    return session;
}
static NSCache *covers;
static NSMutableDictionary<NSString *, NSHashTable *> *loading;
NSImage *RowImage(NSString *url) {
    return url.length ? [covers objectForKey:url] : nil;
}
// Row thumbnails stay small even in long queues. Only visible player art
// requests a separate larger representation, keyed by its original URL.
static NSCache<NSString *, NSImage *> *playerPictures;
static NSMutableDictionary<NSString *, NSDate *> *retryAfter;
NSString *LargeCoverURL(NSString *url) {
    NSURLComponents *parts = [NSURLComponents componentsWithString:url];
    NSString *host = parts.host.lowercaseString;
    if (![parts.scheme isEqual:@"https"] || !([host hasSuffix:@".googleusercontent.com"] ||
        [host hasSuffix:@".ggpht.com"]))
        return url;
    NSString *path = parts.percentEncodedPath;
    NSRange sizes = [path rangeOfString:@"=(?:w[0-9]+-h[0-9]+|s[0-9]+)(?=-|$)" options:NSRegularExpressionSearch];
    if (sizes.location == NSNotFound)
        return url;
    parts.percentEncodedPath = [path stringByReplacingCharactersInRange:sizes withString:@"=w896-h896"];
    return parts.URL.absoluteString ?: url;
}
static void LoadPicture(NSView *view, NSString *url, BOOL large) {
    if (!url.length || (!large && RowImage(url)) || !On(@"catalog") || (A.demo && !A.data[@"catalogCheck"]))
        return;
    NSString *key = large ? [@"large:" stringByAppendingString:url] : url;
    if (large && ([playerPictures objectForKey:url] || [retryAfter[url] timeIntervalSinceNow] > 0))
        return;
    NSURL *target = [NSURL URLWithString:large ? LargeCoverURL(url) : url];
    NSString *host = target.host.lowercaseString;
    if (![target.scheme isEqual:@"https"] ||
        (![host hasSuffix:@".googleusercontent.com"] && ![host hasSuffix:@".ggpht.com"] &&
         ![host hasSuffix:@".ytimg.com"]))
        return;
    if (!covers) {
        covers = [NSCache new];
        covers.countLimit = 60;
        playerPictures = [NSCache new];
        playerPictures.countLimit = 4;
        playerPictures.totalCostLimit = 12 * 1024 * 1024;
        retryAfter = [NSMutableDictionary dictionary];
        loading = [NSMutableDictionary dictionary];
    }
    if (loading[key]) {
        [loading[key] addObject:view];
        return;
    }
    loading[key] = [NSHashTable weakObjectsHashTable];
    [loading[key] addObject:view];
    [[CatalogSession()
          dataTaskWithURL:target
        completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
            CGImageSourceRef src = !e && d.length && d.length < 2000000
                                       ? CGImageSourceCreateWithData((__bridge CFDataRef)d, NULL)
                                       : NULL;
            CGImageRef image = src ? CGImageSourceCreateThumbnailAtIndex(
                                         src, 0, (__bridge CFDictionaryRef) @{
                                             (id)kCGImageSourceCreateThumbnailFromImageAlways : @YES,
                                             (id)kCGImageSourceThumbnailMaxPixelSize : large ? @896 : @160
                                         })
                                   : NULL;
            if (src)
                CFRelease(src);
            Later(0, ^{
                if (image) {
                    NSImage *picture = [[NSImage alloc] initWithCGImage:image size:NSZeroSize];
                    if (large)
                        [playerPictures setObject:picture forKey:url
                                             cost:CGImageGetBytesPerRow(image) * CGImageGetHeight(image)];
                    else
                        [covers setObject:picture forKey:url];
                    CGImageRelease(image);
                }
                if (!image && large) {
                    if (retryAfter.count > 64)
                        [retryAfter removeAllObjects];
                    retryAfter[url] = [NSDate dateWithTimeIntervalSinceNow:60];
                }
                for (NSView *v in loading[key])
                    v.needsDisplay = YES;
                [loading removeObjectForKey:key];
            });
        }] resume];
}
void LoadRowImage(NSView *view, NSString *url) {
    LoadPicture(view, url, NO);
}
NSImage *PlayerPicture(NSView *view) {
    id delegate = view.window.delegate;
    ANPane *pane = [delegate isKindOfClass:ANPane.class] ? delegate : nil;
    NSDictionary *music = PaneMusic(pane);
    NSString *url = String(music[@"image"]);
    NSImage *base = music[@"art"] ?: (PlaybackState(pane) == A.data ? A.art : nil) ?: RowImage(url);
    if (!url.length || !On(@"catalog"))
        return base;
    NSImage *large = [playerPictures objectForKey:url];
    if (!large && NSWidth(view.bounds) >= 56)
        LoadPicture(view, url, YES);
    return large.size.width > base.size.width ? large : base;
}
static NSDictionary *Dict(id v) {
    return [v isKindOfClass:NSDictionary.class] ? v : @{};
}
static NSArray *Array(id v) {
    return [v isKindOfClass:NSArray.class] ? v : @[];
}
static id Nested(id o, NSString *path) {
    for (NSString *part in [path componentsSeparatedByString:@"."])
        o = Dict(o)[part];
    return o;
}
BOOL ValidVideoID(NSString *value) {
    return value.length == 11 &&
           [value rangeOfString:@"[^A-Za-z0-9_-]" options:NSRegularExpressionSearch].location == NSNotFound;
}
static NSString *Runs(id content) {
    NSMutableString *result = [NSMutableString string];
    for (id run in Array(Dict(content)[@"runs"]))
        [result appendString:String(Dict(run)[@"text"])];
    return result;
}
static NSString *Column(NSDictionary *row, NSUInteger n) {
    id col = At(Array(row[@"flexColumns"]), n);
    return Runs(Nested(col, @"musicResponsiveListItemFlexColumnRenderer.text"));
}
static BOOL GroupShelf(NSString *tab) {
    return [tab isEqual:@"Artists"] || [tab isEqual:@"Albums"];
}
static NSDictionary *GroupResult(NSDictionary *row, NSString *tab, NSString *title, NSArray *thumbs) {
    NSDictionary *endpoint = Dict(Nested(row, @"navigationEndpoint.browseEndpoint"));
    NSString *identity = String(endpoint[@"browseId"]);
    NSString *type = String(Nested(endpoint, @"browseEndpointContextSupportedConfigs.browseEndpointContextMusicConfig.pageType"));
    BOOL artist = [tab isEqual:@"Artists"];
    if (!identity.length || !title.length ||
        ![type isEqual:(artist ? @"MUSIC_PAGE_TYPE_ARTIST" : @"MUSIC_PAGE_TYPE_ALBUM")])
        return nil;
    NSArray *info = [Column(row, 1) componentsSeparatedByString:@" • "];
    NSString *by = artist ? title : String(At(info, 1));
    NSString *subtitle = info.count > 1 ?
        [[info subarrayWithRange:NSMakeRange(1, info.count - 1)] componentsJoinedByString:@" · "] :
        (artist ? @"Artist" : @"Album");
    return @{@"title":title, @"group":tab, @"browseID":identity, @"artist":by, @"subtitle":subtitle,
             @"image":String(Dict(thumbs.lastObject)[@"url"])};
}
// Treat the public catalog as optional metadata. Never resolve a raw stream URL.
static void CollectRows(id node, NSMutableArray *rows, NSMutableSet *seen, int depth, BOOL mix, NSString *tab, NSDictionary *parent) {
    if (depth > 32 || rows.count >= (mix ? 12 : parent ? 120 : 30))
        return;
    if ([node isKindOfClass:NSArray.class]) {
        for (id child in node)
            CollectRows(child, rows, seen, depth + 1, mix, tab, parent);
        return;
    }
    if (![node isKindOfClass:NSDictionary.class])
        return;
    NSDictionary *row = Dict(node[mix ? @"playlistPanelVideoRenderer" : @"musicResponsiveListItemRenderer"]);
    if (!row.count) {
        for (id child in [node allValues])
            CollectRows(child, rows, seen, depth + 1, mix, tab, parent);
        return;
    }
    NSString *title = mix ? Runs(row[@"title"]) : Column(row, 0);
    NSArray *thumbs = Array(
        Nested(row, mix ? @"thumbnail.thumbnails" : @"thumbnail.musicThumbnailRenderer.thumbnail.thumbnails"));
    if (GroupShelf(tab)) {
        NSDictionary *entry = GroupResult(row, tab, title, thumbs);
        if (entry && ![seen containsObject:entry[@"browseID"]]) {
            [seen addObject:entry[@"browseID"]];
            [rows addObject:entry];
        }
        return;
    }
    NSString *identifier = mix ? String(row[@"videoId"]) : String(Nested(row, @"playlistItemData.videoId"));
    if (!identifier.length)
        identifier =
            String(Nested(row, @"overlay.musicItemThumbnailOverlayRenderer.content.musicPlayButtonRenderer."
                               @"playNavigationEndpoint.watchEndpoint.videoId"));
    if (!ValidVideoID(identifier) || [seen containsObject:identifier] || !title.length)
        return;
    [seen addObject:identifier];
    NSString *byline = mix ? Runs(row[@"longBylineText"]) : Column(row, 1);
    NSArray *details = [byline componentsSeparatedByString:@" • "];
    BOOL album = [parent[@"group"] isEqual:@"Albums"];
    NSString *image = album ? String(parent[@"image"]) : String(Dict(thumbs.lastObject)[@"url"]);
    NSString *record = parent ? (album ? parent[@"title"] : Column(row, 3)) :
                         (details.count > (mix ? 1 : 2) ? details[1] : @"");
    [rows addObject:@{
        @"title" : title,
        @"artist" : byline.length ? String(details.firstObject) : String(parent[@"artist"]),
        @"app" : @"YouTube Music",
        @"album" : String(record),
        @"video" : identifier,
        @"image" : image
    }];
}
static NSDictionary *Record(NSDictionary *song) {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    for (NSString *k in @[ @"title", @"artist", @"album", @"image", @"app", @"path", @"video" ])
        if (String(song[k]).length)
            d[k] = song[k];
    return d;
}
static BOOL SameSong(NSDictionary *a, NSDictionary *b) {
    if ([a[@"video"] length] && [b[@"video"] length])
        return [a[@"video"] isEqual:b[@"video"]];
    if ([a[@"path"] length] || [b[@"path"] length])
        return [a[@"path"] isEqual:b[@"path"]];
    return [a[@"title"] isEqual:b[@"title"]] && [String(a[@"artist"]) isEqual:String(b[@"artist"])];
}
BOOL IsFavorite(NSDictionary *song) {
    for (NSDictionary *entry in A.data[@"liked"])
        if (SameSong(entry, song))
            return YES;
    return NO;
}
BOOL ToggleFavorite(NSDictionary *song) {
    if (!String(song[@"title"]).length)
        return NO;
    BOOL saved = IsFavorite(song);
    NSMutableArray *liked = [A.data[@"liked"] mutableCopy] ?: [NSMutableArray array];
    if (saved) {
        for (NSDictionary *entry in liked.copy)
            if (SameSong(entry, song))
                [liked removeObject:entry];
    } else
        [liked insertObject:Record(song) atIndex:0];
    A.data[@"liked"] = liked;
    [A.prefs setObject:liked forKey:@"liked"];
    if ([A.data[@"music"] isKindOfClass:NSMutableDictionary.class])
        A.data[@"music"][@"liked"] = @(IsFavorite(A.data[@"music"]));
    if (A.songPlayback)
        A.songPlayback[@"music"][@"liked"] = @(IsFavorite(A.songPlayback[@"music"]));
    return !saved;
}
static NSString *LabelFor(NSDictionary *song) {
    NSString *artist = String(song[@"artist"]), *album = String(song[@"album"]);
    if (!artist.length)
        return String(song[@"app"]);
    return album.length ? Format(@"%@ · %@", artist, album) : artist;
}
// Read old name-only preferences as well as records with artwork and an ID.
static NSArray *SavedCollection(NSString *type) {
    NSMutableArray *saved = [NSMutableArray array];
    for (id entry in [A.prefs arrayForKey:type]) {
        if ([entry isKindOfClass:NSString.class])
            [saved addObject:@{@"group":type, @"title":entry}];
        else if ([String(Dict(entry)[@"title"]) length])
            [saved addObject:entry];
    }
    return saved;
}
static NSUInteger GroupIndex(NSArray *groups, NSDictionary *row) {
    return [groups indexOfObjectPassingTest:^BOOL(NSDictionary *g, NSUInteger idx, BOOL *stop) {
        if ([g[@"browseID"] length] && [row[@"browseID"] length])
            return [g[@"browseID"] isEqual:row[@"browseID"]];
        if ([g[@"title"] caseInsensitiveCompare:row[@"title"]] != NSOrderedSame)
            return NO;
        return ![row[@"group"] isEqual:@"Albums"] || ![g[@"artist"] length] || ![row[@"artist"] length] ||
               [g[@"artist"] caseInsensitiveCompare:row[@"artist"]] == NSOrderedSame;
    }];
}
static NSDictionary *GroupFromSong(NSString *tab, NSDictionary *song) {
    BOOL artist = [tab isEqual:@"Artists"];
    return @{@"group":tab, @"title":String(song[artist ? @"artist" : @"album"]),
             @"artist":String(song[@"artist"]), @"image":artist ? @"" : String(song[@"image"])};
}
static void SaveGroup(NSDictionary *row) {
    NSString *type = row[@"group"];
    if (!GroupShelf(type) || ![row[@"title"] length])
        return;
    NSMutableArray *entries = [SavedCollection(type) mutableCopy];
    NSUInteger index = GroupIndex(entries, row);
    if (index != NSNotFound)
        [entries removeObjectAtIndex:index];
    else {
        NSMutableDictionary *saved = [row mutableCopy];
        [saved removeObjectForKey:@"saved"];
        [entries insertObject:saved atIndex:0];
    }
    [A.prefs setObject:entries forKey:type];
}
static void ResolveSavedImage(ANPane *pane, NSDictionary *entry);
static NSArray *GroupRows(ANPane *pane, NSString *tab, NSString *filter) {
    NSArray *saved = SavedCollection(tab);
    NSDictionary *search = pane.state[tab];
    BOOL current = On(@"catalog") && filter.length && [filter isEqual:search[@"query"]];
    if (current)
        pane.state[@"resultNote"] = search[@"note"];
    NSMutableArray *results = current ? [search[@"items"] mutableCopy] : [NSMutableArray array];
    for (NSDictionary *entry in saved) {
        if (GroupIndex(results, entry) != NSNotFound)
            continue;
        NSString *text = Format(@"%@ %@", entry[@"title"], String(entry[@"artist"]));
        if (!filter.length || [text localizedCaseInsensitiveContainsString:filter])
            [results addObject:entry];
    }
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *value in results) {
        NSMutableDictionary *row = [value mutableCopy];
        row[@"saved"] = @(GroupIndex(saved, value) != NSNotFound);
        if (![row[@"subtitle"] length])
            row[@"subtitle"] = [tab isEqual:@"Artists"] ? @"Following" : row[@"artist"] ?: @"Saved album";
        [rows addObject:row];
        if (!filter.length && ![row[@"image"] length] && On(@"catalog"))
            ResolveSavedImage(pane, value);
    }
    return rows;
}

static NSString *MusicQuery(ANPane *p) {
    return [String(p.fields[@"musicSearch"])
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}
BOOL FilterMusicOnEdit(ANPane *p) {
    if (!MusicQuery(p).length) {
        [p.state removeObjectsForKeys:@[
            @"catalogTicket", @"catalogQuery", @"catalogNote", @"results", @"mixSeed", @"collection", @"Artists", @"Albums"
        ]];
        return YES;
    }
    // Local lists can filter on every edit. Only an explicit search or
    // choosing a catalog tab may send a query to the catalog.
    return ![p.state[@"shelf"] isEqual:@"Songs"] || !On(@"catalog");
}
void PrepareLibrary(ANPane *p) {
    NSString *tab = p.state[@"shelf"] ?: @"Songs";
    BOOL catalog = [tab isEqual:@"Songs"] && On(@"catalog");
    NSString *filter = catalog ? @"" : MusicQuery(p);
    p.state[@"group"] = Format(@"%@/%@", tab, catalog ? String(p.state[@"catalogQuery"]) : filter);
    p.state[@"resultNote"] = catalog         ? String(p.state[@"catalogNote"])
                             : filter.length ? @"No matches in this collection."
                                             : @"";
    NSMutableArray *rows = [NSMutableArray array];
    if (GroupShelf(tab)) {
        p.state[@"headers"] = @0;
        p.state[@"rows"] = GroupRows(p, tab, filter);
        return;
    }
    NSArray *items = p.state[@"results"] ?: A.data[@"recent"];
    if ([tab isEqual:@"Queue"])
        items = A.data[@"upNext"];
    else if ([tab isEqual:@"Liked"] || filter.length)
        items = A.data[@"liked"];
    NSInteger idx = -1;
    NSString *lastLane = nil;
    NSUInteger headers = 0;
    for (id value in items) {
        idx++;
        NSMutableDictionary *row = [value mutableCopy];
        row[@"subtitle"] = LabelFor(row);
        row[@"saved"] = @(IsFavorite(row));
        row[@"index"] = @(idx);
        if (![tab isEqual:@"Queue"]) {
            for (NSDictionary *item in A.data[@"upNext"])
                if (SameSong(item, row)) {
                    row[@"queued"] = @YES;
                    break;
                }
        }
        if (filter.length) {
            NSString *text = Format(@"%@ %@", row[@"title"], row[@"subtitle"]);
            if (![text localizedCaseInsensitiveContainsString:filter])
                continue;
        }
        if ([tab isEqual:@"Queue"]) {
            NSString *lane = row[@"lane"] ?: @"Playing Next";
            if (![lane isEqual:lastLane]) {
                row[@"caption"] = [@[ @"Playing Next", @"Autoplay" ] containsObject:lane]
                                      ? lane
                                      : Format(@"Next from %@", lane);
                headers++;
                lastLane = lane;
            }
        }
        [rows addObject:row];
    }
    p.state[@"headers"] = @(headers);
    p.state[@"rows"] = rows;
}
static void SearchCatalog(ANPane *p, NSString *q);
// The five tabs share one field. Explicit commands such as "Add mix to
// queue" still open the whole destination so newly added items are visible.
static void SelectShelf(ANPane *p, NSString *tab, BOOL keepQuery) {
    [p.window makeFirstResponder:nil];
    if (!keepQuery)
        [p.fields removeObjectForKey:@"musicSearch"];
    p.state[@"shelf"] = tab;
    p.state[@"page"] = @"find";
    p.state[@"expanded"] = @YES;
    NSString *query = MusicQuery(p);
    NSString *cached = GroupShelf(tab) ? p.state[tab][@"query"] : p.state[@"catalogQuery"];
    if (keepQuery && ([tab isEqual:@"Songs"] || GroupShelf(tab)) && On(@"catalog") && query.length &&
        ![query isEqual:cached]) {
        SearchCatalog(p, query);
        return;
    }
    [p render];
}

static NSURLSessionDataTask *FetchCatalog(NSString *q, NSString *seed, NSString *tab,
                                           NSDictionary *parent, void (^reply)(NSArray *, BOOL)) {
    BOOL mix = ValidVideoID(seed);
    NSString *endpoint =
        Format(@"https://music.youtube.com/youtubei/v1/%@?prettyPrint=false", mix ? @"next" : parent ? @"browse" : @"search");
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:endpoint]];
    request.HTTPMethod = @"POST";
    [request setValue:@"https://music.youtube.com" forHTTPHeaderField:@"Origin"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    NSMutableDictionary *body = [@{
        @"context" : @{
            @"client" : @{@"clientName" : @"WEB_REMIX", @"clientVersion" : @"1.20250101.01.00", @"hl" : @"en"}
        }
    } mutableCopy];
    if (mix)
        [body addEntriesFromDictionary:@{
            @"videoId" : seed,
            @"playlistId" : [@"RDAMVM" stringByAppendingString:seed],
            @"isAudioOnly" : @YES
        }];
    else if (parent)
        body[@"browseId"] = parent[@"browseID"];
    else {
        body[@"query"] = q;
        body[@"params"] = [tab isEqual:@"Artists"] ? @"EgWKAQIgAWoKEAkQBRAKEAMQBA==" :
                          [tab isEqual:@"Albums"] ? @"EgWKAQIYAWoKEAkQBRAKEAMQBA==" : @"EgWKAQIIAWoKEAkQBRAKEAMQBA==";
    }
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    NSURLSessionDataTask *task = [CatalogSession()
        dataTaskWithRequest:request
          completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
              NSMutableArray *rows = [NSMutableArray array];
              id result = (!error && data.length && data.length < 6000000)
                              ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil]
                              : nil;
              if (result) {
                  NSMutableSet *seen = [NSMutableSet set];
                  if (mix)
                      [seen addObject:seed];
                  CollectRows(parent ? Dict(result)[@"contents"] : result, rows, seen, 0, mix, tab, parent);
              }
              BOOL unavailable = !result || Dict(result)[@"error"];
              Later(0, ^{
                  reply(rows, unavailable);
              });
          }];
    [task resume];
    return task;
}

// Older saves and artists followed from the song menu may have no image.
// Resolve exact matches only when their collection is opened. Keep one
// request in flight, and never re-create an item removed in the meantime.
static void ResolveSavedImage(ANPane *pane, NSDictionary *entry) {
    if ((A.demo && !A.data[@"catalogCheck"]) || pane.state[@"resolvingImage"] || A.locked)
        return;
    NSString *tab = entry[@"group"], *name = entry[@"title"];
    NSString *query = [tab isEqual:@"Albums"] && [entry[@"artist"] length] ?
                      Format(@"%@ %@", name, entry[@"artist"]) : name;
    NSMutableSet *tried = pane.state[@"imageLookups"] ?: [NSMutableSet set];
    NSString *key = Format(@"%@/%@", tab, query);
    if ([tried containsObject:key] || !name.length || query.length > 300)
        return;
    [tried addObject:key];
    pane.state[@"imageLookups"] = tried;
    pane.state[@"resolvingImage"] = key;
    __weak ANPane *weak = pane;
    FetchCatalog(query, @"", tab, nil, ^(NSArray *rows, BOOL unavailable) {
        ANPane *p = weak;
        if (![p.state[@"resolvingImage"] isEqual:key])
            return;
        [p.state removeObjectForKey:@"resolvingImage"];
        if (!On(@"catalog") || A.locked)
            return;
        NSUInteger found = GroupIndex(rows, entry);
        NSMutableArray *saved = [SavedCollection(tab) mutableCopy];
        NSUInteger index = GroupIndex(saved, entry);
        if (index != NSNotFound && found != NSNotFound && [rows[found][@"image"] length] &&
            ![saved[index][@"image"] length]) {
            saved[index] = rows[found];
            [A.prefs setObject:saved forKey:tab];
        }
        if (p.window.isVisible && !p.editing && [p.state[@"page"] isEqual:@"find"] &&
            GroupShelf(p.state[@"shelf"]) && !MusicQuery(p).length)
            [p render];
    });
}
// The three catalog tabs cache one response each. A late response may
// populate its own cache, but may never replace the current tab's results.
static void SearchGroups(ANPane *p, NSString *tab, NSString *q) {
    if (A.demo && !A.data[@"catalogCheck"]) {
        [p render];
        return;
    }
    NSString *ticket = NSUUID.UUID.UUIDString;
    p.state[tab] = @{@"query":q, @"ticket":ticket, @"items":@[], @"note":@"Searching YouTube Music…"};
    [p render];
    __weak ANPane *weak = p;
    FetchCatalog(q, @"", tab, nil, ^(NSArray *rows, BOOL unavailable) {
        ANPane *pane = weak;
        if (!pane || ![pane.state[tab][@"ticket"] isEqual:ticket] || !On(@"catalog"))
            return;
        NSString *note = rows.count ? @"" : unavailable ? @"YouTube Music is unavailable. Try again." :
            ([tab isEqual:@"Artists"] ? @"No artists found." : @"No albums found.");
        pane.state[tab] = @{@"query":q, @"items":rows, @"note":note};
        if (![pane.state[@"shelf"] isEqual:tab] || ![MusicQuery(pane) isEqual:q])
            return;
        if (!pane.editing && [pane.state[@"page"] isEqual:@"find"] && [pane.state[@"expanded"] boolValue])
            [pane render];
        else
            pane.dirty = YES;
    });
}
static void CatalogRequest(ANPane *p, NSString *q, NSString *seed, NSDictionary *parent) {
    BOOL mix = ValidVideoID(seed);
    if (mix && !On(@"catalog")) {
        [p warn:@"Enable YouTube Music in Connections."];
        return;
    }
    if (!q.length || q.length > 300) {
        [p warn:@"Enter a shorter search."];
        return;
    }
    [p.window makeFirstResponder:nil];
    NSString *shelf = p.state[@"shelf"] ?: @"Songs";
    if (GroupShelf(shelf) && On(@"catalog")) {
        SearchGroups(p, shelf, q);
        return;
    }
    if (![shelf isEqual:@"Songs"] || !On(@"catalog")) {
        [p render];
        return;
    }
    [p.state removeObjectsForKeys:@[ @"mixSeed", @"collection" ]];
    if (mix)
        p.state[@"mixSeed"] = seed;
    p.state[@"catalogQuery"] = q;
    p.state[@"results"] = @[];
    p.state[@"catalogNote"] = mix ? @"Finding related songs…" : @"Searching YouTube Music…";
    NSString *ticket = NSUUID.UUID.UUIDString;
    p.state[@"catalogTicket"] = ticket;
    [p render];
    if (A.demo && !A.data[@"catalogCheck"]) {
        p.state[@"results"] = @[
            @{
                @"title" : @"Late Night Transit",
                @"artist" : @"Studio session",
                @"album" : @"City Lines",
                @"video" : @"demo0000001",
                @"app" : @"YouTube Music"
            },
            @{
                @"title" : @"Passing Lights",
                @"artist" : @"Studio session",
                @"album" : @"City Lines",
                @"video" : @"demo0000002",
                @"app" : @"YouTube Music"
            },
            @{
                @"title" : @"Dawn Platform",
                @"artist" : @"Studio session",
                @"album" : @"First Light",
                @"video" : @"demo0000003",
                @"app" : @"YouTube Music"
            }
        ];
        [p.state removeObjectsForKeys:@[ @"catalogNote", @"catalogTicket" ]];
        [p render];
        return;
    }
    __weak ANPane *weak = p;
    FetchCatalog(q, seed, shelf, parent, ^(NSArray *rows, BOOL unavailable) {
        ANPane *pane = weak;
        if (!pane || ![pane.state[@"catalogTicket"] isEqual:ticket] || !On(@"catalog"))
            return;
        [pane.state removeObjectForKey:@"catalogTicket"];
        pane.state[@"results"] = rows;
        pane.state[@"catalogNote"] = rows.count    ? @""
                                     : unavailable ? @"YouTube Music is unavailable. Try again."
                                                   : @"No songs found.";
        // Cache the reply while a different tab is active. Never replace
        // that tab's rows, focus or empty-state message with catalog data.
        if (![pane.state[@"shelf"] isEqual:@"Songs"])
            return;
        if (!pane.editing && [pane.state[@"page"] isEqual:@"find"] && [pane.state[@"expanded"] boolValue])
            [pane render];
        else
            pane.dirty = YES;
    });
}
static void SearchCatalog(ANPane *p, NSString *q) {
    CatalogRequest(p, q, @"", nil);
}

static void MixFrom(ANPane *p, NSDictionary *row) {
    SelectShelf(p, @"Songs", NO);
    NSString *title = String(row[@"title"]);
    p.fields[@"musicSearch"] = title;
    CatalogRequest(p, title, String(row[@"video"]), nil);
}
// The single upcoming list is ordered by lane. Manual entries survive a new
// selection, the source belongs to that selection, and radio is expendable.
static NSString *const Manual = @"Playing Next", *const Radio = @"Autoplay";
static NSURLSessionDataTask *mixTask;
static ANPane *PlayerPane(void) {
    for (ANPane *p in A.panes)
        if (OwnsYouTube(p))
            return p;
    for (ANPane *p in A.panes)
        if ([p.state[@"kind"] isEqual:@"detail"] && [p.state[@"detachedMusic"] boolValue] &&
            [p.state[@"page"] isEqual:@"home"])
            return p;
    return A.panes.firstObject;
}
static NSUInteger IndexOf(NSArray *songs, NSDictionary *item) {
    for (NSUInteger i = 0; i < songs.count; i++)
        if (SameSong(songs[i], item))
            return i;
    return NSNotFound;
}
static BOOL Playable(NSDictionary *song) {
    return [song[@"path"] length] || (On(@"catalog") && ValidVideoID(String(song[@"video"])));
}
static NSDictionary *Entry(NSDictionary *song, NSString *lane) {
    NSMutableDictionary *item = [Record(song) mutableCopy];
    item[@"lane"] = lane;
    return item;
}
static void ForgetMix(void) {
    [mixTask cancel];
    mixTask = nil;
    [A.data removeObjectsForKeys:@[ @"mixRequest", @"waitingNext", @"radioError" ]];
}
static void DropLane(NSString *lane) {
    NSMutableArray *queue = A.data[@"upNext"];
    for (NSDictionary *song in queue.copy)
        if ([song[@"lane"] isEqual:lane])
            [queue removeObject:song];
}
void AddManual(NSDictionary *song, BOOL next) {
    if (!Playable(song) || SameSong(song, A.data[@"queueCurrent"]))
        return;
    NSMutableArray *queue = A.data[@"upNext"];
    NSUInteger index = IndexOf(queue, song);
    if (index != NSNotFound)
        [queue removeObjectAtIndex:index];
    NSUInteger pos = 0;
    if (!next)
        while (pos < queue.count && [queue[pos][@"lane"] isEqual:Manual])
            pos++;
    [queue insertObject:Entry(song, Manual) atIndex:pos];
}
static void Remember(NSDictionary *song) {
    if (!song)
        return;
    NSMutableArray *past = A.data[@"songHistory"];
    if (!past)
        A.data[@"songHistory"] = past = [NSMutableArray array];
    if (!SameSong(past.lastObject, song))
        [past addObject:song];
    if (past.count > 200)
        [past removeObjectAtIndex:0];
}
static void FillRadio(void);
void ApplyRadio(NSString *request, NSArray *tracks) {
    if (![request isEqual:A.data[@"mixRequest"]])
        return;
    BOOL pending = [A.data[@"waitingNext"] boolValue];
    ForgetMix();
    if (A.locked || !On(@"catalog") || !On(@"autoplay"))
        return;
    NSMutableArray *queue = A.data[@"upNext"];
    for (NSDictionary *song in tracks) {
        if (!ValidVideoID(String(song[@"video"])) || SameSong(song, A.data[@"queueCurrent"]) ||
            IndexOf(queue, song) != NSNotFound || IndexOf(A.data[@"songHistory"], song) != NSNotFound)
            continue;
        [queue addObject:Entry(song, Radio)];
    }
    if (!queue.count)
        A.data[@"radioError"] = @YES;
    if (pending && !AdvanceQueue())
        [PlayerPane() warn:@"No more songs available."];
    [A refresh];
}
static void FillRadio(void) {
    NSDictionary *current = A.data[@"queueCurrent"];
    NSString *seed = String(current[@"video"]);
    if (!On(@"catalog") || !On(@"autoplay") || !ValidVideoID(seed) || A.locked || [A.data[@"upNext"] count] ||
        A.data[@"mixRequest"] || A.data[@"radioError"])
        return;
    NSString *request = NSUUID.UUID.UUIDString;
    A.data[@"mixRequest"] = request;
    if (A.testing && !A.data[@"catalogCheck"])
        return;
    mixTask = FetchCatalog(@"", seed, @"Songs", nil, ^(NSArray *songs, BOOL unavailable) {
        ApplyRadio(request, songs);
    });
}
void QueueOptionsChanged(void) {
    ForgetMix();
    DropLane(Radio);
    if (!A.locked)
        FillRadio();
}
static BOOL Begin(ANPane *p, NSDictionary *song) {
    if (A.locked || !Playable(song))
        return NO;
    if ([song[@"path"] length])
        return StartLocalFile(song[@"path"]);
    return PlayCatalogSong(p, song);
}
static void ChangedTrack(NSDictionary *song, BOOL remember) {
    ForgetMix();
    if (remember && !SameSong(song, A.data[@"queueCurrent"]))
        Remember(A.data[@"queueCurrent"]);
    A.data[@"queueCurrent"] = Record(song);
    FillRadio();
    [A refresh];
}
BOOL PlayAmong(ANPane *p, NSDictionary *song, NSArray *rest, NSString *source) {
    if (!Begin(p, song))
        return NO;
    NSMutableArray *queue = A.data[@"upNext"];
    for (NSDictionary *old in queue.copy)
        if (![old[@"lane"] isEqual:Manual] || SameSong(old, song))
            [queue removeObject:old];
    for (NSDictionary *entry in rest)
        if (Playable(entry) && !SameSong(entry, song) && IndexOf(queue, entry) == NSNotFound)
            [queue addObject:Entry(entry, source)];
    ChangedTrack(song, YES);
    return YES;
}
static BOOL Jump(ANPane *p, NSUInteger i) {
    NSMutableArray *queue = A.data[@"upNext"];
    NSDictionary *song = At(queue, i);
    if (!song || !Begin(p, song))
        return NO;
    if ([song[@"lane"] isEqual:Manual])
        [queue removeObjectAtIndex:i];
    else
        for (NSInteger j = i; j >= 0; j--)
            if (![queue[j][@"lane"] isEqual:Manual])
                [queue removeObjectAtIndex:j];
    ChangedTrack(song, YES);
    return YES;
}
BOOL AdvanceQueue(void) {
    if (A.locked)
        return NO;
    if (![A.data[@"upNext"] count]) {
        if (!A.data[@"mixRequest"])
            return NO;
        A.data[@"waitingNext"] = @YES;
        return YES;
    }
    return Jump(PlayerPane(), 0);
}
BOOL PreviousSong(ANPane *p) {
    NSMutableArray *past = A.data[@"songHistory"], *queue = A.data[@"upNext"];
    NSDictionary *last = past.lastObject, *current = A.data[@"queueCurrent"];
    if (!last || !Begin(p, last))
        return NO;
    [past removeLastObject];
    NSUInteger i = IndexOf(queue, last);
    if (i != NSNotFound)
        [queue removeObjectAtIndex:i];
    if (current && !SameSong(current, last) && IndexOf(queue, current) == NSNotFound)
        [queue insertObject:Entry(current, Manual) atIndex:0];
    ChangedTrack(last, NO);
    return YES;
}
static void PlayItem(ANPane *p, NSDictionary *song) {
    if (!song)
        return;
    if (!song[@"path"] && !ValidVideoID(String(song[@"video"]))) {
        SelectShelf(p, @"Songs", NO);
        NSString *q = Format(@"%@ %@", String(song[@"title"]), String(song[@"artist"]));
        p.fields[@"musicSearch"] = q;
        SearchCatalog(p, q);
        return;
    }
    NSArray *rows = p.state[@"rows"];
    NSString *source = [p.state[@"shelf"] isEqual:@"Liked"] ? @"Liked Songs" :
                     p.state[@"mixSeed"] ? @"Song mix" :
                     p.state[@"collection"] ?: (song[@"path"] ? @"Local files" : nil);
    NSUInteger row = [rows indexOfObjectIdenticalTo:song];
    NSArray *rest =
        source && row < rows.count ? [rows subarrayWithRange:NSMakeRange(row + 1, rows.count - row - 1)] : @[];
    if (!PlayAmong(p, song, rest, source)) {
        if (![p.state[@"warning"] length])
            [p warn:@"Track unavailable. Check the source in Connections."];
        return;
    }
    [p act:@"page:home"];
}
static void Options(ANPane *p, NSDictionary *row) {
    NSString *group = String(row[@"group"]), *artist = String(row[@"artist"]), *album = String(row[@"album"]);
    if (group.length) {
        BOOL saved = [row[@"saved"] boolValue];
        NSString *choice = [group isEqual:@"Artists"] ? (saved ? @"Unfollow artist" : @"Follow artist") :
                                                        (saved ? @"Remove album" : @"Save album");
        [p menu:@[ choice ] selected:^(NSString *v) {
            SaveGroup(row);
            [A refresh];
        }];
        return;
    }
    NSDictionary *artistRow = GroupFromSong(@"Artists", row), *albumRow = GroupFromSong(@"Albums", row);
    NSString *artistOption = GroupIndex(SavedCollection(@"Artists"), artistRow) != NSNotFound ?
                             @"Unfollow artist" : @"Follow artist";
    NSString *albumOption = GroupIndex(SavedCollection(@"Albums"), albumRow) != NSNotFound ?
                            @"Remove album" : @"Save album";
    NSMutableArray *names = [NSMutableArray array];
    if (row[@"path"] || row[@"video"])
        [names addObject:@"Play next"];
    if (On(@"catalog") && ValidVideoID(String(row[@"video"])))
        [names addObject:@"Song mix"];
    [names addObject:@"Find song"];
    if (artist.length)
        [names addObjectsFromArray:@[ @"More by artist", artistOption ]];
    if (album.length)
        [names addObjectsFromArray:@[ @"Show album", albumOption ]];
    [p menu:names
        selected:^(NSString *v) {
            if ([v isEqual:@"Song mix"]) {
                MixFrom(p, row);
                return;
            }
            if ([v isEqual:@"Play next"]) {
                AddManual(row, YES);
                [A refresh];
                return;
            } else if ([v isEqual:artistOption])
                SaveGroup(artistRow);
            else if ([v isEqual:albumOption])
                SaveGroup(albumRow);
            else {
                SelectShelf(p, @"Songs", NO);
                NSString *q = [v isEqual:@"Show album"]  ? Format(@"%@ %@", artist, album)
                              : [v isEqual:@"Find song"] ? Format(@"%@ %@", row[@"title"], artist)
                                                         : artist;
                p.fields[@"musicSearch"] = q;
                SearchCatalog(p, q);
                if (![v isEqual:@"Find song"])
                    p.state[@"collection"] = q;
                return;
            }
            [p render];
        }];
}
BOOL LibraryAction(ANPane *p, NSString *op, NSString *data) {
    if ([op isEqual:@"catalogSearch"]) {
        p.fields[@"musicSearch"] = data;
        SearchCatalog(p, data);
        return YES;
    }
    if (![op isEqual:@"library"])
        return LyricAction(p, op);
    NSArray *parts = [data componentsSeparatedByString:@":"];
    NSString *command = At(parts, 1);
    NSMutableArray *queue = A.data[@"upNext"];
    if ([parts.firstObject isEqual:@"shelf"]) {
        SelectShelf(p, command, YES);
        return YES;
    }
    if ([command isEqual:@"queue"] || [command isEqual:@"liked"]) {
        SelectShelf(p, command.capitalizedString, [p.state[@"page"] isEqual:@"find"]);
        return YES;
    }
    if ([command isEqual:@"addMix"] && p.state[@"mixSeed"]) {
        for (NSDictionary *song in p.state[@"rows"])
            if (![song[@"queued"] boolValue])
                AddManual(song, NO);
        SelectShelf(p, @"Queue", NO);
        return YES;
    }
    if ([command isEqual:@"mix"]) {
        NSMutableArray *mix = [NSMutableArray array];
        for (NSDictionary *song in A.data[@"liked"])
            if ([song[@"path"] length] || (On(@"catalog") && [song[@"video"] length]))
                [mix addObject:song];
        if (!mix.count) {
            [p warn:@"Like a search result or local file first."];
            return YES;
        }
        while (mix.count) {
            NSUInteger i = arc4random_uniform((uint32_t)mix.count);
            AddManual(mix[i], NO);
            [mix removeObjectAtIndex:i];
        }
        SelectShelf(p, @"Queue", NO);
        return YES;
    }
    NSDictionary *row = At(p.state[@"rows"], [At(parts, 2) integerValue]);
    if (!row)
        return YES;
    NSUInteger i = [row[@"index"] unsignedIntegerValue];
    BOOL queued = [p.state[@"shelf"] isEqual:@"Queue"];
    if (queued && !SameSong(row, At(queue, i))) {
        [p render];
        return YES;
    }
    if ([command isEqual:@"radio"]) {
        MixFrom(p, row);
        return YES;
    }
    if ([command isEqual:@"play"]) {
        if (row[@"group"]) {
            SelectShelf(p, @"Songs", NO);
            NSString *q = row[@"title"];
            if (![row[@"browseID"] length] && [row[@"group"] isEqual:@"Albums"] && [row[@"artist"] length])
                q = Format(@"%@ %@", row[@"artist"], q);
            p.fields[@"musicSearch"] = q;
            CatalogRequest(p, q, @"", [row[@"browseID"] length] ? row : nil);
            p.state[@"collection"] = row[@"title"];
        } else {
            if (queued && row[@"video"] && !On(@"catalog")) {
                [p warn:@"Enable YouTube Music in Connections."];
                return YES;
            }
            if (queued) {
                if (Jump(p, i))
                    [p act:@"page:home"];
                else if (![p.state[@"warning"] length])
                    [p warn:@"Track unavailable. Check the source in Connections."];
            } else
                PlayItem(p, row);
        }
    } else if ([command isEqual:@"options"])
        Options(p, row);
    else {
        if ([command isEqual:@"save"]) {
            if (row[@"group"])
                SaveGroup(row);
            else
                ToggleFavorite(row);
        }
        if ([command isEqual:@"add"]) {
            if ([row[@"queued"] boolValue]) {
                SelectShelf(p, @"Queue", NO);
                return YES;
            }
            if (!row[@"path"] && !row[@"video"]) {
                PlayItem(p, row);
                return YES;
            }
            AddManual(row, NO);
        }
        if ([command isEqual:@"remove"] && queued) {
            [queue removeObjectAtIndex:i];
            if (![row[@"lane"] isEqual:Radio])
                FillRadio();
        }
        [A refresh];
    }
    return YES;
}

BOOL PlayCatalogSong(ANPane *p, NSDictionary *song) {
    NSString *identifier = String(song[@"video"]);
    if (!ValidVideoID(identifier) || !On(@"catalog"))
        return NO;
    return StartYouTube(p, Record(song));
}
